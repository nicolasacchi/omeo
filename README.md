# Remedium

Keeps a family's homeopathic remedies: what is in stock, who takes what, when the next dose is due, and photos of the tubes. People use the web app and a Telegram bot; their own AI agent does the rest through a command line program or the JSON API.

The app holds the data, the rules and the reminders. Reading labels and understanding requests is the agent's work; without one, everything can be done by hand on the web.

## Features

- **Inventory** -- Every remedy with its fill level, search, sort, low stock alerts, where it is kept, and expiry dates. Corrections (lost, spilled, recounted) leave an audit log.
- **Shopping List** -- Remedies running low or requested; "Bought" adds the new tube to the stock.
- **Prescriptions** -- A course takes its granules out of the stock when it is created; editing or cancelling it gives back what was not used. One course can be created for several family members at once.
- **Dose Reminders** -- Telegram (with Taken / Skipped / Later buttons) and web push, with adherence per course.
- **Photos of Tubes** -- Upload them on the web, send them to the bot, or let the agent upload them. See [How photos get read](#how-photos-get-read).
- **Dashboard and Member Pages** -- Today's doses, photos to read, scans to review, expiring remedies; courses and adherence per family member.
- **API and CLI** -- An agent reads and writes everything through the `remedium` command or `/api/v1`. What it wrote carries the name of its token. See [Connecting an agent](#connecting-an-agent).
- **Remedy Dictionary** -- 500+ homeopathic remedy names with their abbreviations and spelling variants; corrects misspelled names without guessing between two remedies.
- **Multi-Tenant** -- Every family sees only its own data.
- **English and Italian**, installable as a PWA, CSV export.

## Stack

- Ruby 4.0, Rails 8.1
- SQLite (primary, queue, cache, cable)
- Solid Queue, Solid Cache, Solid Cable
- Tailwind CSS v4, Hotwire (Turbo + Stimulus)
- Devise authentication
- libvips for photos
- telegram-bot-ruby gem
- Go (standard library only) for the CLI
- Docker, behind a reverse proxy with HTTPS

## Documentation

| File | What it covers |
|------|----------------|
| [cli/README.md](cli/README.md) | The `remedium` command: install, log in, commands |
| [doc/api.md](doc/api.md) | The JSON API: authentication, every endpoint, error codes, limits |
| [CLAUDE.md](CLAUDE.md) | Architecture, conventions, testing and deployment, for developers and coding agents |
| [doc/reviews/](doc/reviews) | Past reviews, kept as history |

## How photos get read

1. A photo arrives from the web, from Telegram or through the API, and waits as "to read".
2. The person tells their agent, for example, "Read photo 12 in Remedium". The agent looks at the photo, zooms into the labels, and adds one entry per tube. What it cannot read it records as unclear instead of guessing.
3. The scan is now ready for review and shows what confirming it would do: which remedies are new, and for those already in stock the granules now and after.
4. The person confirms on the web, or tells the agent to. Confirming adds granules, so for a second photo of the same tubes add only the remedies that are new.

Unclear tubes stay on a list until somebody completes them. Without an agent, remedies are added by hand on the web.

## Connecting an agent

Settings -> API access -> "Create a handoff" gives a text to paste into the agent: how to install the command, a token of its own, and the rules that have no exceptions. The token is shown only there; "New handoff" replaces it when the text got lost.

The agent needs a shell on Linux or macOS, network access to the app's own address, and nothing else. What the handoff tells it to do:

```bash
curl -fsSL https://<your app>/cli/install.sh | sh   # into ~/.local/bin
remedium login --url https://<your app>             # asks for a token from Settings -> API access
remedium guide                                      # how an agent should work with the data
```

The script checks the download against its SHA-256; `... | REMEDIUM_BIN_DIR=/some/dir sh` installs it elsewhere. Instead of logging in, the agent can set `REMEDIUM_URL` and `REMEDIUM_TOKEN`. `https://<your app>/llms.txt` tells it the same, so its address is enough to begin.

Give every agent its own token: it can be revoked alone, and its name shows who wrote what. A read-only token is enough for questions.

```bash
remedium status                        # what needs attention
remedium remedies list --low-stock
remedium scans list --to-read
remedium scans show 12                 # with what confirming it would change
```

An agent without a shell can call the [API](doc/api.md) directly. Every `GET` is a read and changes nothing.

The app offers the CLI it was built with. In development, where there is none, build it with Go 1.27 or newer: `bin/build-cli` creates `cli/bin/remedium` for this machine, `bin/build-cli --release public/cli` what the app offers for download.

## Development Setup

```bash
# Install Ruby (the version is in .ruby-version; any version manager works)
mise install

# Install dependencies
bundle config set --local path 'vendor/bundle'
bundle install

# Set up database
bin/rails db:prepare
bin/rails db:seed

# Start dev server (Puma + Tailwind watcher)
bin/dev
```

Visit http://localhost:3000. Demo account: `demo@remedium.test` / `password123`

## Environment Variables

| Variable | Description | Default |
|----------|-------------|---------|
| `TELEGRAM_BOT_TOKEN` | Telegram bot token from @BotFather | required for bot |
| `TELEGRAM_BOT_USERNAME` | Name of the bot, linked in Settings | -- |
| `TELEGRAM_WEBHOOK_SECRET` | Secret for webhook verification | required in production |
| `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY` | Keys for web push reminders; no web push without them. Create a pair with `bin/rails runner 'k = WebPush.generate_key; puts k.public_key, k.private_key'` | -- |
| `VAPID_SUBJECT` | Contact for the push services, `mailto:` or `https:` | `mailto:support@remedium.app` |
| `SMTP_ADDRESS` | Mail server. Without it no mail is sent: share invite links by hand, and create password reset links with `bin/rails "account:reset_link[email]"` | -- |
| `SMTP_PORT`, `SMTP_AUTHENTICATION` | Mail server settings | `587`, `plain` |
| `SMTP_USERNAME`, `SMTP_PASSWORD` | Mail server login | -- |
| `MAILER_FROM` | Sender of the mails | `Remedium <noreply@homeo.scc.im>` |
| `APP_DOMAIN` | Host name of the app in production. Requests to any other host are refused | `homeo.scc.im` |
| `APP_TIME_ZONE` | Time zone of reminders and dates | `Europe/Rome` |
| `SECRET_KEY_BASE` | Rails secret | required in production |
| `RAILS_MASTER_KEY` | Master key for credentials | from `config/master.key` |
| `SOLID_QUEUE_IN_PUMA` | Run the background jobs inside Puma; any value turns it on, even `false` | `true` in the Docker image |

## Testing

`bin/ci` runs every check. Its browser tests need `npm ci` and `npx playwright install chromium` once. `bin/setup` enables the git hooks in `.githooks`: a quick style check on commit, `bin/ci` before a push (about a minute; `git push --no-verify` skips it).

```bash
bin/rails test                # Rails tests
npx playwright test           # Browser tests
(cd cli && go test ./...)     # CLI tests
```

## Docker Deployment

The app runs as the `remedium` service of a Docker Compose file, behind a Traefik reverse proxy. The image also contains the CLI for Linux and macOS (amd64 and arm64), built in a stage of its own.

```bash
# Build
cd path/to/compose-dir
docker compose build remedium

# Deploy
docker compose up -d --no-deps remedium

# Set Telegram webhook (first time or after secret change)
docker compose exec remedium bin/rails telegram:set_webhook

# View logs
docker logs remedium -f

# Rails console
docker compose exec remedium bin/rails console
```

Secrets reach the container as environment variables (see [Environment Variables](#environment-variables)); keep them out of the repository.

### Data and backup

`/rails/storage` must be a volume, or every new container starts empty. It holds all there is to back up: the primary database `production.sqlite3` and the photos, in the two-character folders. The queue, cache and cable databases next to them are expendable.

The database runs in WAL mode, so a plain `cp` can miss recent changes or be corrupt. Let SQLite make the copy, then save it together with the photos:

```bash
docker compose exec remedium sqlite3 storage/production.sqlite3 ".backup storage/backup.sqlite3"
```

## Telegram Bot

The bot does three things:

| You | The bot |
|---------|-------------|
| get a dose reminder | records Taken or Skipped, or reminds you again later |
| send a photo of tubes, or several | stores each one as a scan and gives you its number and link |
| write the name of a remedy, such as `belladonna 30ch` | answers with its stock |

It never changes the stock: that goes through the web app or your agent. `/help` explains it in the chat.

### Account Linking

1. In the app, open Settings and click "Generate Link Token"
2. In Telegram, send `/link <token>` to the bot

"Unlink Telegram" in Settings undoes it.

## Security

- Sign-up by invitation: only the first account of a new installation can be created without one
- Tenant isolation on all data queries
- API tokens are stored as digests, are read-only by default, and can be revoked in Settings
- Rate limits on the API, on photos and on the bot
- Accounts are locked for 15 minutes after 10 wrong passwords
- Telegram webhook requests need a secret
- Photos too large to decode safely are refused
