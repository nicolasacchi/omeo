# Remedium

Multi-tenant homeopathy remedy inventory & prescription tracker with photo-based scanning, Telegram bot, and PWA support.

Live at **https://homeo.scc.im**

## Features

- **Photo Scanning** — Upload photos of remedy tubes, Vision AI extracts remedy names, potencies, scales, and brands. Review/correct results, then merge into inventory.
- **Inventory Dashboard** — Grid view with fill bars (green/amber/red), search, sort, low stock alerts.
- **Prescriptions** — Create prescriptions that deduct granules from inventory. Validates stock before deducting.
- **Dose Reminders** — Schedule Telegram reminders for prescription doses. Checked every minute via Solid Queue.
- **Telegram Bot** — Full bot interface: scan photos, check inventory, create prescriptions, view history, manage stock.
- **Multi-Tenant** — Families as tenants. All data scoped via `current_user.family`. No cross-family data leaks.
- **PWA** — Installable on mobile/desktop with manifest and service worker.

## Stack

- Ruby 3.4.8, Rails 8.1.3
- SQLite (primary, queue, cache, cable)
- Solid Queue, Solid Cache, Solid Cable
- Tailwind CSS v4, Hotwire (Turbo + Stimulus)
- Devise authentication
- telegram-bot-ruby gem
- Faraday for Vision API HTTP calls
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
| `GLM_API_KEY` | ZhipuAI GLM-4.6V API key | required for scanning |
| `VISION_PROVIDER` | Vision adapter: `glm` or `openai_compatible` | `glm` |
| `VISION_API_KEY` | API key for OpenAI-compatible provider | — |
| `VISION_API_URL` | Endpoint for OpenAI-compatible provider | DeepSeek |
| `VISION_MODEL` | Model name for OpenAI-compatible provider | `deepseek-chat` |
| `TELEGRAM_BOT_TOKEN` | Telegram bot token from @BotFather | required for bot |
| `APP_DOMAIN` | Production domain | `homeo.scc.im` |
| `SECRET_KEY_BASE` | Rails secret | required in production |
| `RAILS_MASTER_KEY` | Master key for credentials | from `config/master.key` |
| `SOLID_QUEUE_IN_PUMA` | Run Solid Queue in Puma process | `true` |

## Testing

```bash
bin/rails test          # Run all 30 tests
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

# Set Telegram webhook (first time only)
docker compose exec remedium bin/rails telegram:set_webhook

# View logs
docker logs remedium -f

# Rails console
docker compose exec remedium bin/rails console
```

Secrets are in `~/traefik/.env` with `REMEDIUM_` prefix.

## Telegram Bot Commands

| Command | Action |
|---------|--------|
| (photo) | Scan remedy tubes |
| `/inventory` | List remedies with fill levels |
| `/prescribe` | Start prescription flow |
| `/history` | Last 10 prescriptions |
| `/stock` | Show low-stock items |
| `/members` | Family members |
| `/link <token>` | Link Telegram to web account |
| `/help` | Command list |
