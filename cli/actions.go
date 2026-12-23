package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"math"
	"mime/multipart"
	"net/http"
	"net/textproto"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Session

func login(c *call) error {
	cfg, err := c.settings()
	if c.has("url") {
		cfg.URL, err = normalizeURL(c.str("url"))
	}
	if err != nil {
		return err
	}
	if c.askSecret != nil {
		cfg.Token, err = c.askSecret("API token for " + cfg.URL + ": ")
	} else {
		var raw []byte
		raw, err = io.ReadAll(io.LimitReader(c.stdin, 4096))
		cfg.Token = strings.TrimSpace(string(raw))
	}
	if err != nil {
		return usageError("cannot read the token: %v", err)
	}
	if !strings.HasPrefix(cfg.Token, "rmd_") || strings.ContainsFunc(cfg.Token, func(r rune) bool { return r <= ' ' || r > '~' }) {
		return usageError("that is not an API token: it starts with rmd_. Give it on stdin or at the prompt")
	}
	res, err := c.newClient(cfg).do(request{method: "GET", path: "/me"})
	if err != nil {
		return err
	}
	if _, err := res.parse(); err != nil {
		return err
	}
	file, err := c.saveConfig(cfg)
	if err != nil {
		return err
	}
	if c.getenv("REMEDIUM_TOKEN") != "" {
		fmt.Fprintln(c.stderr, "note: REMEDIUM_TOKEN is set and takes precedence over the stored token")
	}
	return c.show(res, lineView("Signed in to "+cfg.URL+" as {user.email}, family {family.name} ({token.access} token). Stored in "+file))
}

func logout(c *call) error {
	file, err := c.configPath()
	if err != nil {
		return err
	}
	if err := os.Remove(file); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return serverError("config", "cannot delete the config file: %v", err)
	}
	return c.showLocal(map[string]any{"logged_out": true}, "Signed out. The token stays valid until you revoke it in the app (Settings, API access).")
}

// Stock and prescriptions

func adjust(c *call) error {
	given := 0
	for _, name := range []string{"new-granules", "delta", "fraction-remaining"} {
		if c.has(name) {
			given++
		}
	}
	if given != 1 {
		return usageError("give exactly one of --new-granules, --delta and --fraction-remaining")
	}
	return withRemedy(func(c *call, id int) error {
		return c.send("POST", path("/remedies/%d/adjustments", id), c.fields(), stockView)
	})(c)
}

func rxList(c *call) error {
	q := c.query()
	if c.has("member") {
		id, err := c.memberID(c.str("member"))
		if err != nil {
			return err
		}
		q.Set("member_id", fmt.Sprint(id))
	}
	if c.has("remedy") {
		id, err := c.remedyID(c.str("remedy"))
		if err != nil {
			return err
		}
		q.Set("remedy_id", fmt.Sprint(id))
	}
	return c.list("/prescriptions", q, rxLines)
}

func rxAdd(c *call) error {
	body := c.fields()
	remedy, err := c.remedyID(c.args[0])
	if err != nil {
		return err
	}
	body["remedy_id"] = remedy
	var members []int
	for _, arg := range c.flags["member"] {
		id, err := c.memberID(arg)
		if err != nil {
			return err
		}
		members = append(members, id)
	}
	if members != nil {
		body["member_ids"] = members
	}
	res, err := c.sendFor("POST", "/prescriptions", body, 0)
	if err != nil {
		return err
	}
	if c.has("reminders") || c.has("reminder-time") {
		c.warnWithoutChannel()
	}
	return c.show(res, func(w io.Writer, data any) {
		rxLines(w, data)
		if rows, _ := data.([]any); len(rows) > 0 {
			lineView("\nStock left: {remedy.display_name} {remedy.remaining_granules} of {remedy.total_granules} granules.")(w, rows[len(rows)-1])
		}
	})
}

// warnWithoutChannel tells whoever asked for reminders that nothing can deliver them. The course is already written,
// so not being able to find out is no failure of the command.
func (c *call) warnWithoutChannel() {
	res, err := c.client.do(request{method: "GET", path: "/me"})
	if err != nil {
		return
	}
	var me struct {
		ReminderChannels []string `json:"reminder_channels"`
	}
	if res.decode(&me) == nil && me.ReminderChannels != nil && len(me.ReminderChannels) == 0 {
		fmt.Fprintln(c.stderr, "warning: the reminders are scheduled but reach nobody: the token's user has neither Telegram nor web push. Both are set up in the app, in Settings")
	}
}

func rxEdit(c *call) error {
	id, err := c.id(0, "the prescription id")
	if err != nil {
		return err
	}
	if c.bool("no-reminders") && (c.bool("reminders") || c.has("reminder-time")) {
		return usageError("--no-reminders excludes --reminders and --reminder-time")
	}
	body := c.fields()
	if c.bool("no-reminders") {
		body["reminders"] = false
	}
	if c.has("remedy") {
		if body["remedy_id"], err = c.remedyID(c.str("remedy")); err != nil {
			return err
		}
	}
	if c.has("member") {
		body["member_id"] = nil
		if name := c.str("member"); name != "" {
			if body["member_id"], err = c.memberID(name); err != nil {
				return err
			}
		}
	}
	if len(body) == 0 {
		return c.nothingToChange()
	}
	return c.send("PATCH", path("/prescriptions/%d", id), body, rxView)
}

// Scans

// readInput reads a file, or stdin for "-".
func (c *call) readInput(name string) ([]byte, error) {
	var raw []byte
	var err error
	if name == "-" {
		raw, err = io.ReadAll(c.stdin)
	} else {
		raw, err = os.ReadFile(name)
	}
	if err != nil {
		return nil, usageError("cannot read the input: %v", err)
	}
	return raw, nil
}

// readItems reads a list of tubes, bare or as { "items": [...] }, and returns the request body.
func (c *call) readItems(name string) (map[string]any, error) {
	raw, err := c.readInput(name)
	if err != nil {
		return nil, err
	}
	var items []map[string]any
	if json.Unmarshal(raw, &items) != nil {
		var wrapped struct{ Items []map[string]any }
		if json.Unmarshal(raw, &wrapped) != nil {
			return nil, usageError(`the items must be a JSON list like [{"remedy_name":"Belladonna","potency":"30","scale":"CH"}]`)
		}
		items = wrapped.Items
	}
	if len(items) == 0 {
		return nil, usageError("the list of items is empty")
	}
	return map[string]any{"items": items}, nil
}

// scanImage names the file after the scan and the part it shows, so that a crop never replaces the whole photo.
func scanImage(c *call, id int) error {
	q, file := c.query(), path("scan-%d", id)
	if c.has("region") {
		region, err := parseRegion(c.str("region"))
		if err != nil {
			return err
		}
		q.Set("region", region)
		file += "-region-" + region
	}
	if c.has("rotate") {
		file += "-rotate-" + c.str("rotate")
	}
	file += ".jpg"
	if c.has("output") {
		if file = c.str("output"); file == "" {
			return usageError("--output needs a file name, or - for stdout")
		}
	}
	res, err := c.client.do(request{method: "GET", path: withQuery(path("/scans/%d/image", id), q)})
	if err != nil {
		return err
	}
	if !strings.HasPrefix(res.contentType, "image/") {
		return serverError("unexpected_answer", "the server did not send an image")
	}
	if file == "-" {
		_, err := c.stdout.Write(res.body)
		return err
	}
	if err := os.WriteFile(file, res.body, 0o644); err != nil {
		return usageError("cannot write the image: %v", err)
	}
	return c.showLocal(map[string]any{"file": file, "bytes": len(res.body), "content_type": res.contentType},
		fmt.Sprintf("Saved %s (%d bytes).", file, len(res.body)))
}

// parseRegion checks for four numbers and writes them as plain decimals; their range is the server's business.
func parseRegion(value string) (string, error) {
	parts := strings.Split(value, ",")
	valid := len(parts) == 4
	for i, part := range parts {
		n, err := strconv.ParseFloat(strings.TrimSpace(part), 64)
		valid = valid && err == nil && !math.IsNaN(n) && !math.IsInf(n, 0)
		parts[i] = strconv.FormatFloat(n, 'f', -1, 64)
	}
	if !valid {
		return "", usageError("--region needs four numbers X,Y,W,H: left, top, width and height as fractions of the photo, like 0.5,0,0.5,0.5")
	}
	return strings.Join(parts, ","), nil
}

func scanUpload(c *call) error {
	external := c.bool("no-llm") || c.has("items")
	if external && c.bool("wait") {
		return usageError("--wait waits for the app's vision model, which --no-llm and --items leave out")
	}
	if err := c.checkWait(); err != nil {
		return err
	}
	var items map[string]any
	if c.has("items") {
		var err error
		if items, err = c.readItems(c.str("items")); err != nil {
			return err
		}
	}
	body, contentType, err := photoForm(c.args[0], external)
	if err != nil {
		return err
	}
	res, err := c.client.do(request{method: "POST", path: "/scans", body: body, contentType: contentType, timeout: uploadTimeout, key: c.str("idempotency-key")})
	if err != nil {
		return err
	}
	if items == nil {
		return c.showScan(res)
	}

	var scan struct{ ID int }
	if err := res.decode(&scan); err != nil {
		return err
	}
	res, err = c.sendFor("POST", path("/scans/%d/items", scan.ID), items, 0)
	if err != nil {
		var failure *cliError
		if errors.As(err, &failure) {
			failure.Message = fmt.Sprintf("the photo is stored as scan %d, but not its items: %s. Do not upload it again: use `remedium scans add-items %d FILE`", scan.ID, strings.TrimSuffix(failure.Message, "."), scan.ID)
		}
		return err
	}
	return c.show(res, scanView)
}

// photoForm is the multipart body, built once so that a retry sends the same bytes.
func photoForm(name string, external bool) ([]byte, string, error) {
	photo, err := os.ReadFile(name)
	if err != nil {
		return nil, "", usageError("cannot read the photo: %v", err)
	}
	contentType := http.DetectContentType(photo)
	if ext := strings.ToLower(filepath.Ext(name)); ext == ".heic" || ext == ".heif" {
		// The format of iPhone photos is not among the types Go detects.
		contentType = "image/" + ext[1:]
	}
	if !strings.HasPrefix(contentType, "image/") {
		return nil, "", usageError("%s is not an image", name)
	}
	analyze := "internal"
	if external {
		analyze = "none"
	}
	var body bytes.Buffer
	form := multipart.NewWriter(&body)
	part, err := form.CreatePart(textproto.MIMEHeader{
		"Content-Disposition": {multipart.FileContentDisposition("image", filepath.Base(name))},
		"Content-Type":        {contentType},
	})
	if err == nil {
		_, err = part.Write(photo)
	}
	if err = errors.Join(err, form.WriteField("analyze", analyze), form.Close()); err != nil {
		return nil, "", err
	}
	return body.Bytes(), form.FormDataContentType(), nil
}

const pollInterval = 2 * time.Second

func (c *call) checkWait() error {
	if c.has("timeout") && !c.bool("wait") {
		return usageError("--timeout only makes sense with --wait")
	}
	if c.int("timeout", 1) <= 0 {
		return usageError("--timeout must be positive")
	}
	return nil
}

// showScan prints a scan, after waiting for the vision model when --wait asks for it.
func (c *call) showScan(res *response) error {
	if !c.bool("wait") {
		return c.show(res, scanView)
	}
	var scan struct {
		ID        int
		Status    string
		Retryable bool
	}
	if err := res.decode(&scan); err != nil {
		return err
	}
	timeout := time.Duration(c.int("timeout", 180)) * time.Second
	deadline := c.now().Add(timeout)
	for scan.Status == "processing" {
		left := deadline.Sub(c.now())
		if left <= 0 {
			e := serverError("wait_timeout", "scan %d is still processing after %s: look again with `remedium scans show %d`", scan.ID, timeout, scan.ID)
			e.Details = map[string]any{"scan_id": scan.ID, "status": scan.Status}
			return e
		}
		c.sleep(min(pollInterval, left))
		next, err := c.client.do(request{method: "GET", path: path("/scans/%d", scan.ID), timeout: min(requestTimeout, max(left, time.Second))})
		if err != nil {
			// The server restarting or limiting us for a moment does not end the analysis.
			var failure *cliError
			if errors.As(err, &failure) && (failure.exit == exitServer || failure.exit == exitUnavailable) {
				continue
			}
			return err
		}
		res = next
		if err := res.decode(&scan); err != nil {
			return err
		}
	}
	if scan.Status == "failed" {
		e := serverError("scan_failed", "the app's vision model could not read scan %d: `remedium scans retry %d`, or read the photo yourself and use `remedium scans import`", scan.ID, scan.ID)
		e.Details = map[string]any{"scan_id": scan.ID, "status": scan.Status, "retryable": scan.Retryable}
		return e
	}
	return c.show(res, scanView)
}

func scanConfirm(c *call, id int) error {
	if c.bool("only-new") == c.bool("all") {
		return usageError("choose one: --only-new adds only remedies not in the inventory yet, --all adds every tube to the stock")
	}
	mode := "new"
	if c.bool("all") {
		mode = "all"
	}
	return c.send("POST", path("/scans/%d/confirm", id), map[string]any{"mode": mode},
		views(lineView("Scan {scan.id} {scan.status}. Unclear tubes, not added: {scan.unclear_count}."), func(w io.Writer, data any) {
			listView("Nothing was added.", "ID", "id", "ADDED", "display_name", "TUBES", "tubes",
				"STOCK", "{remaining_granules}/{total_granules}")(w, dig(data, "added"))
		}))
}

// The app's LLM, and everything else

func (c *call) askLLM(path string, body map[string]any) error {
	res, err := c.sendFor("POST", path, body, askTimeout)
	if err != nil {
		return err
	}
	return c.show(res, func(w io.Writer, data any) {
		replies, _ := dig(data, "replies").([]any)
		for _, reply := range replies {
			if message, _ := dig(reply, "text").(string); message != "" {
				fmt.Fprintln(w, cleanLines(message))
			}
			choices, _ := dig(reply, "choices").([]any)
			for _, choice := range choices {
				fmt.Fprintf(w, "  %s: remedium choose %s\n", cell(choice, "label"), cell(choice, "choice"))
			}
		}
	})
}

func rawAPI(c *call) error {
	method := strings.ToUpper(c.args[0])
	if !slices.Contains([]string{"GET", "POST", "PATCH", "PUT", "DELETE"}, method) {
		return usageError("the method must be GET, POST, PATCH, PUT or DELETE")
	}
	if strings.Contains(c.args[1], "://") {
		return usageError("give a path such as /remedies, not an address: requests only go to the configured server")
	}
	if c.has("idempotency-key") && method != "POST" {
		return usageError("--idempotency-key only applies to POST")
	}
	r := request{method: method, path: "/" + strings.TrimLeft(c.args[1], "/"), key: c.str("idempotency-key")}
	r.path = strings.TrimPrefix(r.path, "/api/v1")
	if strings.HasPrefix(r.path, "/ask") {
		r.timeout = askTimeout
	}
	if c.has("data") {
		if method == "GET" {
			return usageError("GET takes no --data: put the filters in the path, like /remedies?q=bell")
		}
		data := c.str("data")
		r.body = []byte(data)
		if file, isFile := strings.CutPrefix(data, "@"); isFile || data == "-" {
			var err error
			if r.body, err = c.readInput(file); err != nil {
				return err
			}
		}
		if !json.Valid(r.body) {
			return usageError("--data is not valid JSON")
		}
	}
	res, err := c.client.do(r)
	if err != nil {
		return err
	}
	out := res.body
	if json.Valid(out) {
		if !c.json {
			var pretty bytes.Buffer
			json.Indent(&pretty, out, "", "  ")
			out = pretty.Bytes()
		}
		out = append(bytes.TrimSpace(out), '\n')
	}
	_, err = c.stdout.Write(out)
	return err
}
