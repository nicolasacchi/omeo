package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"regexp"
	"strings"
	"text/tabwriter"
	"time"
	"unicode"
)

func writeJSON(w io.Writer, v any) error {
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	return enc.Encode(v)
}

// view prints an answer's data for people. Data is decoded JSON.
type view func(w io.Writer, data any)

// listView prints rows as an aligned table. Columns are pairs of title and cell; a cell is a path into the row
// ("remedy.display_name"), alternatives ("a|b": the first that is present), or a template ("{taken}/{scheduled}").
func listView(empty string, columns ...string) view {
	return func(w io.Writer, data any) {
		rows, _ := data.([]any)
		if len(rows) == 0 {
			if empty != "" {
				fmt.Fprintln(w, empty)
			}
			return
		}
		tw := tabwriter.NewWriter(w, 0, 0, 2, ' ', 0)
		for i := 0; i < len(columns); i += 2 {
			fmt.Fprint(tw, columns[i], tabUnlessLast(i, columns))
		}
		for _, row := range rows {
			for i := 0; i < len(columns); i += 2 {
				fmt.Fprint(tw, cell(row, columns[i+1]), tabUnlessLast(i, columns))
			}
		}
		tw.Flush()
	}
}

func tabUnlessLast(i int, columns []string) string {
	if i+2 >= len(columns) {
		return "\n"
	}
	return "\t"
}

// detailView prints one record as aligned "label  value" lines, with the same pairs as listView.
func detailView(fields ...string) view {
	return func(w io.Writer, data any) {
		tw := tabwriter.NewWriter(w, 0, 0, 2, ' ', 0)
		for i := 0; i < len(fields); i += 2 {
			fmt.Fprintf(tw, "%s\t%s\n", fields[i], cell(data, fields[i+1]))
		}
		tw.Flush()
	}
}

func lineView(template string) view {
	return func(w io.Writer, data any) { fmt.Fprintln(w, fill(template, data)) }
}

// section prints a nested list below the main view, under a blank line.
func section(path string, v view) view {
	return func(w io.Writer, data any) {
		if rows, _ := dig(data, path).([]any); len(rows) > 0 {
			fmt.Fprintln(w)
			v(w, rows)
		}
	}
}

func views(vs ...view) view {
	return func(w io.Writer, data any) {
		for _, v := range vs {
			v(w, data)
		}
	}
}

var placeholder = regexp.MustCompile(`\{[^}]+\}`)

func fill(template string, row any) string {
	return placeholder.ReplaceAllStringFunc(template, func(p string) string { return cell(row, p[1:len(p)-1]) })
}

func cell(row any, spec string) string {
	if strings.Contains(spec, "{") {
		return fill(spec, row)
	}
	for path := range strings.SplitSeq(spec, "|") {
		if v := dig(row, path); v != nil {
			return text(v)
		}
	}
	return "-"
}

func dig(v any, path string) any {
	for key := range strings.SplitSeq(path, ".") {
		m, _ := v.(map[string]any)
		v = m[key]
	}
	return v
}

// text formats a JSON value for a single line.
func text(v any) string {
	switch v := v.(type) {
	case nil:
		return "-"
	case bool:
		if v {
			return "yes"
		}
		return "no"
	case []any:
		parts := make([]string, len(v))
		for i, item := range v {
			parts[i] = text(item)
		}
		if len(parts) == 0 {
			return "-"
		}
		return strings.Join(parts, ", ")
	case []string:
		return clean(strings.Join(v, ", "))
	case map[string]any:
		raw, _ := json.Marshal(v)
		return clean(string(raw))
	case string:
		if len(v) >= len("2006-01-02T15:04:05Z") {
			if t, err := time.Parse(time.RFC3339, v); err == nil {
				return t.Format("2006-01-02 15:04")
			}
		}
		return clean(v)
	default:
		return fmt.Sprint(v)
	}
}

// clean removes control characters: names read from photos must not be able to drive the terminal.
func clean(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return ' '
		}
		return r
	}, s)
}

func cleanLines(s string) string {
	lines := strings.Split(s, "\n")
	for i, line := range lines {
		lines[i] = clean(line)
	}
	return strings.Join(lines, "\n")
}

// decodeAny keeps numbers as the server wrote them.
func decodeAny(raw []byte) (any, error) {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var v any
	err := dec.Decode(&v)
	return v, err
}

// show prints a successful answer: the server's own JSON for programs, the view for people.
func (c *call) show(r *response, v view) error {
	e, err := r.parse()
	if err != nil {
		return err
	}
	if c.json {
		_, err := fmt.Fprintf(c.stdout, "%s\n", bytes.TrimSpace(r.body))
		return err
	}
	data, err := decodeAny(e.Data)
	if err != nil {
		return err
	}
	v(c.stdout, data)
	var meta pageMeta
	if json.Unmarshal(e.Meta, &meta) == nil && meta.Pages > 1 {
		fmt.Fprintf(c.stdout, "\npage %d of %d, %d in total (--page N, or --all)\n", meta.Page, meta.Pages, meta.Total)
	}
	return nil
}

// showLocal prints a result that is not an answer of the API.
func (c *call) showLocal(data any, v view) error {
	if c.json {
		return writeJSON(c.stdout, map[string]any{"data": data})
	}
	v(c.stdout, data)
	return nil
}
