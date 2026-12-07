# CLAUDE.md

Guidance for Claude Code (and other coding agents) working **on** this repository. Agents *using* the kit should read `google-ads/SKILL.md` and `skills/*/SKILL.md`; see also [AGENTS.md](AGENTS.md).

## What this repo is

Google Ads Copilot is a skill kit for Claude Code and Codex: an orchestrator skill (`google-ads/`), 15 sub-skills (`skills/google-ads-*`), Claude Code subagents (`agents/`), and a bash + curl + jq layer (`scripts/`) that reads from and — only through the audited apply layer — writes to live Google Ads accounts via the REST API (pinned version in `data/api-versions.json`, `v26` as of 2026-12-07).

The flow is **Read → Draft → Apply**: skills analyse data and write drafts into the user's `workspace/ads/`; a human approves a draft; `gads-apply.sh plan` / `commit` make the change; `gads-undo.sh` reverses it.

## Safety invariants (non-negotiable)

1. Nothing changes a live account except `gads-apply.sh commit` and `gads-undo.sh commit`.
2. Every commit needs a plan that was created from an **approved** draft, made in the last 15 minutes, whose checksum the human confirmed.
3. Before every mutation, read the target's live state and check it against the plan. If anything drifted, stop.
4. Every mutation is validated server-side (`validateOnly`) at plan time, verified after commit, and logged (attempts and failures included).
5. Every applied change has a reversal record with its before-state, and undo follows the same plan → commit flow.
6. Agents never type or pass a confirmation the human didn't give in this conversation.

Corollaries for code changes:
- Never add a write path that bypasses `gads-apply.sh commit` / `gads-undo.sh commit` (the smoke test is the one owner-run exception and has its own TTY + restore guard).
- Confirmation is read from `/dev/tty` or passed as `--confirm <code>` — never from stdin.
- `GADS_READ_ONLY=1` must keep blocking every commit path and the smoke test.
- Secrets never go on a command line (`curl -H @file`, `--data-binary @file`) and never into logs.

## Kit home vs workspace

- **Kit home** (`<kit>`): where the kit is installed (`~/.claude/skills/google-ads`, `~/.codex/skills/google-ads`) or the repo root in a checkout. `scripts/gads-home.sh` prints it. `install.sh` assembles it; it holds no user data.
- **Workspace**: `workspace/ads/` in the user's current project (or `--workspace DIR` / `GADS_WORKSPACE`). Drafts, the audit trail, plans and the reversal registry live there. Scripts never create it inside the kit; `plan`/`commit`/`undo` fail closed (exit 2) when it is missing.
- Private state: `~/.config/google-ads-copilot/` (credentials, env.sh), `~/.cache/google-ads-copilot/` (token cache), `~/.local/state/google-ads-copilot/`.

## Common commands

```bash
./scripts/gads-doctor.sh [--customer CID]     # environment + API check (read-only)
./tests/run.sh                                # offline test suite (mocked HTTP)
python3 -B evals/run.py                       # evals (offline)
git ls-files '*.sh' | xargs shellcheck -S warning
./scripts/build-examples.sh                   # regenerate examples/ (deterministic)
./install.sh --target /tmp/x --dry-run        # installer preview
```

## Testing rules

- **Never call a live API from tests, evals, examples or CI** (Google Ads, OAuth, StealAds, anything). `GADS_OFFLINE=1` makes the HTTP layer refuse network calls; tests use `GADS_HTTP_MOCK_DIR` fixtures (see `scripts/lib/http.sh` for the fixture format).
- No real customer IDs or secrets in fixtures. Allowed sample IDs: `1234567890`, `0000000000`, `1112223333`. `tests/test_privacy.sh` enforces this.
- Bash must run on macOS `/bin/bash` 3.2: no `${x,,}`, `${x^^}`, `mapfile`, `declare -A`, `&>>`, negative array indices, and guard empty arrays under `set -u`.
- Deterministic output: use `gads_now_iso` / `gads_now_epoch` (honour `GADS_NOW`) and `gads_new_hex` (honours `GADS_ID_SEED` when `GADS_NOW` is set — test-only).
- New behaviour in the apply layer needs a test in `tests/test_apply_*.sh` / `test_undo.sh`.

## Layout

```text
google-ads/            orchestrator SKILL.md + references/ (references/ at the repo root is a symlink)
skills/google-ads-*/   15 sub-skills
agents/                Claude Code subagents (installed as ~/.claude/agents/google-ads-*.md)
scripts/lib/           env.sh, http.sh (only HTTP layer + mock), gaql.sh
scripts/apply-layer/   gads-apply / gads-undo / gads-status / gads-review / gads-auth / gads-smoke-test
scripts/               gads-doctor, read-layer helpers, gads-home, check-api-version, build-examples
drafts/                templates + manifest schema
data/                  GAQL recipes, MCP config, api-versions.json
tests/                 offline test suite; evals/ offline evals
```
