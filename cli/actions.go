package main

import (
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"math"
	"mime/multipart"
	"net/http"
	"net/textproto"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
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
	if !validToken(cfg.Token) {
		return usageError("that is not an API token: give the token alone, one word without spaces, on stdin or at the prompt")
	}
	c.stderr.token = cfg.Token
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

func status(c *call) error {
	res, err := c.client.do(request{method: "GET", path: "/me"})
	if err != nil {
		return err
	}
	if err := c.show(res, statusView); err != nil {
		return err
	}
	c.noteOtherVersion(res)
	return nil
}

// noteOtherVersion tells whoever runs an outdated program how to replace it. It never does so itself.
func (c *call) noteOtherVersion(me *response) {
	var answer struct {
		CLI struct{ Version, Install string }
	}
	if me.decode(&answer) != nil || answer.CLI.Version == "" || version == "dev" || answer.CLI.Version == version {
		return
	}
	fmt.Fprintf(c.stderr, "note: this program is version %s, the server offers %s. To update it run: %s\n", version, clean(answer.CLI.Version), c.updateCommand(clean(answer.CLI.Install)))
}

// updateCommand makes the installer replace the program that runs, wherever it is, and not put a second one into the
// installer's usual directory.
func (c *call) updateCommand(install string) string {
	download, found := strings.CutSuffix(install, "| sh")
	program, err := c.executable()
	if !found || err != nil {
		return install
	}
	dir := filepath.Dir(resolveLinks(program))
	if dir == resolveLinks(filepath.Join(c.getenv("HOME"), ".local", "bin")) {
		return install
	}
	return download + "| REMEDIUM_BIN_DIR='" + strings.ReplaceAll(dir, "'", `'\''`) + "' sh"
}

func resolveLinks(name string) string {
	if resolved, err := filepath.EvalSymlinks(name); err == nil {
		return resolved
	}
	return name
}

func logout(c *call) error {
	file, err := c.configPath()
	if err != nil {
		return err
	}
	if err := os.Remove(file); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return serverError("config", "cannot delete the config file: %v", err)
	}
	return c.showLocal(map[string]any{"logged_out": true}, lineView("Signed out. The token stays valid until you revoke it in the app (Settings, API access)."))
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
	res, err := c.sendJSON("POST", "/prescriptions", body)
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
	if c.has("output") && c.str("output") == "" {
		return usageError("--output needs a path, or - for stdout")
	}
	if c.has("tiles") {
		return scanTiles(c, id)
	}
	q, file := c.query(), path("scan-%d", id)
	if c.has("region") {
		region, err := parseRegion(c.str("region"))
		if err != nil {
			return err
		}
		q.Set("region", region)
		file += "-region-" + region
	}
	file += c.rotationSuffix() + ".jpg"
	if c.has("output") {
		file = c.str("output")
	}
	res, err := c.fetchImage(id, q)
	if err != nil {
		return err
	}
	if file == "-" {
		_, err := c.stdout.Write(res.body)
		return err
	}
	if err := saveImage(file, res); err != nil {
		return err
	}
	return c.showLocal(map[string]any{"file": file, "bytes": len(res.body), "content_type": res.contentType},
		lineView("Saved {file} ({bytes} bytes)."))
}

func (c *call) rotationSuffix() string {
	if !c.has("rotate") {
		return ""
	}
	return "-rotate-" + c.str("rotate")
}

func (c *call) fetchImage(id int, q url.Values) (*response, error) {
	res, err := c.client.do(request{method: "GET", path: withQuery(path("/scans/%d/image", id), q)})
	if err != nil {
		return nil, err
	}
	if !strings.HasPrefix(res.contentType, "image/") {
		return nil, serverError("unexpected_answer", "the server did not send an image")
	}
	return res, nil
}

func saveImage(file string, image *response) error {
	if err := os.WriteFile(file, image.body, 0o644); err != nil {
		return usageError("cannot write the image: %v", err)
	}
	return nil
}

// scanTiles saves the whole photo in overlapping parts, so that a label cut in two by one is whole in the next.
func scanTiles(c *call, id int) error {
	if c.has("region") {
		return usageError("--tiles excludes --region: the tiles cover the whole photo")
	}
	columns, rows, err := parseTiles(c.str("tiles"))
	if err != nil {
		return err
	}
	dir := c.str("output")
	if dir == "-" {
		return usageError("--tiles writes several files: give a directory with --output")
	}
	if dir != "" {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return usageError("cannot create the directory: %v", err)
		}
	}

	q := c.query()
	saved := []any{}
	for row := range rows {
		top, height := tileSpan(row, rows)
		for column := range columns {
			left, width := tileSpan(column, columns)
			region := strings.Join([]string{left, top, width, height}, ",")
			q.Set("region", region)
			res, err := c.fetchImage(id, q)
			if err != nil {
				return err
			}
			name := fmt.Sprintf("scan-%d-%dx%d-col%d-row%d%s.jpg", id, columns, rows, column+1, row+1, c.rotationSuffix())
			file := filepath.Join(dir, name)
			if err := saveImage(file, res); err != nil {
				return err
			}
			saved = append(saved, map[string]any{"file": file, "column": column + 1, "row": row + 1, "region": region, "bytes": len(res.body)})
		}
	}
	return c.showLocal(saved, listView("", "COLUMN", "column", "ROW", "row", "REGION", "region", "FILE", "file"))
}

const maxTiles = 4 // in each direction

func parseTiles(value string) (columns, rows int, err error) {
	before, after, _ := strings.Cut(strings.ToLower(value), "x")
	columns, errColumns := strconv.Atoi(before)
	rows, errRows := strconv.Atoi(after)
	if errColumns != nil || errRows != nil || min(columns, rows) < 1 || max(columns, rows) > maxTiles {
		return 0, 0, usageError("--tiles needs columns and rows from 1 to %d, like 3x2", maxTiles)
	}
	return columns, rows, nil
}

// tileSpan is where part number i of count begins and how long it is, as fractions of the side. Each part shares about
// a tenth of its length with the next one. It counts in thousandths, rounded up, so that no gap is left between them.
func tileSpan(i, count int) (start, size string) {
	length := int(math.Ceil(1000 / (1 + 0.9*float64(count-1))))
	offset := 0
	if count > 1 {
		offset = i * (1000 - length) / (count - 1)
	}
	fraction := func(thousandths int) string { return strconv.FormatFloat(float64(thousandths)/1000, 'f', -1, 64) }
	return fraction(offset), fraction(length)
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
	var items []byte
	if c.has("items") {
		if len(c.args) > 1 {
			return usageError("--items lists the tubes of one photo: upload the photos one at a time, or add the items later with `remedium scans add-items`")
		}
		body, err := c.readItems(c.str("items"))
		if err != nil {
			return err
		}
		if items, err = json.Marshal(body["items"]); err != nil {
			return err
		}
	}
	// All are checked before the first is sent: a mistyped name uploads nothing.
	contentTypes := make([]string, len(c.args))
	for i, name := range c.args {
		var err error
		if contentTypes[i], err = photoType(name); err != nil {
			return err
		}
	}

	key := c.str("idempotency-key")
	if key == "" {
		key = rand.Text()
	}
	if len(c.args) == 1 {
		photo, digest, err := readPhoto(c.args[0])
		if err != nil {
			return err
		}
		res, err := c.uploadPhoto(photo, digest, contentTypes[0], items, key)
		if err != nil {
			return err
		}
		return c.show(res, scanView)
	}
	return c.uploadPhotos(contentTypes, key)
}

// uploadPhotos prints one entry per scan with the files it came from. A photo given twice is one scan: as two entries
// its tubes would be listed, and counted, twice.
func (c *call) uploadPhotos(contentTypes []string, key string) error {
	type upload struct {
		id    int
		scan  map[string]any
		files []string
	}
	uploads := []*upload{}
	byDigest := map[string]*upload{}
	stored := []any{}
	for i, name := range c.args {
		photo, digest, err := readPhoto(name)
		if err != nil {
			return uploadStopped(err, stored, name, c.args[i+1:])
		}
		current := byDigest[digest]
		if current == nil {
			current = &upload{}
			res, err := c.uploadPhoto(photo, digest, contentTypes[i], nil, key)
			var identity struct{ ID int }
			if err == nil {
				err = errors.Join(res.decode(&current.scan), res.decode(&identity))
			}
			if err != nil {
				return uploadStopped(err, stored, name, c.args[i+1:])
			}
			current.id = identity.ID
			byDigest[digest] = current
			uploads = append(uploads, current)
		}
		current.files = append(current.files, name)
		stored = append(stored, map[string]any{"file": name, "scan_id": current.id})
	}

	list := []any{}
	for _, u := range uploads {
		entry := map[string]any{"files": u.files}
		maps.Copy(entry, u.scan)
		list = append(list, entry)
	}
	body, err := json.Marshal(map[string]any{"data": list})
	if err != nil {
		return err
	}
	return c.show(&response{body: body}, listView("", "SCAN", "id", "STATUS", "status", "FILES", "files"))
}

// uploadStopped adds to the failure of one photo what became of the others.
func uploadStopped(err error, stored []any, failed string, notSent []string) error {
	var failure *cliError
	if !errors.As(err, &failure) {
		failure = serverError("internal", "%v", err)
	}
	message := failed + " failed: " + strings.TrimSuffix(failure.Message, ".") + "."
	if len(stored) > 0 {
		var names []string
		for _, photo := range stored {
			names = append(names, fill("{file} as scan {scan_id}", photo))
		}
		message += " Stored, do not upload again: " + strings.Join(names, ", ") + "."
	}
	if len(notSent) > 0 {
		message += " Not sent: " + strings.Join(notSent, ", ") + "."
	}
	details := map[string]any{"stored": stored, "failed": failed, "not_sent": notSent}
	if reasons, ok := failure.Details.(map[string]any); ok {
		maps.Copy(details, reasons)
	}
	failure.Message, failure.Details = message, details
	return failure
}

// photoType is the photo's content type, from its first bytes.
func photoType(name string) (string, error) {
	file, err := os.Open(name)
	if err != nil {
		return "", usageError("cannot read the photo: %v", err)
	}
	defer file.Close()
	head, err := io.ReadAll(io.LimitReader(file, 512))
	if err != nil {
		return "", usageError("cannot read the photo: %v", err)
	}
	if contentType := http.DetectContentType(head); strings.HasPrefix(contentType, "image/") {
		return contentType, nil
	}
	if ext := strings.ToLower(filepath.Ext(name)); ext == ".heic" || ext == ".heif" {
		// The format of iPhone photos is not among the types Go detects.
		return "image/" + ext[1:], nil
	}
	return "", usageError("%s is not an image", name)
}

// readPhoto also returns what tells the photo from any other, whatever the file is called.
func readPhoto(name string) (photo []byte, digest string, err error) {
	photo, err = os.ReadFile(name)
	if err != nil {
		return nil, "", usageError("cannot read the photo: %v", err)
	}
	sum := sha256.Sum256(photo)
	return photo, fmt.Sprintf("%x", sum[:8]), nil
}

// uploadPhoto sends one photo, with its items if there are any. The server compares only the size of the form when a
// key comes back, so the content goes into the key: one key given by the caller serves for every photo of the command,
// and for those that are left when it is repeated. The photo is named after its content too, because another file name
// would change the size.
func (c *call) uploadPhoto(photo []byte, digest, contentType string, items []byte, key string) (*response, error) {
	name := digest + "." + strings.TrimPrefix(contentType, "image/")
	body, formType, err := photoForm(name, contentType, photo, items)
	if err != nil {
		return nil, err
	}
	return c.client.do(request{method: "POST", path: "/scans", body: body, contentType: formType, timeout: uploadTimeout, key: key + "-" + digest})
}

// photoForm is the multipart body, built once so that a retry sends the same bytes.
func photoForm(name, contentType string, photo, items []byte) ([]byte, string, error) {
	var body bytes.Buffer
	form := multipart.NewWriter(&body)
	part, err := form.CreatePart(textproto.MIMEHeader{
		"Content-Disposition": {multipart.FileContentDisposition("image", name)},
		"Content-Type":        {contentType},
	})
	if err == nil {
		_, err = part.Write(photo)
	}
	if err == nil && items != nil {
		err = form.WriteField("items", string(items))
	}
	if err = errors.Join(err, form.Close()); err != nil {
		return nil, "", err
	}
	return body.Bytes(), form.FormDataContentType(), nil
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

// Everything else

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
