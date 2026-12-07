# Draft: Negative Keywords — 2026-12-07
Status: approved
Skill: /google-ads search-terms
Account: 123-456-7890 / Acme Plumbing Co.

## Summary
Job seekers and DIY researchers are 31% of spend on "Search - Core". Block them, and pause the
broad keyword that keeps pulling them in.

## Evidence
- Source: search-terms review, last 30 days
- "plumber jobs", "plumbing careers near me", "how to unclog a drain", "free plumbing estimate template": 118 clicks, 0 conversions
- Related workspace files: queries.md, negatives.md

## Dependencies
- None

## Confidence
High — four clear non-buyer patterns with zero conversions over 30 days.

## Review
- [x] Evidence checked
- [x] Collateral risk checked
- [x] Dependencies checked
- **Decision:** approve
- **Decision reason:** clear waste, low collateral risk
- **Reviewed by:** Jane Operator
- **Reviewed on:** 2026-12-07
- **Applied on:** ____
- **Notes:** "free" is already a negative; expect a no-op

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
    {"id": "n2", "type": "ADD_NEGATIVE_CAMPAIGN", "risk": "low", "reason": "DIY researchers", "targets": {"campaign_name": "Search - Core", "keyword_text": "how to", "match_type": "PHRASE"}},
    {"id": "n3", "type": "ADD_NEGATIVE_CAMPAIGN", "risk": "low", "reason": "Freebie seekers", "targets": {"campaign_name": "Search - Core", "keyword_text": "free", "match_type": "PHRASE"}},
    {"id": "k1", "type": "PAUSE_KEYWORD", "risk": "low", "reason": "Broad term feeding the junk", "targets": {"campaign_name": "Search - Core", "adgroup_name": "Drain Cleaning", "keyword_text": "plumbing", "match_type": "BROAD"}}
  ]
}
```
