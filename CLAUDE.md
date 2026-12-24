# Remedium - Development Guide

Remedium keeps a family's homeopathic remedies: stock, prescriptions, reminders, photos of tubes. The app holds data, rules and reminders. Whatever takes interpretation (reading a photo, understanding a request) is done outside, by the person's own agent through the API or the `remedium` CLI. Don't add it here.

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
bin/build-cli              # Build the Go CLI into cli/bin/remedium
bin/build-cli --release public/cli   # What the app offers for download; the Docker build does this
(cd cli && go vet ./... && go test ./...)  # CLI checks
bin/rails "api:token[email,name,write]"    # Issue an API token (printed once)
bin/rails "account:reset_link[email]"      # Print a password reset link (valid once, 6 hours)
```

> **Wrong Ruby version?** A shell without mise activated finds the system Ruby and Bundler stops.
> Prefix the command: `mise exec -- bin/rails test`. The git hooks do this on their own.

> **Parallel-test fork-safety:** libvips is NOT fork-safe once initialized.
> Minitest forks parallel workers *after* loading every test file, so NEVER call
> `Vips::Image.*` in a class-body constant — initialize it lazily inside
> setup/tests, or the forked workers deadlock. (See `test/services/scan_photo_test.rb`.)

## Architecture

### Multi-Tenant Scoping
- All data scoped to `current_user.family` via `Tenantable` concern (`app/controllers/concerns/tenantable.rb`)
- `Current.family` set on every request (`app/models/current.rb`). `Current.via` is the name of the API token behind it, nil for a person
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
- `Prescription` -- deducts `granules_per_dose * doses_per_day * days` from remedy. `.prescribe!` (create, multi-member, all or nothing) and `#revise!` (edit) are the only write paths for web and API; `#log_dose!` ties a dose to today's open reminder so it is not counted twice. Supports edit/update with inventory reconciliation, duplicate (represcribe), and cancel.
- `ScanSession` -- a photo (ActiveStorage), a list of tubes, or both; status enum, has many `ScanItem`s
- `ScanItem` -- one tube as somebody read it from its label. `unclear` when name, potency or scale can't be read (see Scan Flow)
- `InventoryAdjustment` -- audit log of stock changes: the types a person picks (`MANUAL_TYPES`: spillage, lost_tube, recount, damage, other) and those the app writes (restock, prescription_cancelled, finished). Records previous/new granules, delta, reason, user.
- `DoseEvent` -- adherence record (taken/skipped; web/telegram/api source) tied to a prescription, at most one per reminder (`Reminder#record_outcome!`, unique index). Powers course progress and adherence %.
- `ApiToken` -- bearer token of an external agent or the CLI; acts as its user, `read` or `write`, only a SHA-256 digest is stored.
- `RecordedVia` (concern) -- fills `via` with the token's name on adjustments, prescriptions, doses and scans, so the family can tell an agent's work from its own
- `PushSubscription` -- a browser Web Push (VAPID) endpoint for a user. Reminders fan out to Telegram AND web push.

### Dashboard, Lifecycle & Reminders
- **Dashboard** (`dashboard#index`, authenticated root) -- today's due doses, photos to read, scans to review, active-course count, low stock, quick actions; `dashboard#activity` is a merged reverse-chron family feed (prescriptions, adjustments, scans).
- **Prescription lifecycle** -- `CompletePrescriptionsJob` (hourly) flips `active -> completed` when `started_at + days` elapses (pure status transition, no granule restore).
- **Reminders add up to doses** -- a course runs for whole days from its start, so times already past on the first day come due on the extra last one: with one time per daily dose there are as many reminders as doses deducted.
- **Reminders are multi-channel** -- `CheckRemindersJob` claims each due reminder once (CAS) then fans out to Telegram (if linked) AND web push (if configured+subscribed). If the user has NO channel, it SKIPS without claiming (so nothing is silently swallowed). Prunes 410/404 push subs. `Reminder.due` ignores cancelled prescriptions and anything older than 3 hours (no burst after downtime). Telegram reminders carry Taken / Skipped / Later buttons.
- **Web Push** -- VAPID keys from `VAPID_PUBLIC_KEY`/`VAPID_PRIVATE_KEY`/`VAPID_SUBJECT` (app boots fine without them; `WebPushConfig.configured?`). Subscribe UI in Settings; `push_controller.js` + service-worker push handlers.
- **Low-stock cooldown** -- `Remedy#last_low_stock_alert_at` suppresses repeat alerts for 24h; resets when stock recovers.

### Concurrency (single-use claims)
Whatever may happen only once is claimed by compare-and-swap, an `update_all` that must hit exactly one row: `ScanSession#confirm_and_merge!` (status), `ScanItem#identify!` (unclear flag), `CheckRemindersJob#deliver_reminder` (`delivered_at`). Mirror this pattern for any new single-use action. SQLite has no row locks, but Rails opens transactions with BEGIN IMMEDIATE: `lock!` INSIDE a transaction re-reads safely, a value read before it may be stale.

### i18n
- Bilingual EN/IT. `config.i18n.available_locales = [:en, :it]`, `fallbacks = true` (partial IT is safe — falls back to EN, never raises). Per-request locale from `user.locale` -> `Accept-Language` -> default (ApplicationController `around_action`). Language selector in Settings. Bot messages use the linked user's locale. API and CLI texts are English only. `test/i18n_parity_test.rb` asserts zero key gaps between EN and IT.

### Scan Flow
1. A photo arrives. Web and API store it as `pending_review` at once. The bot creates the scan as `processing`, and `FetchTelegramPhotoJob` downloads the photo and moves it to `pending_review`. `processing` means nothing else than "the photo is on its way from Telegram", `failed` that it never arrived
2. `ScanSession.to_read` / `#to_read?`: under review, with a photo and without items. Somebody has to read it, usually the person's agent
3. The reader adds one item per tube (`#add_items!`). `TubeReading` checks and normalizes each reading; all or nothing
4. `#would_add` says what confirming would do, per remedy: tubes, granules, stock now and after. Web, API and CLI show it BEFORE the confirmation
5. The person confirms everything, or only what the inventory does not have (`#confirm_and_merge!(user:, only_new: true)`), and `InventoryMerger` merges it, in the name of whoever confirms. Merging ADDS granules: a second photo of the same tray must use only-new
6. A tube that can't be read is recorded as `unclear` with a `note`, never guessed, never dropped, never merged. It stays listed (`GET /api/v1/unclear-tubes`, `remedium scans unclear`) also after the scan is confirmed, until `ScanItem#identify!` completes it and adds it to the stock once. `ScanItem` keeps the invariant on save: missing name, potency or scale means unclear

`ScanPhoto` cuts and turns close-ups from the original file (`GET /api/v1/scans/:id/image?region=X,Y,W,H&rotate=`) and refuses photos that would take too much memory to decode. Always check with it before anything decodes a photo, and decode with `Vips::Image.thumbnail_buffer` (shrink on load), never `new_from_buffer` + `thumbnail_image`. Photos sent through Telegram arrive reduced to about 1280 px, unless they are sent as a file.

### Inventory Adjustments
- `Remedy#adjust_stock!`, `#add_tube!` and `#finish!` change the stock and write the `InventoryAdjustment` in one transaction. Use them instead of setting `remaining_granules`
- Web: `InventoryAdjustmentsController`, form and log on the remedy page. API: `POST /remedies/:id/adjustments`, `/tubes`, `/finish`

### Names and Dilutions
- `TubeReading.canonical_dilution` gives every dilution one notation (`10 MK` -> `XMK K`, `1M K` -> `MK K`); `Remedy` applies it before validation and in `with_dilution`, or one remedy would be stocked twice
- `app/services/remedy_normalizer.rb` -- abbreviations and spelling variants. `RemedyNormalizer.normalize` is the ONLY way a written name becomes a stored one
- `app/services/remedy_dictionary.rb` -- 500+ remedy names from Boericke's Materia Medica. `.exact` knows complete names and known variants, `.find_match` also unique beginnings and misspellings, never a guess between two remedies
- `app/services/inventory_merger.rb` -- finds or creates the remedy, adds the tube (`add_tube!`), appends the brand

### Telegram Bot
Three jobs, none of which interprets anything: dose reminders, an inbox for photos, a stock lookup.
- `app/controllers/telegram_webhook_controller.rb` -- entry point, `POST /telegram/webhook`. An `update_id` already seen is dropped (Telegram re-sends when an answer is slow)
- **Reminders** -- `Telegram::Keyboards` builds the buttons, `Telegram::Callbacks` handles the presses. A button carries the id of its reminder (`dose:taken:7`), so an old one never acts on something newer. Dose buttons stay after the answer, to correct it. Any other button changes nothing
- **Photos** -- each photo of an album is a scan of its own. The answer comes once the photo is stored, with the number to tell the agent
- **Text** -- `Telegram::StockLookup` answers with the family's matching remedies. Text never changes the stock. `/start`, `/link` and `/help` are the only commands
- `app/services/telegram_notifier.rb` -- wrapper of the Telegram API (HTML parse mode); escape every value that comes from data with `TelegramNotifier.escape_html`. It also keeps the bot token out of errors
- `config/initializers/telegram_bot.rb` -- `require 'telegram/bot'` (explicit require needed)

### Security
- **Sign-up by invitation**: `ApplicationController#sign_up_allowed?` needs an open, valid `FamilyInvite` (or an installation without users); the account always gets the invited address
- **Webhook auth**: `X-Telegram-Bot-Api-Secret-Token` header verified on every request
- **Rate limiting** -- API requests per token; web uploads, Telegram photos and lookups per user; `/link`, `/start` and unlinked chats per chat (dropped silently over the limit). The numbers are the `*_PER_MINUTE` constants of the controllers. Throttle every new path that does work for a stranger or stores files
- **Login brute-force**: Devise `:lockable` (10 attempts, 15-min time unlock). The lock stops only password checks: signed-in and remembered devices go on, or a stranger could keep the owner out (`User#valid_for_authentication?`)
- **Password reset**: by e-mail only when `SMTP_ADDRESS` is set (`ApplicationController#mail_deliverable?`); otherwise `account:reset_link`
- **Text is data** -- names, notes, brands and reasons may come from a photo or an agent: limit their length, escape them wherever they are shown
- **Scan ownership**: every lookup goes through the user's family
- **Public pages** -- `/llms.txt` and `/cli/install.sh` (`AgentsController`) use no session and show no data. The installer contains the requested address, so `config.hosts` must stay strict and the answer uncached
- **Account deletion** removes the login only: prescriptions, doses, scans and adjustments are nullified (`user_id` nullable), so `record.user` can be nil everywhere. A new `user_id` column needs an association in `User`, or its foreign key makes the deletion fail
- **Image DoS**: `ScanPhoto` refuses a photo by its header before anything decodes it (see Scan Flow)
- **No personal data in the repo**: no real names, prescriptions, tube photos, tokens, server addresses or home paths, in docs, fixtures and commit messages alike. Examples use invented people (Marco, Sofia)

### Background Jobs (Solid Queue)
- `FetchTelegramPhotoJob` -- downloads a photo sent to the bot, with retries, and tells the sender the result
- `CheckRemindersJob` -- every 1 min, multi-channel due-reminder delivery (Telegram + web push), claim-once CAS
- `CompletePrescriptionsJob` -- hourly, `active -> completed` when the course elapses
- `ReapStuckScanSessionsJob` -- every 5 min, fails scans whose download got lost (killed job)
- Schedules: `config/recurring.yml`. Queues: `config/queue.yml`; the default queue is polled every 30 s on purpose (slow HDDs), and a queue that is not listed there never runs
- Runs in Puma process via `plugin :solid_queue` when `SOLID_QUEUE_IN_PUMA=true` (NOTE: the guard is `if ENV["SOLID_QUEUE_IN_PUMA"]` — Ruby-truthy for ANY non-empty string incl. `"false"`; unset it, don't set it to false.)
- The queue, cache and cable databases have their own schema files and migrations (`db/queue_migrate`, `db/cable_migrate`). `bin/rails db:prepare` covers all of them. After a Solid gem update run its `update` generator and check what it adds.

## Key File Paths

```
app/controllers/concerns/tenantable.rb         # Multi-tenant scoping
app/models/scan_session.rb                     # Photo -> items -> confirmation
app/models/tube_reading.rb                     # Checks and normalizes one label reading
app/services/scan_photo.rb                     # Close-ups, size check before decoding
app/services/telegram/                         # Dose buttons, stock lookup
app/controllers/api/v1/                        # JSON API (contract: doc/api.md)
app/serializers/api/                           # JSON shapes
cli/                                           # `remedium` CLI (Go, standard library only)
app/models/cli_release.rb                      # The CLI builds in public/cli
app/controllers/agents_controller.rb           # /llms.txt and /cli/install.sh
app/controllers/api_tokens_controller.rb       # Creates a token together with its handoff
app/views/api_tokens/_handoff.{en,it}.text.erb # The text for the agent: same commands and rules in both
app/services/inventory_merger.rb               # Scan -> inventory merge logic
app/services/remedy_normalizer.rb              # Name normalization
app/services/remedy_dictionary.rb              # 500+ remedy names + matcher
app/services/telegram_notifier.rb              # Telegram API wrapper
app/services/low_stock_checker.rb              # Alerts after prescription deduction
app/controllers/telegram_webhook_controller.rb # Bot webhook (with secret auth)
app/jobs/fetch_telegram_photo_job.rb           # Photo from Telegram -> scan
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
  boots Puma in development on port 3009 with Tailwind built and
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
  - `test/models/tube_reading_test.rb` -- checks on a reading, dilution notation
  - `test/models/scan_session_test.rb` -- items, what confirming would add, confirming once
  - `test/controllers/api/v1/` -- API contract, tenant isolation, idempotency
  - `test/controllers/agents_controller_test.rb` -- runs the installer script against a fake release
  - `test/controllers/remedies_controller_test.rb` -- tenant scoping isolation
  - `test/controllers/prescriptions_controller_test.rb` -- deduction + insufficient stock, edit, update (inventory reconciliation), duplicate, cancel
  - `test/models/inventory_adjustment_test.rb` -- adjustment validation, types, scopes
  - `test/controllers/inventory_adjustments_controller_test.rb` -- create, delta, tenant isolation

## Deployment

- Docker image built from `Dockerfile` (multi-stage, ruby slim, jemalloc, vips). A Go stage builds the CLI into `public/cli`; Ruby and CLI changes don't invalidate each other's layers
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
- `GET /me` is what an agent reads first: counts, `attention` (what waits for somebody, with ids) and the CLI version on offer (`Api::FamilyOverview`). Keep it cheap and complete: agent platforms may ask the person about every call that isn't a GET, so what a write will do must be visible in a read before it, and a GET must never change anything.
- `Api::V1::BaseController` handles tokens, scopes, errors, pagination, rate limit (120/min per token) and idempotent POSTs. Every lookup goes through `current_family`.
- Every POST accepts an `Idempotency-Key`; the CLI always sends one, so its retries are safe.
- The CLI never prints a token, refuses plain http except to localhost, and never follows redirects. It accepts any token without judging its form: agent platforms hand out stand-ins and replace them on the way.
- The version of the CLI is a hash of the CLI's sources (`bin/build-cli`): it changes with them, not with the Go version that builds them. `remedium status` points out a newer one.
