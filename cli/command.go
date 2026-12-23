package main

import (
	"fmt"
	"io"
	"math"
	"net/url"
	"slices"
	"strconv"
	"strings"
)

type kind int

const (
	kindString kind = iota
	kindInt
	kindNumber
	kindBool
	kindTrueFalse // a boolean that is given a value, for an edit that must be able to say no
)

// flagDef describes one flag. field is the API's name for the value, in the request body or the query string; flags
// without one are read by the command itself.
type flagDef struct {
	name, value string
	usage       string
	field       string
	kind        kind
	repeat      bool
	required    bool
	choices     []string
}

type command struct {
	name    string // "remedies adjust"
	args    string // "REMEDY"
	min     int
	max     int // -1: any number
	summary string
	notes   string
	example string
	flags   []flagDef
	paged   bool // a list: takes --page, --per-page and --all
	post    bool // sends a POST: takes --idempotency-key
	local   bool // needs no server settings
	run     func(*call) error
}

var globalFlags = []flagDef{
	{name: "json", kind: kindBool, usage: "print the API's JSON (the default when stdout is not a terminal)"},
	{name: "verbose", kind: kindBool, usage: "log each request to stderr, without the token"},
	{name: "help", kind: kindBool, usage: "show help"},
}

var pageFlags = []flagDef{
	{name: "page", value: "N", kind: kindInt, field: "page", usage: "page to fetch (default 1)"},
	{name: "per-page", value: "N", kind: kindInt, field: "per_page", usage: "rows per page (default 50, max 200)"},
	{name: "all", kind: kindBool, usage: "fetch every page and merge them into one list"},
}

var keyFlag = flagDef{name: "idempotency-key", value: "KEY", usage: "unique key of this request (default random); repeating a command with the same key within 24 hours acts once"}

// allFlags are the command's own flags and those its nature adds, without the global ones.
func (cmd *command) allFlags() []flagDef {
	flags := slices.Clone(cmd.flags)
	if cmd.paged {
		flags = append(flags, pageFlags...)
	}
	if cmd.post {
		flags = append(flags, keyFlag)
	}
	return flags
}

func (cmd *command) usage() string {
	s := "remedium " + cmd.name
	if cmd.args != "" {
		s += " " + cmd.args
	}
	for _, f := range cmd.flags {
		if f.required {
			s += " " + f.label()
		}
	}
	if len(cmd.allFlags()) > 0 {
		s += " [flags]"
	}
	return s
}

func (f flagDef) label() string {
	if f.value == "" {
		return "--" + f.name
	}
	return "--" + f.name + " " + f.value
}

// call is one parsed command line.
type call struct {
	*app
	cmd    *command // nil: the general help
	group  string   // set with a nil cmd: help of one group
	args   []string
	flags  map[string][]string
	json   bool
	client *client
	stderr io.Writer
}

func (c *call) has(name string) bool  { return len(c.flags[name]) > 0 }
func (c *call) bool(name string) bool { return c.has(name) }

func (c *call) str(name string) string {
	if values := c.flags[name]; len(values) > 0 {
		return values[len(values)-1]
	}
	return ""
}

// int reads a flag whose value parse already checked.
func (c *call) int(name string, fallback int) int {
	if !c.has(name) {
		return fallback
	}
	n, _ := strconv.Atoi(c.str(name))
	return n
}

// fields collects the given flags under their API names. An empty value clears the field: null, or an empty list.
func (c *call) fields() map[string]any {
	body := map[string]any{}
	for _, f := range c.cmd.allFlags() {
		if f.field == "" || !c.has(f.name) {
			continue
		}
		value := c.str(f.name)
		switch {
		case f.repeat:
			list := []string{}
			for _, item := range c.flags[f.name] {
				if item != "" {
					list = append(list, item)
				}
			}
			body[f.field] = list
		case f.kind == kindBool:
			body[f.field] = true
		case f.kind == kindTrueFalse:
			body[f.field] = value == "true"
		case f.kind == kindInt:
			body[f.field] = c.int(f.name, 0)
		case f.kind == kindNumber:
			body[f.field], _ = strconv.ParseFloat(value, 64)
		case value == "":
			body[f.field] = nil
		default:
			body[f.field] = value
		}
	}
	return body
}

func (c *call) query() url.Values {
	q := url.Values{}
	for name, value := range c.fields() {
		if value != nil {
			q.Set(name, fmt.Sprint(value))
		}
	}
	return q
}

// parse splits the command line. Flags may stand anywhere after the program's name; "--" ends them.
func (a *app) parse(args []string) (*call, error) {
	c := &call{app: a, flags: map[string][]string{}}
	c.json = !a.terminal

	// Global flags may come before the command and between its words; the rest waits for the command's own flags.
	var words, early []string
	rest := args
	for len(rest) > 0 && len(words) < 2 {
		word := rest[0]
		if strings.HasPrefix(word, "-") && word != "-" {
			if len(words) > 0 && !isGlobal(word) {
				break
			}
			if word == "--version" {
				word = "version"
			} else if !isGlobal(word) {
				return nil, unknownFlag(word, globalFlags, "remedium")
			} else {
				early = append(early, word)
				rest = rest[1:]
				continue
			}
		}
		words = append(words, word)
		rest = rest[1:]
		if len(words) == 1 && !isGroup(word) {
			break
		}
	}
	rest = append(early, rest...)

	if len(words) == 0 {
		return c, c.parseFlags(rest)
	}
	name := strings.Join(words, " ")
	c.cmd = findCommand(name)
	if c.cmd == nil {
		wantsHelp := slices.Contains(rest, "--help") || slices.Contains(rest, "-h")
		if len(words) == 1 && isGroup(name) {
			c.group = name
			if wantsHelp {
				return c, c.parseFlags(early)
			}
			return nil, usageError("%s needs a command: %s", name, strings.Join(verbs(name), ", "))
		}
		return nil, unknownCommand(words)
	}
	return c, c.parseFlags(rest)
}

func isGlobal(word string) bool {
	return word == "-h" || strings.HasPrefix(word, "--") &&
		slices.ContainsFunc(globalFlags, func(f flagDef) bool { return f.name == word[2:] })
}

func (c *call) parseFlags(args []string) error {
	flags, where := slices.Clone(globalFlags), "remedium"
	if c.cmd != nil {
		flags, where = append(c.cmd.allFlags(), globalFlags...), "remedium "+c.cmd.name
	}
	for i := 0; i < len(args); i++ {
		arg := args[i]
		if arg == "--" {
			c.args = append(c.args, args[i+1:]...)
			break
		}
		if arg == "-" || !strings.HasPrefix(arg, "-") {
			c.args = append(c.args, arg)
			continue
		}
		name, value, inline := strings.Cut(arg, "=")
		switch name {
		case "-h":
			name = "--help"
		case "-o":
			name = "--output"
		}
		at := slices.IndexFunc(flags, func(f flagDef) bool { return "--"+f.name == name })
		if at < 0 {
			return unknownFlag(name, flags, where)
		}
		f := flags[at]
		if f.kind == kindBool {
			if inline {
				return usageError("--%s takes no value", f.name)
			}
			c.flags[f.name] = []string{""}
			continue
		}
		if !inline {
			if i+1 == len(args) || strings.HasPrefix(args[i+1], "--") {
				return usageError("--%s needs a value: %s", f.name, f.label())
			}
			i++
			value = args[i]
		}
		if err := f.check(value); err != nil {
			return err
		}
		if c.has(f.name) && !f.repeat {
			return usageError("--%s was given twice", f.name)
		}
		c.flags[f.name] = append(c.flags[f.name], value)
	}
	c.json = c.json || c.bool("json")
	if c.cmd == nil || c.bool("help") {
		return nil
	}
	return c.checkUsage()
}

func (f flagDef) check(value string) error {
	switch f.kind {
	case kindInt:
		if _, err := strconv.Atoi(value); err != nil {
			return usageError("--%s needs a whole number", f.name)
		}
	case kindNumber:
		if n, err := strconv.ParseFloat(value, 64); err != nil || math.IsNaN(n) || math.IsInf(n, 0) {
			return usageError("--%s needs a number", f.name)
		}
	}
	if len(f.choices) > 0 && !slices.Contains(f.choices, value) {
		return usageError("--%s must be one of: %s", f.name, strings.Join(f.choices, ", "))
	}
	return nil
}

func (c *call) checkUsage() error {
	for _, f := range c.cmd.flags {
		if f.required && !c.has(f.name) {
			return usageError("%s is required. Usage: %s", f.label(), c.cmd.usage())
		}
	}
	// The message does not repeat the argument: someone may have typed a token.
	if n := len(c.args); n < c.cmd.min {
		return usageError("missing argument. Usage: %s", c.cmd.usage())
	} else if c.cmd.max >= 0 && n > c.cmd.max {
		return usageError("too many arguments (quote a name that contains spaces). Usage: %s", c.cmd.usage())
	}
	for _, arg := range c.args {
		if strings.TrimSpace(arg) == "" {
			return usageError("an argument is empty. Usage: %s", c.cmd.usage())
		}
	}
	return nil
}

func findCommand(name string) *command {
	for _, cmd := range commands() {
		if cmd.name == name {
			return cmd
		}
	}
	return nil
}

func isGroup(word string) bool { return len(verbs(word)) > 0 }

func verbs(group string) []string {
	var found []string
	for _, cmd := range commands() {
		if noun, verb, ok := strings.Cut(cmd.name, " "); ok && noun == group {
			found = append(found, verb)
		}
	}
	return found
}

func unknownCommand(words []string) error {
	var candidates []string
	prefix, last := "", words[len(words)-1]
	if len(words) == 2 {
		prefix, candidates = words[0]+" ", verbs(words[0])
	} else {
		for _, cmd := range commands() {
			noun, _, _ := strings.Cut(cmd.name, " ")
			candidates = append(candidates, noun)
		}
	}
	message := fmt.Sprintf("unknown command %q", strings.Join(words, " "))
	if best := closest(last, candidates); best != "" {
		return usageError("%s: did you mean `remedium %s%s`?", message, prefix, best)
	}
	if prefix != "" {
		return usageError("%s: %shas %s", message, prefix, strings.Join(candidates, ", "))
	}
	return usageError("%s: `remedium help` lists them all", message)
}

func unknownFlag(name string, flags []flagDef, where string) error {
	name, _, _ = strings.Cut(name, "=")
	var names []string
	for _, f := range flags {
		names = append(names, "--"+f.name)
	}
	if best := closest(name, names); best != "" {
		return usageError("unknown flag %s: did you mean %s?", name, best)
	}
	return usageError("unknown flag %s: `%s --help` lists the flags", name, where)
}

// closest returns the candidate a typo or an abbreviation most likely meant, or "".
func closest(word string, candidates []string) string {
	best, bestDistance := "", 1+max(2, len(word)/3)
	for _, candidate := range candidates {
		distance := editDistance(word, candidate)
		if stem := strings.TrimLeft(word, "-"); len(stem) >= 3 && strings.Contains(candidate, stem) {
			distance = min(distance, 1)
		}
		if distance < bestDistance && distance < len(word) {
			best, bestDistance = candidate, distance
		}
	}
	return best
}

func editDistance(a, b string) int {
	row := make([]int, len(b)+1)
	for j := range row {
		row[j] = j
	}
	for i := range len(a) {
		diagonal := row[0]
		row[0] = i + 1
		for j := range len(b) {
			cost := 1
			if a[i] == b[j] {
				cost = 0
			}
			diagonal, row[j+1] = row[j+1], min(row[j+1]+1, row[j]+1, diagonal+cost)
		}
	}
	return row[len(b)]
}
