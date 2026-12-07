# Draft: Budget Scale — 2026-12-07
Status: approved
Skill: /google-ads budget
Account: 123-456-7890 / Acme Plumbing Co.

## Summary
Scale "Search - Emergency" by 40% (too big a single move — the guardrails block it).

## Apply Manifest

```json
{
  "draft_version": "0.3",
  "customer_id": "123-456-7890",
  "customer_name": "Acme Plumbing Co.",
  "approved_by": "Jane Operator",
  "approved_at": "2026-12-07T11:50:00Z",
  "meta": {"budget_policy": {"allow_net_increase": true, "max_net_increase_pct": 10}},
  "actions": [
    {"id": "b1", "type": "SET_CAMPAIGN_DAILY_BUDGET", "risk": "medium", "reason": "Scale buyer intent", "targets": {"campaign_name": "Search - Emergency", "proposed_daily_budget_micros": 70000000}, "guardrails": {"max_pct_change": 30, "cooldown_days": 7, "require_budget_neutral": false}}
  ]
}
```
