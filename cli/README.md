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

`REMEDY` is an id or a name such as `"belladonna 30ch"`; `MEMBER` is an id or an exact name. A name that fits several is refused with the list of ids. `remedium help COMMAND` shows the flags and an example.

| Command | What it does |
|---|---|
| `login`, `logout`, `status` | the token, whom it acts as, what needs attention |
| `activity` | what happened recently |
| `family show\|set` | family name and low-stock threshold |
| `members list\|show\|add\|rename\|remove` | who takes the remedies |
| `remedies list\|show\|add\|edit\|remove` | the inventory |
| `remedies adjust\|adjustments` | correct the stock, with an audit trail |
| `remedies add-tube` | a newly bought tube |
| `remedies want\|unwant`, `shopping` | the shopping list |
| `dictionary QUERY` | canonical spelling of a remedy name |
| `rx list\|show\|add\|edit\|cancel\|doses` | prescriptions |
| `dose take\|skip RX_ID` | record a dose |
| `reminders list\|take\|skip\|snooze` | today's reminders |
| `scans list\|show\|image\|upload\|import` | photos and lists of tubes |
| `scans add-items\|edit-item\|remove-item` | correct a scan under review |
| `scans confirm\|cancel\|retry` | merge it into the inventory, discard it, analyse it again |
| `ask TEXT`, `choose CHOICE` | the app's own LLM, for callers without one |
| `api METHOD PATH [--data JSON\|@FILE\|-]` | any other request |
| `guide`, `help`, `version` | documentation |

```bash
remedium remedies list belladonna
remedium rx add "belladonna 30ch" --member Anna --granules-per-dose 5 --doses-per-day 2 --days 7 --reminders
remedium remedies adjust "belladonna 30ch" --type spillage --delta -10
remedium scans upload tray.jpg --wait
```

Lists print one page; `--page`, `--per-page` and `--all` reach the rest. In an edit, an empty value clears the field: `--location ""`.

## For agents

Start with `remedium guide`, a page on how to work with the inventory, and `remedium help --json`, every command with its flags.

- When stdout is not a terminal, or with `--json`, stdout carries exactly the API's `{ "data", "meta" }` and stderr `{ "error": { "code", "message", "details" } }`. `guide`, `help` and `version` stay text unless `--json` is given.
- Use the direct commands. `ask` hands the sentence to the app's smaller model and is only for callers without one.
- Read photos yourself: `scans upload tray.jpg --no-llm`, then `scans add-items ID tubes.json`, `scans show ID` and `scans confirm ID --only-new`.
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
