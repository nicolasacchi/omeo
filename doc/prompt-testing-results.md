# Prompt Engineering Test Results — April 2, 2026

## Overview

Tested improved LLM prompts against real production data after applying techniques from
`~/project/research/` (85+ prompt engineering techniques). Two prompts were upgraded:
the Vision prompt (GLM-4.6v, tube photo analysis) and the AI Router prompt (GLM-4.6, Telegram
intent classification).

---

## Test 1: Vision Prompt (GLM-4.6v)

### Changes Applied
| Technique | What Changed |
|-----------|-------------|
| Identity framing | Added "You are an expert homeopathic remedy label reader" |
| Structured sections | Split into APPROACH, FIELDS, VISUAL CUES, EXTRACTION RULES, FORMAT |
| Reasoning guidance | "Scan entire image, count tubes, extract left-to-right top-to-bottom" |
| Few-shot example | Added 3-tube JSON example with correct format |
| Strict typing | "confidence must be a number 0.0-1.0 (NOT a string)" |

### Test: Session 8 image (real user photo, 286K base64, 1024px)

| Metric | Old Prompt (Mar 30) | New Prompt (Apr 2) |
|--------|--------------------|--------------------|
| Results count | 48 | 48 |
| Response time | 423s | 446s |
| Confidence format | Mixed ("High", 0.9) | All numeric (0.9, 0.8, 0.7) |
| Potency accuracy | "MKMK", "XMKXMK" errors | Clean "MK", "XMK" values |
| Brand detection | Many empty brands | Better brand attribution |
| Null handling | Nulls passed through | Nulls correctly filtered |

### Verdict: IMPROVED
- **Confidence format fixed** — no more string values, all 0.0-1.0 floats
- **Potency duplicates eliminated** — "MKMK" → "MK", "XMKXMK" → "XMK"
- **Same detection count** (48 tubes) — no regression in coverage
- **Response time similar** (~7.5 min) — reasoning model speed unchanged

---

## Test 2: AI Router Prompt (GLM-4.6)

### Changes Applied
| Technique | What Changed |
|-----------|-------------|
| Multilingual identity | "You understand messages in any language (Italian, English, etc.)" |
| Action categorization | Grouped into Inventory / Prescriptions / Scan / Other sections |
| Disambiguation rules | Explicit logic for "si"/"yes"/"ok" based on pending context |
| Few-shot examples | 4 examples including Italian messages |
| Stronger reinforcement | Added "Check conversation context for pending confirmations" |
| max_tokens increase | 1000 → 2000 (reasoning model needs room for chain-of-thought) |

### Test: 11 messages (Italian + English)

| Message | Expected Action | Result | Time |
|---------|----------------|--------|------|
| "mostrami l inventario" | show_inventory | show_inventory | 18.0s |
| "quanta belladonna ho?" | show_remedy | show_remedy(Belladonna) | 5.6s |
| "ho perso meta del tubo di arnica 30ch" | adjust_inventory | adjust_inventory(Arnica,30,CH,spillage) | 26.2s |
| "prendi 3 granuli di nux vomica per marco, 2 volte al giorno per 5 giorni" | create_prescription | create_prescription(Nux Vomica,marco,3,2,5) | 21.2s |
| "cosa sta finendo?" | show_stock_alerts | show_stock_alerts | 2.3s |
| "chi sono i membri della famiglia?" | show_members | show_members | 5.1s |
| "ciao come stai?" | reply | reply("Ciao!...") | 20.9s |
| "show me my inventory" | show_inventory | show_inventory | 2.9s |
| "I spilled half of my Sulphur 30CH" | adjust_inventory | adjust_inventory(Sulphur,30,CH,spillage) | 3.7s |
| "si" (no pending context) | reply | reply (correct — nothing to confirm) | 7.3s |
| "grazie mille" | reply | reply | 3.5s |

**Success rate: 11/11 (100%)**
**Average response time: 10.6s**

### Key Fix: max_tokens 1000 → 2000
At max_tokens=1000, Italian messages like "ho perso meta del tubo di arnica 30ch" would fail
because the reasoning model used all tokens on chain-of-thought reasoning, leaving no room for
the actual JSON output. Increasing to 2000 fixed this — all messages now produce valid JSON.

### Verdict: SIGNIFICANTLY IMPROVED
- **Italian fully supported** — all 7 Italian messages routed correctly
- **English still works** — 4/4 correct
- **Adjust inventory works** — both Italian ("ho perso meta") and English ("I spilled half")
- **Disambiguation works** — "si" with no pending context correctly returns reply
- **100% parse success** — no empty content or parse errors (was 82% before max_tokens fix)

---

## Comparison: Before vs After

| Aspect | Before | After |
|--------|--------|-------|
| Vision: confidence type | Mixed string/number | Always numeric |
| Vision: potency accuracy | Duplicated values | Clean values |
| Router: Italian support | Not mentioned in prompt | Explicit + few-shot examples |
| Router: action grouping | Flat list (12 items) | Categorized (4 groups) |
| Router: disambiguation | No rules | Explicit pending-context rules |
| Router: parse success | ~82% (Italian fails) | 100% |
| Router: max_tokens | 1000 (too low for reasoning) | 2000 |

## Techniques from Research That Had Most Impact

1. **Identity framing** (technique #7) — "expert label reader" and "multilingual assistant"
   improved domain focus and language handling
2. **Few-shot examples** — 3-tube JSON example eliminated confidence string format errors;
   Italian message examples improved routing accuracy
3. **Structured sections** — categorized actions reduced ambiguity in action selection
4. **Explicit type constraints** — "confidence must be 0.0-1.0 NOT a string" directly fixed
   a real production bug
5. **max_tokens for reasoning models** — the research noted reasoning tokens count against
   max_tokens; increasing from 1000→2000 was critical for Italian messages

## Techniques Not Yet Applied (Future Work)

- **Prompt caching** — could split static/dynamic sections for API cache optimization
- **Deferred tool loading** — not applicable (only 2 prompts, not a tool-heavy system)
- **Conversation compaction** — could improve long Telegram conversations (currently limited
  to 10 messages)
- **Structured output schemas** — GLM API may support JSON schema enforcement in future

## Automated harness (added 2026-07)

Both this test and the later GLM -> Kimi K2.6 migration were judged by hand-eyeballing a
handful of runs — see `doc/eval-harness.md` for a harness that makes the *next* change
measurable instead of anecdotal. `bin/rails test test/services/vision/parse_regression_test.rb`
is a CI-safe, no-network suite pinning `Vision::BaseAdapter#parse_response` against fixture
responses. `bin/rails eval:router` transcribes the 11-message table above into
`test/fixtures/files/eval/router_golden.jsonl` and reproduces that 11/11 (100%) result against the
live router LLM on demand; `bin/rails eval:vision` scores vision precision/recall against a
YAML golden set. Both rake tasks are network-gated and skip cleanly (exit 0) without an API
key/fixtures, so they're never run in CI.
