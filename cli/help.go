package main

import (
	"fmt"
	"io"
	"strings"
	"text/tabwriter"
)

type flagHelp struct {
	Name       string   `json:"name"`
	Value      string   `json:"value,omitempty"`
	Summary    string   `json:"summary"`
	Required   bool     `json:"required,omitempty"`
	Repeatable bool     `json:"repeatable,omitempty"`
	Choices    []string `json:"choices,omitempty"`
}

type commandHelp struct {
	Name    string     `json:"name"`
	Usage   string     `json:"usage"`
	Summary string     `json:"summary"`
	Notes   string     `json:"notes,omitempty"`
	Example string     `json:"example"`
	Flags   []flagHelp `json:"flags"`
}

func describeFlags(flags []flagDef) []flagHelp {
	list := []flagHelp{}
	for _, f := range flags {
		list = append(list, flagHelp{"--" + f.name, f.value, f.usage, f.required, f.repeat, f.choices})
	}
	return list
}

// help prints the help of the program, of one group or of one command: the subject of `help X`, or of `X --help`.
func (c *call) help() error {
	subject := c.group
	if c.cmd != nil && (c.cmd.name != "help" || c.bool("help")) {
		subject = c.cmd.name
	} else if len(c.args) > 0 {
		subject = strings.Join(c.args, " ")
	}
	var chosen []*command
	for _, cmd := range commands() {
		if subject == "" || cmd.name == subject || strings.HasPrefix(cmd.name, subject+" ") {
			chosen = append(chosen, cmd)
		}
	}
	if len(chosen) == 0 {
		return unknownCommand(strings.Fields(subject))
	}
	if c.bool("json") {
		return c.helpJSON(chosen)
	}
	if len(chosen) == 1 && chosen[0].name == subject {
		commandText(c.stdout, chosen[0])
		return nil
	}
	if subject == "" {
		fmt.Fprint(c.stdout, "remedium: the family's homeopathy inventory, prescriptions and reminders.\nLLM agents: read `remedium guide` first.\n\n")
	}
	fmt.Fprintln(c.stdout, "Commands:")
	tw := tabwriter.NewWriter(c.stdout, 0, 0, 2, ' ', 0)
	for _, cmd := range chosen {
		fmt.Fprintf(tw, "  %s\t%s\n", strings.TrimSpace(cmd.name+" "+cmd.args), cmd.summary)
	}
	tw.Flush()
	fmt.Fprint(c.stdout, "\n`remedium help COMMAND` shows flags and an example.\n")
	if subject == "" {
		generalText(c.stdout)
	}
	return nil
}

var environment = []struct {
	Name    string `json:"name"`
	Summary string `json:"summary"`
}{
	{"REMEDIUM_URL", "server address, instead of the stored one (default " + defaultURL + ")"},
	{"REMEDIUM_TOKEN", "API token, instead of the stored one"},
}

func (c *call) helpJSON(chosen []*command) error {
	list := []commandHelp{}
	for _, cmd := range chosen {
		list = append(list, commandHelp{cmd.name, cmd.usage(), cmd.summary, cmd.notes, cmd.example, describeFlags(cmd.allFlags())})
	}
	return writeJSON(c.stdout, map[string]any{"data": map[string]any{
		"name": "remedium", "version": version, "commands": list,
		"global_flags": describeFlags(globalFlags), "environment": environment, "exit_codes": exitCodes,
	}})
}

func flagText(w io.Writer, title string, flags []flagDef) {
	if len(flags) == 0 {
		return
	}
	fmt.Fprintf(w, "\n%s:\n", title)
	tw := tabwriter.NewWriter(w, 0, 0, 2, ' ', 0)
	for _, f := range flags {
		note := ""
		if f.required {
			note = " (required)"
		}
		fmt.Fprintf(tw, "  %s\t%s%s\n", f.label(), f.usage, note)
	}
	tw.Flush()
}

func commandText(w io.Writer, cmd *command) {
	fmt.Fprintf(w, "Usage: %s\n\n%s.\n", cmd.usage(), strings.ToUpper(cmd.summary[:1])+cmd.summary[1:])
	if cmd.notes != "" {
		fmt.Fprintf(w, "%s\n", cmd.notes)
	}
	flagText(w, "Flags", cmd.allFlags())
	flagText(w, "Global flags", globalFlags)
	fmt.Fprintf(w, "\nExample:\n  %s\n", cmd.example)
}

func generalText(w io.Writer) {
	flagText(w, "Global flags", globalFlags)
	fmt.Fprint(w, "\nArguments: REMEDY is an id or a name such as \"belladonna 30ch\"; MEMBER an id or an exact name.\nFlags may stand before or after arguments; `--` ends them.\n\nEnvironment:\n")
	tw := tabwriter.NewWriter(w, 0, 0, 2, ' ', 0)
	for _, v := range environment {
		fmt.Fprintf(tw, "  %s\t%s\n", v.Name, v.Summary)
	}
	tw.Flush()
	fmt.Fprintln(w, "\nExit codes:")
	for _, code := range exitCodes {
		fmt.Fprintf(w, "  %d  %s\n", code.Code, code.Meaning)
	}
}
