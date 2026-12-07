# Draft: Negative Keywords — 2026-12-07
Status: approved
Skill: /google-ads negatives
Account: 123-456-7890 / Acme Plumbing Co.

## Summary
Two job-seeker negatives for "Search - Core".

## Apply Manifest

```json
{
  "draft_version": "0.3",
  "customer_id": "123-456-7890",
  "customer_name": "Acme Plumbing Co.",
  "approved_by": "Jane Operator",
  "approved_at": "2026-12-07T11:50:00Z",
  "actions": [
    {"id": "n1", "type": "ADD_NEGATIVE_CAMPAIGN", "risk": "low", "reason": "Job seekers", "targets": {"campaign_name": "Search - Core", "keyword_text": "jobs", "match_type": "PHRASE"}},
    {"id": "n2", "type": "ADD_NEGATIVE_CAMPAIGN", "risk": "low", "reason": "Job seekers", "targets": {"campaign_name": "Search - Core", "keyword_text": "careers", "match_type": "PHRASE"}}
  ]
}
```
