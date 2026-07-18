# Remedium - Development Guide

## Quick Commands

```bash
bundle config set --local path 'vendor/bundle'  # First time only
bin/dev                    # Start dev server (Puma + Tailwind)
bin/rails test             # Run all tests (401 tests, Minitest, parallel)
bin/rails db:migrate       # Run pending migrations
bin/rails db:seed          # Seed brand defaults + demo data
bin/rails console          # Rails console
bin/rails eval:router      # LLM router eval vs golden set (key-gated, on-demand)
bin/rails eval:vision      # Vision OCR eval vs golden photos (key-gated, on-demand)
```

> **Parallel-test fork-safety:** libvips is NOT fork-safe once initialized.
> Minitest forks parallel workers *after* loading every test file, so NEVER call
> `Vips::Image.*` in a class-body constant — initialize it lazily inside
> setup/tests, or the forked workers deadlock. (See `test/jobs/process_scan_job_test.rb`.)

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
- `DoseEvent` -- adherence record (taken/skipped, web/telegram source) tied to a prescription. Powers course-progress + adherence % on the prescription show page and the Telegram `record_dose` action.
- `PushSubscription` -- a browser Web Push (VAPID) endpoint for a user. Reminders fan out to Telegram AND web push.

### Dashboard, Lifecycle & Reminders (2026-07)
- **Dashboard** (`dashboard#index`, authenticated root) -- today's due doses, active-course count, low-stock, quick actions; `dashboard#activity` is a merged reverse-chron family feed (prescriptions, adjustments, scans).
- **Prescription lifecycle** -- `CompletePrescriptionsJob` (hourly) flips `active -> completed` when `started_at + days` elapses (pure status transition, no granule restore). `Prescription#status` `completed` is now actually reached.
- **Reminders are multi-channel** -- `CheckRemindersJob` claims each due reminder once (CAS) then fans out to Telegram (if linked) AND web push (if configured+subscribed). If the user has NO channel, it SKIPS without claiming (so nothing is silently swallowed). Prunes 410/404 push subs.
- **Web Push** -- VAPID keys from `VAPID_PUBLIC_KEY`/`VAPID_PRIVATE_KEY`/`VAPID_SUBJECT` (app boots fine without them; `WebPushConfig.configured?`). Subscribe UI in Settings; `push_controller.js` + service-worker push handlers.
- **Stuck-scan reaper** -- `ReapStuckScanSessionsJob` (every 5 min) fails scans stuck `processing` past 20 min (crashed/killed jobs).
- **Low-stock cooldown** -- `Remedy#last_low_stock_alert_at` suppresses repeat alerts for 24h; resets when stock recovers.

### Confirm-flow concurrency (single-use claims)
All confirm/merge flows use compare-and-swap claims (SQLite `lock!` acquires no row lock): `ScanSession#confirm_and_merge!` (CAS on status), `TelegramConversation#claim_pending!` (CAS on state), and the AI-router `confirm_prescription`/`confirm_adjustment` dispatchers. Mirror this pattern (see `CheckRemindersJob#deliver_reminder`) for any new single-use action — never rely on `lock!` alone.

### i18n
- Bilingual EN/IT. `config.i18n.available_locales = [:en, :it]`, `fallbacks = true` (partial IT is safe — falls back to EN, never raises). Per-request locale from `user.locale` -> `Accept-Language` -> default (ApplicationController `around_action`). Language selector in Settings. Bot replies localize by the linked user's locale (the LLM system prompt stays English — it's model instruction, not user copy). `test/i18n_parity_test.rb` asserts zero key gaps between EN and IT.

### Vision API (Scan Pipeline)
- `app/services/vision/base_adapter.rb` -- prompt + JSON parsing + RemedyDictionary fuzzy matching
- `app/services/vision/glm_adapter.rb` -- ZhipuAI GLM-4.6V via coding plan endpoint
- `app/services/vision/openai_compatible_adapter.rb` -- any OpenAI-compatible endpoint
- `app/services/vision/adapter.rb` -- factory, selects based on `ENV["VISION_PROVIDER"]`
- **API endpoint**: `https://open.bigmodel.cn/api/coding/paas/v4/chat/completions` (coding plan, NOT `/api/paas/v4/`)
- **Image preprocessing** (`ProcessScanJob`): `Vips::Image.thumbnail_buffer` shrink-on-load to 1024px (NOT `new_from_buffer`+`thumbnail_image` — that fully decodes first and is a decompression-bomb OOM vector), sharpen(sigma:1.0), JPEG q80, strip EXIF. Output is ALWAYS JPEG; preprocess failure fails the scan (no "ship the undecoded original" fallback).
- **Response handling**: max_tokens=16000 (reasoning model needs room), partial JSON salvage for truncated responses. **Empty-vs-unparseable taxonomy**: a genuinely-parsed `[]` returns `[]` ("model found nothing"); NON-BLANK content that won't parse raises `Vision::TransientError` (retried) rather than masquerading as empty. Item fields are clamped (confidence 0..1, brand ≤100c, tube_type whitelist, name ≤120c). Usage tokens + elapsed_ms are logged.
- **Evals**: `rake eval:vision` (golden photos) + `test/services/vision/parse_regression_test.rb` (CI-safe, raw-response fixtures). See `doc/eval-harness.md`.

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
- Users talk in plain language, LLM returns JSON action, router dispatches to handler. Actions include `create_prescription`, `adjust_inventory` (now DELTA-based: `amount`/`fraction_remaining`, absolute computed server-side — the model no longer fabricates stock numbers), `confirm_*`, `cancel_pending` ("no"/"annulla"), `record_dose` (adherence), and inventory/history reads.
- **Pending-state flags**: `build_messages` injects one BOOLEANS-ONLY system line (`pending_prescription=`, `pending_adjustment=`, `pending_scan=`) so the model can disambiguate "yes"/"ok" — no inventory data leaks (preserves the no-inventory-in-prompt invariant).
- **Inline keyboards**: pending-confirmation summaries carry Confirm/Cancel buttons whose `callback_data` matches the webhook's `dispatch_callback` whitelist (bypasses the LLM). The text path ("yes/no/si/annulla") still works; CAS claims make double-clicks safe.
- Replies localize by the linked user's `locale` (EN/IT). Config default temperature; `LlmClient` defaults `thinking: disabled` for Moonshot URLs (was inverted — a forgotten `AI_ROUTER_THINKING=disabled` would empty every reply). Usage/latency logged. Router eval: `rake eval:router`.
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
- **Rate limiting**: 10 LLM calls/user/min; web scan uploads 5/min; Telegram photos 5/min; unlinked-chat + `/start` 10/min per chat_id (silent drop over limit) — every request path that costs money or does synchronous work is throttled
- **Login brute-force**: Devise `:lockable` (10 attempts, 15-min time unlock)
- **Input sanitization**: 500 char limit, control chars stripped; nested Array-of-Hash LLM params sanitized too
- **Action whitelist**: only known actions dispatched from LLM response
- **Param validation**: string length caps, numeric clamping, HTML entity stripping
- **Prescription safety**: nonce + 10-min expiry on pending, stock re-validated on confirm, max 500 granules
- **Scan ownership**: session verified against user's family
- **Account deletion**: prescriptions/inventory_adjustments `dependent: :nullify` (user_id nullable) so a co-member's self-delete never destroys shared family history or others' reminders
- **Image DoS**: `thumbnail_buffer` shrink-on-load caps decode memory (see Vision API section)

### Background Jobs (Solid Queue)
- `ProcessScanJob` -- vision API call (Kimi ~5-20s; GLM fallback 2-5 min)
- `CheckRemindersJob` -- every 1 min, multi-channel due-reminder delivery (Telegram + web push), claim-once CAS
- `CompletePrescriptionsJob` -- hourly, `active -> completed` when the course elapses
- `ReapStuckScanSessionsJob` -- every 5 min, fails scans stuck `processing` > 20 min
- `ClearExpiredConversationsJob` -- every 10 min, cleans up stale bot conversations
- Config: `config/recurring.yml`
- Runs in Puma process via `plugin :solid_queue` when `SOLID_QUEUE_IN_PUMA=true` (NOTE: the guard is `if ENV["SOLID_QUEUE_IN_PUMA"]` — Ruby-truthy for ANY non-empty string incl. `"false"`; unset it, don't set it to false. The queue DB needs its schema: `bin/rails db:schema:load:queue`.)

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
