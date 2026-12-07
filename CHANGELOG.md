# Changelog

## 0.5.0 — 2026-12-xx

Modernization release: Claude Code + Codex, Google Ads API v26, and a two-phase apply layer that
agents can't self-confirm.

### Breaking changes / migration
- **Install target moved.** `./install.sh` now installs into `~/.claude/skills` (Claude Code) as a kit
  home (`google-ads/`) plus one skill folder per sub-skill; `--codex` also installs into
  `${CODEX_HOME:-~/.codex}/skills`; `--target DIR` for anything else. The `auto`/legacy-host modes are gone.
- **Move your workspace.** `workspace/ads/` now lives in your project folder, not in the install dir.
  If you used the old installer, your reversal registry is under the old install's `workspace/`;
  `install.sh` prints the exact `mv` command (it never moves it for you).
- **Apply is plan → commit.** `gads-apply.sh plan <draft>` then `gads-apply.sh commit <plan-id> --confirm <code>`.
  The old `gads-apply.sh <draft>` still works for humans at an interactive terminal only (reads `/dev/tty`,
  never stdin; refuses without a TTY). Same for `gads-undo.sh`.
- **Manifest and approval required.** `plan` reads only the `## Apply Manifest` (schema `0.3`) and requires
  `approved_by`/`approved_at` (or `Status: approved`). Legacy drafts: run `gads-apply.sh convert <draft>`
  and paste the reviewed block in.
- **`--force` is gone**; `--override-cooldown` only overrides the budget cooldown and is recorded.
  Budget commits use `--confirm-budgets` instead of typing "confirm budgets".
- **Developer token optional.** Leave `GOOGLE_ADS_DEVELOPER_TOKEN` unset (sunset by Google).
- **Token cache moved** from `/tmp` to `${XDG_CACHE_HOME:-~/.cache}/google-ads-copilot/` (mode 600).
- `scripts/test-mcp.sh` is now `scripts/gads-doctor.sh` (the old name still works).
- `gads-smoke-test.sh` needs `--live --customer CID --campaign-id ID` and a typed confirmation.

### Platform
- Targets Claude Code, Codex, and any agent that reads `SKILL.md` folders; legacy host support removed.
- `install.sh` / `uninstall.sh` rewritten (`--target`, `--codex`, `--agents`/`--no-agents`, `--dry-run`,
  bundle installs); uninstall refuses on a kit home that still holds a `workspace/`.
- Every `SKILL.md` has a host-neutral description and a "Kit files" block, and refers to kit files as `<kit>/…`.
- Subagents install as `~/.claude/agents/google-ads-*.md`.
- `CLAUDE.md`, `AGENTS.md`, `VERSION`; release bundles read `VERSION`, ship `tests/`, and drop maintainer docs.

### API
- Google Ads REST pinned to **v26** (`data/api-versions.json` records sunset months; `check-api-version.sh`
  fails within 90 days of sunset). Stale version folklore removed from docs.
- `google-ads-mcp` pinned to `0.0.6` with a read-only `tools_config.yaml`; new tool names
  (`customers_list_accessible_customers`, `search_search`, `metadata_get_resource_metadata`).
- One HTTP layer (`scripts/lib/http.sh`): secrets never on argv, offline guard (`GADS_OFFLINE=1`), mock mode,
  one-line error summaries with special cases for a sunset version and `CLOUD_PROJECT_NOT_APPROVED_FOR_PRODUCTION`.
- Read scripts call REST + GAQL directly (no third-party MCP CLI).

### Safety
- Six invariants, verbatim in `APPLY-LAYER.md`, `CLAUDE.md`, `AGENTS.md`, and the apply skill.
- `plan`: strict all-or-nothing manifest validation, approval + account checks, live pre-state, `validateOnly`
  for every mutation, a checksum-derived confirm code, 15-minute expiry.
- `commit`: refuses on wrong code / expiry / edited draft / recommit / `GADS_READ_ONLY=1`; re-reads live state
  and skips drifted actions; logs each action immediately; exit 4 on partial.
- Undo uses the same plan → commit flow, verifies, logs, and unwinds stacked budgets newest-first.
- `GADS_READ_ONLY=1` kill switch; README permission snippet for a harness-level prompt.

### Fixes
- F1 API pinned to a supported version (v26).
- F2 Mutation errors keep the response body; duplicate negatives detected by `errorCode`.
- F3 Confirmation can no longer come from stdin; drafts must be approved.
- F4 Already-paused targets become `noop`, so undo never re-enables a pause the kit didn't make.
- F5 Undo verifies and writes the audit log; unverified undos stay active.
- F6 Invalid manifest actions are reported, never silently dropped.
- F7 Legacy parser keeps the last line of a section and never infers a campaign.
- F8 Smoke test requires explicit targets and a typed confirmation, and restores via a trap.
- F9 Kit home / workspace split; budget gates read the real workspace.
- F10 Client identifiers removed from current files; private denylist replaces the inline grep.
- F11 Private, keyed token cache; refresh body sent from a file.
- F12 Read layer ported to REST; doctor replaces the old MCP test script.
- F13 Developer token optional everywhere and never printed.
- F14 Lookup/verify errors are errors, not "not found"; a lookup error aborts the plan.
- F15 bash 3.2 compatible (no `${x,,}` / `${x^^}`).
- F16 Documented guardrails now exist (50-action cap, account match, duplicate pre-check, ENABLED check).
- F17 Budget cooldown keyed by account + campaign id; undone changes still count.
- F18 Evals call the real plan path; the classifier section is labelled a toy smoke test.
- F19 Operator comes from `GADS_OPERATOR` / git / `$USER`.
- F20 `list-customers.sh` error handling works under `set -e`.
- F21 Registry writes are atomic under a lock; reversal ids are `rev-YYYYMMDD-<hex>`.

### Tests / CI
- Offline suite in `tests/` (HTTP, parse, plan, commit, undo, smoke guard, token, install, retrieval, docs,
  privacy) with mocked HTTP that fails on any unmocked request.
- GitHub Actions on ubuntu-latest and macos-latest (`/bin/bash` 3.2): shellcheck, syntax, tests, evals,
  reproducible examples. Weekly API-version watch.
- `scripts/build-examples.sh` regenerates the apply/undo/budget transcripts deterministically
  (`GADS_NOW`, `GADS_ID_SEED`).

### StealAds (optional)
- `google-ads/references/competitor-messaging-stealads.md`: optional, read-only, budget-capped competitor
  Meta messaging as extra evidence for RSA copy, kept separate from search-term evidence. No spend.

## 0.4.0 — Public Alpha (Builder Preview) — 2026-03-15

### Highlights
- **All three layers are live.** Read → Draft → Apply — the full architecture is operational with real write-back to Google Ads API v20.
- **Publish-prep polish pass.** Public-facing materials sanitized, demo workflow defined, examples curated.

### Apply Layer (v1)
- CLI scripts for safe write-back: `gads-apply.sh`, `gads-undo.sh`, `gads-review.sh`, `gads-status.sh`, `gads-smoke-test.sh`
- v1 scope: add negative keywords (campaign + ad group), pause keywords, pause ad groups
- Full safety model: dry run → human confirm → execute → GAQL verify → audit trail → reversal registry
- Bash + curl + jq only — no Python/Node runtime dependency
- API v20 (v18 sunset, v19 unstable)
- End-to-end write cycle proven on live accounts

### New Skills
- `google-ads-apply` — safe write execution with draft parsing
- `google-ads-draft-summary` — prioritized summary of all pending drafts with apply order
- `google-ads-landing-review` — landing page → conversion path diagnosis (Two-Fork model: tracking vs UX)

### New Documents
- `OPERATOR-PLAYBOOK.md` — full operator workflow loop (connect → apply → undo)
- `DEMO-WORKFLOW.md` — blessed happy-path walkthrough for demos and onboarding
- `PUBLISH-CHECKLIST.md` — sanitization and release checklist

### Infrastructure
- `.gitignore` — covers credentials, live workspace data, internal-only files
- `examples/internal/` — real-account test examples separated from public-facing examples
- Sanitized all public-facing docs (README, OPERATOR-PLAYBOOK, ARCHITECTURE, examples)

### Pause Support
- Keyword pause + ad group pause fully scaffolded (parser, template, validation, verification)
- Pause draft template: `drafts/templates/pause-draft.md`

---

## 0.3.0 — Connected Mode Live Testing — 2026-03-14

### Highlights
- First live connected-mode tests against real Google Ads accounts
- Intent Map validated on real data — confirmed as most valuable artifact
- Connected-mode onboarding via `google-ads-connect` skill

### Connected Mode
- `google-ads-connect` skill: first-time setup, health check, account selection
- Customer discovery via `list_accessible_customers`
- Account fingerprint written to `workspace/ads/account.md`
- Date range fallback chain: LAST_30_DAYS → LAST_90_DAYS → LAST_12_MONTHS → all time
- `keyword_view` supplementation alongside `search_term_view`
- PMax search-term fallback documentation + probe script using `campaign_search_term_view`
- `campaign_search_term_insight` caveat documented: requires filtering to a single campaign id

### Intent Map Validation
- Tested against real accounts in connected mode
- Framework transfers well across industries (SaaS, local services, B2B equipment)
- Structural implications section is the key differentiator
- Documented as the most valuable analytical artifact in the package

### Tracking Confidence
- Explicit threshold rubric with decision matrix
- Tracking confidence gates budget/bid decisions (LOW/BROKEN blocks scaling)
- Conv:all_conv ratio threshold (2x = healthy)
- Store visit pollution detection

### Negative Lifecycle
- Three-section template: Add, Remove, Narrow/Move
- Catches harmful existing negatives
- Keyword cross-referencing: identifies which keywords generate waste

### Landing Page Diagnosis
- Two-Fork model: Fork A (tracking broken?) → Fork B (UX broken?)
- Scenario classification: tracking-only, UX-only, both, traffic quality
- Conversion path walking: traces click → landing → CTA → form → conversion

---

## 0.2.0 — Three-Layer Wiring

### Highlights
- Defined Read → Draft → Apply three-layer architecture
- All skills wired with connected + export mode
- Draft system with templates, lifecycle, and queue

### Architecture
- `ARCHITECTURE.md` — full design document
- Connected mode: GAQL queries via `googleads/google-ads-mcp` MCP server
- Export mode: graceful fallback to CSV/paste data
- Draft system: templates, lifecycle, index, dependency tracking

### Skills
- All 11 original skills updated with data acquisition + draft output
- Orchestrator updated with data + draft protocols
- Tracking confidence flows through to gate budget decisions

### Data Layer
- `data/mcp-config.md` — MCP server setup instructions
- `data/gaql-recipes.md` — GAQL query library per skill
- `data/export-formats.md` — manual export specifications

---

## 0.1.0 — Initial Package

- Package skeleton with orchestrator and core skills
- Reference playbooks: operator thesis, intent map, query patterns, negatives, tracking, structure, RSA, budget
- Workspace memory templates
- Eval scaffold
- Specialist agents
