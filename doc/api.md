# Remedium API

JSON API for external agents and the `remedium` CLI. It reads and writes the same data as the web app and the Telegram bot.

Base URL: `https://homeo.scc.im/api/v1`

## Two ways to work

- **Work on the data directly** (every endpoint except `/ask`). No LLM runs on the server. This is the way for a caller that is itself driven by an LLM: it understands the request and calls the endpoint it needs. It can even read tube photos itself and submit what it saw (`analyze: "none"`, see [Scans](#scans)).
- **Let the app's own LLM interpret plain language** (`POST /ask`, and photo scans with `analyze: "internal"`). This is for callers without a model of their own.

## Conventions

- Authentication: `Authorization: Bearer rmd_...`. Create tokens in Settings → API access, or with `bin/rails "api:token[email,name,write]"`. A `read` token can only use GET. A token acts as its user, inside that user's family.
- Requests are JSON (`Content-Type: application/json`), except photo uploads (`multipart/form-data`).
- Success: `{ "data": ..., "meta": {...} }`. Lists are paginated with `?page=` and `?per_page=` (default 50, max 200) and carry `meta: { page, per_page, pages, total }`.
- Failure: `{ "error": { "code": "...", "message": "...", "details": {...} } }`. Codes are stable, messages are for people.
- Times are ISO 8601 with offset, dates `YYYY-MM-DD`. Unknown or empty values are `null`.
- `PATCH` changes only the fields it is given. An explicit `null` clears an optional field.
- Send an `Idempotency-Key` header (any unique string) on every POST. Repeating the request with the same key within 24 hours returns the first answer, with `Idempotency-Replayed: true`, instead of acting twice.
- Limits: 120 requests per minute per token; 10 `/ask` calls and 5 photo analyses per minute per user.

| Status | Codes |
|---|---|
| 400 | `parameter_missing`, `invalid_json` |
| 401 | `unauthorized` |
| 403 | `read_only_token`, `no_family` |
| 404 | `not_found` (also for records of another family) |
| 409 | `already_exists`, `insufficient_stock`, `prescription_not_active`, `scan_not_reviewable`, `scan_not_retryable`, `item_not_unclear`, `reminder_closed`, `in_use`, `request_in_progress` |
| 422 | `validation_failed`, `idempotency_key_reused` |
| 429 | `rate_limited` (with `Retry-After`) |
| 503 | `llm_unavailable` |

## Overview

- `GET /` — name, version and the list of endpoints (`[{ method, path, description }]`).
- `GET /me` — `{ user: { id, email, locale }, family: Family, token: { name, access }, counts: { remedies, low_stock, to_restock, expiring, active_prescriptions, scans_to_review, unclear_tubes, doses_open_today } }`. `expiring` means within 60 days, expired included. `unclear_tubes` counts what `GET /unclear-tubes` lists.
- `GET /activity?limit=50` — newest first, max 200: `[{ kind, at, description, record: { type, id } }]`. `kind`: `prescription_created`, `prescription_cancelled`, `inventory_adjustment`, `scan_session`. `type`: `prescription`, `remedy`, `scan`.

## Family and members

Family: `{ id, name, low_stock_threshold_percent }`

- `GET /family`, `PATCH /family` `{ name?, low_stock_threshold_percent? }`

Member: `{ id, name, active_prescriptions, created_at }`

- `GET /members`, `GET /members/:id`, `POST /members` `{ name }`, `PATCH /members/:id` `{ name }`, `DELETE /members/:id` (their prescriptions stay, without a member) → `{ deleted: true }`

## Remedies

A remedy is one name + potency + scale; tubes of the same remedy share one stock. High potencies have one notation, whatever the label says: `1M K`, `1 MK` and `MK` are potency `MK`, scale `K`; `10 MK` is `XMK` `K`; `50 MK` is `LMK` `K`.

Remedy: `{ id, name, potency, scale, display_name, remaining_granules, total_granules, fill_percent, low_stock, brands: [..], location, expires_on, expired, restock_requested, created_at, updated_at }`

- `GET /remedies` — filters, combinable: `q` (words matched against name, potency and scale), `name` / `potency` / `scale` (exact, ignoring case; `name` also accepts abbreviations and known spelling variants), `location` (exact), `low_stock=true`, `to_restock=true`, `expiring_days=60`. `sort`: `name` (default), `fill`, `recent`.
- `GET /remedies/:id`
- `POST /remedies` `{ name, potency, scale, total_granules, remaining_granules?, brands?: [..], location?, expires_on? }`. `remaining_granules` defaults to a full tube. The name is normalized (`"Bell."` → `"Belladonna"`). `409 already_exists` carries `details: { id: [existing id] }`: add a tube to that one instead.
- `PATCH /remedies/:id` — same fields. To change the stock, prefer an adjustment: it leaves an audit trail.
- `DELETE /remedies/:id` → `{ deleted: true }`. `409 in_use` when it has prescriptions or adjustments.
- `GET /remedies/:id/adjustments` — paginated, newest first. Adjustment: `{ id, type, previous_granules, new_granules, delta, reason, user, created_at }` (`user` is an email or `null`).
- `POST /remedies/:id/adjustments` — `{ type, reason?, <one of> new_granules | delta | fraction_remaining }` → `{ adjustment, remedy }`. `type`: `spillage`, `lost_tube`, `recount`, `damage`, `other`. `delta` is signed; `fraction_remaining` (0–1) is a share of the full capacity. The result must stay between 0 and the capacity.
- `POST /remedies/:id/tubes` `{ granules?, tubes? }` — a newly bought tube: capacity and stock grow and the remedy leaves the shopping list → `{ adjustment, remedy }`. `granules` (per tube) defaults to the brand's usual content, `tubes` to 1; at most 2000 granules in total.
- `PUT /remedies/:id/restock` puts it on the shopping list, `DELETE` takes the request off → Remedy.
- `GET /shopping-list` — paginated remedies running low or requested, each with `reasons: ["low_stock", "requested"]` and `suggested_granules`.
- `GET /dictionary?q=bell` — up to 10 canonical remedy names, best match first: `[{ name, exact }]`. Useful to spell a name before writing it.

## Prescriptions

Prescription: `{ id, status, remedy: { id, display_name }, member: { id, name } | null, granules_per_dose, doses_per_day, days, total_granules, started_at, ends_at, reminders_enabled, reminder_times: ["08:00"], progress: { taken, skipped, scheduled, adherence_percent }, created_by, created_at }`. `status`: `active`, `completed`, `cancelled`.

- `GET /prescriptions?status=&member_id=&remedy_id=`, newest first
- `GET /prescriptions/:id` — plus `reminders: [Reminder]`
- `POST /prescriptions` `{ remedy_id, member_ids?: [..], granules_per_dose, doses_per_day, days, reminder_times?: ["08:00"], reminders?: true }` → array of created prescriptions, one per member. The whole course is deducted from the stock at once. `reminders: true` without times picks sensible ones. `409 insufficient_stock` carries `details: { available: [n], needed: [n] }`.
- `PATCH /prescriptions/:id` — `remedy_id, member_id, granules_per_dose, doses_per_day, days, reminder_times, reminders`; stock is reconciled. Active prescriptions only. `reminder_times: []` or `reminders: false` turns reminders off.
- `POST /prescriptions/:id/cancel` — returns the unused granules to the stock.
- `GET /prescriptions/:id/doses` — paginated `[{ id, status, recorded_at, source, reminder_id, user }]`
- `POST /prescriptions/:id/doses` `{ status: "taken" | "skipped", reminder_id? }` → `{ dose, progress }`. Without `reminder_id` it answers today's latest open reminder, if there is one. Active prescriptions only.

Reminder: `{ id, prescription_id, remedy: { id, display_name }, member, granules, scheduled_at, delivered, outcome: "taken" | "skipped" | null }`

- `GET /reminders?date=2026-12-22` (default today; cancelled prescriptions excluded), `?open=true` for those without an outcome
- `POST /reminders/:id/outcome` `{ status }` → Reminder. Answering again corrects the outcome.
- `POST /reminders/:id/snooze` `{ minutes?: 30 }` (1–720) → Reminder. `409 reminder_closed` once it has an outcome or the prescription is no longer active.

## Scans

A scan is a photo of a tray of tubes, or just a list of tubes, waiting to be merged into the inventory.

Scan: `{ id, status, source, has_image, item_count, known_count, unclear_count, retryable, created_at, updated_at }`, with `items: [Item]` when reading, creating or changing a single scan. `status`: `processing`, `pending_review`, `confirmed`, `cancelled`, `failed`. `known_count` is how many items the inventory already has, `unclear_count` how many could not be read; `item_count` includes both.

Item: `{ id, remedy_name, potency, scale, brand, tube_type, estimated_granules, confidence, known, unclear, note }`. `unclear` and `note` are explained under [Unclear tubes](#unclear-tubes).

- `GET /scans?status=`, newest first; `GET /scans/:id`
- `GET /scans/:id/image?region=X,Y,W,H&rotate=90` — the photo as JPEG, see [Looking closer at a photo](#looking-closer-at-a-photo)
- `POST /scans`
  - with a photo, `multipart/form-data`: `image`, `analyze`. `internal` (default) queues the app's own vision model: poll `GET /scans/:id` until `status` leaves `processing`. `none` stores the photo without analysing it: the caller reads it and adds the items.
  - without a photo, JSON: `{ items: [{ remedy_name, potency, scale, brand?, tube_type?, estimated_granules?, confidence?, unclear?, note? }] }`, at most 100, all or nothing. No LLM involved.
  - Answers `201` with the scan.
- `POST /scans/:id/items` `{ items: [..] }` appends (at most 100 in total), `PATCH /scans/:id/items/:item_id`, `DELETE /scans/:id/items/:item_id` → the scan. Only while `pending_review`, otherwise `409 scan_not_reviewable`. Exception for unclear tubes: a `confirmed` scan still accepts new items if every one of them is unclear, and an unclear item can still be deleted.
- Names, potencies and scales are normalized as for photos (`"10" + "MK"` → `XMK` `K`, `"1M" + "K"` → `MK` `K`, `"30CH"` → `30` `CH`). `scale` is one of `CH K LM DH D X`. Invalid items are refused with `422` and `details: { "items[2].scale": [..] }`.
- `POST /scans/:id/confirm` `{ mode: "new" | "all" }` → `{ scan, added: [{ id, display_name }] }`. **Merging adds granules**, so confirming a second photo of the same tray doubles its stock: `new` adds only remedies the inventory does not have yet. `mode` is required. Unclear tubes are never merged: they stay on the scan and in `GET /unclear-tubes`. A scan with only unclear tubes can be confirmed too and adds nothing.
- `POST /scans/:id/cancel`; `POST /scans/:id/retry` runs the app's vision model again on a failed or empty scan with a photo → the scan

### Looking closer at a photo

`GET /scans/:id/image` without parameters is the whole photo, at most 1600 px. Small labels need more detail, so parts can be cut from the original:

- `region=X,Y,W,H` — left, top, width and height of the part, as fractions from 0 to 1 of the photo as it is shown upright.
- `rotate` — `0`, `90`, `180` or `270` degrees clockwise, applied after cutting. `region` always refers to the photo before this turn.

The part is enlarged up to four times, to at most 1600 px. A region that reaches outside the photo or any other rotation is refused with `422`.

Example: in the overview, a tube lies on its side in the lower right corner; its label starts at 60% of the width and 75% of the height and covers 30% by 20% of the photo. This returns just the label, turned upright:

```
GET /scans/12/image?region=0.6,0.75,0.3,0.2&rotate=90
```

### Unclear tubes

A tube whose label can't be read completely is recorded as unclear instead of being guessed or left out. It never reaches the stock until someone holding the tube says what it is.

- Send it with `unclear: true` and a `note` (at most 200 characters) on what is visible: cap colour, partial text, why it can't be read. `potency` and `scale` may then be missing. `remedy_name` is what is readable, or `"?"`; it is stored as written, not matched to a remedy.
- An item without potency, scale or a readable name is always unclear. A complete item can be marked unclear as well, when its name is in doubt. Without `unclear: true`, an incomplete new item is refused with `422`.
- `PATCH /scans/:id/items/:item_id`: filling in what is missing clears `unclear`, unless the same request sets it. Clearing potency or scale with `null` makes the item unclear.
- `GET /unclear-tubes` — paginated items of all scans that are `pending_review` or `confirmed`, newest scan first, each with `scan: { id, status, has_image, created_at }`.
- `POST /scans/:scan_id/items/:id/identify` `{ remedy_name?, potency?, scale?, brand?, tube_type?, estimated_granules? }` → `{ scan, remedy: { id, display_name } | null }`. Send what was missing or wrong; the rest stays as recorded. If the recorded name could mean several remedies or none (`"Natrum"`, `"Vomica"`), `remedy_name` is required. In a `confirmed` scan the tube is added to the stock at once and `remedy` is the one it was added to, even if the inventory already had it. In a scan still under review `remedy` is `null` and the confirm adds the tube. `422` names what is still missing or invalid. `409 item_not_unclear` when the tube was already identified, `409 scan_not_reviewable` for any other scan status.

### Reading a photo as an agent

1. `POST /scans` with the original photo and `analyze: "none"`, then look at the overview, `GET /scans/:id/image`, and count the tubes.
2. Where labels are small, fetch overlapping parts with `region` (for example quarters of 0.55 by 0.55), and single labels with a smaller region and `rotate`.
3. `POST /scans/:id/items` with one item per tube. Never guess: what is still unreadable goes in with `unclear: true` and a `note`.
4. Check the scan, then `POST /scans/:id/confirm` with `mode: "new"`.
5. Ask the person about the tubes in `GET /unclear-tubes`, now or days later, and complete each with `identify`. `DELETE` the ones that are already in the stock or no longer exist.

## Ask the app's LLM

- `POST /ask` `{ text }` (max 500 characters, any language) → `{ replies: [{ text, choices: [{ label, choice }] }], action, model }`. The reply uses the user's language. `action` is what the model decided to do, e.g. `create_prescription`. Actions that change stock are not executed at once: they come back with `choices`.
- `POST /ask/choice` `{ choice }` — executes one of the offered choices → `{ replies: [..] }`. `404 not_found` when it is unknown. Answering "yes" through `/ask` works too. A proposal expires after 10 minutes.
- `503 llm_unavailable` when no provider answered.
- The conversation is separate from the Telegram one.
