package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"slices"
	"strings"
)

// Exit codes, one per class of failure so that a script can branch on them.
const (
	exitOK          = 0
	exitServer      = 1
	exitUsage       = 2
	exitAuth        = 3
	exitNotFound    = 4
	exitConflict    = 5
	exitValidation  = 6
	exitUnavailable = 7
)

var exitCodes = []struct {
	Code    int    `json:"code"`
	Meaning string `json:"meaning"`
}{
	{exitOK, "done"},
	{exitServer, "server or network error, failed scan, or --wait timed out"},
	{exitUsage, "wrong command, flag or argument, or an ambiguous name; nothing was changed"},
	{exitAuth, "no token, invalid token, or a read-only token used to write"},
	{exitNotFound, "not found"},
	{exitConflict, "conflict with the current state (already exists, insufficient stock, not active, in use)"},
	{exitValidation, "the server refused the values"},
	{exitUnavailable, "rate limited, or no LLM available"},
}

// cliError is every failure the program reports: the API's own error, or a local one in the same shape.
type cliError struct {
	exit    int
	Code    string `json:"code"`
	Message string `json:"message"`
	Details any    `json:"details"`
}

func (e *cliError) Error() string { return e.Message }

func usageError(format string, args ...any) *cliError {
	return &cliError{exit: exitUsage, Code: "usage", Message: fmt.Sprintf(format, args...)}
}

func serverError(code, format string, args ...any) *cliError {
	return &cliError{exit: exitServer, Code: code, Message: fmt.Sprintf(format, args...)}
}

// errorFromResponse reads { error: { code, message, details } }; anything else (a proxy's error page) is named by its status.
func errorFromResponse(status int, body []byte) *cliError {
	var answer struct {
		Error struct {
			Code    string         `json:"code"`
			Message string         `json:"message"`
			Details map[string]any `json:"details"`
		} `json:"error"`
	}
	if json.Unmarshal(body, &answer) != nil || answer.Error.Code == "" {
		answer.Error.Code = fmt.Sprintf("http_%d", status)
		answer.Error.Message = fmt.Sprintf("the server answered HTTP %d %s", status, http.StatusText(status))
	}
	e := &cliError{exit: exitServer, Code: answer.Error.Code, Message: answer.Error.Message}
	if answer.Error.Details != nil {
		e.Details = answer.Error.Details
	}
	switch status {
	case http.StatusUnauthorized, http.StatusForbidden:
		e.exit = exitAuth
	case http.StatusNotFound:
		e.exit = exitNotFound
	case http.StatusConflict:
		e.exit = exitConflict
	case http.StatusBadRequest, http.StatusUnprocessableEntity:
		e.exit = exitValidation
	case http.StatusTooManyRequests:
		e.exit = exitUnavailable
	}
	if e.Code == "llm_unavailable" {
		e.exit = exitUnavailable
	}
	return e
}

// printError writes the error to stderr: JSON for programs, a few lines for people.
func printError(w io.Writer, e *cliError, asJSON bool) {
	if asJSON {
		if e.Details == nil {
			e.Details = map[string]any{}
		}
		writeJSON(w, map[string]any{"error": e})
		return
	}
	fmt.Fprintf(w, "remedium: %s (%s)\n", cleanLines(e.Message), e.Code)
	details, _ := e.Details.(map[string]any)
	for _, key := range sortedKeys(details) {
		if key == "matches" {
			listView("", "ID", "id", "NAME", "display_name|name")(w, details[key])
			continue
		}
		fmt.Fprintf(w, "  %s: %s\n", clean(key), text(details[key]))
	}
}

func sortedKeys(m map[string]any) []string {
	keys := make([]string, 0, len(m))
	for key := range m {
		keys = append(keys, key)
	}
	slices.Sort(keys)
	return keys
}

var tokenPattern = regexp.MustCompile(`rmd_[^\s"'\\]+`)

// redactor keeps the token out of everything written to stderr, whatever put it there: a mistyped argument, a server
// that echoes the request, a transport error.
type redactor struct {
	w     io.Writer
	token string
}

func (r *redactor) Write(p []byte) (int, error) {
	out := tokenPattern.ReplaceAllString(string(p), "[token]")
	if len(r.token) >= 8 {
		out = strings.ReplaceAll(out, r.token, "[token]")
	}
	if _, err := io.WriteString(r.w, out); err != nil {
		return 0, err
	}
	return len(p), nil
}
