# Draft: Test draft — 2026-12-07
Status: proposed
Skill: /google-ads negatives
Account: Acme Equipment Co. (1234567890)

## Summary
Test fixture draft (fake account).

## Apply Manifest

```json
{
  "draft_version": "0.3",
  "customer_id": "123-456-7890",
  "customer_name": "Acme Equipment Co.",
  "approved_by": "Test Approver",
  "approved_at": "2026-12-07T11:55:00Z",
  "actions": [
    {"id": "k1", "type": "PAUSE_KEYWORD", "reason": "Waste", "targets": {"campaign_name": "Brand Search", "adgroup_name": "Core", "keyword_text": "cheap widgets", "match_type": "EXACT"}}
  ]
}
```
