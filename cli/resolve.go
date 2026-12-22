package main

import (
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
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

var scales = []string{"ch", "k", "lm", "dh", "d", "x"}

// matches is stricter than the server's search, which looks for each word anywhere: there "belladonna 5ch" also finds
// Belladonna 15CH, and acting on that would change the wrong stock.
func (r remedyRef) matches(words []string) bool {
	potency, scale := strings.ToLower(r.Potency), strings.ToLower(r.Scale)
	name := strings.Fields(strings.ToLower(r.Name))
	for _, word := range words {
		if word == potency || word == scale || word == potency+scale {
			continue
		}
		if slices.Contains(scales, word) || !slices.ContainsFunc(name, func(part string) bool { return strings.HasPrefix(part, word) }) {
			return false
		}
	}
	return true
}

// remedyID turns an id or a name such as "belladonna 30ch" into an id. It never chooses between several remedies.
func (c *call) remedyID(arg string) (int, error) {
	arg = strings.TrimSpace(arg)
	if onlyDigits.MatchString(arg) {
		return parseID("the remedy id", arg)
	}
	q := url.Values{"q": {arg}, "per_page": {"200"}}
	res, err := c.client.do(request{method: "GET", path: "/remedies?" + q.Encode()})
	if err != nil {
		return 0, err
	}
	var found []remedyRef
	if err := res.decode(&found); err != nil {
		return 0, err
	}
	words := strings.Fields(strings.ToLower(arg))
	var matching, exact []remedyRef
	for _, r := range found {
		if r.matches(words) {
			matching = append(matching, r)
		}
		if squash(r.DisplayName) == squash(arg) {
			exact = append(exact, r)
		}
	}
	if len(exact) == 1 {
		return exact[0].ID, nil
	}
	switch {
	case len(matching) == 1:
		return matching[0].ID, nil
	case len(matching) > 1:
		return 0, ambiguous("remedies", arg, refList(matching))
	case len(found) > 0:
		return 0, notFound("no remedy is called %q; these are similar, use an id", arg, refList(found))
	}
	return 0, notFound("no remedy matches %q: `remedium dictionary` finds the right spelling, `remedium remedies list` what is in stock", arg, nil)
}

func squash(s string) string { return strings.ToLower(strings.Join(strings.Fields(s), "")) }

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
