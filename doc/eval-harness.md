# LLM Eval + Parse-Regression Harness

Purpose: make a prompt, model or provider change measurable instead of judging
it by eyeballing a handful of runs, as the early ones were (see
`doc/prompt-testing-results.md`).

It has two independent pieces with very different operating modes:

| Piece | Runs in CI? | Network? | Command |
|---|---|---|---|
| Parse-regression suite | **Yes**, every run | No | `bin/rails test test/services/vision/parse_regression_test.rb` |
| `eval:router` / `eval:vision` rake tasks | **No**, on-demand only | Yes (real provider APIs) | `bin/rails eval:router`, `bin/rails eval:vision` |

## 1. CI-safe parse-regression suite

`test/services/vision/parse_regression_test.rb` feeds a fixed set of
REAL-SHAPED raw vision answers through `Vision::BaseAdapter#parse_response`, the
private parser behind `Vision::Adapter#analyze`. Every fixture
lives as a plain-text file under `test/fixtures/files/llm/*.txt`, one response
shape per file:

| Fixture | Shape | Expected outcome |
|---|---|---|
| `clean_array.txt` | bare JSON array | all items parsed |
| `fenced_array.txt` | ` ```json ... ``` ` fenced array | all items parsed |
| `fenced_with_prose_prefix.txt` | prose before the fence ("Here is the JSON:\n\`\`\`json...") | all items parsed (via the outer-bracket-slice fallback) |
| `truncated_array.txt` | array cut off mid-object, missing the final `]` | the complete leading items are salvaged |
| `wrapper_object.txt` | `{"tubes":[...]}` wrapper | unwrapped, all items parsed |
| `empty_array.txt` | `[]` | `[]`, no error (legitimate "found nothing") |
| `garbage_prose.txt` | non-JSON prose, no brackets at all | raises `Vision::TransientError` (never silently `[]` — see the taxonomy comment on `Vision::TransientError` and on `parse_response`) |

No network, no ActiveStorage/Vips, no ActiveRecord writes — pure string-in /
array-out — so it is fork-safe under Rails' parallel test workers and runs in
CI on every push.

### Adding a new regression case

1. Drop a new `.txt` fixture under `test/fixtures/files/llm/` containing the
   raw answer text. An answer that could not be parsed is logged as `Vision:
   unparseable answer` with its first 500 characters.
2. Add a test to `parse_regression_test.rb` that reads the fixture and asserts
   the expected item count/fields, following the lettered pattern already
   there.
3. Run `bin/rails test test/services/vision/parse_regression_test.rb`.

## Choosing a provider

Both rake tasks use the app's own provider chain: `LLM_PROVIDERS` (default
`openrouter,lumo`), skipping providers without a key, with failover from one to
the next. Each result line names the provider and model that answered. To score
one provider on its own, restrict the chain:

```bash
LLM_PROVIDERS=lumo bin/rails eval:router
```

`OPENROUTER_TEXT_MODEL`, `OPENROUTER_VISION_MODEL`, `LUMO_TEXT_MODEL` and
`LUMO_VISION_MODEL` override the model, to compare models of one provider.

## 2. `rake eval:router` — Telegram AI-router intent routing

Scores `Telegram::AiRouter`'s intent routing against a golden set, using the
**exact** production path: `AiRouter#build_messages` (system prompt + user
turn + context-flags line + reinforcement) -> `Telegram::LlmClient#chat` (a
real HTTP call) -> `AiRouter#parse_action` -> `AiRouter#validate_action`. Those
three `AiRouter` methods are private; the task calls them via `send`, the same
pattern the existing test suites use, rather than editing `ai_router.rb`.

### Running it

```bash
export OPENROUTER_API_KEY=...   # and/or LUMO_API_KEY
bin/rails eval:router
```

Without a key set, it prints a one-line skip message and exits 0 — safe to
leave wired into any keyless environment, including CI (it is intentionally
**not** added to CI).

### Golden set format

`test/fixtures/files/eval/router_golden.jsonl`, one JSON object per line:

```json
{"message": "quanta belladonna ho?", "pending_flags": {}, "expected_action": "show_remedy", "expected_params_subset": {"name": "belladonna"}}
```

- `message` — the raw user text.
- `history` — optional: earlier user messages of the same conversation, oldest
  first, all already handled. The router must act on `message` only.
- `pending_flags` — a hash of the server-computed context flags the case wants
  seeded before routing (`{"pending_prescription": true}`, `{"pending_adjustment":
  true}`; `{}` for "nothing pending", which is what all 11 cases seeded from
  `doc/prompt-testing-results.md` use). `pending_scan` is accepted but not
  wired up yet (would need a real `ScanSession`); the task logs a warning and
  ignores it rather than silently skipping the case.
- `expected_action` — must equal `action["action"]` exactly.
- `expected_params_subset` — every key must be present on the live
  `action["params"]`, matched loosely (case-insensitive substring for
  strings, membership for arrays, stringified equality otherwise — see
  `EvalHarness::Router.subset_match?` in `lib/tasks/eval.rake`). Loose on
  purpose: this compares non-deterministic LLM output against a hand-written
  golden set, so brittle exact-match would make the harness flaky rather than
  a useful signal. Only assert the params that actually matter for a case
  (e.g. don't assert `adjustment_type` if the point of the case is the
  language). Do assert `fraction_lost` or `fraction_remaining` when the message
  states a fraction: "lost half" counts from what was left, "half full" from
  the capacity, so mixing them up gives a wrong stock.
  `corrections` (of `scan_correction`) are compared strictly: the same tubes by
  `index`, the same potency and scale, and no field the case doesn't list. Only
  `name` is matched loosely.

The 11 seeded cases are a direct transcription of the "11 messages (Italian +
English)" table in `doc/prompt-testing-results.md` — the harness's first job
is reproducing that hand-run 100%/10.6s-mean-latency result on demand.

Each case creates a throwaway `Family`/`User`/`TelegramConversation` inside an
`ActiveRecord::Base.transaction { ...; raise ActiveRecord::Rollback }` — never
persisted, safe to run against a real (dev/staging) database.

### Adding a case

Append a line to `router_golden.jsonl`. Keep `expected_params_subset` to the
minimum that actually matters for what the case is testing.

### Output

Per-case `PASS`/`FAIL` with the message, actual vs. expected action/params,
and latency; a summary line with pass rate and mean latency:

```
#2 PASS (5.61s, lumo/lumo-max) "quanta belladonna ho?" -> "show_remedy" {"name"=>"Belladonna"} (expected "show_remedy" {"name"=>"belladonna"})
...
eval:router — 11/11 passed (100.0%), mean latency 10.62s
```

## 3. `rake eval:vision` — vision adapter extraction quality

Scores `Vision::Adapter.instance.analyze(image)` against a golden set of expected
`(name, potency, scale)` triples, **after** `RemedyNormalizer.normalize` —
mirroring the real pipeline: `parse_response` already runs `RemedyDictionary`
fuzzy-matching on `remedy_name`, then `ProcessScanJob` runs
`RemedyNormalizer.normalize` on the result before creating each `ScanItem`.
Prints per-image and overall precision/recall.

### Running it

```bash
export OPENROUTER_API_KEY=...   # and/or LUMO_API_KEY
bin/rails eval:vision
```

### Adding a case (bring your own photos)

No tube photos are committed to the repo. To add one locally:

1. Drop an anonymized photo in `test/fixtures/files/eval/` (e.g. `tray_01.jpg`
   — crop out anything identifying).
2. Add an entry to `test/fixtures/files/eval/vision_golden.yml`:

   ```yaml
   tray_01.jpg:
     - name: Belladonna
       potency: "30"
       scale: CH
     - name: Arnica Montana
       potency: "9"
       scale: CH
   ```

3. Run `bin/rails eval:vision`.

With an empty (or comment-only) golden file, or a golden entry whose image
file is missing, the task prints a clear no-op/skip message per case and
never fails — see `test/fixtures/files/eval/README.md`.

### Output

```
tray_01.jpg (6.2s, lumo/lumo-max): precision=0.92 recall=0.88 tp=11 fp=1 fn=1
eval:vision — overall precision=0.92 recall=0.88 (tp=11 fp=1 fn=1)
```

## Why not run the rake tasks in CI

Both hit real, rate-limited or paid, non-deterministic third-party APIs (tens of seconds to
minutes per case for the vision reasoning-model path). CI must stay
network-free and deterministic. The parse-regression suite is the CI-safe
half — it pins the parsing/taxonomy logic that both rake tasks otherwise
depend on implicitly, so a parsing regression is still caught on every push
even though the end-to-end provider-quality check is on-demand only.
