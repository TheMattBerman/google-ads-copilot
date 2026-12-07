# Draft: Budget Reallocation — 2026-12-07
Status: approved
Skill: /google-ads budget
Account: 123-456-7890 / Acme Plumbing Co.

## Summary
"Search - Emergency" is budget-limited by 11:00 with strong buyer intent; "Search - Core" carries
mixed intent. Move $5/day, budget-neutral.

## Apply Manifest

```json
{
  "draft_version": "0.3",
  "customer_id": "123-456-7890",
  "customer_name": "Acme Plumbing Co.",
  "approved_by": "Jane Operator",
  "approved_at": "2026-12-07T11:50:00Z",
  "meta": {"budget_policy": {"allow_net_increase": false}},
  "actions": [
    {"id": "b1", "type": "SET_CAMPAIGN_DAILY_BUDGET", "risk": "medium", "reason": "Budget-limited buyer intent", "targets": {"campaign_name": "Search - Emergency", "proposed_daily_budget_micros": 55000000}, "guardrails": {"max_pct_change": 30, "cooldown_days": 7, "require_budget_neutral": true}},
    {"id": "b2", "type": "SET_CAMPAIGN_DAILY_BUDGET", "risk": "medium", "reason": "Mixed intent; fund the shift", "targets": {"campaign_name": "Search - Core", "proposed_daily_budget_micros": 55000000}, "guardrails": {"max_pct_change": 30, "cooldown_days": 7, "require_budget_neutral": true}}
  ]
}
```
