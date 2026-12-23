# Remedium - Development Guide

## Quick Commands

```bash
mise install                                    # Ruby from .ruby-version; the Gemfile refuses any other
bundle config set --local path 'vendor/bundle'  # First time only
bin/dev                    # Start dev server (Puma + Tailwind)
bin/rails test             # Run all tests (Minitest, parallel)
bin/ci                     # Every check: style, security, Rails, CLI and browser tests (config/ci.rb)
bin/rails db:migrate       # Run pending migrations
bin/rails db:seed          # Seed brand defaults + demo data
bin/rails console          # Rails console
bin/rails eval:router      # LLM router eval vs golden set (key-gated, on-demand)
bin/rails eval:vision      # Vision OCR eval vs golden photos (key-gated, on-demand)
LLM_PROVIDERS=lumo bin/rails eval:router   # Score a single provider
bin/build-cli              # Build the Go CLI into cli/bin/remedium
(cd cli && go vet ./... && go test ./...)  # CLI checks
bin/rails "api:token[email,name,write]"    # Issue an API token (printed once)
bin/rails "account:reset_link[email]"      # Print a password reset link (valid once, 6 hours)
```

> **Wrong Ruby version?** A shell without mise activated finds the system Ruby and Bundler stops.
> Prefix the command: `mise exec -- bin/rails test`. The git hooks do this on their own.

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
- `Remedy` -- pooled by `[family_id, name, potency, scale]` unique index. Also `location`, `expires_on`, `restock_requested_at` (shopping list = low stock OR requested, scope `to_restock`)
  - `add_tube!` adds a tube with an audited `restock` adjustment. Capacity counts only the tubes that still hold something: empty old ones drop out
  - `booked_granules` -- already deducted for active courses but still in the tube; add it to `remaining_granules` to compare with what a person counts
  - `finish!` -- the last tube is empty and will not be bought again: stock and capacity 0, off the shopping list, history kept
  - `Remedy.named(text)` is how a remedy is chosen by name: a complete name means only itself ("Sulphur" is not "Sulphur Iodatum"), anything else is a fragment
- `Prescription` -- deducts `granules_per_dose * doses_per_day * days` from remedy. `.prescribe!` (create, multi-member, all or nothing) and `#revise!` (edit) are the only write paths for web, bot and API; `#log_dose!` ties a dose to today's open reminder so it is not counted twice. Supports edit/update with inventory reconciliation, duplicate (represcribe), and cancel.
- `ScanSession` -- holds image (ActiveStorage), status enum, has many `ScanItem`s
- `ScanItem` -- one tube as read from its label. `unclear` when name, potency or scale can't be read (see Scan Flow)
- `InventoryAdjustment` -- audit log of stock changes: the types a person picks (`MANUAL_TYPES`: spillage, lost_tube, recount, damage, other) and those the app writes (restock, prescription_cancelled, finished). Records previous/new granules, delta, reason, user.
- `TelegramConversation` -- stores AI chat history + pending actions as JSON, 30-min expiry
- `DoseEvent` -- adherence record (taken/skipped; web/telegram/api source) tied to a prescription, at most one per reminder (`Reminder#record_outcome!`, unique index). Powers course-progress + adherence % on the prescription show page and the Telegram `record_dose` action.
- `ApiToken` -- bearer token of an external agent or the CLI; acts as its user, `read` or `write`, only a SHA-256 digest is stored.
- `PushSubscription` -- a browser Web Push (VAPID) endpoint for a user. Reminders fan out to Telegram AND web push.

### Dashboard, Lifecycle & Reminders (2026-07)
- **Dashboard** (`dashboard#index`, authenticated root) -- today's due doses, active-course count, low-stock, quick actions; `dashboard#activity` is a merged reverse-chron family feed (prescriptions, adjustments, scans).
- **Prescription lifecycle** -- `CompletePrescriptionsJob` (hourly) flips `active -> completed` when `started_at + days` elapses (pure status transition, no granule restore).
- **Reminders add up to doses** -- a course runs for whole days from its start, so times already past on the first day come due on the extra last one: with one time per daily dose there are as many reminders as doses deducted.
- **Reminders are multi-channel** -- `CheckRemindersJob` claims each due reminder once (CAS) then fans out to Telegram (if linked) AND web push (if configured+subscribed). If the user has NO channel, it SKIPS without claiming (so nothing is silently swallowed). Prunes 410/404 push subs. `Reminder.due` ignores cancelled prescriptions and anything older than 3 hours (no burst after downtime). Telegram reminders carry Taken / Skipped / Later buttons.
- **Web Push** -- VAPID keys from `VAPID_PUBLIC_KEY`/`VAPID_PRIVATE_KEY`/`VAPID_SUBJECT` (app boots fine without them; `WebPushConfig.configured?`). Subscribe UI in Settings; `push_controller.js` + service-worker push handlers.
- **Stuck-scan reaper** -- `ReapStuckScanSessionsJob` (every 5 min) fails scans stuck `processing` past 20 min (crashed/killed jobs).
- **Low-stock cooldown** -- `Remedy#last_low_stock_alert_at` suppresses repeat alerts for 24h; resets when stock recovers.

### Confirm-flow concurrency (single-use claims)
All confirm/merge flows use compare-and-swap claims: `ScanSession#confirm_and_merge!` (CAS on status), `TelegramConversation#claim_pending!` (CAS on state), and the AI-router `confirm_prescription`/`confirm_adjustment` dispatchers. Mirror this pattern (see `CheckRemindersJob#deliver_reminder`) for any new single-use action. SQLite has no row locks, but Rails opens transactions with BEGIN IMMEDIATE: `lock!` INSIDE a transaction re-reads safely, a value read before it may be stale.

### i18n
- Bilingual EN/IT. `config.i18n.available_locales = [:en, :it]`, `fallbacks = true` (partial IT is safe — falls back to EN, never raises). Per-request locale from `user.locale` -> `Accept-Language` -> default (ApplicationController `around_action`). Language selector in Settings. Bot replies localize by the linked user's locale (the LLM system prompt stays English — it's model instruction, not user copy). `test/i18n_parity_test.rb` asserts zero key gaps between EN and IT.

### LLM layer
- `app/services/llm/provider.rb` -- provider registry and failover order (`LLM_PROVIDERS`, default `openrouter,lumo`); a provider without a key is skipped
- `app/services/llm/client.rb` -- the only HTTP transport for chat completions; logs one `llm.usage` line per call, never keys or prompts
- `Telegram::LlmClient` (text, 8 s per provider) and `Vision::Adapter` (photos, 90 s per provider) walk the chain; the first usable answer wins
- To add a provider, add an entry to `Llm::Provider::REGISTRY`. No other code knows provider names.

### Vision API (Scan Pipeline)
- `app/services/vision/base_adapter.rb` -- prompt + JSON parsing; `app/services/vision/tube.rb` -- normalizes one reading (dictionary match, clamps), shared with the API. `Tube.canonical_dilution` gives every dilution one notation (`10 MK` -> `XMK K`, `1M K` -> `MK K`); `Remedy` applies it before validation and in `with_dilution`, or one remedy would be stocked twice
- **Image preprocessing** (`ProcessScanJob`): `Vips::Image.thumbnail_buffer` shrink-on-load to 1024px (NOT `new_from_buffer`+`thumbnail_image` — that fully decodes first and is a decompression-bomb OOM vector), sharpen(sigma:1.0), JPEG q80, strip EXIF. Output is ALWAYS JPEG; preprocess failure fails the scan (no "ship the undecoded original" fallback).
- **Response handling**: max_tokens=16000, partial JSON salvage for truncated responses. **Empty-vs-unparseable taxonomy**: a genuinely-parsed `[]` returns `[]` ("model found nothing"); NON-BLANK content that won't parse raises `Vision::TransientError` (retried) rather than masquerading as empty. Item fields are clamped (confidence 0..1, brand ≤100c, tube_type whitelist, name ≤120c). Usage tokens + elapsed_ms are logged.
- **Evals**: `rake eval:vision` (golden photos) + `test/services/vision/parse_regression_test.rb` (CI-safe, raw-response fixtures). See `doc/eval-harness.md`.

### Scan Flow
1. Upload image -> `ScanSessionsController#create` -> `ProcessScanJob` enqueued
2. Job preprocesses image (Vips: resize, sharpen, compress) -> base64 encode
3. Vision adapter calls the LLM chain -> parses JSON -> normalizes each tube
4. Creates `ScanItem` records -> status -> `pending_review`
5. User reviews/corrects -> adds all, or only what the inventory does not have (`confirm_and_merge!(only_new: true)`) -> `InventoryMerger` merges into `Remedy` pool. Merging ADDS granules: a second photo of the same tray must use only-new
6. Failed or empty scans can be retried (`ScanSession#restart_processing!`), or filled by whoever read the photo instead (`#add_items!` reopens a failed scan for review)
7. A tube that can't be read is recorded as `unclear` with a `note`, never guessed, never dropped, never merged. It stays listed (`GET /api/v1/unclear-tubes`, `remedium scans unclear`) also after the scan is confirmed, until `ScanItem#identify!` completes it and adds it to the stock once. `ScanItem` keeps the invariant on save: missing name, potency or scale means unclear.
8. `ScanPhoto` cuts and turns close-ups from the original file (`GET /api/v1/scans/:id/image?region=X,Y,W,H&rotate=`). Photos sent through Telegram arrive reduced to about 1280 px

### Inventory Adjustments
- Web: `InventoryAdjustmentsController` -- form on remedy show page, records adjustment + updates stock
- Telegram: `adjust_inventory`, `add_tube` and `finish_remedy` actions in AI router with pending state + `confirm_adjustment` (proposal id + 10-min expiry)
- Audit log: `InventoryAdjustment` records shown on remedy show page

### Remedy Processing
- `app/services/remedy_normalizer.rb` -- abbreviations and spelling variants. `RemedyNormalizer.normalize` is the ONLY way a written name becomes a stored one
- `app/services/remedy_dictionary.rb` -- 500+ remedy names from Boericke's Materia Medica. `.exact` knows complete names and known variants, `.find_match` also unique beginnings and misspellings, never a guess between two remedies
- `app/services/inventory_merger.rb` -- finds or creates the remedy, adds the tube (`add_tube!`), appends the brand

### Telegram Bot (AI-Powered)
- **AI Router** (`app/services/telegram/ai_router.rb`) -- natural language processing via the LLM layer
- Users talk in plain language, LLM returns JSON action, router dispatches to handler. Actions include `create_prescription`, `adjust_inventory` (DELTA-based: `amount`, `fraction_lost` of what is in the tube (stock + booked granules), `fraction_remaining` of the capacity; absolute computed server-side), `confirm_*`, `cancel_pending` ("no"/"annulla"), `record_dose` (adherence; optional `member`, `potency`, `scale`), `add_tube`, `finish_remedy` (`buy_again: false` = `Remedy#finish!`), `set_location`, `show_unclear_tubes` / `identify_tube` (by name, also after the scan was confirmed), the shopping list, and inventory/history reads. Remedies are picked with `Remedy.named`, never `name_matches`. `create_prescription` takes `reminder_times` / `reminders`.
- **Pending-state flags**: `build_messages` injects one BOOLEANS-ONLY system line (`pending_prescription=`, `pending_adjustment=`, `pending_scan=`) so the model can disambiguate "yes"/"ok" — no inventory data leaks (preserves the no-inventory-in-prompt invariant).
- **Inline keyboards**: `Telegram::Keyboards` builds them, `Telegram::Callbacks` handles presses without the LLM. Buttons carry an id: of the record for scans and doses (`scan:new:12`, `dose:taken:7`), of the proposal for a pending prescription or adjustment (`confirm_adjustment:<id>`), of the question for one of several courses or unclear tubes (`pick:<id>:<record>`), so an old button never acts on something newer. The text path ("yes/no/si/annulla") still works; CAS claims make double presses safe. Dose buttons stay after the answer, to correct it.
- **Proposals**: one open at a time (`AiRouter#propose`), so a typed "yes" means the newest. Each stores the stock it was written for; if that changed, confirming writes nothing and proposes again.
- **Albums**: each photo is a scan with its own `scan_correction` conversation. Typed corrections go to the newest scan in review; `Telegram::PhotoLabel` says which photo a message is about while several are open.
- **Outlet**: the router and callbacks write to an injected notifier and conversation flow, so `/api/v1/ask` reuses them without Telegram.
- **Duplicate updates**: an `update_id` already seen is dropped (Telegram re-sends when an answer is slow).
- Replies localize by the linked user's `locale` (EN/IT). Router eval: `rake eval:router`.
- Conversation memory: last 10 messages stored for context continuity (the AI-chat conversation is `flow: "ai_chat"`, kept separate from the `scan_correction` conversation)
- Only `/start`, `/link`, and `/help` are handled directly by the webhook; every other message (including `/inventory`, `/stock`, etc.) is sent to the AI router and interpreted by the LLM — they are not hardcoded shortcuts
- Photo uploads go directly to scan flow (no LLM needed); the photo and `/link` paths are rate-limited independently of the AI router's 10/min limiter
- Outgoing AI-router replies are HTML-escaped (`TelegramNotifier.escape_html`) since they interpolate OCR'd names/brands into HTML parse-mode messages
- Webhook at `POST /telegram/webhook` with secret token verification
- `app/controllers/telegram_webhook_controller.rb` -- entry point
- `app/services/telegram_notifier.rb` -- Telegram API wrapper (HTML parse mode)
- `config/initializers/telegram_bot.rb` -- `require 'telegram/bot'` (explicit require needed)

### Security
- **Sign-up by invitation**: `ApplicationController#sign_up_allowed?` needs an open, valid `FamilyInvite` (or an installation without users); the account always gets the invited address
- **Webhook auth**: `X-Telegram-Bot-Api-Secret-Token` header verified on every request
- **Prompt injection defense**: no inventory data in LLM system prompt, sandwich reinforcement
- **Rate limiting**: 10 LLM calls/user/min; web scan uploads 5/min; Telegram photos 10/min (a whole album); unlinked-chat + `/start` 10/min per chat_id (silent drop over limit) — every request path that costs money or does synchronous work is throttled
- **Login brute-force**: Devise `:lockable` (10 attempts, 15-min time unlock). The lock stops only password checks: signed-in and remembered devices go on, or a stranger could keep the owner out (`User#valid_for_authentication?`)
- **Password reset**: by e-mail only when `SMTP_ADDRESS` is set (`ApplicationController#mail_deliverable?`); otherwise `account:reset_link`
- **Input sanitization**: 500 char limit, control chars stripped; nested Array-of-Hash LLM params sanitized too
- **Action whitelist**: only known actions dispatched from LLM response
- **Param validation**: string length caps, numeric clamping, HTML entity stripping
- **Prescription safety**: proposal id + 10-min expiry on pending, stock re-validated on confirm, max 500 granules
- **Scan ownership**: session verified against user's family
- **Account deletion** removes the login only: prescriptions, doses, scans and adjustments are nullified (`user_id` nullable), so `record.user` can be nil everywhere. A new `user_id` column needs an association in `User`, or its foreign key makes the deletion fail
- **Image DoS**: `thumbnail_buffer` shrink-on-load caps decode memory (see Vision API section)
- **No personal data in the repo**: no real names, prescriptions, tube photos, tokens, server addresses or home paths, in docs, fixtures and commit messages alike. Examples use invented people (Marco, Sofia)

### Background Jobs (Solid Queue)
- `ProcessScanJob` -- vision call, on its own `scans` queue and worker (2 s polling). Every other queue is polled every 30 s on purpose (slow HDDs) and must be listed in `config/queue.yml`, or its jobs never run
- `CheckRemindersJob` -- every 1 min, multi-channel due-reminder delivery (Telegram + web push), claim-once CAS
- `CompletePrescriptionsJob` -- hourly, `active -> completed` when the course elapses
- `ReapStuckScanSessionsJob` -- every 5 min, fails scans stuck `processing` > 20 min
- `ClearExpiredConversationsJob` -- every 10 min, cleans up stale bot conversations
- Config: `config/recurring.yml`
- Runs in Puma process via `plugin :solid_queue` when `SOLID_QUEUE_IN_PUMA=true` (NOTE: the guard is `if ENV["SOLID_QUEUE_IN_PUMA"]` — Ruby-truthy for ANY non-empty string incl. `"false"`; unset it, don't set it to false.)
- The queue, cache and cable databases have their own schema files and migrations (`db/queue_migrate`, `db/cable_migrate`). `bin/rails db:prepare` covers all of them. After a Solid gem update run its `update` generator and check what it adds.

## Key File Paths

```
app/controllers/concerns/tenantable.rb         # Multi-tenant scoping
app/services/telegram/ai_router.rb             # AI-powered bot intent routing (sole bot dispatcher)
app/services/llm/                              # LLM providers, failover, HTTP client
app/services/vision/                           # Photo prompt, parsing, tube normalization
app/controllers/api/v1/                        # JSON API (contract: doc/api.md)
app/serializers/api/                           # JSON shapes
cli/                                           # `remedium` CLI (Go, standard library only)
app/services/inventory_merger.rb               # Scan -> inventory merge logic
app/services/remedy_normalizer.rb              # Name normalization
app/services/remedy_dictionary.rb              # 500+ remedy names + matcher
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
app/helpers/application_helper.rb                   # Icon helper (Heroicons)
app/views/prescriptions/_form.html.erb              # Shared prescription form
```

## Testing

- **Local CI**: `.githooks/pre-commit` (RuboCop and gofmt on staged files) and `.githooks/pre-push` (`bin/ci`), enabled per clone by `bin/setup`. GitHub Actions repeats the checks on pull requests and on `main`. Do not use `--no-verify` to get past a failure.
- Framework: Minitest (Rails default). `config.i18n.raise_on_missing_translations = true`
  in test + development, so any missing i18n key fails the build / 500s in dev.
- **E2E**: Playwright (`e2e/*.spec.js`, `playwright.config.js`). Run with `npx playwright test`
  (first time: `npm ci && npx playwright install chromium`). The Playwright `webServer`
  boots Puma directly (bypassing Thruster) in development on port 3009 with Tailwind built and
  the demo user seeded (`demo@remedium.test` / `password123`). Covers sign-in, i18n nav,
  Turbo navigation (asserts no CSP violations), CSP nonce enforcement, and the prescription form.
  Runs in CI via the `e2e` job in `.github/workflows/ci.yml`.
- Fixtures in `test/fixtures/` -- two families (rossi, bianchi) for tenant isolation
- Key test files:
  - `test/models/remedy_test.rb` -- fill %, pooling, brands
  - `test/models/prescription_test.rb` -- deduction, stock validation
  - `test/services/inventory_merger_test.rb` -- merge existing, create new, brand append
  - `test/services/remedy_dictionary_test.rb` -- exact names, unique beginnings, misspellings
  - `test/services/remedy_normalizer_test.rb` -- abbreviation expansion
  - `test/services/llm/`, `test/services/vision/` -- failover, response parsing, dilution notation
  - `test/controllers/api/v1/` -- API contract, tenant isolation, idempotency
  - `test/controllers/remedies_controller_test.rb` -- tenant scoping isolation
  - `test/controllers/prescriptions_controller_test.rb` -- deduction + insufficient stock, edit, update (inventory reconciliation), duplicate, cancel
  - `test/models/inventory_adjustment_test.rb` -- adjustment validation, types, scopes
  - `test/controllers/inventory_adjustments_controller_test.rb` -- create, delta, tenant isolation

## Deployment

- Docker image built from `Dockerfile` (multi-stage, ruby slim, jemalloc, vips)
- Runs as the `remedium` service of a Docker Compose file, behind Traefik
- Domain: `homeo.scc.im`
- Traefik handles HTTPS via Let's Encrypt DNS challenge
- Secrets reach the container as environment variables, never through the repository
- Storage volume: `remedium-storage` mounted at `/rails/storage`: databases and photos (backup: see README)
- `bin/docker-entrypoint` runs `db:prepare` (all four databases) + `db:seed` on startup; a failed migration stops the boot

```bash
cd path/to/compose-dir
docker compose build remedium
docker compose up -d --no-deps remedium
docker compose exec remedium bin/rails telegram:set_webhook  # first time or after secret change
docker logs remedium -f                                       # view logs
docker compose exec remedium bin/rails console               # rails console
```

## API and CLI

- `doc/api.md` is the contract. Change it together with the endpoint, its tests, and the CLI.
- Agents driven by their own LLM work on the data directly; only `POST /ask` and photo scans with `analyze: internal` use the app's LLM.
- `Api::V1::BaseController` handles tokens, scopes, errors, pagination, rate limit (120/min per token) and idempotent POSTs. Every lookup goes through `current_family`.
- Every POST accepts an `Idempotency-Key`; the CLI always sends one, so its retries are safe.
- The CLI never prints a token, refuses plain http except to localhost, and never follows redirects.

## LLM Providers

| Provider | Model | Role | Notes |
|---|---|---|---|
| OpenRouter | `nvidia/nemotron-3.5-super-vl:free` | primary, text and photos | Reasoning model: `reasoning.effort=low` is required, otherwise calls take minutes. Free endpoint: expect 429/503 |
| Proton Lumo | `lumo-max` | fallback | `lumo-lite` failed on a real tray |

Measured 2026-12-22: router eval 22/23 for Nemotron (one timeout, mean 2.9 s). Lumo reads a 40-tube tray in 6-8 s with the same accuracy as the previous provider. Nemotron's image input was down that day (`content safety screening is temporarily unavailable`), so photos were served by Lumo.

The free quota is per OpenRouter account and shared by every app that uses the same account.
