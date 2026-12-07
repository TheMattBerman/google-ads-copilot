# Apply Manifest — Draft-to-Apply Contract

This document defines the machine-readable “Apply Manifest” format embedded in draft markdown files.

Goals:
- Provide a stable, evaluable contract between the Draft layer and Apply layer.
- Avoid brittle markdown parsing for new action types (budgets, RSA updates, etc.).
- Keep the apply layer implementation compatible with existing constraints (bash + curl + jq).
- Keep budget writes fail-closed unless the manifest explicitly opts into the allowed policy.

## Where It Lives In a Draft

Every apply-eligible draft (negatives, pauses, budgets) MUST include an `## Apply Manifest` section with a fenced JSON block:

```markdown
## Apply Manifest

~~~json
{ ... }
~~~
```

Apply-layer parsing rules:
- `gads-apply.sh plan` reads only the manifest. The prose is for humans.
- No manifest → `plan` exits 2 and points at `gads-apply.sh convert <draft>`, which prints a proposed
  manifest from legacy markdown (marking anything it can't parse; it never guesses a campaign).
- Validation is strict and all-or-nothing: every problem is listed (action id + field + problem)
  and nothing is accepted until the manifest is clean.

## Schema (v0.3)

Top-level object:
- `draft_version` (required): `"0.3"` (`"0.2"` is still accepted; it has no approval fields, so it
  needs `Status: approved` in the draft header)
- `customer_id` (required): 10-digit string; dashes are stripped. Must match `- Customer ID:` in
  `workspace/ads/account.md`
- `customer_name` (optional): string
- `approved_by` (required to apply): the name of the human who approved the draft. Placeholders like
  `<name>` don't count. **Agents never fill this in unless the user explicitly approves the draft.**
- `approved_at` (required to apply): ISO 8601 time of approval
- `meta` (optional): object for draft-level policy
- `actions` (required): array of 1–50 action objects with unique ids

Draft-level `meta.budget_policy` fields used by budget actions:
- `allow_net_increase` (boolean, default `false`): permit a draft-level net budget increase
- `max_net_increase_pct` (number 0–30, default `10`): maximum aggregate increase vs current total budget
- If `allow_net_increase` is omitted or false, the draft must be budget-neutral.

Action object (common fields):
- `id` (required): stable, unique identifier (e.g. `n1`, `k2`, `b1`)
- `type` (required): action type enum (see below)
- `risk` (recommended): `"low" | "medium" | "high"`
- `reason` (recommended): short string (<= 240 chars), shown in the plan and audit log
- `depends_on` (optional): array of action ids
- `targets` (required): object; type-specific fields
- `guardrails` (optional): object; required for money-moving actions

## Action Types

### Negatives and pauses
- `ADD_NEGATIVE_CAMPAIGN`
  - `targets`: `{ "campaign_name": string, "keyword_text": string, "match_type": "PHRASE"|"EXACT"|"BROAD" }`
- `ADD_NEGATIVE_ADGROUP`
  - `targets`: `{ "campaign_name": string, "adgroup_name": string, "keyword_text": string, "match_type": "PHRASE"|"EXACT"|"BROAD" }`
- `PAUSE_KEYWORD`
  - `targets`: `{ "campaign_name": string, "adgroup_name": string, "keyword_text": string, "match_type": "PHRASE"|"EXACT"|"BROAD" }`
- `PAUSE_ADGROUP`
  - `targets`: `{ "campaign_name": string, "adgroup_name": string }`

### Budgets
- `SET_CAMPAIGN_DAILY_BUDGET`
  - `targets`: `{ "campaign_name": string, "proposed_daily_budget_micros": positive integer }`
  - `guardrails` (optional; defaults apply):
    - `max_pct_change` (integer, default 30)
    - `cooldown_days` (integer, default 7)
    - `require_budget_neutral` (boolean, default true)
    - `tracking_min_confidence` (`"medium"` default; `account.md` must say High or Medium)
  - Budget actions in one draft are all-or-nothing: one blocked budget action blocks them all.
  - Commit also needs `--confirm-budgets`.

Every string field in `targets` is required and non-empty. `match_type` is case-insensitive.
Names resolve to exactly one non-removed entity; zero or several matches make the action invalid.

## Example (Budget Reallocation)

```json
{
  "draft_version": "0.3",
  "customer_id": "1234567890",
  "approved_by": "Jane Operator",
  "approved_at": "2026-12-07T11:55:00Z",
  "meta": {
    "budget_policy": {
      "allow_net_increase": false,
      "max_net_increase_pct": 10
    }
  },
  "actions": [
    {
      "id": "b1",
      "type": "SET_CAMPAIGN_DAILY_BUDGET",
      "risk": "medium",
      "reason": "Budget-limited buyer intent campaign; scale cautiously within cap.",
      "targets": {
        "campaign_name": "High Intent - Search",
        "proposed_daily_budget_micros": 75000000
      },
      "guardrails": {
        "max_pct_change": 30,
        "cooldown_days": 7,
        "require_budget_neutral": true,
        "tracking_min_confidence": "medium"
      }
    }
  ]
}
```

Legacy markdown parsing is kept only for `gads-apply.sh review` and `convert`; it is never an apply input.
