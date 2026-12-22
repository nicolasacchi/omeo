// Command remedium is the command line client of the Remedium API (doc/api.md).
package main

import (
	"errors"
	"io"
	"net/http"
	"os"
	"slices"
	"time"
)

// app is the world the commands run in; tests replace it.
type app struct {
	stdin  io.Reader
	stdout io.Writer
	stderr io.Writer
	getenv func(string) string
	// terminal says whether stdout is one: people get text, everything else JSON.
	terminal bool
	// askSecret prompts without echo; nil when stdin is not a terminal.
	askSecret func(prompt string) (string, error)
	sleep     func(time.Duration)
	now       func() time.Time
}

func main() {
	a := &app{
		stdin: os.Stdin, stdout: os.Stdout, stderr: os.Stderr,
		getenv:   os.Getenv,
		terminal: isTerminal(os.Stdout),
		sleep:    time.Sleep, now: time.Now,
	}
	if isTerminal(os.Stdin) {
		a.askSecret = func(prompt string) (string, error) { return readHidden(os.Stdin, prompt) }
	}
	os.Exit(a.run(os.Args[1:]))
}

// run executes one command line and returns the exit code.
func (a *app) run(args []string) int {
	stderr := &redactor{w: a.stderr}
	err := a.dispatch(args, stderr)
	if err == nil {
		return exitOK
	}
	var failure *cliError
	if !errors.As(err, &failure) {
		failure = serverError("internal", "%v", err)
	}
	// The arguments may not have been parsed: look for the flag itself.
	printError(stderr, failure, !a.terminal || slices.Contains(args, "--json"))
	return failure.exit
}

func (a *app) dispatch(args []string, stderr *redactor) error {
	c, err := a.parse(args)
	if err != nil {
		return err
	}
	c.stderr = stderr
	if c.cmd == nil || c.bool("help") {
		return c.help()
	}
	if c.cmd.local {
		return c.cmd.run(c)
	}
	cfg, err := a.settings()
	if err != nil {
		return err
	}
	stderr.token = cfg.Token
	c.client = c.newClient(cfg)
	return c.cmd.run(c)
}

func (c *call) newClient(cfg config) *client {
	cl := &client{base: cfg.URL, token: cfg.Token, sleep: c.sleep, http: &http.Client{CheckRedirect: noRedirects}}
	if c.bool("verbose") {
		cl.verbose = c.stderr
	}
	return cl
}
