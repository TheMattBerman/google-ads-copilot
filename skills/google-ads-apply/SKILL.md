---
name: google-ads-apply
description: >
  Apply an approved Google Ads draft to the live account, or undo a previous
  change. Use when the user asks to apply, push, execute, or undo a draft or a
  reversal (campaign/ad-group negatives, keyword or ad-group pauses, campaign
  daily budgets). Always runs plan first, shows the dry-run table and a confirm
  code, and commits only after the human confirms that code in the conversation.
argument-hint: "plan <draft> | commit <plan-id> | review <draft|--all> | status | undo <rev-id>|--draft <file> | log"
---

# Google Ads Apply

> **Kit files.** `<kit>` is the `google-ads` skill directory: `~/.claude/skills/google-ads` (Claude Code), `~/.codex/skills/google-ads` (Codex), or the repo root in a git checkout. Find it with `<kit>/scripts/gads-home.sh` if unsure. **Workspace** (`workspace/ads/`) is always relative to the user's current project directory, never inside `<kit>`.

The apply layer is the only part of the kit that writes to a live account. It
talks to the Google Ads REST API at the pinned version (`v26` as of 2026-12-07;
see `<kit>/data/api-versions.json`). Scripts live in `<kit>/scripts/apply-layer/`.

Read first:
- `<kit>/APPLY-LAYER.md` — design, plan/commit/undo flow, audit trail
- `<kit>/OPERATOR-PLAYBOOK.md` — the operator loop (connect → review → plan → commit → verify → undo)
- `<kit>/drafts/DRAFTS.md` — draft lifecycle and the Apply Manifest

Read workspace:
- `workspace/ads/account.md` — the connected Customer ID (`plan` checks the draft against it)
- `workspace/ads/drafts/_index.md` — the draft queue
- `workspace/ads/audit-trail/_log.md` — previous sessions
- `workspace/ads/audit-trail/reversal-registry.json` — active reversals

## Safety invariants

1. Nothing changes a live account except `gads-apply.sh commit` and `gads-undo.sh commit`.
2. Every commit needs a plan that was created from an **approved** draft, made in the last 15 minutes, whose checksum the human confirmed.
3. Before every mutation, read the target's live state and check it against the plan. If anything drifted, stop.
4. Every mutation is validated server-side (`validateOnly`) at plan time, verified after commit, and logged (attempts and failures included).
5. Every applied change has a reversal record with its before-state, and undo follows the same plan → commit flow.
6. Agents never type or pass a confirmation the human didn't give in this conversation.

## Agent rules

- Always run `gads-apply.sh plan` first and show the user the dry-run table and the `CONFIRM CODE` it prints.
- Only run `gads-apply.sh commit <plan-id> --confirm <code>` after the user, in this conversation, replies with that code or an unambiguous "confirm" right after seeing it. Budget plans also need `--confirm-budgets`, under the same rule.
- Never pipe input into these scripts. Never set `GADS_HTTP_MOCK_DIR` or `GADS_READ_ONLY=0` in a user session.
- Never create or edit the `approved_by` / `approved_at` fields yourself unless the user explicitly says they approve that draft.
- On `drifted`, show the before/after values and stop. Don't re-plan in a loop; ask the user.
- If `plan` exits 2, relay its message (not approved, account mismatch, no workspace, legacy draft…) and stop.
- Plans expire after 15 minutes. If the user confirms late, run `plan` again and show the new code.
- If `GADS_READ_ONLY=1` is set, every commit refuses. Don't work around it.

## Commands

All paths below are `<kit>/scripts/apply-layer/…`. Every command takes
`--workspace DIR` (default: `$GADS_WORKSPACE`, else `./workspace/ads`). Always put the subcommand
(`plan` / `commit`) right after the script name and options after it; users' permission rules match
`gads-apply.sh commit`.

### 1. Plan (no changes)
```bash
<kit>/scripts/apply-layer/gads-apply.sh plan workspace/ads/drafts/<draft>.md
```
- Requires a `## Apply Manifest` (schema `0.3`, or `0.2` with `Status: approved` in the header).
  A legacy draft without one exits 2; run `gads-apply.sh convert <draft>` to get a proposed manifest
  block for the user to review and paste in.
- Requires approval (`approved_by` + `approved_at`, or `Status: approved`).
- Checks the draft's `customer_id` against `workspace/ads/account.md`.
- Resolves ids, reads live pre-state, applies guardrails (already-paused / existing negative → `noop`,
  budget gates), and sends every valid mutation with `validateOnly: true`.
- Writes `workspace/ads/audit-trail/plans/<plan-id>.json`, prints the table, the `CONFIRM CODE`, and the
  exact commit command. `--dry-run` is an alias.

### 2. Commit (live)
```bash
<kit>/scripts/apply-layer/gads-apply.sh commit <plan-id> --confirm <code> [--confirm-budgets]
```
Refuses when the plan is missing, expired, already committed, the code is wrong, the draft changed
since planning, or `GADS_READ_ONLY=1`. For each action it re-reads live state (skips with `drifted`
on any difference), mutates, verifies, and logs immediately. Exit 0 = all applied and verified,
4 = partial, 1 = nothing applied, 2 = refused.

### 3. Review / status / log (read-only)
```bash
<kit>/scripts/apply-layer/gads-review.sh <draft> | --all     # local, no API calls
<kit>/scripts/apply-layer/gads-status.sh [--applied|--pending]
<kit>/scripts/apply-layer/gads-undo.sh --list [--draft <file>]
```
The apply log is `workspace/ads/audit-trail/_log.md`.

### 4. Undo (same plan → commit flow)
```bash
<kit>/scripts/apply-layer/gads-undo.sh plan <rev-id>...          # or --draft <file> | --plan <apply-plan-id>
<kit>/scripts/apply-layer/gads-undo.sh commit <undo-plan-id> --confirm <code>
```
A record is undone only if the live state still equals what the apply left (`afterState`);
otherwise it is `drifted` and excluded (unless `--include-drifted`, which shows both values).
Stacked budget changes unwind newest-first. Undo never re-enables something that was already
paused before the apply, because a `noop` creates no reversal record.

### 5. Smoke test (owner-run, live)
```bash
<kit>/scripts/apply-layer/gads-smoke-test.sh --live negative --customer <CID> --campaign-id <ID>
<kit>/scripts/apply-layer/gads-smoke-test.sh --live budget   --customer <CID> --campaign-id <ID>
```
A human runs this in their own terminal: it asks them to type the customer ID on the TTY and
refuses without one. An agent should suggest the command, not run it.

## Scope

| Manifest `type` | Live change | Risk |
|---|---|---|
| `ADD_NEGATIVE_CAMPAIGN` | add a campaign-level negative keyword | Low |
| `ADD_NEGATIVE_ADGROUP` | add an ad-group-level negative keyword | Low |
| `PAUSE_KEYWORD` | set an ENABLED keyword to PAUSED | Low |
| `PAUSE_ADGROUP` | set an ENABLED ad group to PAUSED | Medium |
| `SET_CAMPAIGN_DAILY_BUDGET` | set a non-shared campaign budget's `amount_micros` | Medium |

Out of scope, never executed: bid strategy changes, campaign creation, RSA edits, enabling
entities (except through undo), deletes, shared budgets, shared negative lists. A manifest with
any other `type` is rejected as a whole; validation is all-or-nothing.

Budget actions also pass the budget gates: tracking confidence from `workspace/ads/account.md`,
no pending tracking draft, `max_pct_change`, a per-campaign cooldown (an undone change still
counts; `--override-cooldown` is explicit and recorded), budget neutrality, and the net-increase cap.

## Draft templates

- `<kit>/drafts/templates/negative-draft.md`
- `<kit>/drafts/templates/pause-draft.md`
- `<kit>/drafts/templates/budget-draft.md`

Each has a `## Apply Manifest` with `approved_by` / `approved_at` placeholders that `plan` refuses
until a human fills them in.

## Audit trail

Written under `workspace/ads/audit-trail/`: `plans/<plan-id>.json`, a session file per commit,
`_log.md` (append-only), and `reversal-registry.json` (locked, atomic writes). The draft gets an
`Applied: <ISO> via plan <id> (rev-…)` line and moves to `## Applied` in `drafts/_index.md`.
