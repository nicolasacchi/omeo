package main

import (
	"fmt"
	"io"
	"net/url"
	"strings"
)

// commands is the whole program, in the order help shows it.
func commands() []*command {
	return []*command{
		{
			name: "login", local: true,
			summary: "store the API token on this machine",
			notes:   "Reads the token from stdin or from a hidden prompt, never from an argument, and checks it before storing it. Create one in the app: Settings, API access.",
			example: "remedium login < token.txt",
			flags:   []flagDef{{name: "url", value: "URL", usage: "server address (default " + defaultURL + ")"}},
			run:     login,
		},
		{
			name: "logout", local: true,
			summary: "delete the stored token (it stays valid until revoked in the app)",
			example: "remedium logout",
			run:     logout,
		},
		{
			name:    "status",
			summary: "who the token acts as, and what needs attention",
			example: "remedium status",
			run:     status,
		},
		{
			name:    "activity",
			summary: "what happened recently in the family, newest first",
			example: "remedium activity --limit 20",
			flags:   []flagDef{{name: "limit", value: "N", kind: kindInt, field: "limit", usage: "how many entries (default 50, max 200)"}},
			run: func(c *call) error {
				return c.get(withQuery("/activity", c.query()), listView("Nothing happened yet.",
					"WHEN", "at", "KIND", "kind", "RECORD", "{record.type} {record.id}", "VIA", "via", "DESCRIPTION", "description"))
			},
		},
		{
			name:    "family show",
			summary: "the family and its low-stock threshold",
			example: "remedium family show",
			run:     func(c *call) error { return c.get("/family", familyView) },
		},
		{
			name:    "family set",
			summary: "change the family's name or low-stock threshold",
			example: "remedium family set --low-stock-threshold-percent 25",
			flags: []flagDef{
				{name: "name", value: "NAME", field: "name", usage: "family name"},
				{name: "low-stock-threshold-percent", value: "N", kind: kindInt, field: "low_stock_threshold_percent", usage: "below this share of its capacity a remedy is low"},
			},
			run: func(c *call) error {
				body, err := c.changes()
				if err != nil {
					return err
				}
				return c.send("PATCH", "/family", body, familyView)
			},
		},
		{
			name: "members list", paged: true,
			summary: "the family members remedies are prescribed to",
			example: "remedium members list",
			run: func(c *call) error {
				return c.list("/members", c.query(), listView("No members yet.",
					"ID", "id", "NAME", "name", "ACTIVE RX", "active_prescriptions"))
			},
		},
		{
			name: "members show", args: "MEMBER", min: 1, max: 1,
			summary: "one member",
			example: "remedium members show Anna",
			run:     withMember(func(c *call, id int) error { return c.get(path("/members/%d", id), memberView) }),
		},
		{
			name: "members add", args: "NAME", min: 1, max: 1, post: true,
			summary: "add a member",
			example: "remedium members add Anna",
			run: func(c *call) error {
				return c.send("POST", "/members", map[string]any{"name": c.args[0]}, memberView)
			},
		},
		{
			name: "members rename", args: "MEMBER NEW_NAME", min: 2, max: 2,
			summary: "rename a member",
			example: `remedium members rename Anna "Anna Maria"`,
			run: withMember(func(c *call, id int) error {
				return c.send("PATCH", path("/members/%d", id), map[string]any{"name": c.args[1]}, memberView)
			}),
		},
		{
			name: "members remove", args: "MEMBER", min: 1, max: 1,
			summary: "remove a member; their prescriptions stay, without a member",
			example: "remedium members remove Anna",
			run: withMember(func(c *call, id int) error {
				return c.send("DELETE", path("/members/%d", id), nil, lineView("Member removed."))
			}),
		},
		{
			name: "remedies list", args: "[WORDS]", max: -1, paged: true,
			summary: "the inventory, filtered by words and flags",
			example: "remedium remedies list belladonna --low-stock",
			flags: []flagDef{
				{name: "name", value: "NAME", field: "name", usage: "exact name; abbreviations and known variants work too"},
				{name: "potency", value: "P", field: "potency", usage: "exact potency, e.g. 30"},
				{name: "scale", value: "S", field: "scale", usage: "exact scale: CH, K, LM, DH, D or X"},
				{name: "location", value: "PLACE", field: "location", usage: "exact place"},
				{name: "low-stock", kind: kindBool, field: "low_stock", usage: "only those running low"},
				{name: "to-restock", kind: kindBool, field: "to_restock", usage: "only those running low or on the shopping list"},
				{name: "expiring-days", value: "N", kind: kindInt, field: "expiring_days", usage: "only those that expire within N days, or already did"},
				{name: "sort", value: "ORDER", field: "sort", choices: []string{"name", "fill", "recent"}, usage: "name (default), fill or recent"},
			},
			run: func(c *call) error {
				q := c.query()
				if len(c.args) > 0 {
					q.Set("q", strings.Join(c.args, " "))
				}
				return c.list("/remedies", q, listView("No remedy found.",
					"ID", "id", "REMEDY", "display_name", "GRANULES", "{remaining_granules}/{total_granules}", "BOOKED", "booked_granules", "FILL", "{fill_percent}%",
					"LOW", "low_stock", "EXPIRES", "expires_on", "LOCATION", "location"))
			},
		},
		{
			name: "remedies show", args: "REMEDY", min: 1, max: 1,
			summary: "one remedy, by id or name",
			example: `remedium remedies show "belladonna 30ch"`,
			run:     withRemedy(func(c *call, id int) error { return c.get(path("/remedies/%d", id), remedyView) }),
		},
		{
			name: "remedies add", args: "NAME", min: 1, max: 1, post: true,
			summary: "add a remedy the inventory does not have yet",
			notes:   "The server normalizes the name. If the remedy exists the answer is already_exists with its id: use `remedies add-tube` on that one.",
			example: "remedium remedies add Belladonna --potency 30 --scale CH --total-granules 80 --brand Boiron",
			flags:   remedyFlags(true),
			run: func(c *call) error {
				body := c.fields()
				body["name"] = c.args[0]
				return c.send("POST", "/remedies", body, remedyView)
			},
		},
		{
			name: "remedies edit", args: "REMEDY", min: 1, max: 1,
			summary: "correct a remedy's data; an empty value clears a field",
			notes:   "To change the stock use `remedies adjust`: it leaves an audit trail.",
			example: `remedium remedies edit 12 --location "Kitchen drawer" --expires-on 2027-06-30`,
			flags:   append([]flagDef{{name: "name", value: "NAME", field: "name", usage: "new name"}}, remedyFlags(false)...),
			run: func(c *call) error {
				body, err := c.changes()
				if err != nil {
					return err
				}
				return withRemedy(func(c *call, id int) error {
					return c.send("PATCH", path("/remedies/%d", id), body, remedyView)
				})(c)
			},
		},
		{
			name: "remedies remove", args: "REMEDY", min: 1, max: 1,
			summary: "delete a remedy without prescriptions or adjustments; cannot be undone",
			notes:   "For one with a history whose last tube is empty: `remedies finish`.",
			example: "remedium remedies remove 12",
			run: withRemedy(func(c *call, id int) error {
				return c.send("DELETE", path("/remedies/%d", id), nil, lineView("Remedy removed."))
			}),
		},
		{
			name: "remedies adjust", args: "REMEDY", min: 1, max: 1, post: true,
			summary: "correct the stock: spilled, lost, damaged or recounted granules",
			notes:   "Give exactly one of --new-granules, --delta and --fraction-remaining. The stock leaves out the granules booked for running courses (`remedies show`), although they are still in the tube: --fraction-remaining subtracts them for you, from a count you must subtract them yourself.",
			example: `remedium remedies adjust "belladonna 30ch" --type spillage --delta -10 --reason "dropped the tube"`,
			flags: []flagDef{
				{name: "type", value: "TYPE", field: "type", required: true, choices: []string{"spillage", "lost_tube", "recount", "damage", "other"}, usage: "spillage, lost_tube, recount, damage or other"},
				{name: "new-granules", value: "N", kind: kindInt, field: "new_granules", usage: "the stock is now N, without the booked granules"},
				{name: "delta", value: "N", kind: kindInt, field: "delta", usage: "add N granules, or take them off when negative"},
				{name: "fraction-remaining", value: "F", kind: kindNumber, field: "fraction_remaining", usage: "the tube is still this full, 0 to 1; booked granules are subtracted"},
				{name: "reason", value: "TEXT", field: "reason", usage: "note for the audit trail"},
			},
			run: adjust,
		},
		{
			name: "remedies adjustments", args: "REMEDY", min: 1, max: 1, paged: true,
			summary: "the stock corrections of a remedy, newest first",
			example: "remedium remedies adjustments 12",
			run: withRemedy(func(c *call, id int) error {
				return c.list(path("/remedies/%d/adjustments", id), c.query(), listView("No adjustments.",
					"ID", "id", "WHEN", "created_at", "TYPE", "type", "FROM", "previous_granules", "TO", "new_granules", "DELTA", "delta", "BY", "user", "VIA", "via", "REASON", "reason"))
			}),
		},
		{
			name: "remedies add-tube", args: "REMEDY", min: 1, max: 1, post: true,
			summary: "record a newly bought tube: the stock grows; old empty tubes leave the capacity",
			notes:   "To undo it take the granules off with `remedies adjust`, then set the capacity it had before, total_granules in `remedies show`, with `remedies edit --total-granules`.",
			example: `remedium remedies add-tube "belladonna 30ch" --granules 80`,
			flags: []flagDef{
				{name: "granules", value: "N", kind: kindInt, field: "granules", usage: "granules per tube (default: what the brand usually holds)"},
				{name: "tubes", value: "N", kind: kindInt, field: "tubes", usage: "how many tubes (default 1)"},
			},
			run: withRemedy(func(c *call, id int) error {
				return c.send("POST", path("/remedies/%d/tubes", id), c.fields(), stockView)
			}),
		},
		{
			name: "remedies finish", args: "REMEDY", min: 1, max: 1, post: true,
			summary: "the last tube is empty and won't be bought again; the history stays",
			notes:   "Stock and capacity become 0 and the remedy leaves the shopping list. If it will be bought again set the stock to 0 with `remedies adjust` instead: it stays on the shopping list. In both cases `rx cancel` a running course first; until then this command is refused (in_use, with prescription_ids).",
			example: `remedium remedies finish "belladonna 30ch"`,
			run: withRemedy(func(c *call, id int) error {
				return c.send("POST", path("/remedies/%d/finish", id), nil,
					lineView("{display_name} (id {id}) is finished: {remaining_granules} granules left, off the shopping list, history kept."))
			}),
		},
		{
			name: "remedies want", args: "REMEDY", min: 1, max: 1,
			summary: "put a remedy on the shopping list",
			example: `remedium remedies want "nux vomica 200k"`,
			run: withRemedy(func(c *call, id int) error {
				return c.send("PUT", path("/remedies/%d/restock", id), nil, lineView("{display_name} is on the shopping list."))
			}),
		},
		{
			name: "remedies unwant", args: "REMEDY", min: 1, max: 1,
			summary: "take the request off the shopping list; low stock still shows there",
			example: `remedium remedies unwant "nux vomica 200k"`,
			run: withRemedy(func(c *call, id int) error {
				return c.send("DELETE", path("/remedies/%d/restock", id), nil, lineView("{display_name} is no longer requested."))
			}),
		},
		{
			name: "shopping", paged: true,
			summary: "what to buy: remedies running low or requested",
			example: "remedium shopping --all",
			run: func(c *call) error {
				return c.list("/shopping-list", c.query(), listView("Nothing to buy.",
					"ID", "id", "REMEDY", "display_name", "GRANULES", "{remaining_granules}/{total_granules}", "WHY", "reasons", "SUGGESTED", "suggested_granules"))
			},
		},
		{
			name: "dictionary", args: "QUERY", min: 1, max: -1,
			summary: "find the canonical spelling of a remedy name",
			example: "remedium dictionary bell",
			run: func(c *call) error {
				return c.get(withQuery("/dictionary", url.Values{"q": {strings.Join(c.args, " ")}}), listView("No such name.", "NAME", "name", "EXACT", "exact"))
			},
		},
		{
			name: "rx list", paged: true,
			summary: "prescriptions, newest first",
			example: "remedium rx list --status active --member Anna",
			flags: []flagDef{
				{name: "status", value: "STATUS", field: "status", choices: []string{"active", "completed", "cancelled"}, usage: "active, completed or cancelled"},
				{name: "member", value: "MEMBER", usage: "of this member, by id or name"},
				{name: "remedy", value: "REMEDY", usage: "of this remedy, by id or name"},
			},
			run: rxList,
		},
		{
			name: "rx show", args: "RX_ID", min: 1, max: 1,
			summary: "one prescription with its progress and reminders",
			example: "remedium rx show 7",
			run: withID("the prescription id", func(c *call, id int) error {
				return c.get(path("/prescriptions/%d", id), views(rxView, section("reminders", reminderList)))
			}),
		},
		{
			name: "rx add", args: "REMEDY", min: 1, max: 1, post: true,
			summary: "prescribe a remedy; the whole course leaves the stock at once",
			example: `remedium rx add "belladonna 30ch" --member Anna --granules-per-dose 5 --doses-per-day 2 --days 7 --reminders`,
			flags: append([]flagDef{
				{name: "member", value: "MEMBER", repeat: true, usage: "who takes it, by id or name; repeat for one prescription each"},
			}, rxFlags(true)...),
			run: rxAdd,
		},
		{
			name: "rx edit", args: "RX_ID", min: 1, max: 1,
			summary: "change an active prescription; the stock is reconciled",
			example: "remedium rx edit 7 --days 10 --reminder-time 08:00 --reminder-time 20:00",
			flags: append(append([]flagDef{
				{name: "remedy", value: "REMEDY", usage: "another remedy, by id or name"},
				{name: "member", value: "MEMBER", usage: "another member, by id or name; empty for nobody"},
			}, rxFlags(false)...), flagDef{name: "no-reminders", kind: kindBool, usage: "turn reminders off"}),
			run: rxEdit,
		},
		{
			name: "rx cancel", args: "RX_ID", min: 1, max: 1, post: true,
			summary: "cancel a prescription; unused granules return to the stock",
			example: "remedium rx cancel 7",
			run: withID("the prescription id", func(c *call, id int) error {
				return c.send("POST", path("/prescriptions/%d/cancel", id), nil, rxView)
			}),
		},
		{
			name: "rx doses", args: "RX_ID", min: 1, max: 1, paged: true,
			summary: "the doses recorded for a prescription",
			example: "remedium rx doses 7",
			run: withID("the prescription id", func(c *call, id int) error {
				return c.list(path("/prescriptions/%d/doses", id), c.query(), listView("No doses recorded.",
					"ID", "id", "WHEN", "recorded_at", "STATUS", "status", "SOURCE", "source", "REMINDER", "reminder_id", "BY", "user", "VIA", "via"))
			}),
		},
		doseCommand("take", "taken"),
		doseCommand("skip", "skipped"),
		{
			name: "dose remove", args: "RX_ID DOSE_ID", min: 2, max: 2,
			summary: "delete a dose recorded by mistake; a reminder it answered is open again",
			notes:   "`rx doses RX_ID` lists the doses with their ids.",
			example: "remedium dose remove 7 52",
			run: withID("the prescription id", func(c *call, id int) error {
				dose, err := c.id(1, "the dose id")
				if err != nil {
					return err
				}
				return c.send("DELETE", path("/prescriptions/%d/doses/%d", id, dose), nil, lineView("Dose removed. "+progressLine))
			}),
		},
		{
			name: "reminders list", paged: true,
			summary: "the reminders of a day (default today)",
			example: "remedium reminders list --open",
			flags: []flagDef{
				{name: "date", value: "YYYY-MM-DD", field: "date", usage: "another day"},
				{name: "open", kind: kindBool, field: "open", usage: "only those without an outcome"},
			},
			run: func(c *call) error { return c.list("/reminders", c.query(), reminderList) },
		},
		reminderCommand("take", "taken"),
		reminderCommand("skip", "skipped"),
		{
			name: "reminders snooze", args: "REMINDER_ID", min: 1, max: 1, post: true,
			summary: "remind again later",
			example: "remedium reminders snooze 31 --minutes 45",
			flags:   []flagDef{{name: "minutes", value: "N", kind: kindInt, field: "minutes", usage: "1 to 720 (default 30)"}},
			run: withID("the reminder id", func(c *call, id int) error {
				return c.send("POST", path("/reminders/%d/snooze", id), c.fields(), reminderView)
			}),
		},
		{
			name: "scans list", paged: true,
			summary: "photos and lists of tubes, newest first",
			notes:   "A processing scan waits for its photo from Telegram; for a failed one the photo never arrived.",
			example: "remedium scans list --to-read",
			flags: []flagDef{
				{name: "status", value: "STATUS", field: "status", usage: "processing, pending_review, confirmed, cancelled or failed",
					choices: []string{"processing", "pending_review", "confirmed", "cancelled", "failed"}},
				{name: "to-read", kind: kindBool, field: "to_read", usage: "only photos whose tubes nobody has listed yet"},
			},
			run: func(c *call) error { return c.list("/scans", c.query(), scanList) },
		},
		{
			name: "scans show", args: "SCAN_ID", min: 1, max: 1,
			summary: "one scan with its items, and what confirming it would add to the stock",
			notes:   "`known` items are already in the inventory. While the scan is under review `would_add` has, for each remedy, the stock now and after confirming.",
			example: "remedium scans show 9",
			run:     withScan(func(c *call, id int) error { return c.get(path("/scans/%d", id), scanView) }),
		},
		{
			name: "scans unclear", paged: true,
			summary: "tubes nobody could read for certain, newest scan first; they are not in the stock",
			notes:   "Ask someone to read the tube, then complete it with `scans identify`.",
			example: "remedium scans unclear --all",
			run: func(c *call) error {
				return c.list("/unclear-tubes", c.query(), listView("No unclear tubes.",
					"SCAN", "scan.id", "ITEM", "id", "REMEDY", "remedy_name", "POTENCY", "potency", "SCALE", "scale", "BRAND", "brand",
					"PHOTO", "scan.has_image", "NOTE", "note"))
			},
		},
		{
			name: "scans image", args: "SCAN_ID", min: 1, max: 1,
			summary: "save the photo of a scan as JPEG, whole or zoomed into a part",
			notes:   "The whole photo is reduced to 1600 px; parts are cut from the original, so small labels become readable. --tiles saves the whole photo in overlapping parts, one file each, and lists them.",
			example: "remedium scans image 9 --tiles 3x2 -o parts",
			flags: []flagDef{
				{name: "output", value: "PATH", usage: "the file to write, - for stdout; with --tiles the directory (short: -o; by default a name in the current directory that tells the scan and the part)"},
				{name: "region", value: "X,Y,W,H", usage: "only this part: left, top, width and height as fractions (0 to 1) of the upright photo"},
				{name: "tiles", value: "CxR", usage: "all parts of a grid of C columns and R rows, up to 4x4; neighbours overlap by about 10%"},
				{name: "rotate", value: "DEG", field: "rotate", choices: []string{"0", "90", "180", "270"}, usage: "turn the picture clockwise, each part after cutting: 0, 90, 180 or 270"},
			},
			run: withScan(scanImage),
		},
		{
			name: "scans upload", args: "PHOTO...", min: 1, max: -1, post: true,
			summary: "store photos of trays of tubes, one scan each",
			notes:   "Look at the photo with `scans image`, then list its tubes with `scans add-items`; or give the list at once with --items. Several photos answer with one list of scans, each with its `files`; the same photo under two names is stored once. If one fails the command stops, and the error says which are stored. With --idempotency-key each photo is recognized by its content, so the same key may be used again with only the missing photos.",
			example: "remedium scans upload tray.jpg",
			flags:   []flagDef{{name: "items", value: "FILE", usage: "JSON list of the tubes on the photo, - for stdin; for a single photo"}},
			run:     scanUpload,
		},
		{
			name: "scans import", args: "FILE", min: 1, max: 1, post: true,
			summary: "create a scan from a JSON list of tubes, without a photo (- for stdin)",
			notes:   itemsNote,
			example: `echo '[{"remedy_name":"Belladonna","potency":"30","scale":"CH"}]' | remedium scans import -`,
			run: func(c *call) error {
				items, err := c.readItems(c.args[0])
				if err != nil {
					return err
				}
				return c.send("POST", "/scans", items, scanView)
			},
		},
		{
			name: "scans add-items", args: "SCAN_ID FILE", min: 2, max: 2, post: true,
			summary: "append tubes to a scan under review, from a JSON list (- for stdin)",
			notes:   itemsNote + " It appends: a tube the scan already has would count twice, see `scans show`. A confirmed scan still takes unclear tubes.",
			example: "remedium scans add-items 9 tubes.json",
			run: withScan(func(c *call, id int) error {
				items, err := c.readItems(c.args[1])
				if err != nil {
					return err
				}
				return c.send("POST", path("/scans/%d/items", id), items, scanView)
			}),
		},
		{
			name: "scans edit-item", args: "SCAN_ID ITEM_ID", min: 2, max: 2,
			summary: "correct one tube of a scan under review",
			example: "remedium scans edit-item 9 41 --potency 200 --scale K",
			flags: append(tubeFlags(),
				flagDef{name: "confidence", value: "F", kind: kindNumber, field: "confidence", usage: "0 to 1"},
				flagDef{name: "unclear", value: "true|false", kind: kindTrueFalse, field: "unclear", choices: []string{"true", "false"}, usage: "true: cannot be read for certain, so it is not added to the stock"},
				flagDef{name: "note", value: "TEXT", field: "note", usage: "what is visible and why it cannot be read, at most 200 characters"},
			),
			run: withScanItem(func(c *call, itemPath string) error {
				body, err := c.changes()
				if err != nil {
					return err
				}
				return c.send("PATCH", itemPath, body, scanView)
			}),
		},
		{
			name: "scans identify", args: "SCAN_ID ITEM_ID", min: 2, max: 2, post: true,
			summary: "complete an unclear tube after someone read it",
			notes:   "Give what was missing or wrong. If the scan is confirmed the tube is added to the stock now, also to a remedy already there; otherwise when the scan is confirmed. A tube that was already counted: `scans remove-item`.",
			example: "remedium scans identify 9 41 --potency 30 --scale CH",
			flags:   tubeFlags(),
			run: withScanItem(func(c *call, itemPath string) error {
				body, err := c.changes()
				if err != nil {
					return err
				}
				return c.send("POST", itemPath+"/identify", body, identifiedTube)
			}),
		},
		{
			name: "scans remove-item", args: "SCAN_ID ITEM_ID", min: 2, max: 2,
			summary: "drop one tube from a scan under review, or an unclear one from a confirmed scan",
			example: "remedium scans remove-item 9 41",
			run:     withScanItem(func(c *call, itemPath string) error { return c.send("DELETE", itemPath, nil, scanView) }),
		},
		{
			name: "scans confirm", args: "SCAN_ID", min: 1, max: 1, post: true,
			summary: "merge a scan into the inventory: this adds granules",
			notes:   "One of --only-new and --all is mandatory; `scans show` tells what each would do to the stock. Confirming a second photo of the same tray with --all doubles its stock. Unclear tubes are not added: they wait in `scans unclear`.",
			example: "remedium scans confirm 9 --only-new",
			flags: []flagDef{
				{name: "only-new", kind: kindBool, usage: "add only remedies the inventory does not have yet"},
				{name: "all", kind: kindBool, usage: "add every clear tube, also to remedies already in stock"},
			},
			run: withScan(scanConfirm),
		},
		{
			name: "scans cancel", args: "SCAN_ID", min: 1, max: 1, post: true,
			summary: "discard a scan",
			example: "remedium scans cancel 9",
			run: withScan(func(c *call, id int) error {
				return c.send("POST", path("/scans/%d/cancel", id), nil, scanView)
			}),
		},
		{
			name: "api", args: "METHOD PATH", min: 2, max: 2, post: true,
			summary: "send any request to the API and print the answer as it is",
			example: `remedium api POST /remedies/12/tubes --data '{"granules":80}'`,
			flags:   []flagDef{{name: "data", value: "JSON", usage: "request body: JSON, @FILE, or - for stdin"}},
			run:     rawAPI,
		},
		{
			name: "guide", local: true,
			summary: "how an agent should work with this program",
			example: "remedium guide",
			flags:   []flagDef{{name: "skill", kind: kindBool, usage: "print it as a SKILL.md, for agent systems that install skills"}},
			run: func(c *call) error {
				text := guide
				if c.bool("skill") {
					text = skillHeader + guide
				}
				return c.document(text, map[string]any{"guide": text})
			},
		},
		{
			name: "version", local: true,
			summary: "print the version",
			example: "remedium version",
			run:     func(c *call) error { return c.document(version, map[string]any{"version": version}) },
		},
		{
			name: "help", args: "[COMMAND]", max: 2, local: true,
			summary: "help on a command; with --json the whole command tree",
			example: "remedium help scans upload",
			run:     func(c *call) error { return c.help() },
		},
	}
}

const itemsNote = `The file is a list of { "remedy_name", "potency", "scale", "brand"?, "tube_type"?, "estimated_granules"?, "confidence"?, "unclear"?, "note"? }, at most 100; if one is invalid none is stored. A tube that cannot be read for certain has "unclear": true and a "note" on what is visible; it may lack potency and scale, and its name is what is readable, or "?".`

func tubeFlags() []flagDef {
	return []flagDef{
		{name: "remedy-name", value: "NAME", field: "remedy_name", usage: "remedy name"},
		{name: "potency", value: "P", field: "potency", usage: "potency, e.g. 30"},
		{name: "scale", value: "S", field: "scale", usage: "CH, K, LM, DH, D or X"},
		{name: "brand", value: "BRAND", field: "brand", usage: "brand"},
		{name: "tube-type", value: "TYPE", field: "tube_type", usage: "granules or globuli"},
		{name: "estimated-granules", value: "N", kind: kindInt, field: "estimated_granules", usage: "granules in the tube"},
	}
}

func remedyFlags(adding bool) []flagDef {
	return []flagDef{
		{name: "potency", value: "P", field: "potency", required: adding, usage: "potency, e.g. 30"},
		{name: "scale", value: "S", field: "scale", required: adding, usage: "CH, K, LM, DH, D or X"},
		{name: "total-granules", value: "N", kind: kindInt, field: "total_granules", required: adding, usage: "capacity: granules when full"},
		{name: "remaining-granules", value: "N", kind: kindInt, field: "remaining_granules", usage: "granules left (a new remedy is full by default)"},
		{name: "brand", value: "BRAND", field: "brands", repeat: true, usage: "brand; repeat for several"},
		{name: "location", value: "PLACE", field: "location", usage: "where it is kept"},
		{name: "expires-on", value: "YYYY-MM-DD", field: "expires_on", usage: "expiry date"},
	}
}

func rxFlags(adding bool) []flagDef {
	return []flagDef{
		{name: "granules-per-dose", value: "N", kind: kindInt, field: "granules_per_dose", required: adding, usage: "granules in one dose"},
		{name: "doses-per-day", value: "N", kind: kindInt, field: "doses_per_day", required: adding, usage: "doses a day"},
		{name: "days", value: "N", kind: kindInt, field: "days", required: adding, usage: "length of the course"},
		{name: "reminder-time", value: "HH:MM", field: "reminder_times", repeat: true, usage: "remind at this time; repeat for several"},
		{name: "reminders", kind: kindBool, field: "reminders", usage: "remind at sensible times"},
	}
}

const progressLine = "Progress: {progress.taken} taken, {progress.skipped} skipped of {progress.scheduled}."

func doseCommand(verb, status string) *command {
	return &command{
		name: "dose " + verb, args: "RX_ID", min: 1, max: 1, post: true,
		summary: "record a dose of a prescription as " + status,
		notes:   "Without --reminder it answers today's latest open reminder, if there is one. The stock does not change: the course was deducted when prescribed.",
		example: "remedium dose " + verb + " 7",
		flags:   []flagDef{{name: "reminder", value: "ID", kind: kindInt, field: "reminder_id", usage: "the reminder this dose answers"}},
		run: withID("the prescription id", func(c *call, id int) error {
			body := c.fields()
			body["status"] = status
			return c.send("POST", path("/prescriptions/%d/doses", id), body,
				lineView("Dose {dose.id} {dose.status}. "+progressLine))
		}),
	}
}

func reminderCommand(verb, status string) *command {
	return &command{
		name: "reminders " + verb, args: "REMINDER_ID", min: 1, max: 1, post: true,
		summary: "answer a reminder: dose " + status + "; answering again corrects it",
		example: "remedium reminders " + verb + " 31",
		run: withID("the reminder id", func(c *call, id int) error {
			return c.send("POST", path("/reminders/%d/outcome", id), map[string]any{"status": status}, reminderView)
		}),
	}
}

func withID(what string, run func(*call, int) error) func(*call) error {
	return func(c *call) error {
		id, err := c.id(0, what)
		if err != nil {
			return err
		}
		return run(c, id)
	}
}

func withScan(run func(*call, int) error) func(*call) error { return withID("the scan id", run) }

func withScanItem(run func(c *call, itemPath string) error) func(*call) error {
	return withScan(func(c *call, scan int) error {
		item, err := c.id(1, "the item id")
		if err != nil {
			return err
		}
		return run(c, path("/scans/%d/items/%d", scan, item))
	})
}

func withRemedy(run func(*call, int) error) func(*call) error {
	return func(c *call) error {
		id, err := c.remedyID(c.args[0])
		if err != nil {
			return err
		}
		return run(c, id)
	}
}

func withMember(run func(*call, int) error) func(*call) error {
	return func(c *call) error {
		id, err := c.memberID(c.args[0])
		if err != nil {
			return err
		}
		return run(c, id)
	}
}

var (
	statusView = views(
		detailView(
			"User", "user.email", "Family", "family.name", "Token", "{token.name} ({token.access})",
			"Remedies", "counts.remedies", "Low stock", "counts.low_stock", "To restock", "counts.to_restock", "Expiring", "counts.expiring",
			"Active prescriptions", "counts.active_prescriptions", "Photos to read", "counts.photos_to_read", "Scans to review", "counts.scans_to_review",
			"Unclear tubes", "counts.unclear_tubes", "Open doses today", "counts.doses_open_today",
			"Reminders reach you by", "reminder_channels", "Reminders not delivered", "counts.reminders_undelivered"),
		attention("Photos to read", "photos_to_read", "scans list --to-read",
			"SCAN", "scan_id", "SOURCE", "source", "CREATED", "created_at"),
		attention("Scans to review", "scans_to_review", "scans list --status pending_review",
			"SCAN", "scan_id", "ITEMS", "item_count", "KNOWN", "known_count", "UNCLEAR", "unclear_count", "CREATED", "created_at"),
		attention("Unclear tubes", "unclear_tubes", "scans unclear",
			"SCAN", "scan_id", "ITEM", "item_id", "REMEDY", "remedy_name", "POTENCY", "potency", "SCALE", "scale", "BRAND", "brand", "NOTE", "note"),
		attention("Open doses today", "open_doses", "reminders list --open",
			"REMINDER", "reminder_id", "WHEN", "scheduled_at", "REMEDY", "remedy", "GRANULES", "granules", "MEMBER", "member", "RX", "prescription_id"),
		attention("To restock", "to_restock", "shopping",
			"ID", "remedy_id", "REMEDY", "display_name", "GRANULES", "remaining_granules"),
		attention("Expiring", "expiring", "remedies list --expiring-days 60",
			"ID", "remedy_id", "REMEDY", "display_name", "EXPIRES", "expires_on"))
	familyView = detailView("Family", "{name} (id {id})", "Low stock below", "{low_stock_threshold_percent}%")
	memberView = detailView("Member", "{name} (id {id})", "Active prescriptions", "active_prescriptions")
	remedyView = detailView(
		"Remedy", "{display_name} (id {id})", "Granules", "{remaining_granules} of {total_granules} ({fill_percent}%)",
		"Booked for courses", "{booked_granules} (in the tube, not in the stock)",
		"Low stock", "low_stock", "Requested", "restock_requested", "Brands", "brands", "Location", "location",
		"Expires", "expires_on", "Expired", "expired")
	stockView = lineView("{remedy.display_name} (id {remedy.id}): {adjustment.previous_granules} -> {adjustment.new_granules} granules, capacity {remedy.total_granules}, booked for courses {remedy.booked_granules}.")
	rxView    = detailView(
		"Prescription", "{id} ({status})", "Remedy", "{remedy.display_name} (id {remedy.id})", "Member", "member.name",
		"Dose", "{granules_per_dose} granules, {doses_per_day} a day, {days} days", "Course", "{total_granules} granules, {used_granules} used",
		"Stock left", "{remedy.remaining_granules} of {remedy.total_granules} granules",
		"From", "started_at", "To", "ends_at", "Reminders", "reminder_times", "Reminders scheduled", "reminders_scheduled",
		"Progress", "{progress.taken} taken, {progress.skipped} skipped of {progress.scheduled} (adherence {progress.adherence_percent}%)")
	reminderView = detailView("Reminder", "{id} at {scheduled_at}", "Remedy", "{remedy.display_name}, {granules} granules", "Member", "member.name", "Prescription", "prescription_id", "Outcome", "outcome")
	reminderList = listView("No reminders.",
		"ID", "id", "WHEN", "scheduled_at", "REMEDY", "remedy.display_name", "GRANULES", "granules", "MEMBER", "member.name", "RX", "prescription_id", "OUTCOME", "outcome")
	itemList = listView("",
		"ITEM", "id", "REMEDY", "remedy_name", "POTENCY", "{potency}{scale}", "BRAND", "brand", "GRANULES", "estimated_granules", "CONFIDENCE", "confidence", "KNOWN", "known", "UNCLEAR", "unclear", "NOTE", "note")
	scanList = listView("No scans.",
		"ID", "id", "CREATED", "created_at", "STATUS", "status", "SOURCE", "source", "PHOTO", "has_image", "ITEMS", "item_count", "KNOWN", "known_count", "UNCLEAR", "unclear_count")
	scanView = views(
		detailView("Scan", "{id} ({status})", "Source", "source", "Via", "via", "Photo", "has_image", "To read", "to_read",
			"Items", "{item_count}, {known_count} already in the inventory, {unclear_count} unclear"),
		section("items", itemList),
		section("would_add", views(
			lineView("Confirming would add:"),
			listView("", "REMEDY", "display_name", "TUBES", "tubes", "GRANULES", "granules", "STOCK NOW", "stock_now", "STOCK AFTER", "stock_after", "ID", "remedy_id"),
			lineView("Those with an id are already in the inventory: --all adds to them, --only-new leaves them out."))))
)

// attention is one list of `status`, which is cut short: the command shows all of it.
func attention(title, list, command string, columns ...string) view {
	return section("attention."+list, views(lineView(title+" (all: remedium "+command+"):"), listView("", columns...)))
}

func identifiedTube(w io.Writer, data any) {
	line := "Identified. It is not in the stock yet: that happens when scan {scan.id} is confirmed."
	if dig(data, "remedy") != nil {
		line = "Identified and added to the stock: {remedy.display_name} (id {remedy.id}), now {remedy.remaining_granules} of {remedy.total_granules} granules."
	}
	fmt.Fprintf(w, "%s\n\n", cell(data, line))
	scanView(w, dig(data, "scan"))
}

func rxLines(w io.Writer, data any) {
	listView("No prescriptions.",
		"ID", "id", "STATUS", "status", "REMEDY", "remedy.display_name", "MEMBER", "member.name",
		"DOSE", "{granules_per_dose} x {doses_per_day}/day x {days}d", "TAKEN", "{progress.taken}/{progress.scheduled}", "USED", "{used_granules}/{total_granules}",
		"REMINDERS", "reminders_scheduled", "ENDS", "ends_at")(w, data)
}

func (c *call) document(content string, data any) error {
	if c.bool("json") {
		return writeJSON(c.stdout, map[string]any{"data": data})
	}
	_, err := fmt.Fprintln(c.stdout, strings.TrimSpace(content))
	return err
}
