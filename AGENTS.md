# AGENTS.md — Google Ads Copilot

Google Ads Copilot is an AI Google Ads operator for Claude Code and Codex that manages accounts through **search intent**, not bid automation. Read → Draft → Apply, with every live change planned, confirmed, verified, logged, and reversible.

This file is for any coding agent working in this repository (Codex reads it; Claude Code reads [CLAUDE.md](CLAUDE.md), which has the same rules plus more detail).

## Safety invariants (non-negotiable)

1. Nothing changes a live account except `gads-apply.sh commit` and `gads-undo.sh commit`.
2. Every commit needs a plan that was created from an **approved** draft, made in the last 15 minutes, whose checksum the human confirmed.
3. Before every mutation, read the target's live state and check it against the plan. If anything drifted, stop.
4. Every mutation is validated server-side (`validateOnly`) at plan time, verified after commit, and logged (attempts and failures included).
5. Every applied change has a reversal record with its before-state, and undo follows the same plan → commit flow.
6. Agents never type or pass a confirmation the human didn't give in this conversation.

## Rules for agents operating the kit

- Always run `gads-apply.sh plan <draft>` first and show the user the dry-run table and the confirm code.
- Run `gads-apply.sh commit <plan-id> --confirm <code>` only after the user, in this conversation, replies with that code (or an unambiguous "confirm" right after seeing it). Budgets also need the user's explicit OK for `--confirm-budgets`.
- Never pipe input into these scripts. Never set `GADS_HTTP_MOCK_DIR` or `GADS_READ_ONLY=0` in a user session. Never create or edit a draft's `approved_by` / `approved_at` unless the user explicitly approves that draft.
- On `drifted`, show the before/after values and stop.
- Read-only work (analysis, drafts, `gads-status.sh`, `gads-review.sh`, `gads-undo.sh --list`) needs no confirmation.

## Rules for agents changing the code

- Never call live APIs (Google Ads, OAuth, StealAds) from tests, evals, examples or CI. Use the mock HTTP layer; `GADS_OFFLINE=1` enforces it.
- No real customer IDs or secrets in fixtures (allowed: `1234567890`, `0000000000`, `1112223333`).
- Keep bash compatible with macOS `/bin/bash` 3.2.
- Workspace (`workspace/ads/`) belongs to the user's project, never to the kit home.

## Commands

```bash
./scripts/gads-doctor.sh
./tests/run.sh
python3 -B evals/run.py
./scripts/build-examples.sh && git diff --exit-code -- examples/
```
