package main

import (
	"encoding/json"
	"fmt"
	"net/url"
	"strconv"
	"time"
)

type pageMeta struct {
	Page    int `json:"page"`
	PerPage int `json:"per_page"`
	Pages   int `json:"pages"`
	Total   int `json:"total"`
}

func (c *call) get(path string, v view) error {
	res, err := c.client.do(request{method: "GET", path: path})
	if err != nil {
		return err
	}
	return c.show(res, v)
}

func withQuery(path string, q url.Values) string {
	if len(q) == 0 {
		return path
	}
	return path + "?" + q.Encode()
}

// list prints one page, or with --all every page merged.
func (c *call) list(path string, q url.Values, v view) error {
	if !c.bool("all") {
		return c.get(withQuery(path, q), v)
	}
	if c.has("page") {
		return usageError("--all and --page exclude each other")
	}
	res, err := c.fetchAll(path, q)
	if err != nil {
		return err
	}
	return c.show(res, v)
}

// fetchAll follows the pages of a list and returns them as a single page.
func (c *call) fetchAll(path string, q url.Values) (*response, error) {
	if !q.Has("per_page") {
		q.Set("per_page", "200")
	}
	rows := []json.RawMessage{}
	for page := 1; ; page++ {
		q.Set("page", strconv.Itoa(page))
		res, err := c.client.do(request{method: "GET", path: withQuery(path, q)})
		if err != nil {
			return nil, err
		}
		var some []json.RawMessage
		if err := res.decode(&some); err != nil {
			return nil, err
		}
		rows = append(rows, some...)
		var answer struct{ Meta pageMeta }
		if err := json.Unmarshal(res.body, &answer); err != nil {
			return nil, err
		}
		if page >= answer.Meta.Pages {
			break
		}
	}
	body, err := json.Marshal(map[string]any{
		"data": rows,
		"meta": pageMeta{Page: 1, PerPage: len(rows), Pages: 1, Total: len(rows)},
	})
	return &response{body: body}, err
}

// send makes a request with a JSON body (nil for none) and prints the answer.
func (c *call) send(method, path string, body any, v view) error {
	res, err := c.sendFor(method, path, body, 0)
	if err != nil {
		return err
	}
	return c.show(res, v)
}

func (c *call) sendFor(method, path string, body any, timeout time.Duration) (*response, error) {
	r := request{method: method, path: path, timeout: timeout, key: c.str("idempotency-key")}
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			return nil, err
		}
		r.body = raw
	}
	return c.client.do(r)
}

// changes is fields for an edit, which must change something.
func (c *call) changes() (map[string]any, error) {
	body := c.fields()
	if len(body) == 0 {
		return nil, c.nothingToChange()
	}
	return body, nil
}

func (c *call) nothingToChange() error {
	return usageError("nothing to change: give at least one flag. `remedium %s --help` lists them", c.cmd.name)
}

func path(format string, ids ...any) string { return fmt.Sprintf(format, ids...) }
