# Apply Layer — Design Document

The apply layer is the third layer of Google Ads Copilot:

```
READ  →  DRAFT  →  APPLY
```

It turns an **approved** draft into live changes in a Google Ads account, safely,
reversibly, and with a complete audit trail. The implementation is
`scripts/apply-layer/` (bash + curl + jq); this document is its operating contract.

- API: Google Ads REST at the pinned version — `v26` as of 2026-12-07. The pin and
  every version's sunset month live in `data/api-versions.json`;
  `scripts/check-api-version.sh` fails within 90 days of the pinned version's sunset.
  Override with `GADS_API_VERSION` only if you know why.
- Auth: an `authorized_user` refresh-token JSON (`GOOGLE_APPLICATION_CREDENTIALS`,
  or `~/.config/google-ads-copilot/credentials.json` from `gads-auth.sh --init`).
  The developer token is optional (sunset by Google); leave it unset.
- Kill switch: `GADS_READ_ONLY=1` makes every `commit` and the smoke test refuse.

---

## Safety invariants

1. Nothing changes a live account except `gads-apply.sh commit` and `gads-undo.sh commit`.
2. Every commit needs a plan that was created from an **approved** draft, made in the last 15 minutes, whose checksum the human confirmed.
3. Before every mutation, read the target's live state and check it against the plan. If anything drifted, stop.
4. Every mutation is validated server-side (`validateOnly`) at plan time, verified after commit, and logged (attempts and failures included).
5. Every applied change has a reversal record with its before-state, and undo follows the same plan → commit flow.
6. Agents never type or pass a confirmation the human didn't give in this conversation.

---

## Scope

| Manifest `type` | Live change | Reversal | Risk |
|---|---|---|---|
| `ADD_NEGATIVE_CAMPAIGN` | add a campaign negative keyword | remove that criterion | Low |
| `ADD_NEGATIVE_ADGROUP` | add an ad-group negative keyword | remove that criterion | Low |
| `PAUSE_KEYWORD` | ENABLED keyword → PAUSED | set it back to ENABLED | Low |
| `PAUSE_ADGROUP` | ENABLED ad group → PAUSED | set it back to ENABLED | Medium |
| `SET_CAMPAIGN_DAILY_BUDGET` | set a non-shared campaign budget | restore the previous `amount_micros` | Medium |

Never in scope: bid strategies, campaign creation, RSA edits, enabling entities
(except by undoing a pause this kit made), deletes, shared budgets, shared negative
lists. A manifest with any other `type` is rejected whole.

---

## Workspace resolution

Every script resolves the workspace as `--workspace DIR` > `$GADS_WORKSPACE` >
`$PWD/workspace/ads`. It is never inside the installed kit. If it doesn't exist,
read-only commands (`status`, `review`, `--list`) say so and exit 0; `plan`,
`commit`, and undo exit 2 and never create it. Budget gates read
`account.md` and `drafts/_index.md` from this workspace and fail closed when
they're missing or unclear.

Machine state lives outside the workspace: the token cache in
`${XDG_CACHE_HOME:-~/.cache}/google-ads-copilot/` (mode 600, keyed by credentials
file), config in `${XDG_CONFIG_HOME:-~/.config}/google-ads-copilot/`.

---

## The draft and its Apply Manifest

`plan` reads only the `## Apply Manifest` JSON block. The prose around it is for
humans. Templates: `drafts/templates/{negative,pause,budget}-draft.md`.

```json
{
  "draft_version": "0.3",
  "customer_id": "123-456-7890",
  "approved_by": "Jane Operator",
  "approved_at": "2026-12-07T11:55:00Z",
  "actions": [
    {"id": "n1", "type": "ADD_NEGATIVE_CAMPAIGN", "reason": "Job seekers",
     "targets": {"campaign_name": "Brand Search", "keyword_text": "jobs", "match_type": "PHRASE"}}
  ]
}
```

Validation is strict and all-or-nothing: every error (action id + field + problem)
is printed and nothing is accepted. `customer_id` must be 10 digits after removing
dashes; ids are unique; at most 50 actions; per-type fields are non-empty strings;
`proposed_daily_budget_micros` is a positive integer; `match_type` is EXACT,
PHRASE, or BROAD; `meta.budget_policy.max_net_increase_pct` is 0–30.

**Approval.** A draft is approved when the manifest has a real `approved_by` and an
ISO `approved_at` (schema `0.3`), or the header says `Status: approved`. Template
placeholders don't count. Agents never fill these in unless the user explicitly
approves that draft.

**Legacy drafts** (no manifest) are no longer an apply input. `gads-apply.sh
convert <draft>` prints a proposed manifest, marking any action it can't parse
(for example, a pause with no explicit campaign — the parser never guesses). The
operator reviews it and pastes it in. `review` still works on legacy drafts.

---

## Plan

```bash
scripts/apply-layer/gads-apply.sh plan workspace/ads/drafts/<draft>.md
```

1. Parse and validate the manifest; require approval (else exit 2).
2. Check the draft's `customer_id` against `- Customer ID:` in `workspace/ads/account.md`
   (else exit 2, unless `--account-mismatch-ok`, which is recorded in the plan).
3. Resolve names to ids with GAQL (`status != 'REMOVED'`). Zero rows → the action is
   invalid; more than one → invalid (`ambiguous: N matches`). A lookup **error** (non-2xx)
   aborts the whole plan with exit 1 and writes nothing.
4. Read pre-state per action: keyword/ad-group status, budget `amount_micros` +
   `explicitly_shared`, whether the negative already exists at that scope.
5. Guardrails: a pause target that isn't ENABLED → `noop: already paused`; an existing
   negative → `noop: already exists`; budget gates (below).
6. Send every valid mutation with `"validateOnly": true` and record the server's answer.
7. Write `workspace/ads/audit-trail/plans/<plan-id>.json` (operator, draft path +
   sha256, customer, API version, per-action targets, resolved resource names,
   pre/post state, validateOnly result, status, budget totals, `expires_at` = +15 min).
8. Print the dry-run table, `CONFIRM CODE: <8 hex>` (the first 8 hex of the sha256 of
   the canonical plan content), and the exact commit command.

`--dry-run` is an alias for `plan`. `--override-cooldown` (budget cooldown only)
is explicit and recorded; the old generic `--force` is gone.

### Budget gates

Each `SET_CAMPAIGN_DAILY_BUDGET` action must pass:
- `Tracking confidence` in `account.md` is High or Medium;
- no tracking draft still Proposed/Approved in `drafts/_index.md` (a missing index blocks too);
- `max_pct_change` (default 30 %); a current budget of 0/unknown is invalid;
- the per-campaign cooldown (default 7 days), keyed by account + campaign id. **A change
  that was later undone still counts** — its `appliedAt` is real account churn;
- budget neutrality when `require_budget_neutral` is set, and the draft-level net-increase
  cap (`meta.budget_policy`).

Budget plans are all-or-nothing: if any budget action is blocked, none are applied.

---

## Commit

```bash
scripts/apply-layer/gads-apply.sh commit <plan-id> --confirm <code> [--confirm-budgets]
```

Refuses (exit 2) when the plan is missing or expired, the code is wrong, the
draft's sha256 changed, the plan was already committed, a budget plan lacks
`--confirm-budgets`, or `GADS_READ_ONLY=1`.

For each valid action, in order:
1. Re-read live state. If it differs from `pre_state`, mark it `drifted` and skip it.
2. Mutate (no validateOnly, no retries), then verify by resource name.
3. Append the row to the session log **immediately**, so a crash still leaves a trail.

Then write reversal records (successes only), set `committed_at` on the plan,
append `Applied: <ISO> via plan <id> (rev-…)` to the draft, and move its line in
`drafts/_index.md` to `## Applied`.

Exit codes: 0 all applied and verified · 4 partial · 1 none · 2 refused · 3 offline guard.

The legacy form `gads-apply.sh <draft>` still exists for humans: it runs `plan`
and then asks for the code on `/dev/tty`. It never reads stdin and refuses without a TTY.

---

## Undo

```bash
scripts/apply-layer/gads-undo.sh plan <rev-id>...        # or --draft <file> | --plan <apply-plan-id>
scripts/apply-layer/gads-undo.sh commit <undo-plan-id> --confirm <code>
scripts/apply-layer/gads-undo.sh --list                  # read-only
```

Same shape as apply. A record is eligible only if the live state still equals its
`afterState` (budget == `afterMicros`, status == PAUSED, the criterion still exists);
otherwise it is `drifted` and excluded unless `--include-drifted` (which shows both
values). Records run newest first, so stacked budget changes unwind to the original
value. Undo commits verify and log (`Undo Session`), then mark records
`status: "undone"` with `undoneAt` and `undoPlanId`. If verification fails, the
record stays `active` and the result says `undo_unverified`.

Undo can never re-enable something that was paused before the kit touched it: a
`noop` creates no reversal record.

---

## Audit trail

Under `workspace/ads/audit-trail/`:

| File | Contents |
|---|---|
| `plans/<plan-id>.json` | the plan, later `committed_at` |
| `<date>-apply-session.md`, `<date>-undo-session.md` | one row per attempted action, written as it happens |
| `_log.md` | append-only summary of every session |
| `reversal-registry.json` | reversal records (mode 600) |

Registry writes are atomic (`jq … > tmp && mv`) under a `mkdir` lock with a 10 s
timeout, so two sessions can't interleave. Reversal ids are `rev-YYYYMMDD-<6 hex>`;
old `rev-NNN` ids still work. A record holds the account and campaign ids, the
manifest action, `beforeState`/`afterState`, `appliedAt`, `appliedBy`
(`GADS_OPERATOR` > `git config user.name` > `$USER`), the draft, and the plan id.

---

## Errors

All HTTP goes through `scripts/lib/http.sh`. Errors are summarised on one line:
HTTP code, `error.status`, the first `errorCode` as `key=VALUE`, the first
message, and the request id. A 404 on the version path says the pinned API
version is unavailable; `CLOUD_PROJECT_NOT_APPROVED_FOR_PRODUCTION` prints the fix.
A duplicate-criterion error on a negative is reported as `already exists`.

Retries happen only for read calls (`searchStream`, `listAccessibleCustomers`) on
429/5xx. Mutations are never retried automatically; plan again instead.

Secrets never go on argv: headers and form bodies are written to mode-600 temp files.

---

## Smoke test (owner-run)

```bash
scripts/apply-layer/gads-smoke-test.sh --live negative --customer <CID> --campaign-id <ID>
scripts/apply-layer/gads-smoke-test.sh --live budget   --customer <CID> --campaign-id <ID>
```

Requires `--live`, an explicit customer and campaign (no auto-pick), and the
customer ID typed on the terminal. `negative` adds an EXACT test negative, verifies,
removes it, and verifies. `budget` lowers a non-shared budget by min(5 %, one
currency unit), verifies, and restores. A trap restores and verifies on success,
failure, or Ctrl-C, and the run is logged as a smoke-test session.

---

## Testing

`tests/` exercises all of this offline: `GADS_HTTP_MOCK_DIR` routes every request
to fixtures, `GADS_OFFLINE=1` aborts any unmocked network call (exit 3), and
`GADS_NOW` + `GADS_ID_SEED` (test-only) make plan ids, reversal ids, and confirm
codes deterministic. See `tests/run.sh`.
