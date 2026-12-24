package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"time"
)

const (
	requestTimeout = 30 * time.Second
	uploadTimeout  = 120 * time.Second

	maxRetries   = 2
	maxRetryWait = 60 * time.Second
)

// version is set by bin/build-cli.
var version = "dev"

type client struct {
	base    string // the app's address, without /api/v1
	token   string
	http    *http.Client
	sleep   func(time.Duration)
	verbose io.Writer // nil unless --verbose
}

type request struct {
	method, path string
	body         []byte
	contentType  string        // default application/json
	timeout      time.Duration // default requestTimeout
	key          string        // Idempotency-Key of a POST; random when empty
}

type response struct {
	body        []byte
	contentType string
	retryAfter  time.Duration
}

// noRedirects makes the client return a redirect as it came: following it could hand the token to another address.
func noRedirects(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }

// do sends the request and returns the body of a successful answer.
//
// A POST carries an Idempotency-Key, so repeating it is safe even when the first attempt may have gone through. The
// other methods are repeated only when no connection was made at all.
func (c *client) do(r request) (*response, error) {
	if c.token == "" {
		return nil, &cliError{exit: exitAuth, Code: "no_token", Message: "no API token: create one in the app (Settings, API access), then run `remedium login` or set REMEDIUM_TOKEN"}
	}
	if !validToken(c.token) {
		return nil, &cliError{exit: exitAuth, Code: "invalid_token", Message: "the API token must be one word of printable characters: check REMEDIUM_TOKEN, or run `remedium login` again"}
	}
	if r.method == http.MethodPost && r.key == "" {
		r.key = rand.Text()
	}
	waited := time.Duration(0)
	for attempt := 0; ; attempt++ {
		resp, err := c.once(r)
		if err == nil {
			return resp, nil
		}
		if attempt == maxRetries || !retryable(r.method, err) {
			return nil, err
		}
		wait := time.Second << attempt
		if resp != nil && resp.retryAfter > 0 {
			wait = resp.retryAfter
		}
		if waited += wait; waited > maxRetryWait {
			return nil, err
		}
		c.logf("retrying in %s", wait)
		c.sleep(wait)
	}
}

func retryable(method string, err error) bool {
	var transport *transportError
	if errors.As(err, &transport) {
		var op *net.OpError
		neverSent := errors.As(transport.cause, &op) && op.Op == "dial"
		return method == http.MethodPost || neverSent
	}
	var status *statusError
	if method != http.MethodPost || !errors.As(err, &status) {
		return false
	}
	return status.status >= 500 || status.status == http.StatusTooManyRequests || status.Code == "request_in_progress"
}

// transportError is a request without an answer; statusError an answer that is not a success.
type transportError struct {
	*cliError
	cause error
}

func (e *transportError) Unwrap() error { return e.cliError }

type statusError struct {
	*cliError
	status int
}

func (e *statusError) Unwrap() error { return e.cliError }

// once is a single attempt. With a statusError it also returns the response, for its Retry-After.
func (c *client) once(r request) (*response, error) {
	timeout := r.timeout
	if timeout == 0 {
		timeout = requestTimeout
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, r.method, c.base+"/api/v1"+r.path, bytes.NewReader(r.body))
	if err != nil {
		return nil, usageError("not a valid path: %s", r.path)
	}
	req.Header.Set("Authorization", "Bearer "+c.token)
	req.Header.Set("User-Agent", "remedium-cli/"+version)
	if r.body != nil {
		contentType := r.contentType
		if contentType == "" {
			contentType = "application/json"
		}
		req.Header.Set("Content-Type", contentType)
	}
	if r.method == http.MethodPost {
		req.Header.Set("Idempotency-Key", r.key)
	}

	start := time.Now()
	res, err := c.http.Do(req)
	if err != nil {
		return nil, c.transportFailure(r, err, timeout)
	}
	defer res.Body.Close()
	body, err := io.ReadAll(res.Body)
	if err != nil {
		return nil, c.transportFailure(r, err, timeout)
	}
	c.logf("%s %s -> %d (%d ms)", r.method, req.URL, res.StatusCode, time.Since(start).Milliseconds())

	answer := &response{body: body, contentType: res.Header.Get("Content-Type")}
	if seconds, err := strconv.Atoi(res.Header.Get("Retry-After")); err == nil && seconds > 0 {
		answer.retryAfter = time.Duration(seconds) * time.Second
	}
	switch {
	case res.StatusCode >= 200 && res.StatusCode <= 299:
		return answer, nil
	case res.StatusCode >= 300 && res.StatusCode <= 399:
		return nil, serverError("redirected", "the server answered with a redirect (HTTP %d), which is never followed so that the token goes nowhere else: check the server address %s", res.StatusCode, c.base)
	default:
		failure := errorFromResponse(res.StatusCode, body)
		if answer.retryAfter > 0 {
			failure.Message += fmt.Sprintf(" It works again after %d seconds at the latest.", int(answer.retryAfter.Seconds()))
		}
		return answer, &statusError{failure, res.StatusCode}
	}
}

func (c *client) transportFailure(r request, err error, timeout time.Duration) error {
	var wrapped *url.Error
	if errors.As(err, &wrapped) {
		err = wrapped.Err
	}
	c.logf("%s %s/api/v1%s -> %v", r.method, c.base, r.path, err)
	if errors.Is(err, context.DeadlineExceeded) {
		return &transportError{serverError("timeout", "no answer from %s within %s", c.base, timeout), err}
	}
	return &transportError{serverError("network", "cannot reach %s: %v", c.base, err), err}
}

func (c *client) logf(format string, args ...any) {
	if c.verbose != nil {
		fmt.Fprintf(c.verbose, format+"\n", args...)
	}
}

// envelope is the shape of every successful JSON answer.
type envelope struct {
	Data json.RawMessage `json:"data"`
	Meta json.RawMessage `json:"meta,omitempty"`
}

// parse refuses a success that is not the API's, such as a proxy's login page.
func (r *response) parse() (envelope, error) {
	var e envelope
	if json.Unmarshal(r.body, &e) != nil || e.Data == nil {
		return e, serverError("unexpected_answer", "the server did not answer as the Remedium API: check the server address")
	}
	return e, nil
}

func (r *response) decode(v any) error {
	e, err := r.parse()
	if err != nil {
		return err
	}
	if err := json.Unmarshal(e.Data, v); err != nil {
		return serverError("unexpected_answer", "the server's answer has an unexpected shape: %v", err)
	}
	return nil
}
