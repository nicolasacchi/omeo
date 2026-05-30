# Remedium - Development Guide

## Quick Commands

```bash
bundle config set --local path 'vendor/bundle'  # First time only
bin/dev                    # Start dev server (Puma + Tailwind)
bin/rails test             # Run all tests (53 tests, Minitest)
bin/rails db:migrate       # Run pending migrations
bin/rails db:seed          # Seed brand defaults + demo data
bin/rails console          # Rails console
```

## Architecture

### Multi-Tenant Scoping
- All data scoped to `current_user.family` via `Tenantable` concern (`app/controllers/concerns/tenantable.rb`)
- `Current.family` set on every request (`app/models/current.rb`)
- Models use `scope :for_family` -- no default_scope
- Every controller action must be scoped. Never query without family context.

### Key Models
- `Family` -- tenant root. Has users, remedies, prescriptions, scan sessions
- `User` -- Devise auth. Belongs to family. Optional `telegram_chat_id`
- `Remedy` -- pooled by `[family_id, name, potency, scale]` unique index
- `Prescription` -- deducts `granules_per_dose * doses_per_day * days` from remedy. Supports edit/update with inventory reconciliation, duplicate (represcribe), and cancel.
- `ScanSession` -- holds image (ActiveStorage), status enum, has many `ScanItem`s
- `ScanItem` -- raw OCR result per detected tube
- `InventoryAdjustment` -- audit log for stock corrections (spillage, lost_tube, recount, damage, other). Records previous/new granules, delta, reason, user.
- `TelegramConversation` -- stores AI chat history + pending actions as JSON, 30-min expiry

### Vision API (Scan Pipeline)
- `app/services/vision/base_adapter.rb` -- prompt + JSON parsing + RemedyDictionary fuzzy matching
- `app/services/vision/glm_adapter.rb` -- ZhipuAI GLM-4.6V via coding plan endpoint
- `app/services/vision/openai_compatible_adapter.rb` -- any OpenAI-compatible endpoint
- `app/services/vision/adapter.rb` -- factory, selects based on `ENV["VISION_PROVIDER"]`
- **API endpoint**: `https://open.bigmodel.cn/api/coding/paas/v4/chat/completions` (coding plan, NOT `/api/paas/v4/`)
- **Image preprocessing** (`ProcessScanJob`): resize to 1024px, sharpen(sigma:1.0), JPEG q80, strip EXIF
- **Response handling**: max_tokens=16000 (reasoning model needs room), partial JSON salvage for truncated responses

### Scan Flow
1. Upload image -> `ScanSessionsController#create` -> `ProcessScanJob` enqueued
2. Job preprocesses image (Vips: resize, sharpen, compress) -> base64 encode
3. Vision adapter calls GLM API -> parses JSON -> RemedyDictionary fuzzy match
4. Creates `ScanItem` records -> status -> `pending_review`
5. User reviews/corrects -> "Confirm All" -> `InventoryMerger` merges into `Remedy` pool

### Inventory Adjustments
- Web: `InventoryAdjustmentsController` -- form on remedy show page, records adjustment + updates stock
- Telegram: `adjust_inventory` action in AI router with pending state + `confirm_adjustment` (nonce + 10-min expiry)
- Audit log: `InventoryAdjustment` records shown on remedy show page

### Remedy Processing
- `app/services/remedy_dictionary.rb` -- 500+ remedy names from Boericke's Materia Medica, fuzzy matching (exact, prefix, Levenshtein distance <= 2)
- `app/services/remedy_normalizer.rb` -- 120+ abbreviation/spelling variant mappings
- `app/services/inventory_merger.rb` -- find-or-create remedy pool, add granules, append brands

### Telegram Bot (AI-Powered)
- **AI Router** (`app/services/telegram/ai_router.rb`) -- natural language processing via GLM-4.6 LLM
- Users talk in plain language, LLM returns JSON action, router dispatches to handler (including `adjust_inventory`, `confirm_adjustment`)
- Conversation memory: last 10 messages stored for context continuity (the AI-chat conversation is `flow: "ai_chat"`, kept separate from the `scan_correction` conversation)
- Only `/start`, `/link`, and `/help` are handled directly by the webhook; every other message (including `/inventory`, `/stock`, etc.) is sent to the AI router and interpreted by the LLM — they are not hardcoded shortcuts
- Photo uploads go directly to scan flow (no LLM needed); the photo and `/link` paths are rate-limited independently of the AI router's 10/min limiter
- Outgoing AI-router replies are HTML-escaped (`TelegramNotifier.escape_html`) since they interpolate OCR'd names/brands into HTML parse-mode messages
- Webhook at `POST /telegram/webhook` with secret token verification
- `app/controllers/telegram_webhook_controller.rb` -- entry point
- `app/services/telegram_notifier.rb` -- Telegram API wrapper (HTML parse mode)
- `config/initializers/telegram_bot.rb` -- `require 'telegram/bot'` (explicit require needed)

### Security
- **Webhook auth**: `X-Telegram-Bot-Api-Secret-Token` header verified on every request
- **Prompt injection defense**: no inventory data in LLM system prompt, sandwich reinforcement
- **Rate limiting**: max 10 LLM calls per user per minute via Rails.cache
- **Input sanitization**: 500 char limit, control chars stripped
- **Action whitelist**: only known actions dispatched from LLM response
- **Param validation**: string length caps, numeric clamping, HTML entity stripping
- **Prescription safety**: nonce + 10-min expiry on pending, stock re-validated on confirm, max 500 granules
- **Scan ownership**: session verified against user's family

### Background Jobs (Solid Queue)
- `ProcessScanJob` -- vision API call (can take 2-5 min for GLM reasoning model)
- `CheckRemindersJob` -- every 1 minute, sends due Telegram reminders
- `ClearExpiredConversationsJob` -- every 10 minutes, cleans up stale bot conversations
- Config: `config/recurring.yml`
- Runs in Puma process via `plugin :solid_queue` when `SOLID_QUEUE_IN_PUMA=true`

## Key File Paths

```
app/controllers/concerns/tenantable.rb         # Multi-tenant scoping
app/services/telegram/ai_router.rb             # AI-powered bot intent routing (sole bot dispatcher)
app/services/vision/                           # Vision API adapters
app/services/inventory_merger.rb               # Scan -> inventory merge logic
app/services/remedy_normalizer.rb              # Name normalization (120+ mappings)
app/services/remedy_dictionary.rb              # 500+ remedy names + fuzzy matcher
app/services/telegram_notifier.rb              # Telegram API wrapper
app/services/low_stock_checker.rb              # Alerts after prescription deduction
app/controllers/telegram_webhook_controller.rb # Bot webhook (with secret auth)
app/jobs/process_scan_job.rb                   # Vision API + image preprocessing
config/recurring.yml                           # Scheduled jobs
config/database.yml                            # Multi-DB (primary, queue, cache, cable)
config/initializers/telegram_bot.rb            # telegram-bot-ruby require
app/controllers/inventory_adjustments_controller.rb # Stock adjustment form
app/models/inventory_adjustment.rb                  # Adjustment audit log
app/views/remedies/_tube.html.erb                   # SVG tube visualization
app/helpers/application_helper.rb                   # Icon helper (17 Heroicons)
app/views/prescriptions/_form.html.erb              # Shared prescription form
```

## Testing

- Framework: Minitest (Rails default), 175 tests. `config.i18n.raise_on_missing_translations = true`
  in test + development, so any missing i18n key fails the build / 500s in dev.
- **E2E**: Playwright (`e2e/*.spec.js`, `playwright.config.js`). Run with `npx playwright test`
  (first time: `npm install && npx playwright install chromium`). The Playwright `webServer`
  boots Puma directly (bypassing Thruster) in development on port 3009 with Tailwind built and
  the demo user seeded (`demo@remedium.test` / `password123`). Covers sign-in, i18n nav,
  Turbo navigation (asserts no CSP violations), CSP nonce enforcement, and the prescription form.
  Runs in CI via the `e2e` job in `.github/workflows/ci.yml`.
- Fixtures in `test/fixtures/` -- two families (rossi, bianchi) for tenant isolation
- Key test files:
  - `test/models/remedy_test.rb` -- fill %, pooling, brands
  - `test/models/prescription_test.rb` -- deduction, stock validation
  - `test/services/inventory_merger_test.rb` -- merge existing, create new, brand append
  - `test/services/remedy_dictionary_test.rb` -- fuzzy matching, exact/prefix/edit distance
  - `test/services/remedy_normalizer_test.rb` -- abbreviation expansion
  - `test/services/vision/glm_adapter_test.rb` -- response parsing, markdown stripping
  - `test/controllers/remedies_controller_test.rb` -- tenant scoping isolation
  - `test/controllers/prescriptions_controller_test.rb` -- deduction + insufficient stock, edit, update (inventory reconciliation), duplicate, cancel
  - `test/models/inventory_adjustment_test.rb` -- adjustment validation, types, scopes
  - `test/controllers/inventory_adjustments_controller_test.rb` -- create, delta, tenant isolation

## Deployment

- Docker image built from `Dockerfile` (multi-stage, ruby:3.4.8-slim, jemalloc, vips)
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
docker compose exec remedium bin/rails telegram:set_webhook  # first time or after secret change
docker logs remedium -f                                       # view logs
docker compose exec remedium bin/rails console               # rails console
```

## LLM Providers

Both vision OCR and Telegram intent routing run through pluggable adapters.
Primary provider is **Moonshot Kimi K2.6**; **GLM-4.6** is kept wired as fallback.

### Kimi K2.6 (primary, since 2026-04-25)
- **Endpoint**: `https://api.moonshot.ai/v1/chat/completions` (OpenAI-compatible)
- **Model**: `kimi-k2.6` for both vision + text (native multimodal)
- **Mode**: instant (`extra_body.thinking.type=disabled`) — fast, deterministic, perfect for our JSON dispatch
- **Vision tuning**: `max_tokens=4000`, `read_timeout=120s`, `temperature=0.3`
- **Text tuning**: `max_tokens=1500`, `timeout=30s`, `temperature=0.3`
- **Image preprocessing unchanged**: 1024px + sharpen sigma 1.0 + JPEG q80 (validated for GLM, revalidate after Kimi rollout)

Switch to Kimi via env (`VISION_PROVIDER=kimi`, `AI_ROUTER_API_URL=…/v1/chat/completions`, `AI_ROUTER_MODEL=kimi-k2.6`).

### GLM (fallback, ZhipuAI Coding Pro Monthly)
- **Coding endpoint**: `https://open.bigmodel.cn/api/coding/paas/v4/chat/completions` (NOT `/api/paas/v4/`)
- **Vision model**: `glm-4.6v` (reasoning, 16000 max_tokens, 600s timeout — slow but high recall)
- **Text model**: `glm-4.6`
- **Rollback**: set `VISION_PROVIDER=glm`, unset `AI_ROUTER_*` env vars, redeploy
