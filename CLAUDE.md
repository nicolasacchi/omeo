# Remedium - Development Guide

## Quick Commands

```bash
bundle config set --local path 'vendor/bundle'  # First time only
bin/dev                    # Start dev server (Puma + Tailwind)
bin/rails test             # Run all tests (30 tests, Minitest)
bin/rails db:migrate       # Run pending migrations
bin/rails db:seed          # Seed brand defaults + demo data
bin/rails console          # Rails console
```

## Architecture

### Multi-Tenant Scoping
- All data scoped to `current_user.family` via `Tenantable` concern (`app/controllers/concerns/tenantable.rb`)
- `Current.family` set on every request (`app/models/current.rb`)
- Models use `scope :for_family` — no default_scope
- Every controller action must be scoped. Never query without family context.

### Key Models
- `Family` — tenant root. Has users, remedies, prescriptions, scan sessions
- `User` — Devise auth. Belongs to family. Optional `telegram_chat_id`
- `Remedy` — pooled by `[family_id, name, potency, scale]` unique index
- `Prescription` — deducts `granules_per_dose * doses_per_day * days` from remedy
- `ScanSession` — holds image (ActiveStorage), status enum, has many `ScanItem`s
- `ScanItem` — raw OCR result per detected tube
- `TelegramConversation` — stores multi-step bot flow state as JSON, 10-min expiry

### Vision API Adapters
- `app/services/vision/base_adapter.rb` — interface + shared prompt + JSON parsing
- `app/services/vision/glm_adapter.rb` — ZhipuAI GLM-4.6V (primary)
- `app/services/vision/openai_compatible_adapter.rb` — any OpenAI-compatible endpoint
- `app/services/vision/adapter.rb` — factory, selects based on `ENV["VISION_PROVIDER"]`

### Scan Flow
1. Upload image → `ScanSessionsController#create` → `ProcessScanJob` enqueued
2. Job calls Vision adapter → creates `ScanItem` records → status → `pending_review`
3. User reviews/corrects in table → clicks "Confirm All"
4. `InventoryMerger` merges items into `Remedy` pool (find or create, add granules)

### Telegram Bot
- Webhook at `POST /telegram/webhook` → `TelegramWebhookController`
- Uses `telegram-bot-ruby` gem (requires explicit `require 'telegram/bot'` in initializer)
- API calls via `TelegramNotifier.api` (returns `Telegram::Bot::Api` instance)
- Multi-step flows managed by `Telegram::ConversationHandler` using `TelegramConversation` table
- HTML parse mode — escape `<>` as `&lt;&gt;` in all bot messages

### Background Jobs (Solid Queue)
- `ProcessScanJob` — vision API call, creates scan items
- `CheckRemindersJob` — every 1 minute, sends due Telegram reminders
- `ClearExpiredConversationsJob` — every 10 minutes, cleans up stale bot conversations
- Config: `config/recurring.yml`
- Runs in Puma process via `plugin :solid_queue` when `SOLID_QUEUE_IN_PUMA=true`

## Key File Paths

```
app/controllers/concerns/tenantable.rb    # Multi-tenant scoping
app/services/vision/                      # Vision API adapters
app/services/inventory_merger.rb          # Scan → inventory merge logic
app/services/remedy_normalizer.rb         # Name normalization + abbreviations
app/services/telegram_notifier.rb         # Telegram API wrapper
app/services/telegram/conversation_handler.rb  # Multi-step bot flows
app/services/low_stock_checker.rb         # Alerts after prescription deduction
app/controllers/telegram_webhook_controller.rb # Bot webhook handler
config/recurring.yml                      # Scheduled jobs
config/database.yml                       # Multi-DB (primary, queue, cache, cable)
```

## Testing

- Framework: Minitest (Rails default)
- Fixtures in `test/fixtures/` — two families (rossi, bianchi) for tenant isolation tests
- Key test files:
  - `test/models/remedy_test.rb` — fill %, pooling, brands
  - `test/models/prescription_test.rb` — deduction, stock validation
  - `test/services/inventory_merger_test.rb` — merge existing, create new, brand append
  - `test/services/vision/glm_adapter_test.rb` — response parsing, markdown stripping
  - `test/controllers/remedies_controller_test.rb` — tenant scoping isolation
  - `test/controllers/prescriptions_controller_test.rb` — deduction + insufficient stock

## Deployment

- Docker image built from `Dockerfile` (multi-stage, ruby:3.4.8-slim)
- Runs in `~/traefik/docker-compose.yml` as `remedium` service
- Domain: `homeo.scc.im`
- Traefik handles HTTPS via Let's Encrypt DNS challenge
- Secrets in `~/traefik/.env` with `REMEDIUM_` prefix
- Storage volume: `remedium-storage` mounted at `/rails/storage`
- `bin/docker-entrypoint` runs `db:prepare` + schema loads + `db:seed` on startup

```bash
cd ~/traefik
docker compose build remedium
docker compose up -d remedium
docker compose exec remedium bin/rails telegram:set_webhook  # first time
```
