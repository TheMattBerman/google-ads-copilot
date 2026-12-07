# Operator Playbook — Google Ads Copilot

## The Loop

This is how you run an account with the agent. Connect, analyze, review what it found, approve or reject its proposals, apply the good ones, verify they worked. Repeat.

```
┌─────────────────────────────────────────────────────────────────────┐
│                                                                     │
│   CONNECT  →  SELECT  →  REVIEW  →  DRAFT  →  APPLY  →  VERIFY    │
│      ↑                                                    │         │
│      │              ← ← ← ← UNDO ← ← ← ← ← ← ← ← ← ←┘         │
│      │                                                              │
│      └──────────────── NEXT SESSION ────────────────────────────────┘
│                                                                     │
└─────────────────────────────────────────────────────────────────────┘
```

---

## Phase 1: Connect

**Command:** `/google-ads connect setup` or `/google-ads connect healthcheck`

**What happens:**
1. `<kit>/scripts/gads-doctor.sh --customer <CID>` checks bash, jq, curl, credentials, token refresh, accessible accounts, and the API version's sunset date
2. The MCP server (`google-ads-mcp==0.0.6`, read-only tools config) is checked if your host lists it
3. No developer token is needed (optional; sunset by Google)

**What you see** (abridged):
```
Google Ads Copilot — doctor
Local
  ok    bash 5.2.37(1)-release
  ok    jq-1.7.1
  ok    curl 8.11.0
  ok    credentials: ~/.config/google-ads-copilot/credentials.json (authorized_user)
  info  developer token: not set (optional — sunset by Google in Sept 2026; leave unset)
  ok    Google Ads API v26 sunsets 2027-11 (328 days away; table checked 2026-12-07).

Google Ads API (v26)
  ok    OAuth token refresh
  ok    listAccessibleCustomers: 2 account(s): 1234567890, 1112223333
  ok    campaign query for 1234567890: 1 campaign(s)

All required checks passed.
```

**If something fails:** The connect skill provides a diagnosis table with exact symptoms, causes, and fixes. Don't guess — run the healthcheck.

**State after:** Credentials confirmed. Ready to select an account.

---

## Phase 2: Select Account

**Command:** `/google-ads connect select` or automatic during setup

**What happens:**
1. All accessible accounts are discovered via the MCP `customers_list_accessible_customers` tool (or `<kit>/scripts/list-customers.sh`)
2. Each account gets a name, ID, and type (direct vs MCC)
3. You pick the one you want to work with
4. An account fingerprint is written to `workspace/ads/account.md`

**What you see:**
```
## Accessible Google Ads Accounts

| # | Customer ID | Name                    | Type    |
|---|-------------|-------------------------|---------|
| 1 | 1234567890  | Acme Equipment Co.      | Direct  |
| 2 | 1112223333  | Metro Recycling LLC     | Direct  |
| 3 | 0000000000  | [Manager Account]       | MCC     |

Currently selected: Acme Equipment Co. (1234567890)
```

**Safety check:** If you asked about "Metro Recycling" but selected a different CID, the agent warns you. Wrong-account audits are a real risk.

**State after:** Account selected. `workspace/ads/account.md` is populated. All subsequent commands target this account.

---

## Phase 3: Review Findings

**Command:** `/google-ads audit` or `/google-ads daily` or individual skills

**What happens:**
1. Live data is pulled from the selected account
2. The agent runs its analytical engine (intent mapping, waste detection, tracking diagnosis)
3. Findings are written to `workspace/ads/findings.md`

**What you see:** A structured operator briefing with:
- Account status and health flags
- Tracking confidence (HIGH/MEDIUM/LOW/BROKEN)
- Waste patterns identified
- Intent mixing problems
- Landing page issues
- Opportunities

**Key rule:** Findings are READ-ONLY observations. They don't change anything in the account. They inform drafts.

**State after:** Analytical context established. Ready to generate or review drafts.

---

## Phase 4: Review Drafts

**Command:** `/google-ads draft-summary` to see all pending drafts

**What happens:**
1. All pending drafts in `workspace/ads/drafts/` are read
2. Each is classified by priority (P0–P3), impact, risk, and reversibility
3. Dependencies between drafts are mapped
4. A recommended apply order is produced

**Note:** This updates `workspace/ads/drafts/_summary.md`, which is the current backlog snapshot. Audit runs that create multiple drafts should also leave behind `_batch-YYYY-MM-DD-[account-slug].md` as the point-in-time packet for that run.

**What you see:**
```
## Draft Summary — 2026-03-15
Pending: 4 drafts | Quick-apply: 2 | Blocked: 1

### Apply Order:
1. P0 CRITICAL — Tracking Fix (blocks budget decisions)
2. P1 QUICK WIN — 13 Negatives + KW Pause ($1,550/mo waste)
3. P2 STRATEGIC — Structure Changes (needs negatives first)
4. P0 CRITICAL — Landing Page Fix (needs client resources)
```

**Decision point:** You decide which drafts to approve, defer, or reject.

**Individual draft review:** Read any draft file directly to see full reasoning, evidence, and risk analysis for each proposed action.

**State after:** You know what's proposed and what you want to apply.

---

## Phase 5: Apply

**Command:** `/google-ads apply [draft-file]` — the agent runs `plan`, shows you the table and the confirm code, and commits only after you reply with that code.

**Before you start:** the draft needs an `## Apply Manifest`, and you approve it by filling
`"approved_by"` / `"approved_at"` (or setting `Status: approved`). Agents don't approve drafts for you.

**What happens — in this exact order:**
1. **Plan** (`gads-apply.sh plan <draft>`) — validate the manifest (all-or-nothing), require approval, check the account against `workspace/ads/account.md`
2. **Resolve + pre-state** — names → resource ids via GAQL; read each target's live state
3. **Guardrails** — already paused / existing negative → `noop`; budget gates
4. **validateOnly** — every valid mutation is checked by Google without changing anything
5. **Confirm code** — the plan prints `CONFIRM CODE: xxxxxxxx`; it expires in 15 minutes
6. **Commit** (`gads-apply.sh commit <plan-id> --confirm <code>`) — re-read live state per action, skip anything that drifted, mutate, verify, log each action immediately
7. **Audit** — reversal records, `_log.md`, the draft is marked applied

The exact plan and commit output is in [`examples/apply-workflow-example.md`](examples/apply-workflow-example.md), generated from the real CLI against mock fixtures.

**Commit result:** per-action `applied` / `drifted` / `failed` with verification, then a
summary and the reversal ids. Exit 4 means partial: check the session log.

### What Can Be Applied

| Action | What It Does | Risk | Undo |
|--------|-------------|------|------|
| Add negative keyword (campaign) | Blocks search terms from triggering ads | Low — can only REDUCE traffic | Remove the negative |
| Add negative keyword (ad group) | Same, scoped to one ad group | Low | Remove the negative |
| Pause keyword | Stops a specific keyword from serving | Low — preserves all history | Re-enable keyword |
| Pause ad group | Stops an entire ad group from serving | Medium — multiple keywords affected | Re-enable ad group |
| Set campaign daily budget | Changes a non-shared budget within the budget gates | Medium | Restore the previous amount |

### What CANNOT Be Applied
- ❌ Bid strategy changes
- ❌ Creating campaigns or ad groups
- ❌ Modifying RSA assets
- ❌ Enabling paused entities (except undoing a pause this kit made)
- ❌ Deleting anything
- ❌ Shared budgets, shared negative lists, account-level settings

A manifest containing any of these is rejected as a whole.

**State after:** Changes are live in Google Ads. Reversal records exist for every applied action.

---

## Phase 6: Verify

**What happens — automatically after apply:**
1. Each applied action is verified via a GAQL query
2. Negative keywords are confirmed to exist in the target campaign/ad group
3. Paused entities are confirmed to have status PAUSED
4. Results are reported in the apply session output

**Additionally, you can verify manually:**
- Check Google Ads UI → Campaign → Negative Keywords to see your additions
- Check Google Ads UI → Keywords to see paused status
- Run `/google-ads apply log` to see the full audit trail

**What to watch for in the next 7 days:**
- Did waste queries stop appearing in search term reports?
- Did the paused keyword stop accruing spend?
- Are any good search terms being blocked by your negatives?

**State after:** Changes confirmed. Agent is monitoring.

---

## Phase 7: Undo (When Needed)

**Commands:**
- `/google-ads undo [reversal-id]` — plans an undo for one action (`gads-undo.sh plan <rev-id>`)
- `/google-ads undo-draft [draft-file]` — plans an undo for every active action from a draft (`gads-undo.sh plan --draft <file>`)
- `/google-ads apply log` — see what's been applied and what can be undone (`gads-undo.sh --list`)

**When to undo:**
- A negative keyword is blocking good traffic (check search term report)
- A paused keyword was actually performing well (rare if analysis was good)
- Client/operator changes strategy direction
- You applied to the wrong account (should be caught by validation, but safety net)

**Undo flow (same plan → commit shape as apply):**
1. Plan: read each record's live state; it must still match what the apply left, otherwise it's `drifted` and excluded
2. Newest first, so stacked budget changes unwind to the original value
3. validateOnly, a confirm code, and a 15-minute expiry
4. Commit with `--confirm <code>` after you confirm; each reversal is verified and logged
5. Verified records become `undone`; an unverified one stays `active`

**State after:** Change is reversed. Reversal is logged. Draft can be re-applied with modifications.

---

## Session Rhythm

### Daily Operator Check (~10 minutes)
```
/google-ads daily
```
Quick scan: anything bleeding? Any new patterns? Any verification failures?

### Weekly Review Session (~30 minutes)
```
/google-ads draft-summary
```
Review all pending drafts. Apply quick wins. Plan strategic moves.

### Monthly Deep Dive (~2 hours)
```
/google-ads audit
```
Full intent map refresh. New search term patterns. Structure reassessment.

---

## Quick Reference

| What You Want | Command | Time |
|---------------|---------|------|
| Check connection health | `/google-ads connect healthcheck` | 30s |
| Switch accounts | `/google-ads connect select [CID]` | 30s |
| See what's pending | `/google-ads draft-summary` | 2 min |
| See what's been applied | `/google-ads apply log` | 30s |
| See what can be undone | `/google-ads undo --list` | 30s |
| Plan a draft (no changes) | `/google-ads apply [draft-file]` → `gads-apply.sh plan` | 2 min |
| Commit a plan | reply with the confirm code → `gads-apply.sh commit <plan-id> --confirm <code>` | 2 min |
| Undo one action | `/google-ads undo [rev-ID]` | 1 min |
| Undo entire draft | `/google-ads undo-draft [draft-file]` | 3 min |
| Full account audit | `/google-ads audit` | 15 min |
| Fast daily check | `/google-ads daily` | 5 min |

---

## Safety Principles (Never Violated)

1. Nothing changes a live account except `gads-apply.sh commit` and `gads-undo.sh commit`.
2. Every commit needs a plan that was created from an **approved** draft, made in the last 15 minutes, whose checksum the human confirmed.
3. Before every mutation, read the target's live state and check it against the plan. If anything drifted, stop.
4. Every mutation is validated server-side (`validateOnly`) at plan time, verified after commit, and logged (attempts and failures included).
5. Every applied change has a reversal record with its before-state, and undo follows the same plan → commit flow.
6. Agents never type or pass a confirmation the human didn't give in this conversation.

`GADS_READ_ONLY=1` makes every commit refuse. See [`APPLY-LAYER.md`](APPLY-LAYER.md) and the
README's Safety section for a Claude Code permission rule that adds a harness prompt before any commit.
