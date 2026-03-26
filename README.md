# Remedium

Multi-tenant homeopathy remedy inventory & prescription tracker with AI-powered photo scanning, natural language Telegram bot, and PWA support.

Live at **https://homeo.scc.im**

## Features

- **AI Photo Scanning** -- Upload photos of remedy tubes, Vision AI (GLM-4.6V) extracts remedy names, potencies, scales, and brands. Image preprocessing (1024px, sharpen, q80) for optimal OCR. Review/correct results, then merge into inventory.
- **Inventory Dashboard** -- Grid view with fill bars (green/amber/red), search, sort, low stock alerts.
- **Prescriptions** -- Create prescriptions that deduct granules from inventory. Server-side stock validation, max 500 granules per prescription.
- **Dose Reminders** -- Schedule Telegram reminders for prescription doses. Checked every minute via Solid Queue.
- **AI Telegram Bot** -- Natural language interface powered by GLM LLM. Talk to the bot in plain language: "how much belladonna do I have?", "prescribe arnica for Marco, 3 granules twice a day for 5 days", "what's running low?". Photo scanning also works via Telegram.
- **Remedy Dictionary** -- 500+ homeopathic remedy names with fuzzy matching (Levenshtein distance) for OCR correction. 120+ abbreviation/spelling variant mappings.
- **Multi-Tenant** -- Families as tenants. All data scoped via `current_user.family`. No cross-family data leaks.
- **Inventory Adjustments** -- Track lost, spilled, or damaged tubes with a full audit log. Adjust stock from the web UI or via natural language in Telegram.
- **Prescription Management** -- Edit, duplicate (represcribe), and cancel prescriptions with automatic inventory reconciliation.
- **Visual Tube Display** -- SVG homeopathic tube visualization with hex-packed globules showing fill levels at a glance.
- **Icon-rich UI** -- Heroicon SVG icons across all buttons and navigation for a polished, consistent interface.
- **PWA** -- Installable on mobile/desktop with manifest and service worker.

## Stack

- Ruby 3.4.8, Rails 8.1.3
- SQLite (primary, queue, cache, cable)
- Solid Queue, Solid Cache, Solid Cable
- Tailwind CSS v4, Hotwire (Turbo + Stimulus)
- Devise authentication
- telegram-bot-ruby gem
- ZhipuAI GLM-4.6V (vision) + GLM-4.6 (text/routing)
- Faraday for API HTTP calls
- Docker, Traefik reverse proxy

## Development Setup

```bash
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
| `GLM_API_KEY` | ZhipuAI API key (coding plan) | required for scanning + AI bot |
| `GLM_MODEL` | Vision model name | `glm-4.6v` |
| `VISION_PROVIDER` | Vision adapter: `glm` or `openai_compatible` | `glm` |
| `VISION_API_KEY` | API key for OpenAI-compatible provider | -- |
| `VISION_API_URL` | Endpoint for OpenAI-compatible provider | DeepSeek |
| `VISION_MODEL` | Model name for OpenAI-compatible provider | `deepseek-chat` |
| `TELEGRAM_BOT_TOKEN` | Telegram bot token from @BotFather | required for bot |
| `TELEGRAM_WEBHOOK_SECRET` | Secret for webhook verification | recommended |
| `APP_DOMAIN` | Production domain | `homeo.scc.im` |
| `SECRET_KEY_BASE` | Rails secret | required in production |
| `RAILS_MASTER_KEY` | Master key for credentials | from `config/master.key` |
| `SOLID_QUEUE_IN_PUMA` | Run Solid Queue in Puma process | `true` |

## Testing

```bash
bin/rails test               # Run all 53 tests
bin/rails test test/models/  # Model tests only
bin/rails test test/services/ # Service tests only
```

## Docker Deployment

The app runs as a service in the Traefik docker-compose at `~/traefik/docker-compose.yml`.

```bash
# Build
cd ~/traefik
docker compose build remedium

# Deploy
docker compose up -d remedium

# Set Telegram webhook (first time or after secret change)
docker compose exec remedium bin/rails telegram:set_webhook

# View logs
docker logs remedium -f

# Rails console
docker compose exec remedium bin/rails console
```

Secrets are in `~/traefik/.env` with `REMEDIUM_` prefix.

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

Slash commands still work as shortcuts: `/inventory` `/stock` `/history` `/members` `/help`

### Account Linking

1. Sign up at https://homeo.scc.im
2. Go to Settings, click "Generate Link Token"
3. In Telegram, send `/link <token>` to the bot

## Security

- Webhook secret verification (rejects unauthorized requests)
- AI prompt injection defense (no data in system prompt, sandwich reinforcement)
- Rate limiting (10 AI calls per user per minute)
- Input sanitization (500 char limit, control chars stripped)
- Action whitelist on LLM responses
- Prescription confirmation with nonce and expiry
- Tenant isolation on all data queries
