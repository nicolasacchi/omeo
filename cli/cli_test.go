package main

import (
	"bytes"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"
)

const testToken = "rmd_secret0123456789"

type sent struct {
	method, target, body, contentType, key, authorization string
}

// harness runs command lines against a fake server, without really sleeping.
type harness struct {
	t        *testing.T
	server   *httptest.Server
	answer   http.HandlerFunc
	requests []sent
	env      map[string]string
	stdin    string
	terminal bool
	sleeps   []time.Duration
	secret   func(string) (string, error)
	program  string // the path it runs from
}

func newHarness(t *testing.T, answer http.HandlerFunc) *harness {
	h := &harness{t: t, answer: answer}
	h.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		h.requests = append(h.requests, sent{r.Method, strings.TrimPrefix(r.URL.RequestURI(), "/api/v1"), string(body),
			r.Header.Get("Content-Type"), r.Header.Get("Idempotency-Key"), r.Header.Get("Authorization")})
		r.Body = io.NopCloser(bytes.NewReader(body))
		h.answer(w, r)
	}))
	t.Cleanup(h.server.Close)
	h.env = map[string]string{"HOME": t.TempDir(), "REMEDIUM_URL": h.server.URL, "REMEDIUM_TOKEN": testToken}
	h.program = filepath.Join(h.env["HOME"], ".local", "bin", "remedium")
	return h
}

// run also checks on every command line that the token shows up nowhere.
func (h *harness) run(args ...string) (code int, stdout, stderr string) {
	h.t.Helper()
	var out, errs bytes.Buffer
	a := &app{
		stdin: strings.NewReader(h.stdin), stdout: &out, stderr: &errs,
		getenv: func(name string) string { return h.env[name] }, terminal: h.terminal, askSecret: h.secret,
		sleep:      func(d time.Duration) { h.sleeps = append(h.sleeps, d) },
		executable: func() (string, error) { return h.program, nil },
	}
	code = a.run(args)
	if strings.Contains(out.String()+errs.String(), testToken) {
		h.t.Errorf("%v printed the token:\n%s%s", args, out.String(), errs.String())
	}
	return code, out.String(), errs.String()
}

func reply(status int, body string) http.HandlerFunc {
	return func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		io.WriteString(w, body)
	}
}

func errorCode(t *testing.T, stderr string) string {
	t.Helper()
	var answer struct {
		Error struct {
			Code    string
			Message string
			Details map[string]any
		}
	}
	if err := json.Unmarshal([]byte(stderr), &answer); err != nil || answer.Error.Message == "" || answer.Error.Details == nil {
		t.Fatalf("stderr is not one { error: { code, message, details } }: %q (%v)", stderr, err)
	}
	return answer.Error.Code
}

func writeFile(t *testing.T, name, content string) string {
	t.Helper()
	file := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(file, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	return file
}

const jpeg = "\xff\xd8\xff\xe0 a photo"

func TestEveryCommandSendsItsRequest(t *testing.T) {
	items := writeFile(t, "items.json", `[{"remedy_name":"Belladonna","potency":"30","scale":"CH"}]`)
	itemsBody := `{"items":[{"remedy_name":"Belladonna","potency":"30","scale":"CH"}]}`
	image := filepath.Join(t.TempDir(), "out.jpg")

	tests := []struct {
		args   string // split at "|"
		method string
		target string
		body   string
	}{
		{"status", "GET", "/me", ""},
		{"activity|--limit|20", "GET", "/activity?limit=20", ""},
		{"family|show", "GET", "/family", ""},
		{"family|set|--name|Rossi|--low-stock-threshold-percent|25", "PATCH", "/family", `{"name":"Rossi","low_stock_threshold_percent":25}`},
		{"members|list|--page|2|--per-page|10", "GET", "/members?page=2&per_page=10", ""},
		{"members|show|3", "GET", "/members/3", ""},
		{"members|add|Anna Maria", "POST", "/members", `{"name":"Anna Maria"}`},
		{"members|rename|3|Anna", "PATCH", "/members/3", `{"name":"Anna"}`},
		{"members|remove|3", "DELETE", "/members/3", ""},
		{"remedies|list|bella|30ch|--low-stock|--to-restock|--expiring-days|60|--sort|fill|--location|Kitchen", "GET",
			"/remedies?expiring_days=60&location=Kitchen&low_stock=true&q=bella+30ch&sort=fill&to_restock=true", ""},
		{"remedies|list|--name|Bell.|--potency|30|--scale|CH", "GET", "/remedies?name=Bell.&potency=30&scale=CH", ""},
		{"remedies|show|12", "GET", "/remedies/12", ""},
		{"remedies|add|--potency|30|Belladonna|--scale|CH|--total-granules|80|--remaining-granules|40|--brand|Boiron|--brand|Guna|--location|Box|--expires-on|2027-01-31", "POST", "/remedies",
			`{"name":"Belladonna","potency":"30","scale":"CH","total_granules":80,"remaining_granules":40,"brands":["Boiron","Guna"],"location":"Box","expires_on":"2027-01-31"}`},
		{"remedies|edit|12|--location||--brand||--name|Bryonia", "PATCH", "/remedies/12", `{"location":null,"brands":[],"name":"Bryonia"}`},
		{"remedies|remove|12", "DELETE", "/remedies/12", ""},
		{"remedies|adjust|12|--type|spillage|--delta|-10|--reason|dropped", "POST", "/remedies/12/adjustments", `{"type":"spillage","delta":-10,"reason":"dropped"}`},
		{"remedies|adjust|12|--type=recount|--fraction-remaining=0.5", "POST", "/remedies/12/adjustments", `{"type":"recount","fraction_remaining":0.5}`},
		{"remedies|adjust|12|--type|recount|--new-granules|0", "POST", "/remedies/12/adjustments", `{"type":"recount","new_granules":0}`},
		{"remedies|adjustments|12", "GET", "/remedies/12/adjustments", ""},
		{"remedies|add-tube|12|--granules|80|--tubes|2", "POST", "/remedies/12/tubes", `{"granules":80,"tubes":2}`},
		{"remedies|finish|12", "POST", "/remedies/12/finish", ""},
		{"remedies|want|12", "PUT", "/remedies/12/restock", ""},
		{"remedies|unwant|12", "DELETE", "/remedies/12/restock", ""},
		{"shopping", "GET", "/shopping-list", ""},
		{"dictionary|nux|vom", "GET", "/dictionary?q=nux+vom", ""},
		{"rx|list|--status|active|--member|3|--remedy|12", "GET", "/prescriptions?member_id=3&remedy_id=12&status=active", ""},
		{"rx|show|7", "GET", "/prescriptions/7", ""},
		{"rx|add|12|--member|3|--member|4|--granules-per-dose|5|--doses-per-day|2|--days|7", "POST", "/prescriptions",
			`{"remedy_id":12,"member_ids":[3,4],"granules_per_dose":5,"doses_per_day":2,"days":7}`},
		{"rx|edit|7|--days|10|--remedy|13|--member|", "PATCH", "/prescriptions/7", `{"days":10,"remedy_id":13,"member_id":null}`},
		{"rx|edit|7|--no-reminders", "PATCH", "/prescriptions/7", `{"reminders":false}`},
		{"rx|cancel|7", "POST", "/prescriptions/7/cancel", ""},
		{"rx|doses|7", "GET", "/prescriptions/7/doses", ""},
		{"dose|take|7|--reminder|31", "POST", "/prescriptions/7/doses", `{"status":"taken","reminder_id":31}`},
		{"dose|skip|7", "POST", "/prescriptions/7/doses", `{"status":"skipped"}`},
		{"dose|remove|7|52", "DELETE", "/prescriptions/7/doses/52", ""},
		{"reminders|list|--date|2026-12-22|--open", "GET", "/reminders?date=2026-12-22&open=true", ""},
		{"reminders|take|31", "POST", "/reminders/31/outcome", `{"status":"taken"}`},
		{"reminders|skip|31", "POST", "/reminders/31/outcome", `{"status":"skipped"}`},
		{"reminders|snooze|31|--minutes|45", "POST", "/reminders/31/snooze", `{"minutes":45}`},
		{"reminders|snooze|31", "POST", "/reminders/31/snooze", `{}`},
		{"scans|list|--status|pending_review", "GET", "/scans?status=pending_review", ""},
		{"scans|list|--to-read", "GET", "/scans?to_read=true", ""},
		{"scans|show|9", "GET", "/scans/9", ""},
		{"scans|unclear|--per-page|10", "GET", "/unclear-tubes?per_page=10", ""},
		{"scans|image|9|-o|" + image, "GET", "/scans/9/image", ""},
		{"scans|import|" + items, "POST", "/scans", itemsBody},
		{"scans|add-items|9|" + items, "POST", "/scans/9/items", itemsBody},
		{"scans|edit-item|9|41|--remedy-name|Bryonia|--brand||--estimated-granules|80|--confidence|0.9", "PATCH", "/scans/9/items/41",
			`{"remedy_name":"Bryonia","brand":null,"estimated_granules":80,"confidence":0.9}`},
		{"scans|edit-item|9|41|--unclear|true|--note|blue cap", "PATCH", "/scans/9/items/41", `{"unclear":true,"note":"blue cap"}`},
		{"scans|edit-item|9|41|--unclear=false|--note|", "PATCH", "/scans/9/items/41", `{"unclear":false,"note":null}`},
		{"scans|identify|9|41|--remedy-name|Nux vomica|--potency|30|--scale|CH|--brand|Boiron|--tube-type|globuli|--estimated-granules|80", "POST", "/scans/9/items/41/identify",
			`{"remedy_name":"Nux vomica","potency":"30","scale":"CH","brand":"Boiron","tube_type":"globuli","estimated_granules":80}`},
		{"scans|remove-item|9|41", "DELETE", "/scans/9/items/41", ""},
		{"scans|confirm|9|--only-new", "POST", "/scans/9/confirm", `{"mode":"new"}`},
		{"scans|confirm|9|--all", "POST", "/scans/9/confirm", `{"mode":"all"}`},
		{"scans|cancel|9", "POST", "/scans/9/cancel", ""},
		{"api|get|/remedies?q=bell", "GET", "/remedies?q=bell", ""},
		{"api|POST|/api/v1/remedies/12/tubes|--data|{\"granules\":80}", "POST", "/remedies/12/tubes", `{"granules":80}`},
		{"api|PATCH|family|--data|@" + writeFile(t, "body.json", `{"name":"R"}`), "PATCH", "/family", `{"name":"R"}`},
	}

	covered := map[string]bool{"login": true, "logout": true, "guide": true, "version": true, "help": true, "scans upload": true}
	for _, test := range tests {
		args := strings.Split(test.args, "|")
		covered[args[0]] = true
		covered[strings.Join(args[:min(2, len(args))], " ")] = true
		t.Run(strings.Join(args[:min(3, len(args))], " "), func(t *testing.T) {
			h := newHarness(t, reply(200, `{"data":{"id":1}}`))
			if strings.HasSuffix(test.target, "/image") {
				h.answer = func(w http.ResponseWriter, _ *http.Request) {
					w.Header().Set("Content-Type", "image/jpeg")
					io.WriteString(w, jpeg)
				}
			}
			code, stdout, stderr := h.run(args...)
			if code != 0 || stderr != "" {
				t.Fatalf("exit %d, stderr %s", code, stderr)
			}
			if !json.Valid([]byte(stdout)) {
				t.Errorf("stdout is not JSON: %q", stdout)
			}
			if len(h.requests) != 1 {
				t.Fatalf("%d requests: %+v", len(h.requests), h.requests)
			}
			got := h.requests[0]
			if got.method != test.method || got.target != test.target {
				t.Errorf("sent %s %s, want %s %s", got.method, got.target, test.method, test.target)
			}
			if !sameJSON(got.body, test.body) {
				t.Errorf("body %s, want %s", got.body, test.body)
			}
			if got.authorization != "Bearer "+testToken {
				t.Errorf("authorization %q", got.authorization)
			}
			if (got.key != "") != (test.method == "POST") {
				t.Errorf("%s with Idempotency-Key %q", got.method, got.key)
			}
		})
	}
	for _, cmd := range commands() {
		if !covered[cmd.name] {
			t.Errorf("no test sends the request of %q", cmd.name)
		}
	}
	if saved, _ := os.ReadFile(image); string(saved) != jpeg {
		t.Errorf("saved image %q", saved)
	}
}

func sameJSON(a, b string) bool {
	if a == "" || b == "" {
		return a == b
	}
	var x, y any
	return json.Unmarshal([]byte(a), &x) == nil && json.Unmarshal([]byte(b), &y) == nil && reflect.DeepEqual(x, y)
}

func TestInputFromStdin(t *testing.T) {
	h := newHarness(t, reply(201, `{"data":{"id":9}}`))
	h.stdin = `{"items":[{"remedy_name":"Bryonia"},{"remedy_name":"?","unclear":true,"note":"blue cap"}]}`
	for _, args := range [][]string{{"scans", "import", "-"}, {"scans", "add-items", "9", "-"}, {"api", "POST", "/scans", "--data", "-"}} {
		if code, _, stderr := h.run(args...); code != 0 {
			t.Fatalf("%v: exit %d, %s", args, code, stderr)
		}
		if got := h.requests[len(h.requests)-1].body; !sameJSON(got, h.stdin) {
			t.Errorf("%v sent %s", args, got)
		}
	}
}

func TestZoomedImage(t *testing.T) {
	t.Chdir(t.TempDir())
	h := newHarness(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/jpeg")
		io.WriteString(w, r.URL.RawQuery)
	})
	tests := []struct {
		args  []string
		query string
		file  string
	}{
		{nil, "", "scan-9.jpg"},
		{[]string{"--region", "0.5, 0,.5,0.25", "--rotate", "90"}, "region=0.5%2C0%2C0.5%2C0.25&rotate=90", "scan-9-region-0.5,0,0.5,0.25-rotate-90.jpg"},
		{[]string{"--region", "0,0,0.5,0.5"}, "region=0%2C0%2C0.5%2C0.5", "scan-9-region-0,0,0.5,0.5.jpg"},
		{[]string{"--rotate", "180", "-o", "turned.jpg"}, "rotate=180", "turned.jpg"},
	}
	for _, test := range tests {
		code, stdout, stderr := h.run(append([]string{"scans", "image", "9"}, test.args...)...)
		if code != 0 || !strings.Contains(stdout, `"file":"`+test.file+`"`) {
			t.Errorf("%v: exit %d, stdout %s, stderr %s", test.args, code, stdout, stderr)
		}
	}
	// Checked after all of them: none replaced another's file.
	for _, test := range tests {
		if saved, err := os.ReadFile(test.file); err != nil || string(saved) != test.query {
			t.Errorf("%s shows %q, want %q (%v)", test.file, saved, test.query, err)
		}
	}
}

func TestUnclearTubesText(t *testing.T) {
	h := newHarness(t, reply(200, `{"data":[{"id":41,"remedy_name":"Vomica","potency":null,"scale":null,"unclear":true,"note":"blue\u001b[31m cap",
		"scan":{"id":9,"status":"confirmed","has_image":true}}],"meta":{"page":1,"per_page":50,"pages":1,"total":1}}`))
	h.terminal = true
	_, stdout, _ := h.run("scans", "unclear")
	lines := strings.Split(stdout, "\n")
	if len(lines) != 3 || !strings.HasPrefix(lines[1], "9 ") || !strings.Contains(lines[1], " 41 ") || !strings.Contains(lines[1], "Vomica") ||
		!strings.HasSuffix(lines[1], " cap") || strings.Contains(stdout, "\x1b") {
		t.Errorf("list: %q", stdout)
	}

	const scan = `"scan":{"id":9,"status":"confirmed","item_count":1,"known_count":0,"unclear_count":0,"items":[]}`
	h.answer = reply(200, `{"data":{`+scan+`,"remedy":{"id":12,"display_name":"Nux vomica 30CH","remaining_granules":95,"total_granules":160}}}`)
	if _, stdout, _ := h.run("scans", "identify", "9", "41", "--potency", "30"); !strings.Contains(stdout, "added to the stock: Nux vomica 30CH (id 12), now 95 of 160 granules") {
		t.Errorf("identified in a confirmed scan: %q", stdout)
	}
	h.answer = reply(200, `{"data":{`+scan+`,"remedy":null}}`)
	if _, stdout, _ := h.run("scans", "identify", "9", "41", "--potency", "30"); !strings.Contains(stdout, "not in the stock yet") || !strings.Contains(stdout, "when scan 9 is confirmed") {
		t.Errorf("identified in a scan under review: %q", stdout)
	}
}

// span is one part of a side, as offset and length.
type span struct{ start, size float64 }

func TestTilesCoverThePhotoAndOverlap(t *testing.T) {
	t.Chdir(t.TempDir())
	h := newHarness(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/jpeg")
		io.WriteString(w, r.URL.RawQuery)
	})
	covers := func(what string, spans map[int]span, count int) {
		t.Helper()
		if len(spans) != count {
			t.Errorf("%s: %d parts, want %d", what, len(spans), count)
		}
		if last := spans[count]; spans[1].start != 0 || math.Abs(last.start+last.size-1) > 1e-9 {
			t.Errorf("%s: the edges are missing: %v", what, spans)
		}
		for i := 1; i < count; i++ {
			shared := (spans[i].start + spans[i].size - spans[i+1].start) / spans[i].size
			if shared < 0.08 || shared > 0.12 {
				t.Errorf("%s: parts %d and %d share %.3f", what, i, i+1, shared)
			}
		}
	}
	for columns := 1; columns <= 4; columns++ {
		for rows := 1; rows <= 4; rows++ {
			h.requests = nil
			grid := fmt.Sprintf("%dx%d", columns, rows)
			code, stdout, stderr := h.run("scans", "image", "9", "--tiles", grid, "--rotate", "90", "-o", "parts/"+grid)
			var answer struct {
				Data []struct {
					File, Region string
					Column, Row  int
				}
			}
			if err := json.Unmarshal([]byte(stdout), &answer); err != nil || code != 0 || len(answer.Data) != columns*rows || len(h.requests) != columns*rows {
				t.Fatalf("%s: exit %d, %d requests, %s%s", grid, code, len(h.requests), stdout, stderr)
			}
			across, down := map[int]span{}, map[int]span{}
			for _, part := range answer.Data {
				var x, y span
				if _, err := fmt.Sscanf(part.Region, "%g,%g,%g,%g", &x.start, &y.start, &x.size, &y.size); err != nil {
					t.Fatalf("region %q: %v", part.Region, err)
				}
				across[part.Column], down[part.Row] = x, y
				if name := fmt.Sprintf("scan-9-%s-col%d-row%d-rotate-90.jpg", grid, part.Column, part.Row); filepath.Base(part.File) != name {
					t.Errorf("column %d, row %d is in %s", part.Column, part.Row, part.File)
				}
				want := url.Values{"region": {part.Region}, "rotate": {"90"}}.Encode()
				if saved, err := os.ReadFile(part.File); err != nil || string(saved) != want {
					t.Errorf("%s shows %q, want %q (%v)", part.File, saved, want, err)
				}
			}
			covers(grid+" across", across, columns)
			covers(grid+" down", down, rows)
		}
	}
}

// uploadedPhoto is what the server got in an upload.
func uploadedPhoto(t *testing.T, r *http.Request) (content, items string) {
	t.Helper()
	file, header, err := r.FormFile("image")
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := io.ReadAll(file)
	if header.Header.Get("Content-Type") != "image/jpeg" {
		t.Errorf("image %v", header)
	}
	return string(raw), r.FormValue("items")
}

func TestUpload(t *testing.T) {
	photo := writeFile(t, "tray.jpg", jpeg)
	const scan = `{"data":{"id":9,"status":"pending_review"}}`
	var content, items string
	h := newHarness(t, func(w http.ResponseWriter, r *http.Request) {
		content, items = uploadedPhoto(t, r)
		reply(201, scan)(w, r)
	})
	code, stdout, stderr := h.run("scans", "upload", photo)
	if code != 0 || stdout != scan+"\n" || content != jpeg || items != "" {
		t.Errorf("exit %d, stdout %s, stderr %s; sent %q %q", code, stdout, stderr, content, items)
	}

	h.requests = nil
	h.stdin = `{"items":[{"remedy_name":"Bryonia"}]}`
	code, _, stderr = h.run("scans", "upload", photo, "--items", "-")
	if code != 0 || len(h.requests) != 1 || !sameJSON(items, `[{"remedy_name":"Bryonia"}]`) {
		t.Errorf("--items: exit %d, %d requests, items %s, %s", code, len(h.requests), items, stderr)
	}
}

func TestUploadOfSeveralPhotos(t *testing.T) {
	// Of one size, which is all the server compares when a key comes back.
	photos := []string{writeFile(t, "a.jpg", jpeg+"1"), writeFile(t, "b.jpg", jpeg+"2"), writeFile(t, "c.jpg", jpeg+"3")}
	ids := map[string]int{jpeg + "1": 9, jpeg + "2": 10, jpeg + "3": 11}
	refused := jpeg + "2"
	h := newHarness(t, func(w http.ResponseWriter, r *http.Request) {
		content, _ := uploadedPhoto(t, r)
		if content == refused {
			reply(422, `{"error":{"code":"validation_failed","message":"Image is too large.","details":{"image":["is too large"]}}}`)(w, r)
			return
		}
		reply(201, fmt.Sprintf(`{"data":{"id":%d,"status":"pending_review"}}`, ids[content]))(w, r)
	})
	upload := append([]string{"scans", "upload", "--idempotency-key", "mine"}, photos...)

	code, stdout, stderr := h.run(upload...)
	if code != exitValidation || stdout != "" || len(h.requests) != 2 {
		t.Fatalf("exit %d, stdout %q, %d requests", code, stdout, len(h.requests))
	}
	var failure struct {
		Error struct {
			Message string
			Details struct {
				Stored []struct {
					File   string
					ScanID int `json:"scan_id"`
				}
				Failed  string
				NotSent []string `json:"not_sent"`
				Image   []string
			}
		}
	}
	if err := json.Unmarshal([]byte(stderr), &failure); err != nil {
		t.Fatal(err)
	}
	details := failure.Error.Details
	if len(details.Stored) != 1 || details.Stored[0].File != photos[0] || details.Stored[0].ScanID != 9 || details.Failed != photos[1] ||
		!reflect.DeepEqual(details.NotSent, photos[2:]) || len(details.Image) != 1 {
		t.Errorf("details %+v", details)
	}
	if !strings.Contains(failure.Error.Message, "a.jpg as scan 9") || !strings.Contains(failure.Error.Message, "too large") {
		t.Errorf("message %q", failure.Error.Message)
	}

	// Repeating the command must reuse the key of the stored photo, and no other photo may come with it.
	first := h.requests
	h.requests, refused = nil, ""
	code, stdout, stderr = h.run(upload...)
	want := fmt.Sprintf(`{"data":[{"id":9,"status":"pending_review","files":[%q]},{"id":10,"status":"pending_review","files":[%q]},{"id":11,"status":"pending_review","files":[%q]}]}`,
		photos[0], photos[1], photos[2])
	if code != 0 || !sameJSON(stdout, want) {
		t.Errorf("repeated: exit %d, stdout %s, stderr %s", code, stdout, stderr)
	}
	keys := map[string]bool{}
	for _, r := range h.requests {
		keys[r.key] = true
	}
	if h.requests[0].key != first[0].key || len(keys) != 3 {
		t.Errorf("keys %v, the first photo had %q", keys, first[0].key)
	}
	// Alone it is still the same photo.
	h.run("scans", "upload", "--idempotency-key", "mine", photos[1])
	if last := h.requests[len(h.requests)-1]; last.key != first[1].key {
		t.Errorf("key %q alone, %q among others", last.key, first[1].key)
	}
}

func TestTheSamePhotoUnderTwoNames(t *testing.T) {
	a, b, other := writeFile(t, "a.jpg", jpeg), writeFile(t, "a copy.jpeg", jpeg), writeFile(t, "c.jpg", jpeg+"3")
	h := newHarness(t, func(w http.ResponseWriter, r *http.Request) {
		id := 9
		if content, _ := uploadedPhoto(t, r); content != jpeg {
			id = 10
		}
		reply(201, fmt.Sprintf(`{"data":{"id":%d}}`, id))(w, r)
	})
	code, stdout, stderr := h.run("scans", "upload", a, other, b)
	if want := fmt.Sprintf(`{"data":[{"id":9,"files":[%q,%q]},{"id":10,"files":[%q]}]}`, a, b, other); code != 0 || !sameJSON(stdout, want) {
		t.Errorf("exit %d, stdout %s, stderr %s", code, stdout, stderr)
	}
	if len(h.requests) != 2 {
		t.Errorf("%d uploads", len(h.requests))
	}
}

// The server refuses a key that comes back with a form of another size.
func TestARenamedPhotoIsTheSameUpload(t *testing.T) {
	h := newHarness(t, reply(201, `{"data":{"id":9}}`))
	for _, name := range []string{"a.jpg", "the kitchen drawer.jpeg", "wrong.heic"} {
		if code, _, stderr := h.run("scans", "upload", writeFile(t, name, jpeg), "--idempotency-key", "mine"); code != 0 {
			t.Fatalf("%s: exit %d, %s", name, code, stderr)
		}
	}
	for _, r := range h.requests[1:] {
		if first := h.requests[0]; r.key != first.key || len(r.body) != len(first.body) {
			t.Errorf("key %q with %d bytes, then %q with %d", first.key, len(first.body), r.key, len(r.body))
		}
	}
}

func TestNoPhotoIsSentWhenOneCannotBeRead(t *testing.T) {
	h := newHarness(t, reply(201, `{"data":{"id":9}}`))
	code, _, stderr := h.run("scans", "upload", writeFile(t, "a.jpg", jpeg), "missing.jpg")
	if code != exitUsage || len(h.requests) != 0 || !strings.Contains(stderr, "missing.jpg") {
		t.Errorf("exit %d, %d requests, %s", code, len(h.requests), stderr)
	}
}

func TestExitCodes(t *testing.T) {
	tests := []struct {
		status int
		code   string
		exit   int
	}{
		{400, "invalid_json", exitValidation},
		{401, "unauthorized", exitAuth},
		{403, "read_only_token", exitAuth},
		{404, "not_found", exitNotFound},
		{409, "insufficient_stock", exitConflict},
		{422, "validation_failed", exitValidation},
		{429, "rate_limited", exitRateLimited},
		{500, "internal", exitServer},
	}
	for _, test := range tests {
		h := newHarness(t, reply(test.status, `{"error":{"code":"`+test.code+`","message":"No.","details":{"available":[3]}}}`))
		code, stdout, stderr := h.run("remedies", "show", "1")
		if code != test.exit || stdout != "" || errorCode(t, stderr) != test.code || !strings.Contains(stderr, `"available":[3]`) {
			t.Errorf("HTTP %d %s: exit %d, stdout %q, stderr %s", test.status, test.code, code, stdout, stderr)
		}
	}

	h := newHarness(t, reply(502, "<html>Bad gateway</html>"))
	if code, _, stderr := h.run("status"); code != exitServer || errorCode(t, stderr) != "http_502" {
		t.Errorf("a proxy's error page: exit %d, %s", code, stderr)
	}
	h.answer = reply(200, "<html>Sign in</html>")
	if code, stdout, stderr := h.run("status"); code != exitServer || stdout != "" || errorCode(t, stderr) != "unexpected_answer" {
		t.Errorf("a page instead of JSON: exit %d, stdout %q, %s", code, stdout, stderr)
	}
}

func TestPostRetriesWithTheSameKey(t *testing.T) {
	inProgress := reply(409, `{"error":{"code":"request_in_progress","message":"Running."}}`)
	limited := func(after string) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Retry-After", after)
			reply(429, `{"error":{"code":"rate_limited","message":"Slow down."}}`)(w, r)
		}
	}
	dropped := func(w http.ResponseWriter, _ *http.Request) { panic(http.ErrAbortHandler) }
	ok := reply(200, `{"data":{}}`)
	seconds := func(ns ...int) (ds []time.Duration) {
		for _, n := range ns {
			ds = append(ds, time.Duration(n)*time.Second)
		}
		return ds
	}
	tests := []struct {
		name    string
		answers []http.HandlerFunc
		exit    int
		sleeps  []time.Duration
	}{
		{"in progress, then done", []http.HandlerFunc{inProgress, ok}, exitOK, seconds(1)},
		{"lost connections, then done", []http.HandlerFunc{dropped, dropped, ok}, exitOK, seconds(1, 2)},
		{"gives up after two retries", []http.HandlerFunc{reply(500, ""), reply(500, ""), reply(500, ""), ok}, exitServer, seconds(1, 2)},
		{"honours Retry-After", []http.HandlerFunc{limited("7"), ok}, exitOK, seconds(7)},
		{"waits 60 seconds in total", []http.HandlerFunc{limited("60"), limited("60"), ok}, exitRateLimited, seconds(60)},
		{"does not wait longer", []http.HandlerFunc{limited("61"), ok}, exitRateLimited, nil},
		{"a real conflict is final", []http.HandlerFunc{reply(409, `{"error":{"code":"insufficient_stock","message":"No."}}`), ok}, exitConflict, nil},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			h := newHarness(t, nil)
			h.answer = func(w http.ResponseWriter, r *http.Request) { test.answers[len(h.requests)-1](w, r) }
			code, _, stderr := h.run("members", "add", "Anna")
			if code != test.exit || !reflect.DeepEqual(h.sleeps, test.sleeps) || len(h.requests) != len(test.sleeps)+1 {
				t.Errorf("exit %d, slept %v, %d requests, stderr %s", code, h.sleeps, len(h.requests), stderr)
			}
			for _, r := range h.requests {
				if r.key == "" || r != h.requests[0] {
					t.Errorf("a retry differs from the first request: %+v, %+v", r, h.requests[0])
				}
			}
		})
	}
}

func TestRateLimitTellsHowLongToWait(t *testing.T) {
	h := newHarness(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Retry-After", "3600")
		reply(429, `{"error":{"code":"rate_limited","message":"At most 60 photos an hour. Retry later."}}`)(w, r)
	})
	code, _, stderr := h.run("scans", "upload", writeFile(t, "tray.jpg", jpeg))
	if code != exitRateLimited || !strings.Contains(stderr, "60 photos an hour") || !strings.Contains(stderr, "3600 seconds") {
		t.Errorf("exit %d, %s", code, stderr)
	}
}

func TestIdempotencyKeys(t *testing.T) {
	h := newHarness(t, reply(200, `{"data":{}}`))
	h.run("members", "add", "Anna")
	h.run("members", "add", "Anna")
	h.run("members", "add", "Anna", "--idempotency-key", "mine")
	if h.requests[0].key == h.requests[1].key || h.requests[2].key != "mine" {
		t.Errorf("keys %q %q %q", h.requests[0].key, h.requests[1].key, h.requests[2].key)
	}
}

func TestOtherMethodsRetryOnlyWithoutConnection(t *testing.T) {
	h := newHarness(t, reply(500, ""))
	for _, args := range [][]string{{"status"}, {"members", "remove", "3"}, {"remedies", "want", "3"}, {"members", "rename", "3", "A"}} {
		h.requests = nil
		if code, _, _ := h.run(args...); code != exitServer || len(h.requests) != 1 {
			t.Errorf("%v: exit %d after %d requests", args, code, len(h.requests))
		}
	}
	h.server.Close()
	h.sleeps = nil
	if code, _, stderr := h.run("members", "remove", "3"); code != exitServer || errorCode(t, stderr) != "network" || len(h.sleeps) != 2 {
		t.Errorf("no connection: exit %d, slept %v, %s", code, h.sleeps, stderr)
	}
}

func TestRedirectIsNotFollowed(t *testing.T) {
	elsewhere := newHarness(t, reply(200, `{"data":{}}`))
	h := newHarness(t, func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, elsewhere.server.URL, http.StatusTemporaryRedirect)
	})
	for _, args := range [][]string{{"status"}, {"members", "add", "Anna"}} {
		if code, _, stderr := h.run(args...); code != exitServer || errorCode(t, stderr) != "redirected" {
			t.Errorf("%v: exit %d, %s", args, code, stderr)
		}
	}
	if len(elsewhere.requests) != 0 || len(h.requests) != 2 {
		t.Errorf("%d requests followed, %d sent", len(elsewhere.requests), len(h.requests))
	}
}

func TestPlainHTTPIsRefused(t *testing.T) {
	h := newHarness(t, nil)
	h.env["REMEDIUM_URL"] = "http://homeo.scc.im"
	if code, _, stderr := h.run("status"); code != exitUsage || !strings.Contains(stderr, "unencrypted") {
		t.Errorf("exit %d, %s", code, stderr)
	}
	h.stdin = testToken
	if code, _, _ := h.run("login", "--url", "http://10.0.0.1"); code != exitUsage {
		t.Errorf("login: exit %d", code)
	}

	accepted := map[string]string{
		"https://homeo.scc.im/":        "https://homeo.scc.im",
		"https://homeo.scc.im/api/v1/": "https://homeo.scc.im",
		"http://localhost:3000":        "http://localhost:3000",
		"http://127.0.0.1:3000":        "http://127.0.0.1:3000",
		"http://[::1]:3000":            "http://[::1]:3000",
	}
	for raw, want := range accepted {
		if got, err := normalizeURL(raw); got != want || err != nil {
			t.Errorf("%s -> %q, %v", raw, got, err)
		}
	}
	for _, raw := range []string{"homeo.scc.im", "ftp://homeo.scc.im", "http://localhost.evil.com", "http://127.0.0.1@evil.com", "https://user:pw@homeo.scc.im"} {
		if got, err := normalizeURL(raw); err == nil {
			t.Errorf("%s was accepted as %q", raw, got)
		}
	}
}

func TestLoginStoresTheTokenPrivately(t *testing.T) {
	h := newHarness(t, reply(200, `{"data":{"user":{"email":"a@b.c"}}}`))
	home := h.env["HOME"]
	dir := filepath.Join(home, ".config", "remedium")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	h.env = map[string]string{"HOME": home}
	h.stdin = testToken + "\n"
	if code, _, stderr := h.run("login", "--url", h.server.URL); code != 0 {
		t.Fatalf("exit %d, %s", code, stderr)
	}
	if h.requests[0].target != "/me" || h.requests[0].authorization != "Bearer "+testToken {
		t.Errorf("checked with %+v", h.requests[0])
	}
	for file, want := range map[string]os.FileMode{dir: 0o700, filepath.Join(dir, "config.json"): 0o600} {
		if info, err := os.Stat(file); err != nil || info.Mode().Perm() != want {
			t.Errorf("%s: %v, %v", file, info, err)
		}
	}

	// The stored address and token serve the next command; the environment overrides each of them.
	h.run("status")
	h.env["REMEDIUM_TOKEN"] = "rmd_other"
	h.run("status")
	if h.requests[1].authorization != "Bearer "+testToken || h.requests[2].authorization != "Bearer rmd_other" {
		t.Errorf("sent %q, then %q", h.requests[1].authorization, h.requests[2].authorization)
	}
	other := newHarness(t, reply(200, `{"data":{}}`))
	h.env = map[string]string{"HOME": home, "REMEDIUM_URL": other.server.URL}
	h.run("status")
	if len(other.requests) != 1 {
		t.Error("REMEDIUM_URL did not override the stored address")
	}

	if code, _, _ := h.run("logout"); code != 0 {
		t.Errorf("logout: exit %d", code)
	}
	if code, _, stderr := h.run("status"); code != exitAuth || errorCode(t, stderr) != "no_token" {
		t.Errorf("after logout: exit %d, %s", code, stderr)
	}
}

func TestLoginRefusals(t *testing.T) {
	h := newHarness(t, reply(401, `{"error":{"code":"unauthorized","message":"Invalid token `+testToken+`"}}`))
	config := t.TempDir()
	h.env["XDG_CONFIG_HOME"] = config
	stored := filepath.Join(config, "remedium", "config.json")

	if code, _, stderr := h.run("login", testToken); code != exitUsage || len(h.requests) != 0 {
		t.Errorf("a token as argument: exit %d, %s", code, stderr)
	}
	if code, _, _ := h.run("login", "--token="+testToken); code != exitUsage {
		t.Errorf("a token as flag: exit %d", code)
	}
	h.stdin = "not a token"
	if code, _, _ := h.run("login"); code != exitUsage || len(h.requests) != 0 {
		t.Errorf("not a token: exit %d", code)
	}
	h.stdin = testToken
	if code, _, _ := h.run("login"); code != exitAuth {
		t.Errorf("a refused token: exit %d", code)
	}
	if _, err := os.Stat(stored); err == nil {
		t.Error("a refused token was stored")
	}

	h.answer = reply(200, `{"data":{}}`)
	h.stdin, h.secret = "", func(string) (string, error) { return testToken, nil }
	if code, _, stderr := h.run("login"); code != 0 {
		t.Errorf("at the prompt: exit %d, %s", code, stderr)
	}
	if _, err := os.Stat(stored); err != nil {
		t.Errorf("XDG_CONFIG_HOME is not honoured: %v", err)
	}
}

// Agent platforms hand out a surrogate and put the real token in on the way: how it looks is none of our business.
func TestSurrogateToken(t *testing.T) {
	const surrogate = "{{vault:remedium/token}}"
	h := newHarness(t, reply(200, `{"data":{}}`))
	h.env["REMEDIUM_TOKEN"] = ""
	h.stdin = surrogate + "\n"
	if code, _, stderr := h.run("login"); code != 0 {
		t.Fatalf("login: exit %d, %s", code, stderr)
	}
	h.run("status")
	h.env["REMEDIUM_TOKEN"] = "surrogate-from-the-environment"
	h.run("status")
	for i, want := range []string{surrogate, surrogate, "surrogate-from-the-environment"} {
		if got := h.requests[i].authorization; got != "Bearer "+want {
			t.Errorf("request %d carries %q", i, got)
		}
	}

	// It is as secret as a real one.
	h.env["REMEDIUM_TOKEN"] = ""
	h.answer = reply(401, `{"error":{"code":"unauthorized","message":"Invalid token `+surrogate+`"}}`)
	for _, command := range []string{"login", "status"} {
		if code, _, stderr := h.run(command, "--verbose"); code != exitAuth || strings.Contains(stderr, surrogate) {
			t.Errorf("%s refused: exit %d, %s", command, code, stderr)
		}
	}
	h.env["REMEDIUM_TOKEN"] = "surrogate-from-the-environment"
	if _, _, stderr := h.run("surrogate-from-the-environment"); strings.Contains(stderr, "surrogate-from") {
		t.Errorf("as a command: %s", stderr)
	}

	h.requests = nil
	for _, bad := range []string{"two words", "line\nbreak", "t\u00f6ken"} {
		h.env["REMEDIUM_TOKEN"] = bad
		if code, _, stderr := h.run("status"); code != exitAuth || errorCode(t, stderr) != "invalid_token" {
			t.Errorf("%q in the environment: exit %d, %s", bad, code, stderr)
		}
		h.stdin = bad
		if code, _, _ := h.run("login"); code != exitUsage {
			t.Errorf("%q at login: exit %d", bad, code)
		}
	}
	h.stdin = "\n"
	if code, _, _ := h.run("login"); code != exitUsage || len(h.requests) != 0 {
		t.Errorf("an empty token: exit %d, %d requests", code, len(h.requests))
	}
}

func TestNoteAboutAnotherVersion(t *testing.T) {
	built := version
	t.Cleanup(func() { version = built })
	const install = "curl -fsSL https://homeo.scc.im/cli/install.sh | sh"
	offers := func(v string) string { return `{"data":{"cli":{"version":"` + v + `","install":"` + install + `"}}}` }
	tests := []struct {
		own, answer string
		noted       bool
	}{
		{"0123456789ab", offers("ba9876543210"), true},
		{"0123456789ab", offers("0123456789ab"), false},
		{"dev", offers("ba9876543210"), false},
		{"0123456789ab", `{"data":{"cli":null}}`, false},
		{"0123456789ab", `{"data":{}}`, false},
	}
	for _, test := range tests {
		version = test.own
		h := newHarness(t, reply(200, test.answer))
		code, stdout, stderr := h.run("status")
		if code != 0 || stdout != test.answer+"\n" || len(h.requests) != 1 {
			t.Errorf("%+v: exit %d, stdout %s", test, code, stdout)
		}
		if noted := strings.Contains(stderr, install) && strings.Count(stderr, "\n") == 1; noted != test.noted || !noted && stderr != "" {
			t.Errorf("%+v: stderr %q", test, stderr)
		}
	}
}

func TestUpdateReplacesTheProgramThatRuns(t *testing.T) {
	built := version
	t.Cleanup(func() { version = built })
	version = "0123456789ab"
	// Instead of installing, this installer tells where it would.
	const install = `echo 'printf %s "$REMEDIUM_BIN_DIR"' | sh`
	offer, err := json.Marshal(map[string]any{"data": map[string]any{"cli": map[string]any{"version": "ba9876543210", "install": install}}})
	if err != nil {
		t.Fatal(err)
	}
	command := func(h *harness) string {
		_, _, stderr := h.run("status")
		_, command, _ := strings.Cut(stderr, "To update it run: ")
		return strings.TrimSuffix(command, "\n")
	}
	makeDir := func(dir string) string {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "remedium"), nil, 0o755); err != nil {
			t.Fatal(err)
		}
		resolved, err := filepath.EvalSymlinks(dir)
		if err != nil {
			t.Fatal(err)
		}
		return resolved
	}
	link := func(target, name string) {
		if err := errors.Join(os.MkdirAll(filepath.Dir(name), 0o755), os.Symlink(target, name)); err != nil {
			t.Fatal(err)
		}
	}

	// Linked into the usual directory, the program itself is elsewhere.
	h := newHarness(t, reply(200, string(offer)))
	dir := makeDir(filepath.Join(t.TempDir(), `it's $HOME here`))
	link(filepath.Join(dir, "remedium"), h.program)
	got := command(h)
	if out, err := exec.Command("sh", "-c", got).CombinedOutput(); err != nil || string(out) != dir {
		t.Errorf("%s installs into %q, want %q (%v)", got, out, dir, err)
	}

	// The usual directory may be a link itself.
	h = newHarness(t, reply(200, string(offer)))
	link(makeDir(filepath.Join(t.TempDir(), "bin")), filepath.Dir(h.program))
	if got := command(h); got != install {
		t.Errorf("in the usual directory: %s", got)
	}
}

// TestMain also lets a test run the program in a process of its own, for what Go reads from the environment only once.
func TestMain(m *testing.M) {
	if os.Getenv("REMEDIUM_TEST_RUN_PROGRAM") != "" {
		main()
	}
	os.Exit(m.Run())
}

// An agent's machine often reaches the network only through a proxy that signs with its own certificate.
func TestProxyAndSystemCertificates(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("SSL_CERT_FILE replaces the system's certificates on Linux only")
	}
	server := httptest.NewTLSServer(reply(200, `{"data":{"user":{"email":"a@b.c"}}}`))
	defer server.Close()
	tunnels := make(chan string, 10)
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tunnels <- r.Method + " " + r.Host
		upstream, err := net.Dial("tcp", server.Listener.Addr().String())
		if err != nil {
			t.Error(err)
			return
		}
		defer upstream.Close()
		conn, _, err := http.NewResponseController(w).Hijack()
		if err != nil {
			t.Error(err)
			return
		}
		defer conn.Close()
		io.WriteString(conn, "HTTP/1.1 200 Connection established\r\n\r\n")
		go io.Copy(upstream, conn)
		io.Copy(conn, upstream)
	}))
	defer proxy.Close()
	certificate := writeFile(t, "ca.pem", string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: server.Certificate().Raw})))

	program, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command(program, "status")
	// The certificate of httptest is for example.com.
	cmd.Env = []string{"REMEDIUM_TEST_RUN_PROGRAM=1", "HOME=" + t.TempDir(), "REMEDIUM_URL=https://example.com", "REMEDIUM_TOKEN=" + testToken,
		"HTTPS_PROXY=" + proxy.URL, "SSL_CERT_FILE=" + certificate}
	out, err := cmd.CombinedOutput()
	if err != nil || !strings.Contains(string(out), "a@b.c") {
		t.Fatalf("%v: %s", err, out)
	}
	if got := <-tunnels; got != "CONNECT example.com:443" {
		t.Errorf("the proxy was asked for %q", got)
	}
}

func TestTokenNeverPrinted(t *testing.T) {
	h := newHarness(t, reply(500, `{"error":{"code":"internal","message":"header Bearer `+testToken+`","details":{"token":"`+testToken+`"}}}`))
	for _, terminal := range []bool{false, true} {
		h.terminal = terminal
		// run checks the output of each.
		h.run("status", "--verbose")
		h.run("members", "add", testToken, "extra")
		h.run(testToken)
		h.run("remedies", testToken)
		h.run("--" + testToken)
		h.run("help", testToken)
		h.run("api", "GET", "/x y/"+testToken+"\x7f")
	}
	_, _, stderr := h.run("status", "--verbose")
	if !strings.Contains(stderr, "/api/v1/me -> 500") {
		t.Errorf("--verbose does not log the request: %s", stderr)
	}
}

func TestOutputIsTheAnswerWhenPiped(t *testing.T) {
	const body = `{"data":[{"id":1,"display_name":"Nux <vomica> 200K","fill_percent":15.0}],"meta":{"page":1,"per_page":1,"pages":2,"total":2}}`
	h := newHarness(t, reply(200, body))
	if _, stdout, stderr := h.run("remedies", "list"); stdout != body+"\n" || stderr != "" {
		t.Errorf("stdout %q, stderr %q", stdout, stderr)
	}
	h.terminal = true
	if _, stdout, _ := h.run("--json", "remedies", "list"); stdout != body+"\n" {
		t.Errorf("--json on a terminal: %q", stdout)
	}
	_, stdout, _ := h.run("remedies", "list")
	if strings.Contains(stdout, "{") || !strings.Contains(stdout, "Nux <vomica> 200K") || !strings.Contains(stdout, "page 1 of 2") {
		t.Errorf("text: %q", stdout)
	}
}

func TestTerminalText(t *testing.T) {
	h := newHarness(t, reply(200, `{"data":{"id":9,"status":"pending_review","source":"api","has_image":false,"item_count":2,"known_count":0,"unclear_count":1,
		"items":[{"id":41,"remedy_name":"Bella\u001b[31mdonna","potency":"30","scale":"CH","brand":null,"known":false,"unclear":false,"note":null},
		{"id":42,"remedy_name":"?","potency":null,"scale":null,"brand":null,"known":false,"unclear":true,"note":"label torn"}]}}`))
	h.terminal = true
	_, stdout, _ := h.run("scans", "show", "9")
	if strings.Contains(stdout, "\x1b") || !strings.Contains(stdout, "30CH") || !strings.Contains(stdout, "41") ||
		!strings.Contains(stdout, "1 unclear") || !strings.Contains(stdout, "label torn") {
		t.Errorf("scan: %q", stdout)
	}

	h.answer = reply(422, `{"error":{"code":"validation_failed","message":"Name can't be blank","details":{"name":["can't be blank"]}}}`)
	if _, stdout, stderr := h.run("members", "add", "x"); stdout != "" || stderr != "remedium: Name can't be blank (validation_failed)\n  name: can't be blank\n" {
		t.Errorf("error: %q %q", stdout, stderr)
	}
}

func remedies(rows ...string) http.HandlerFunc {
	var list []string
	for _, row := range rows {
		f := strings.Split(row, "|") // id|name|potency|scale
		list = append(list, `{"id":`+f[0]+`,"name":"`+f[1]+`","potency":"`+f[2]+`","scale":"`+f[3]+`","display_name":"`+f[1]+" "+f[2]+f[3]+`"}`)
	}
	return reply(200, `{"data":[`+strings.Join(list, ",")+`],"meta":{"page":1,"per_page":200,"pages":1,"total":1}}`)
}

// known is the dictionary's answer; a name with a "!" is the one the query stands for.
func known(names ...string) http.HandlerFunc {
	list := []string{}
	for _, name := range names {
		plain, exact := strings.CutSuffix(name, "!")
		list = append(list, fmt.Sprintf(`{"name":%q,"exact":%t}`, plain, exact))
	}
	return reply(200, `{"data":[`+strings.Join(list, ",")+`]}`)
}

func TestRemedyNames(t *testing.T) {
	const (
		bella30  = "12|Belladonna|30|CH"
		bella200 = "13|Belladonna|200|K"
		hepar    = "20|Hepar Sulphuris Calcareum|30|CH"
		sulphur  = "21|Sulphur|30|CH"
		iodatum  = "22|Sulphur Iodatum|30|CH"
		nuxMK    = "31|Nux Vomica|MK|K"
		nuxXMK   = "32|Nux Vomica|XMK|K"
		nuxLMK   = "33|Nux Vomica|LMK|K"
	)
	nux := remedies(nuxMK, nuxXMK, nuxLMK, "34|Nux Vomica|200|K", "35|Nux Vomica|30|CH")
	tests := []struct {
		name   string
		arg    string
		search string // the words looked for in the inventory
		found  http.HandlerFunc
		known  http.HandlerFunc // nil: the dictionary is not needed
		exit   int
		id     string // of the remedy acted on
		lists  []string
	}{
		{"complete name", "belladonna 30ch", "belladonna", remedies(bella30, bella200), nil, exitOK, "12", nil},
		{"dilution first", "30CH Belladonna", "Belladonna", remedies(bella30, bella200), nil, exitOK, "12", nil},
		{"complete name, several dilutions", "belladonna", "belladonna", remedies(bella30, bella200), nil, exitUsage, "", []string{`"id":12`, `"id":13`}},
		{"another potency", "belladonna 5ch", "belladonna", remedies("14|Belladonna|15|CH"), nil, exitNotFound, "", []string{`"id":14`}},
		{"another scale", "china 200 ch", "china", remedies("15|China|200|K"), nil, exitNotFound, "", []string{`"id":15`}},
		{"part of another name in stock", "Sulphur 30CH", "Sulphur", remedies(hepar, iodatum), known("Sulphur!", "Sulphur Iodatum", "Hepar Sulphuris Calcareum"), exitNotFound, "", []string{`"id":20`, `"id":22`}},
		{"part of another name, both in stock", "Sulphur 30CH", "Sulphur", remedies(hepar, sulphur, iodatum), nil, exitOK, "21", nil},
		{"only another dilution of the name", "Sulphur 200K", "Sulphur", remedies("23|Hepar Sulphuris Calcareum|200|K", sulphur), nil, exitNotFound, "", []string{`"id":21`, `"id":23`}},
		{"a name the inventory has as typed", "Arnica 30CH", "Arnica", remedies("1|Arnica|30|CH", "2|Arnica Montana|30|CH"), nil, exitOK, "1", nil},
		{"a short name", "arnica 30ch", "arnica", remedies("2|Arnica Montana|30|CH", "3|Arnica Radix|30|CH"), known("Arnica Montana!"), exitOK, "2", nil},
		{"a short name that stands for one not in stock", "calcarea 30ch", "calcarea", remedies("4|Calcarea Phosphorica|30|CH"), known("Calcarea Carbonica!", "Calcarea Phosphorica"), exitNotFound, "", []string{`"id":4`}},
		{"part of a name", "bella 30ch", "bella", remedies(bella30, bella200), known("Belladonna", "Bellis Perennis"), exitOK, "12", nil},
		{"parts of a name", "calc phos 30ch", "calc phos", remedies("4|Calcarea Phosphorica|30|CH"), known("Calcarea Phosphorica"), exitOK, "4", nil},
		{"two words for one part", "calc c 30ch", "calc c", remedies("4|Calcarea Phosphorica|30|CH"), known(), exitNotFound, "", []string{`"id":4`}},
		{"a word too short for the dictionary", "ferr m 30ch", "ferr m", remedies("5|Ferrum Muriaticum|30|CH"), known(), exitUsage, "", []string{`"id":5`}},
		{"a short word the dictionary has one name for", "calc s 30ch", "calc s", remedies("6|Calcarea Sulphurica|30|CH"), known("Calcarea Sulphurica"), exitUsage, "", []string{`"id":6`}},
		{"part of a name the dictionary does not know", "omeo 30ch", "omeo", remedies("7|Omeogriphi|30|CH"), known(), exitUsage, "", []string{`"id":7`}},
		{"part of a name, several dilutions", "bella", "bella", remedies(bella30, bella200), known("Belladonna"), exitUsage, "", []string{`"id":12`, `"id":13`}},
		{"part of several names", "nux 30ch", "nux", remedies("35|Nux Vomica|30|CH", "36|Nux Moschata|30|CH"), known("Nux Vomica", "Nux Moschata"), exitUsage, "", []string{`"id":35`, `"id":36`}},
		{"part of several names, one in stock", "nux 30ch", "nux", remedies("35|Nux Vomica|30|CH"), known("Nux Vomica", "Nux Moschata"), exitUsage, "", []string{"Nux Moschata", `"id":35`}},
		{"the middle of a word", "donna 30ch", "donna", remedies(bella30), known(), exitNotFound, "", []string{`"id":12`}},
		{"nothing similar", "sulphur", "sulphur", remedies(), known("Sulphur!"), exitNotFound, "", nil},
		{"1mk", "nux vomica 1mk", "nux vomica", nux, nil, exitOK, "31", nil},
		{"1m k", "nux vomica 1m k", "nux vomica", nux, nil, exitOK, "31", nil},
		{"MKK, as shown", "Nux Vomica MKK", "Nux Vomica", nux, nil, exitOK, "31", nil},
		{"10 mk", "nux vomica 10 mk", "nux vomica", nux, nil, exitOK, "32", nil},
		{"xmk", "nux vomica xmk", "nux vomica", nux, nil, exitOK, "32", nil},
		{"50mk", "nux vomica 50mk", "nux vomica", nux, nil, exitOK, "33", nil},
		{"200k", "nux vomica 200k", "nux vomica", nux, nil, exitOK, "34", nil},
		{"30 ch", "nux vomica 30 ch", "nux vomica", nux, nil, exitOK, "35", nil},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			h := newHarness(t, func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case "/api/v1/remedies":
					if r.URL.Query().Get("q") != test.search {
						t.Errorf("searched %q", r.URL.RawQuery)
					}
					test.found(w, r)
				case "/api/v1/dictionary":
					if test.known == nil {
						t.Error("asked the dictionary")
						test.known = known()
					}
					test.known(w, r)
				default:
					reply(200, `{"data":{}}`)(w, r)
				}
			})
			code, _, stderr := h.run("remedies", "adjust", test.arg, "--type", "spillage", "--delta", "-10")
			if code != test.exit {
				t.Fatalf("exit %d, %s", code, stderr)
			}
			last := h.requests[len(h.requests)-1]
			if test.id != "" {
				if last.target != "/remedies/"+test.id+"/adjustments" {
					t.Errorf("acted on %s", last.target)
				}
				return
			}
			if last.method != "GET" {
				t.Errorf("acted anyway: %+v", last)
			}
			if want := map[int]string{exitUsage: "ambiguous", exitNotFound: "not_found"}[test.exit]; errorCode(t, stderr) != want {
				t.Errorf("not %s: %s", want, stderr)
			}
			for _, part := range test.lists {
				if !strings.Contains(stderr, part) {
					t.Errorf("%s is missing in %s", part, stderr)
				}
			}
		})
	}
}

func TestAnotherSpellingOfARemedy(t *testing.T) {
	h := newHarness(t, func(w http.ResponseWriter, r *http.Request) {
		switch q := r.URL.Query().Get("q"); {
		case r.Method != "GET":
			reply(200, `{"data":{}}`)(w, r)
		case r.URL.Path == "/api/v1/dictionary":
			known("Sulphur!")(w, r)
		case q == "Sulphur":
			remedies("20|Hepar Sulphuris Calcareum|30|CH", "21|Sulphur|30|CH")(w, r)
		default:
			remedies()(w, r)
		}
	})
	if code, _, stderr := h.run("remedies", "want", "sulfur 30ch"); code != 0 || h.requests[len(h.requests)-1].target != "/remedies/21/restock" {
		t.Errorf("exit %d, %s, %+v", code, stderr, h.requests)
	}
}

func TestSimilarRemediesText(t *testing.T) {
	h := newHarness(t, remedies("12|Belladonna|30|CH", "13|Belladonna|200|K"))
	h.terminal = true
	if _, _, stderr := h.run("remedies", "want", "belladonna"); !strings.Contains(stderr, "13  Belladonna 200K") {
		t.Errorf("text: %s", stderr)
	}

	h.answer = func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/v1/dictionary" {
			known("Nux Vomica", "Nux Moschata")(w, r)
			return
		}
		remedies("35|Nux Vomica|30|CH")(w, r)
	}
	if _, _, stderr := h.run("remedies", "want", "nux"); !strings.Contains(stderr, "35  Nux Vomica 30CH") || !strings.Contains(stderr, "Nux Vomica, Nux Moschata") {
		t.Errorf("text: %s", stderr)
	}
}

func TestRemindersWithoutAChannel(t *testing.T) {
	const course = `{"data":[{"id":7,"status":"active","remedy":{"id":12,"display_name":"Belladonna 30CH","remaining_granules":10,"total_granules":80},
		"granules_per_dose":5,"doses_per_day":2,"days":7,"total_granules":70,"used_granules":0,"reminders_scheduled":14,"progress":{"taken":0,"skipped":0,"scheduled":14}}]}`
	tests := []struct {
		name  string
		flags []string
		body  string // of the flags
		me    http.HandlerFunc
		asks  bool
		warns bool
	}{
		{"none", []string{"--reminders"}, `"reminders":true`, reply(200, `{"data":{"reminder_channels":[]}}`), true, true},
		{"none, with times", []string{"--reminder-time", "08:00", "--reminder-time", "20:00"}, `"reminder_times":["08:00","20:00"]`, reply(200, `{"data":{"reminder_channels":[]}}`), true, true},
		{"one", []string{"--reminders"}, `"reminders":true`, reply(200, `{"data":{"reminder_channels":["web_push"]}}`), true, false},
		{"unknown", []string{"--reminders"}, `"reminders":true`, reply(500, ""), true, false},
		{"no reminders", nil, `"days":7`, nil, false, false},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			h := newHarness(t, func(w http.ResponseWriter, r *http.Request) {
				if r.URL.Path == "/api/v1/me" {
					test.me(w, r)
					return
				}
				reply(201, course)(w, r)
			})
			code, stdout, stderr := h.run(append([]string{"rx", "add", "12", "--granules-per-dose", "5", "--doses-per-day", "2", "--days", "7"}, test.flags...)...)
			if code != 0 || stdout != course+"\n" {
				t.Errorf("exit %d, stdout %s", code, stdout)
			}
			if got := h.requests[0].body; !strings.Contains(got, test.body) {
				t.Errorf("sent %s", got)
			}
			if (len(h.requests) == 2) != test.asks || strings.Contains(stderr, "warning") != test.warns {
				t.Errorf("%d requests, stderr %q", len(h.requests), stderr)
			}
		})
	}
}

// What a person reads after a change: the stock that is left, and what is promised to courses.
func TestStockText(t *testing.T) {
	const (
		brief  = `"id":12,"display_name":"Belladonna 30CH","remaining_granules":41,"total_granules":160`
		remedy = `{` + brief + `,"booked_granules":37}`
		course = `{"id":7,"status":"cancelled","remedy":{` + brief + `},"total_granules":70,"used_granules":23,"reminders_scheduled":14}`
	)
	tests := []struct {
		args string // split at "|"
		data string
		says []string
	}{
		{"remedies|show|12", remedy, []string{"41 of 160", "37"}},
		{"remedies|list", `[` + remedy + `]`, []string{"BOOKED", "37"}},
		{"remedies|adjust|12|--type|recount|--fraction-remaining|0.5", `{"adjustment":{"previous_granules":60,"new_granules":41},"remedy":` + remedy + `}`,
			[]string{"60 -> 41", "booked for courses 37"}},
		{"rx|add|12|--granules-per-dose|5|--doses-per-day|2|--days|7", `[` + course + `]`, []string{"Stock left: Belladonna 30CH 41 of 160", "14"}},
		{"rx|cancel|7", course, []string{"70 granules, 23 used", "41 of 160", "14"}},
		{"scans|confirm|9|--all", `{"scan":{"id":9,"status":"confirmed","unclear_count":0},"added":[{` + brief + `,"tubes":2}]}`,
			[]string{"TUBES", "Belladonna 30CH  2", "41/160"}},
		{"dose|take|7", `{"dose":{"id":52,"status":"taken"},"progress":{"taken":1,"skipped":0,"scheduled":14}}`, []string{"Dose 52 taken", "1 taken"}},
		{"dose|remove|7|52", `{"deleted":true,"progress":{"taken":0,"skipped":0,"scheduled":14}}`, []string{"Dose removed", "0 taken"}},
		{"status", `{"reminder_channels":["telegram","web_push"],"counts":{"reminders_undelivered":3}}`, []string{"telegram, web_push", "3"}},
		{"status", `{"attention":{"photos_to_read":[{"scan_id":9,"source":"telegram"}],"scans_to_review":[],
			"open_doses":[{"reminder_id":31,"prescription_id":7,"remedy":"Belladonna 30CH","member":"Anna","granules":5}],
			"expiring":[{"remedy_id":12,"display_name":"Bryonia 9CH","expires_on":"2027-01-31"}]}}`,
			[]string{"scans list --to-read", "telegram", "reminders list --open", "Belladonna 30CH  5         Anna", "Bryonia 9CH  2027-01-31"}},
		{"scans|show|9", `{"id":9,"status":"pending_review","items":[{"id":41,"remedy_name":"Belladonna"}],"would_add":[
			{"remedy_id":12,"display_name":"Belladonna 30CH","tubes":2,"granules":160,"stock_now":41,"stock_after":201},
			{"remedy_id":null,"display_name":"Bryonia 9CH","tubes":1,"granules":80,"stock_now":0,"stock_after":80}]}`,
			[]string{"Confirming would add", "Belladonna 30CH  2      160       41         201          12", "Bryonia 9CH      1      80        0          80           -"}},
		{"members|remove|3", `{"deleted":true}`, []string{"Member removed."}},
	}
	for _, test := range tests {
		h := newHarness(t, reply(200, `{"data":`+test.data+`}`))
		h.terminal = true
		code, stdout, stderr := h.run(strings.Split(test.args, "|")...)
		if code != 0 {
			t.Errorf("%s: exit %d, %s", test.args, code, stderr)
		}
		for _, part := range test.says {
			if !strings.Contains(stdout, part) {
				t.Errorf("%s does not say %q: %s", test.args, part, stdout)
			}
		}
	}
}

func TestMemberNames(t *testing.T) {
	h := newHarness(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method != "GET":
			reply(200, `{"data":[]}`)(w, r)
		case r.URL.Query().Get("page") == "2":
			reply(200, `{"data":[{"id":4,"name":"Anna"},{"id":5,"name":"Leo"},{"id":6,"name":"leo"}],"meta":{"page":2,"pages":2}}`)(w, r)
		default:
			reply(200, `{"data":[{"id":3,"name":"Annamaria"}],"meta":{"page":1,"pages":2}}`)(w, r)
		}
	})
	rx := func(member string) (int, string) {
		h.requests = nil
		code, _, stderr := h.run("rx", "add", "12", "--member", member, "--granules-per-dose", "5", "--doses-per-day", "2", "--days", "7")
		return code, stderr
	}
	if code, stderr := rx("anna"); code != 0 || !strings.Contains(h.requests[len(h.requests)-1].body, `"member_ids":[4]`) {
		t.Errorf("exit %d, %s, %+v", code, stderr, h.requests)
	}
	if code, stderr := rx("Ann"); code != exitNotFound || !strings.Contains(stderr, "Annamaria") {
		t.Errorf("part of a name: exit %d, %s", code, stderr)
	}
	if code, stderr := rx("Leo"); code != exitUsage || errorCode(t, stderr) != "ambiguous" {
		t.Errorf("two with one name: exit %d, %s", code, stderr)
	}
}

func TestAllMergesPages(t *testing.T) {
	h := newHarness(t, func(w http.ResponseWriter, r *http.Request) {
		page := r.URL.Query().Get("page")
		reply(200, `{"data":[{"id":`+page+`}],"meta":{"page":`+page+`,"per_page":1,"pages":3,"total":3}}`)(w, r)
	})
	_, stdout, stderr := h.run("remedies", "list", "--all", "--low-stock", "--per-page", "1")
	if !sameJSON(stdout, `{"data":[{"id":1},{"id":2},{"id":3}],"meta":{"page":1,"per_page":3,"pages":1,"total":3}}`) {
		t.Errorf("merged %s (%s)", stdout, stderr)
	}
	if len(h.requests) != 3 || h.requests[2].target != "/remedies?low_stock=true&page=3&per_page=1" {
		t.Errorf("requests %+v", h.requests)
	}

	h.answer = reply(200, `{"data":[],"meta":{"page":1,"per_page":200,"pages":1,"total":0}}`)
	if _, stdout, _ := h.run("remedies", "list", "--all"); !strings.Contains(stdout, `"data":[]`) {
		t.Errorf("an empty list: %s", stdout)
	}
}

func TestUsageErrors(t *testing.T) {
	tests := []struct {
		args []string
		says string
	}{
		{[]string{"remedis", "list"}, "remedium remedies"},
		{[]string{"remedies", "lst"}, "remedium remedies list"},
		{[]string{"remedies", "frobnicate"}, "add-tube"},
		{[]string{"remedies"}, "needs a command"},
		{[]string{"remedies", "list", "--lowstock"}, "--low-stock"},
		{[]string{"--jsn", "status"}, "--json"},
		{[]string{"remedies", "list", "--sort", "colour"}, "one of"},
		{[]string{"remedies", "list", "--page"}, "needs a value"},
		{[]string{"remedies", "list", "--page", "x"}, "whole number"},
		{[]string{"remedies", "list", "--all", "--page", "2"}, "exclude"},
		{[]string{"remedies", "show"}, "missing argument"},
		{[]string{"remedies", "show", "belladonna", "30ch"}, "quote"},
		{[]string{"remedies", "add", "Belladonna", "--potency", "30"}, "--scale S is required"},
		{[]string{"remedies", "edit", "12"}, "nothing to change"},
		{[]string{"remedies", "adjust", "12", "--type", "recount"}, "exactly one"},
		{[]string{"remedies", "adjust", "12", "--type", "recount", "--delta", "1", "--new-granules", "2"}, "exactly one"},
		{[]string{"rx", "edit", "7", "--reminders", "--no-reminders"}, "excludes"},
		{[]string{"rx", "show", "seven"}, "must be a number"},
		{[]string{"dose", "remove", "7"}, "missing argument"},
		{[]string{"remedies", "want", "30ch"}, "only a dilution"},
		{[]string{"scans", "confirm", "9"}, "choose one"},
		{[]string{"scans", "confirm", "9", "--all", "--only-new"}, "choose one"},
		{[]string{"scans", "image", "9", "-o", ""}, "--output"},
		{[]string{"scans", "image", "9", "--region", "0,0,0.5"}, "four numbers"},
		{[]string{"scans", "image", "9", "--region", "0,0,half,1"}, "four numbers"},
		{[]string{"scans", "image", "9", "--region", "0,0,NaN,1"}, "four numbers"},
		{[]string{"scans", "image", "9", "--rotate", "45"}, "one of"},
		{[]string{"scans", "identify", "9", "41"}, "at least one flag"},
		{[]string{"scans", "edit-item", "9", "41", "--unclear", "maybe"}, "true, false"},
		{[]string{"scans", "upload", "cli_test.go"}, "not an image"},
		{[]string{"scans", "upload", "missing.jpg"}, "cannot read"},
		{[]string{"scans", "upload", "a.jpg", "b.jpg", "--items", "cli_test.go"}, "one photo"},
		{[]string{"scans", "image", "9", "--tiles", "5x1"}, "from 1 to 4"},
		{[]string{"scans", "image", "9", "--tiles", "0x2"}, "from 1 to 4"},
		{[]string{"scans", "image", "9", "--tiles", "3"}, "like 3x2"},
		{[]string{"scans", "image", "9", "--tiles", "2x2", "--region", "0,0,1,1"}, "excludes"},
		{[]string{"scans", "image", "9", "--tiles", "2x2", "-o", "-"}, "directory"},
		{[]string{"scans", "import", "cli_test.go"}, "JSON list"},
		{[]string{"api", "TRACE", "/me"}, "method"},
		{[]string{"api", "GET", "https://evil.example/me"}, "configured server"},
		{[]string{"api", "POST", "/members", "--data", "{"}, "not valid JSON"},
	}
	for _, test := range tests {
		h := newHarness(t, reply(200, `{"data":{}}`))
		code, stdout, stderr := h.run(test.args...)
		if code != exitUsage || stdout != "" || len(h.requests) != 0 {
			t.Errorf("%v: exit %d, stdout %q, %d requests", test.args, code, stdout, len(h.requests))
		}
		if errorCode(t, stderr); !strings.Contains(stderr, test.says) {
			t.Errorf("%v: %s does not say %q", test.args, stderr, test.says)
		}
	}
}

// Of the program as it was: somebody may still have them in a script.
func TestRemovedCommands(t *testing.T) {
	photo := writeFile(t, "tray.jpg", jpeg)
	for _, args := range [][]string{
		{"ask", "how much belladonna?"}, {"choose", "confirm:1"}, {"scans", "retry", "9"},
		{"scans", "upload", photo, "--no-llm"}, {"scans", "upload", photo, "--wait"}, {"scans", "upload", photo, "--timeout", "5"},
	} {
		h := newHarness(t, reply(200, `{"data":{}}`))
		if code, stdout, stderr := h.run(args...); code != exitUsage || stdout != "" || len(h.requests) != 0 || !strings.Contains(stderr, "unknown") {
			t.Errorf("%v: exit %d, stdout %q, %d requests, %s", args, code, stdout, len(h.requests), stderr)
		}
	}
}

func TestFlagsStandAnywhere(t *testing.T) {
	h := newHarness(t, reply(200, `{"data":{}}`))
	h.run("--json", "reminders", "snooze", "--minutes", "5", "31")
	h.run("reminders", "--json", "snooze", "31", "--minutes=5")
	h.run("dictionary", "--", "--why")
	if h.requests[0].target != "/reminders/31/snooze" || h.requests[0].body != h.requests[1].body || h.requests[2].target != "/dictionary?q=--why" {
		t.Errorf("sent %+v", h.requests)
	}
}

func TestHelp(t *testing.T) {
	h := newHarness(t, nil)
	h.env = map[string]string{} // help needs neither a token nor a home
	for _, cmd := range commands() {
		code, stdout, stderr := h.run(append(strings.Fields(cmd.name), "--help")...)
		if code != 0 || !strings.Contains(stdout, "Usage: remedium "+cmd.name) || !strings.Contains(stdout, "remedium "+cmd.name) {
			t.Errorf("%s --help: exit %d, %q, %s", cmd.name, code, stdout, stderr)
		}
	}

	_, stdout, _ := h.run("help", "--json")
	var tree struct {
		Data struct {
			Commands []struct {
				Name, Usage, Summary string
				Flags                []struct{ Name string }
			}
		}
	}
	if err := json.Unmarshal([]byte(stdout), &tree); err != nil || len(tree.Data.Commands) != len(commands()) {
		t.Fatalf("help --json lists %d commands, %v", len(tree.Data.Commands), err)
	}
	for _, cmd := range tree.Data.Commands {
		if cmd.Usage == "" || cmd.Summary == "" || cmd.Flags == nil {
			t.Errorf("incomplete: %+v", cmd)
		}
	}
	if _, stdout, _ := h.run("remedies", "--help"); !strings.Contains(stdout, "remedies add-tube") || strings.Contains(stdout, "scans") {
		t.Errorf("group help: %s", stdout)
	}
	if _, stdout, _ := h.run(); !strings.Contains(stdout, "Exit codes") {
		t.Errorf("general help: %s", stdout)
	}
	if code, _, stderr := h.run("help", "shoping"); code != exitUsage || !strings.Contains(stderr, "shopping") {
		t.Errorf("help on a typo: exit %d, %s", code, stderr)
	}
}

// An example that does not parse would be copied by an agent and fail.
func TestExamplesParse(t *testing.T) {
	a := &app{terminal: true}
	for _, cmd := range commands() {
		_, line, _ := strings.Cut(cmd.example, "remedium ")
		line, _, _ = strings.Cut(line, " < ")
		c, err := a.parse(splitQuoted(line))
		if err != nil || c.cmd == nil || c.cmd.name != cmd.name {
			t.Errorf("%s: example %q: %v", cmd.name, cmd.example, err)
		}
	}
}

// The guide and the README are what agents copy commands from.
func TestDocumentsNameRealCommands(t *testing.T) {
	readme, err := os.ReadFile("README.md")
	if err != nil {
		t.Fatal(err)
	}
	flags := map[string]bool{}
	for _, f := range globalFlags {
		flags["--"+f.name] = true
	}
	for _, cmd := range commands() {
		for _, f := range cmd.allFlags() {
			flags["--"+f.name] = true
		}
	}
	for name, text := range map[string]string{"guide": guide, "README.md": string(readme)} {
		for _, flag := range regexp.MustCompile(`--[a-z][a-z-]*`).FindAllString(text, -1) {
			if !flags[flag] {
				t.Errorf("%s: there is no %s", name, flag)
			}
		}
		for _, match := range regexp.MustCompile("(?:remedium |[\"`(])((?:"+strings.Join(groups(), "|")+") [a-z-]+)").FindAllStringSubmatch(text, -1) {
			if findCommand(match[1]) == nil {
				t.Errorf("%s: there is no command %q", name, match[1])
			}
		}
	}
}

func groups() []string {
	var names []string
	for _, cmd := range commands() {
		if group, _, ok := strings.Cut(cmd.name, " "); ok && !slices.Contains(names, group) {
			names = append(names, group)
		}
	}
	return names
}

func TestGuideAsSkill(t *testing.T) {
	h := newHarness(t, nil)
	h.env = map[string]string{}
	_, plain, _ := h.run("guide")
	code, skill, _ := h.run("guide", "--skill")
	_, rest, _ := strings.Cut(skill, "---\nname: remedium\ndescription: ")
	description, text, found := strings.Cut(rest, "\n---\n")
	// A colon and a space would end the value for a YAML parser, a second line would begin another field.
	if code != 0 || !strings.HasPrefix(skill, "---\n") || !found || description == "" || strings.ContainsAny(description, "\n#") || strings.Contains(description, ": ") {
		t.Errorf("exit %d, header of %q", code, skill[:min(len(skill), 400)])
	}
	if strings.TrimSpace(text) != strings.TrimSpace(plain) {
		t.Error("the skill is not the guide")
	}
}

func splitQuoted(line string) []string {
	var words []string
	var word strings.Builder
	quote := rune(0)
	for _, r := range line + " " {
		switch {
		case quote == 0 && (r == '"' || r == '\''):
			quote = r
		case r == quote:
			quote = 0
		case r == ' ' && quote == 0:
			words = append(words, word.String())
			word.Reset()
		default:
			word.WriteRune(r)
		}
	}
	return words
}
