# Remedium

Multi-tenant homeopathy remedy inventory & prescription tracker with AI-powered photo scanning, a natural language Telegram bot, a JSON API with a CLI for external agents, and PWA support.

## Features

- **AI Photo Scanning** -- Upload photos of remedy tubes, on the web or in Telegram; a vision model extracts names, potencies, scales, and brands. Review and correct the result, then add everything or only the remedies you do not have yet. Failed scans can be retried.
- **Inventory** -- Grid view with fill bars (green/amber/red), search, sort, low stock alerts, where each remedy is kept, and expiry dates.
- **Shopping List** -- Remedies running low or requested; "Bought" adds the new tube to the stock.
- **Dashboard and Member Pages** -- Today's doses with Taken/Skip buttons, scans to review, expiring remedies; courses and adherence per family member.
- **Prescriptions** -- Create prescriptions that deduct granules from inventory. Server-side stock validation, max 500 granules per prescription.
- **Dose Reminders** -- Telegram (with Taken / Skipped / Later buttons) and web push.
- **AI Telegram Bot** -- Talk to it in plain Italian or English: "quanta belladonna ho?", "prescrivi arnica a Marco, 3 granuli due volte al giorno per 5 giorni, ricordamelo alle 8 e alle 20", "ho comprato un tubo di arnica 30ch", "dov'è la mia arnica?".
- **API and CLI** -- External agents read and write everything through `/api/v1` or the `remedium` command, without going through the app's own LLM. See [API and CLI](#api-and-cli).
- **Remedy Dictionary** -- 500+ homeopathic remedy names with fuzzy matching (Levenshtein distance) for OCR correction. 120+ abbreviation/spelling variant mappings.
- **Multi-Tenant** -- Families as tenants. All data scoped via `current_user.family`. No cross-family data leaks.
- **Inventory Adjustments** -- Track lost, spilled, or damaged tubes with a full audit log. Adjust stock from the web UI or via natural language in Telegram.
- **Prescription Management** -- Edit, duplicate (represcribe), and cancel prescriptions with automatic inventory reconciliation.
- **Visual Tube Display** -- SVG homeopathic tube visualization with hex-packed globules showing fill levels at a glance.
- **Icon-rich UI** -- Heroicon SVG icons across all buttons and navigation for a polished, consistent interface.
- **PWA** -- Installable on mobile/desktop with manifest and service worker.

## Stack

- Ruby 4.0, Rails 8.1
- SQLite (primary, queue, cache, cable)
- Solid Queue, Solid Cache, Solid Cable
- Tailwind CSS v4, Hotwire (Turbo + Stimulus)
- Devise authentication
- telegram-bot-ruby gem
- OpenRouter (`nvidia/nemotron-3.5-super-vl:free`) for vision and text, Proton Lumo as fallback
- Go (standard library only) for the CLI
- Faraday for API HTTP calls
- Docker, Traefik reverse proxy

## Documentation

| File | What it covers |
|------|----------------|
| [cli/README.md](cli/README.md) | The `remedium` command: install, log in, commands |
| [doc/api.md](doc/api.md) | The JSON API: authentication, every endpoint, error codes, limits |
| [CLAUDE.md](CLAUDE.md) | Architecture, conventions, testing and deployment, for developers and coding agents |
| [doc/eval-harness.md](doc/eval-harness.md) | Measuring a prompt, model or provider change |
| [doc/prompt-testing-results.md](doc/prompt-testing-results.md), [doc/reviews/](doc/reviews) | Past tests and reviews, kept as history |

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
| `LLM_PROVIDERS` | LLM providers in failover order | `openrouter,lumo` |
| `OPENROUTER_API_KEY` | OpenRouter key; the provider is skipped without it | -- |
| `LUMO_API_KEY` | Proton Lumo key; the provider is skipped without it | -- |
| `OPENROUTER_TEXT_MODEL`, `OPENROUTER_VISION_MODEL` | Model overrides | `nvidia/nemotron-3.5-super-vl:free` |
| `LUMO_TEXT_MODEL`, `LUMO_VISION_MODEL` | Model overrides | `lumo-max` |
| `TELEGRAM_BOT_TOKEN` | Telegram bot token from @BotFather | required for bot |
| `TELEGRAM_WEBHOOK_SECRET` | Secret for webhook verification | required in production |
| `APP_DOMAIN` | Production domain | `homeo.scc.im` |
| `SECRET_KEY_BASE` | Rails secret | required in production |
| `RAILS_MASTER_KEY` | Master key for credentials | from `config/master.key` |
| `SOLID_QUEUE_IN_PUMA` | Run Solid Queue in Puma process | `true` |

## Testing

`bin/ci` runs every check. `bin/setup` enables the git hooks in `.githooks`: a quick style check on commit, `bin/ci` before a push (about a minute; `git push --no-verify` skips it).

```bash
bin/rails test                # Rails tests
npx playwright test           # Browser tests
(cd cli && go test ./...)     # CLI tests
bin/rails eval:router         # Scores the bot's understanding with the real LLM
```

## API and CLI

An external agent only needs the CLI and a token, not the Rails app. From a clone of this repository, with Go 1.27 or newer:

```bash
bin/build-cli                                 # builds cli/bin/remedium
mkdir -p ~/.local/bin && install -m 755 cli/bin/remedium ~/.local/bin/
remedium login                                # asks for a token from Settings -> API access, or set REMEDIUM_TOKEN
remedium guide                                # how an LLM agent should work with the data
```

An agent without a shell can call the API directly. Give every agent its own token, so that it can be revoked alone.

```bash
remedium status
remedium remedies list --low
remedium scans upload tray.jpg --no-llm       # the calling agent reads the photo itself
remedium ask "cosa sta finendo?"              # uses the app's LLM
```

## Docker Deployment

The app runs as the `remedium` service of a Docker Compose file, behind a Traefik reverse proxy.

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

## Telegram Bot

The bot uses AI-powered natural language understanding. Just talk to it:

| Example | What happens |
|---------|-------------|
| "show my inventory" | Lists all remedies with stock levels |
| "how much belladonna do I have?" | Shows specific remedy details |
| "prescribe arnica for Marco, 3 granules twice a day for 5 days" | Creates prescription (with confirmation) |
| "what's running low?" | Shows low stock alerts |
| "show recent prescriptions" | Prescription history |
| "I lost half of my Belladonna" | Adjusts inventory with reason logged |
| (send a photo) | Scans remedy tubes via Vision AI |

`/help` shows examples. Confirmations come with buttons.

### Account Linking

1. In the app, open Settings and click "Generate Link Token"
2. In Telegram, send `/link <token>` to the bot

## Security

- Sign-up by invitation: only the first account of a new installation can be created without one
- Webhook secret verification (rejects unauthorized requests)
- AI prompt injection defense (no data in system prompt, sandwich reinforcement)
- Rate limiting (10 AI calls per user per minute)
- Input sanitization (500 char limit, control chars stripped)
- Action whitelist on LLM responses
- Prescription confirmation with nonce and expiry
- Tenant isolation on all data queries
- API tokens are stored as digests, are read-only by default, and can be revoked in Settings
