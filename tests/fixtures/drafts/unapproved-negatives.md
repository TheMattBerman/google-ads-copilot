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
  "approved_by": "",
  "approved_at": "",
  "actions": [
    {"id": "n1", "type": "ADD_NEGATIVE_CAMPAIGN", "reason": "Job seekers", "targets": {"campaign_name": "Brand Search", "keyword_text": "jobs", "match_type": "phrase"}},
    {"id": "n2", "type": "ADD_NEGATIVE_CAMPAIGN", "reason": "Job seekers", "targets": {"campaign_name": "Brand Search", "keyword_text": "careers", "match_type": "PHRASE"}}
  ]
}
```
