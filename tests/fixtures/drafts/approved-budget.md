# Draft: Budget reallocation — 2026-12-07
Status: proposed
Skill: /google-ads budget
Account: Acme Equipment Co. (1234567890)

## Summary
Test fixture draft (fake account). Move $5/day from Generic Search to Brand Search.

## Apply Manifest

```json
{
  "draft_version": "0.3",
  "customer_id": "1234567890",
  "customer_name": "Acme Equipment Co.",
  "approved_by": "Test Approver",
  "approved_at": "2026-12-07T11:55:00Z",
  "meta": {"budget_policy": {"allow_net_increase": false}},
  "actions": [
    {"id": "b1", "type": "SET_CAMPAIGN_DAILY_BUDGET", "reason": "Brand is capped", "targets": {"campaign_name": "Brand Search", "proposed_daily_budget_micros": 55000000}, "guardrails": {"max_pct_change": 30, "cooldown_days": 7}},
    {"id": "b2", "type": "SET_CAMPAIGN_DAILY_BUDGET", "reason": "Generic is weak", "targets": {"campaign_name": "Generic Search", "proposed_daily_budget_micros": 55000000}, "guardrails": {"max_pct_change": 30, "cooldown_days": 7}}
  ]
}
```
