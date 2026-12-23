package main

import (
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"
)

func parseID(what, arg string) (int, error) {
	id, err := strconv.Atoi(arg)
	if err != nil || id <= 0 {
		return 0, usageError("%s must be a number", what)
	}
	return id, nil
}

// id reads the positional argument at index i as a record's id.
func (c *call) id(i int, what string) (int, error) { return parseID(what, c.args[i]) }

var onlyDigits = regexp.MustCompile(`^\d+$`)

type remedyRef struct {
	ID          int    `json:"id"`
	Name        string `json:"name"`
	Potency     string `json:"potency"`
	Scale       string `json:"scale"`
	DisplayName string `json:"display_name"`
}

// dilution is a potency and a scale in the server's notation. An empty part was not given and matches any.
type dilution struct{ potency, scale string }

func (d dilution) matches(r remedyRef) bool {
	return (d.potency == "" || strings.EqualFold(d.potency, r.Potency)) && (d.scale == "" || strings.EqualFold(d.scale, r.Scale))
}

var dilutionPattern = regexp.MustCompile(`^(\d{1,4}|CM|MM)?(CH|LM|DH|K|D|X)?$`)

// highPotencies are the Korsakov potencies as people say them; the inventory has one code for each, always of scale K.
var highPotencies = map[string]string{
	"1M": "MK", "MK": "MK", "1MK": "MK",
	"10M": "XMK", "XMK": "XMK", "10MK": "XMK",
	"50M": "LMK", "LMK": "LMK", "50MK": "LMK",
}

func readDilution(words []string) (d dilution, ok bool) {
	written := strings.ToUpper(strings.Join(words, ""))
	for _, code := range []string{written, strings.TrimSuffix(written, "K")} {
		if potency := highPotencies[code]; potency != "" {
			return dilution{potency, "K"}, true
		}
	}
	parts := dilutionPattern.FindStringSubmatch(written)
	if parts == nil {
		return d, false
	}
	return dilution{parts[1], parts[2]}, true
}

// splitDilution takes the dilution off the end of what was typed, or off its beginning. It may be in up to three
// words ("1 m k").
func splitDilution(words []string) ([]string, dilution) {
	for n := min(3, len(words)); n > 0; n-- {
		rest := len(words) - n
		if d, ok := readDilution(words[rest:]); ok {
			return words[:rest], d
		}
		if d, ok := readDilution(words[:n]); ok {
			return words[n:], d
		}
	}
	return words, dilution{}
}

// remedyID turns an id or a name such as "belladonna 30ch" into an id. A complete name means only the remedy of that
// name: "sulphur" is never Hepar Sulphuris. Part of a name is accepted when the dictionary knows a single remedy it can
// mean, in stock or not. It never chooses between several.
func (c *call) remedyID(arg string) (int, error) {
	arg = strings.TrimSpace(arg)
	if onlyDigits.MatchString(arg) {
		return parseID("the remedy id", arg)
	}
	words, wanted := splitDilution(strings.Fields(arg))
	if len(words) == 0 {
		return 0, usageError("%q is only a dilution: give the name of the remedy too, or its id", arg)
	}
	name := strings.Join(words, " ")
	found, err := c.searchRemedies(name)
	if err != nil {
		return 0, err
	}
	candidates := named(found, name)
	certain := true
	var possible []string // the names in the dictionary that part of a name can stand for
	if len(candidates) == 0 {
		canonical, similar, err := c.lookUpName(name)
		if err != nil {
			return 0, err
		}
		if canonical == "" {
			candidates = selectRefs(found, func(r remedyRef) bool { return abbreviates(words, r.Name) })
			for _, name := range similar {
				if abbreviates(words, name) {
					possible = append(possible, name)
				}
			}
			// The dictionary does not complete words of one or two letters, so its silence means nothing for them.
			short := slices.ContainsFunc(words, func(word string) bool { return utf8.RuneCountInString(word) < 3 })
			certain = !short && len(possible) == 1 && len(named(candidates, possible[0])) == len(candidates)
		} else if candidates = named(found, canonical); len(candidates) == 0 && !abbreviates(words, canonical) {
			// Another spelling: the search for the typed one does not find it.
			others, err := c.searchRemedies(canonical)
			if err != nil {
				return 0, err
			}
			candidates = named(others, canonical)
			found = append(candidates, found...)
		}
	}

	matching := selectRefs(candidates, wanted.matches)
	switch {
	case len(matching) > 1:
		return 0, ambiguous("remedies", arg, refList(matching))
	case len(matching) == 0 && len(found) > 0:
		return 0, notFound("the inventory has no %q; similar remedies are listed: use an id only if you mean that one", arg, refList(found))
	case len(matching) == 0:
		return 0, notFound("the inventory has no %q: `remedium dictionary` finds the right spelling, `remedium remedies list` what is in stock", arg, nil)
	}
	if !certain {
		e := usageError("%q is not enough to tell which remedy is meant: use the full name or an id", arg)
		details := map[string]any{"matches": refList(candidates)}
		if len(possible) > 0 {
			details["possible_names"] = possible
		}
		e.Code, e.Details = "ambiguous", details
		return 0, e
	}
	return matching[0].ID, nil
}

// searchRemedies returns the remedies that contain every word, anywhere in their names.
func (c *call) searchRemedies(name string) ([]remedyRef, error) {
	res, err := c.client.do(request{method: "GET", path: withQuery("/remedies", url.Values{"q": {name}, "per_page": {"200"}})})
	if err != nil {
		return nil, err
	}
	var found []remedyRef
	err = res.decode(&found)
	return found, err
}

// lookUpName asks the dictionary which remedy a complete name or a known abbreviation stands for. It returns "" for
// anything else, and the similar names.
func (c *call) lookUpName(name string) (canonical string, similar []string, err error) {
	res, err := c.client.do(request{method: "GET", path: withQuery("/dictionary", url.Values{"q": {name}})})
	if err != nil {
		return "", nil, err
	}
	var entries []struct {
		Name  string
		Exact bool
	}
	if err := res.decode(&entries); err != nil {
		return "", nil, err
	}
	for _, entry := range entries {
		if entry.Exact {
			canonical = entry.Name
		}
		similar = append(similar, entry.Name)
	}
	return canonical, similar, nil
}

func named(refs []remedyRef, name string) []remedyRef {
	return selectRefs(refs, func(r remedyRef) bool { return strings.EqualFold(r.Name, name) })
}

func selectRefs(refs []remedyRef, accept func(remedyRef) bool) []remedyRef {
	var some []remedyRef
	for _, r := range refs {
		if accept(r) {
			some = append(some, r)
		}
	}
	return some
}

// abbreviates says whether the words begin parts of the name, each its own and in the same order.
func abbreviates(words []string, name string) bool {
	left := words
	for part := range strings.FieldsSeq(strings.ToLower(name)) {
		if len(left) > 0 && strings.HasPrefix(part, strings.ToLower(left[0])) {
			left = left[1:]
		}
	}
	return len(left) == 0
}

func refList(refs []remedyRef) []any {
	list := make([]any, len(refs))
	for i, r := range refs {
		list[i] = map[string]any{"id": r.ID, "display_name": r.DisplayName}
	}
	return list
}

// memberID turns an id or an exact name, ignoring case, into an id.
func (c *call) memberID(arg string) (int, error) {
	arg = strings.TrimSpace(arg)
	if onlyDigits.MatchString(arg) {
		return parseID("the member id", arg)
	}
	res, err := c.fetchAll("/members", url.Values{})
	if err != nil {
		return 0, err
	}
	var members []struct {
		ID   int    `json:"id"`
		Name string `json:"name"`
	}
	if err := res.decode(&members); err != nil {
		return 0, err
	}
	var id int
	var matching, everyone []any
	for _, m := range members {
		entry := map[string]any{"id": m.ID, "name": m.Name}
		everyone = append(everyone, entry)
		if strings.EqualFold(m.Name, arg) {
			id, matching = m.ID, append(matching, entry)
		}
	}
	switch len(matching) {
	case 1:
		return id, nil
	case 0:
		return 0, notFound("no family member is called %q", arg, everyone)
	}
	return 0, ambiguous("members", arg, matching)
}

func ambiguous(what, arg string, matches []any) error {
	e := usageError("%q matches %d %s: use the id of the one you mean", arg, len(matches), what)
	e.Code, e.Details = "ambiguous", map[string]any{"matches": matches}
	return e
}

func notFound(format, arg string, matches []any) error {
	e := usageError(format, arg)
	e.exit, e.Code = exitNotFound, "not_found"
	if len(matches) > 0 {
		e.Details = map[string]any{"matches": matches}
	}
	return e
}
