# remedium

Command line client of the [Remedium API](../doc/api.md): the family's homeopathic remedies, prescriptions, reminders and tube scans. It is made for agents working in a shell, and comfortable for people. Go standard library only; Linux and macOS.

## Install

```bash
curl -fsSL https://homeo.scc.im/cli/install.sh | sh
```

Or build it from the repository root:

```bash
bin/build-cli                                  # builds cli/bin/remedium
install -m 755 cli/bin/remedium ~/.local/bin/
```

The program never updates itself. When the server offers another version, `remedium status` says so on stderr, with the command that replaces the program where it is.

## Log in

Create a token in the app (Settings → API access), then:

```bash
remedium login                                 # asks for the token without showing it
remedium login < token.txt                     # or reads it from stdin
remedium login --url http://localhost:3000     # another server
```

The token is checked, then stored in `~/.config/remedium/config.json` (or under `XDG_CONFIG_HOME`), readable only by you. `REMEDIUM_URL` and `REMEDIUM_TOKEN` override the file. The default server is `https://homeo.scc.im`.

Any single word of printable characters is accepted as a token, because agent platforms hand out a surrogate and put the real token in on the way; the server decides whether it is valid. The token is never accepted as an argument, never printed, never sent over plain `http://` except to this machine, and redirects are not followed.

`HTTPS_PROXY` and `NO_PROXY` are honoured, and the certificates the system trusts are trusted; on Linux `SSL_CERT_FILE` names others.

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
| `scans list\|show` | photos and lists of tubes; `--to-read` lists the photos nobody has read yet |
| `scans upload PHOTO... [--items FILE]`, `scans import FILE` | store photos, or a list of tubes without one |
| `scans image SCAN_ID [-o PATH] [--region X,Y,W,H \| --tiles CxR] [--rotate DEG]` | save the photo, one part of it, or all parts enlarged |
| `scans add-items\|edit-item\|remove-item` | list and correct the tubes of a scan under review |
| `scans unclear`, `scans identify SCAN_ID ITEM_ID` | tubes nobody could read, and completing one |
| `scans confirm\|cancel` | merge it into the inventory, or discard it |
| `api METHOD PATH [--data JSON\|@FILE\|-]` | any other request |
| `guide [--skill]`, `help`, `version` | documentation |

```bash
remedium remedies list belladonna
remedium rx add "belladonna 30ch" --member Anna --granules-per-dose 5 --doses-per-day 2 --days 7 --reminders
remedium remedies adjust "belladonna 30ch" --type spillage --delta -10
remedium scans upload tray.jpg
remedium scans image 9 --tiles 3x2 -o parts
remedium scans add-items 9 tubes.json
remedium scans confirm 9 --only-new
remedium scans identify 9 41 --potency 30 --scale CH
```

The stock leaves out the granules booked for running courses, although they are still in the tube; `remedies show` prints both. `remedies adjust --fraction-remaining 0.5` ("the tube is half full") subtracts them, `--new-granules` does not.

`rx add` with reminders warns on stderr when the token's user has neither Telegram nor web push to receive them.

Lists print one page; `--page`, `--per-page` and `--all` reach the rest. In an edit, an empty value clears the field: `--location ""`.

### Photos and unclear tubes

`scans upload` stores each photo as a scan. One photo prints its scan, several print one list of scans, each with the `files` it came from; the same photo under two names is stored once. All files are checked before the first is sent. If one is refused on the way the command stops, and the error names the stored ones with their scan ids (`details.stored`), the one that failed and those not sent. With `--idempotency-key` a photo is recognized by its content, not by its name: repeating the command, or sending only the missing photos with the same key, stores none twice. `--items` sends the tubes along with a single photo.

`scans image` saves the whole photo, reduced to 1600 px, as `scan-9.jpg`. `--region` cuts a part out of the original instead: left, top, width and height as fractions (0 to 1) of the upright photo. `--tiles 3x2` saves the whole photo in 3 columns and 2 rows (up to 4x4) of enlarged parts, each overlapping its neighbours by about 10%, as `scan-9-3x2-col1-row1.jpg` and so on, and prints file, column, row and region of each. `--rotate` turns the result, or each part, clockwise by 0, 90, 180 or 270 degrees. `-o` chooses the file, or the directory of the tiles.

While a scan is under review, `scans show` and the answer to `scans add-items` end with what confirming it would do: for each remedy the tubes, the granules, and the stock now and after (`would_add`). `--only-new` adds only the remedies that are not in the inventory yet, `--all` adds to the others too.

A tube that cannot be read for certain is recorded as unclear and never added to the stock: `"unclear": true` and a `"note"` in the file of `add-items` or `import`, or `scans edit-item 9 41 --unclear true --note "blue cap, label torn"`. `scans unclear` lists them. When someone has read the tube, `scans identify` completes it with any of `--remedy-name`, `--potency`, `--scale`, `--brand`, `--tube-type` and `--estimated-granules`. In a confirmed scan that adds the tube to the stock at once, otherwise the confirmation does.

## For agents

Start with `remedium guide`, a page on how to work with the inventory, and `remedium help --json`, every command with its flags.

- `remedium guide --skill > SKILL.md` prints the guide as a skill, for agent systems that install them.
- One `remedium status` tells what needs attention: photos to read, scans to review, unclear tubes, open doses, what to buy and what expires.
- When stdout is not a terminal, or with `--json`, stdout carries exactly the API's `{ "data", "meta" }` and stderr `{ "error": { "code", "message", "details" } }`. `guide`, `help` and `version` stay text unless `--json` is given.
- Reading photos is the agent's part: `scans upload tray.jpg`, look with `scans image ID` and `--tiles`, then `scans add-items ID tubes.json`, whose answer tells what confirming would do to the stock. Record what you cannot read as unclear instead of guessing, and confirm only after the person has seen the stock now and after.
- Repeating is safe. Every POST carries an idempotency key, and is retried up to twice with the same key after a lost connection, a timeout, a server error or a rate limit. Set `--idempotency-key` to repeat a command safely across runs. Other methods are retried only when no connection was made.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | done |
| 1 | server or network error |
| 2 | wrong command, flag or argument, or an ambiguous name |
| 3 | no token, invalid token, or a read-only token used to write |
| 4 | not found |
| 5 | conflict: already exists, insufficient stock, not active, in use |
| 6 | the server refused the values |
| 7 | rate limited: wait a minute (120 requests a minute per token); for photos up to an hour (60 photos an hour) |

## Development

```bash
cd cli && go vet ./... && go test ./...
```
