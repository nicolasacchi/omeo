# Remedium - Project Memory

## Stack
- Rails 8.1.3, Ruby 3.4.8, SQLite, Tailwind CSS v4
- Devise auth, Solid Queue/Cache/Cable
- telegram-bot-ruby gem (NOT telegram-bot, which is incompatible with Rails 8.1)
- Faraday for HTTP (vision API calls)
- Vision: Kimi K2.6 (Moonshot, instant mode) primary; GLM-4.6V fallback via VISION_PROVIDER=glm
- AI Router: Kimi K2.6 text routing; GLM-4.6 fallback via unsetting AI_ROUTER_* env

## Key Paths
- App: ~/project/omeo
- Traefik: ~/traefik/docker-compose.yml [STALE: file not found]
- Env vars: ~/traefik/.env (REMEDIUM_* prefix)
- namectl: ~/project/dns-tool
- Domain: homeo.scc.im
- Git remote: (private remote)

## Dev Setup
- `bundle config set --local path 'vendor/bundle'` (system gems are read-only)
- Rails binary needs: `export PATH="$HOME/.local/share/gem/ruby/3.4.0/bin:$PATH"`
- Solid Queue runs in Puma: `SOLID_QUEUE_IN_PUMA=true`

## LLM Providers
- See CLAUDE.md § LLM Providers for full details
- Primary: Moonshot Kimi K2.6 at https://api.moonshot.ai/v1/chat/completions [SHIPPED 2026-04-25]
- Fallback: GLM-4.6 (text) and GLM-4.6V (vision) via env flip
- Kimi instant mode: extra_body.thinking.type=disabled (5–20s vision response vs GLM's 3–8min)
- Kimi vision tuning: max_tokens=4000, read_timeout=120s, temperature=0.3
- Kimi text tuning: max_tokens=1500, timeout=30s, temperature=0.3
- Image preprocessing: 1024px + sharpen(sigma:1.0) + JPEG q80 (validated for GLM, revalidate for Kimi)
- KIMI_API_KEY env var shared with hermes service (no REMEDIUM_ prefix needed)
- Kimi prompt tuning: strict-field rules + scale-code recap [SHIPPED 2026-04-25]
- Kimi K2.6 thinking flag location and temperature constraint fix [SHIPPED 2026-04-25]
- Few-shot calibration examples reverted — apples-to-apples test showed regression [2026-04-25]

## Architecture
- See CLAUDE.md § Architecture for full details
- SVG tube visualization: _tube.html.erb with hex-packed globules, 3D gradients, fill levels
- Icon helper: ApplicationHelper#icon with 17 Heroicons Mini inline SVGs
- Family invitations: invite users by email to share inventory [SHIPPED 2026-03-27]
- Scan processing UX improvements for long vision API timeouts [SHIPPED 2026-03-31]
- AI router max_tokens raised to 2000 + prompt test results doc [SHIPPED 2026-04-02]
- LLM prompts improved with research-backed techniques [SHIPPED 2026-04-02]
- Telegram bot UX: vision parsing, multi-member, suggestions, observability [SHIPPED 2026-05-04]

## Security
- See CLAUDE.md § Security for full details
- Key point: no inventory data in LLM system prompt (prevents prompt injection extraction)
- Hardening: transactions, secure_compare, authorization, indexes [SHIPPED 2026-03-26]
- Security and concurrency hardening sweep [SHIPPED 2026-04-24]
- Skip webhook secret guard during Docker asset precompile [SHIPPED 2026-04-24]
- LLM provider switched from GLM to Kimi K2.6 [SHIPPED 2026-04-25]

## Tests
- See CLAUDE.md § Testing for full details
- Minitest (suite grew 100 → 163 in the 2026-05 review)

## Reviews
- [Review 2026-05 deferrals](review-2026-05-deferrals.md) [STALE: file not found] — full-project review fixes (branch review-fixes-2026-05) + what was deliberately deferred (AiRouter decomposition, i18n, CSP unsafe_inline, fill-sort)
