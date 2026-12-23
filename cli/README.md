# remedium

Command line client of the [Remedium API](../doc/api.md): the family's homeopathic remedies, prescriptions, reminders and tube scans. It is made for LLM agents working in a shell, and comfortable for people. Go standard library only; Linux and macOS.

## Install

```bash
bin/build-cli                                  # from the repository root: builds cli/bin/remedium
install -m 755 cli/bin/remedium ~/.local/bin/
```

## Log in

Create a token in the app (Settings → API access), then:

```bash
remedium login                                 # asks for the token without showing it
remedium login < token.txt                     # or reads it from stdin
remedium login --url http://localhost:3000     # another server
```

The token is checked, then stored in `~/.config/remedium/config.json` (or under `XDG_CONFIG_HOME`), readable only by you. `REMEDIUM_URL` and `REMEDIUM_TOKEN` override the file. The default server is `https://homeo.scc.im`.

The token is never accepted as an argument, never printed, never sent over plain `http://` except to this machine, and redirects are not followed.

## Commands

`REMEDY` is an id or a name such as `"belladonna 30ch"`; `MEMBER` is an id or an exact name. A complete name means only that remedy: `sulphur 30ch` is never Hepar Sulphuris. Part of a name (`bella 30ch`, `calc phos 30ch`) works when the dictionary has a single remedy it can mean, with at least three letters of each word. Anything else is refused with the similar ones and their ids. High potencies may be written as spoken: `1mk`, `10 mk`. `remedium help COMMAND` shows the flags and an example.

| Command | What it does |
|---|---|
| `login`, `logout`, `status` | the token, whom it acts as, what needs attention |
| `activity` | what happened recently |
| `family show\|set` | family name and low-stock threshold |
| `members list\|show\|add\|rename\|remove` | who takes the remedies |
| `remedies list\|show\|add\|edit\|remove` | the inventory |
| `remedies adjust\|adjustments` | correct the stock, with an audit trail |
| `remedies add-tube` | a newly bought tube |
| `remedies finish` | the last tube is empty and will not be bought again |
| `remedies want\|unwant`, `shopping` | the shopping list |
| `dictionary QUERY` | canonical spelling of a remedy name |
| `rx list\|show\|add\|edit\|cancel\|doses` | prescriptions |
| `dose take\|skip RX_ID` | record a dose |
| `dose remove RX_ID DOSE_ID` | delete a dose recorded by mistake; `rx doses` lists the ids |
| `reminders list\|take\|skip\|snooze` | today's reminders |
| `scans list\|show\|upload\|import` | photos and lists of tubes |
| `scans image SCAN_ID [-o FILE] [--region X,Y,W,H] [--rotate DEG]` | save the photo, or zoom into a part of it |
| `scans add-items\|edit-item\|remove-item` | correct a scan under review, or read a failed one yourself |
| `scans unclear`, `scans identify SCAN_ID ITEM_ID` | tubes nobody could read, and completing one |
| `scans confirm\|cancel\|retry` | merge it into the inventory, discard it, analyse it again |
| `ask TEXT`, `choose CHOICE` | the app's own LLM, for callers without one |
| `api METHOD PATH [--data JSON\|@FILE\|-]` | any other request |
| `guide`, `help`, `version` | documentation |

```bash
remedium remedies list belladonna
remedium rx add "belladonna 30ch" --member Anna --granules-per-dose 5 --doses-per-day 2 --days 7 --reminders
remedium remedies adjust "belladonna 30ch" --type spillage --delta -10
remedium scans upload tray.jpg --wait
remedium scans image 9 --region 0.5,0,0.5,0.5 --rotate 90
remedium scans identify 9 41 --potency 30 --scale CH
```

The stock leaves out the granules booked for running courses, although they are still in the tube; `remedies show` prints both. `remedies adjust --fraction-remaining 0.5` ("the tube is half full") subtracts them, `--new-granules` does not.

`rx add` with reminders warns on stderr when the token's user has neither Telegram nor web push to receive them.

Lists print one page; `--page`, `--per-page` and `--all` reach the rest. In an edit, an empty value clears the field: `--location ""`.

### Photos and unclear tubes

`scans image` saves the whole photo, reduced to 1600 px, as `scan-9.jpg`. `--region` cuts a part out of the original instead: left, top, width and height as fractions (0 to 1) of the upright photo. `--rotate` turns the result clockwise by 0, 90, 180 or 270 degrees. A part gets a file name of its own, such as `scan-9-region-0.5,0,0.5,0.5-rotate-90.jpg`; `-o` chooses another one.

A tube that cannot be read for certain is recorded as unclear and never added to the stock: `"unclear": true` and a `"note"` in the file of `add-items` or `import`, or `scans edit-item 9 41 --unclear true --note "blue cap, label torn"`. `scans unclear` lists them. When someone has read the tube, `scans identify` completes it with any of `--remedy-name`, `--potency`, `--scale`, `--brand`, `--tube-type` and `--estimated-granules`. In a confirmed scan that adds the tube to the stock at once, otherwise the confirmation does.

## For agents

Start with `remedium guide`, a page on how to work with the inventory, and `remedium help --json`, every command with its flags.

- When stdout is not a terminal, or with `--json`, stdout carries exactly the API's `{ "data", "meta" }` and stderr `{ "error": { "code", "message", "details" } }`. `guide`, `help` and `version` stay text unless `--json` is given.
- Use the direct commands. `ask` hands the sentence to the app's smaller model and is only for callers without one.
- Read photos yourself: `scans upload tray.jpg --no-llm`, look with `scans image ID` and zoom in with `--region`, then `scans add-items ID tubes.json`, `scans show ID` and `scans confirm ID --only-new`. Record what you cannot read as unclear instead of guessing.
- Repeating is safe. Every POST carries an idempotency key, and is retried up to twice with the same key after a lost connection, a timeout, a server error or a rate limit. Set `--idempotency-key` to repeat a command safely across runs. Other methods are retried only when no connection was made.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | done |
| 1 | server or network error, failed scan, or `--wait` timed out |
| 2 | wrong command, flag or argument, or an ambiguous name |
| 3 | no token, invalid token, or a read-only token used to write |
| 4 | not found |
| 5 | conflict: already exists, insufficient stock, not active, in use |
| 6 | the server refused the values |
| 7 | rate limited, or no LLM available |

## Development

```bash
cd cli && go vet ./... && go test ./...
```
