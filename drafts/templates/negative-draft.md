# Draft: Negative Keywords — [DATE]
Status: proposed
Skill: /google-ads negatives
Account: [Customer ID / Name]

## Summary
[One paragraph: how many negatives to add, how many to remove/narrow, which campaigns, why these were selected.]

## Evidence
- Source: [search-terms analysis / intent-map review / audit]
- Date range analyzed: [e.g., last 30 days]
- Total waste identified: $[amount] on [N] non-converting terms
- Keyword view cross-reference: [Yes/No — note which targeted keywords triggered waste]
- Related workspace files: findings.md, queries.md

---

## Section A: Negatives to ADD

### Negative 1: "[keyword]"
- **Match type:** phrase | exact | broad
- **Scope:** Campaign "[name]" | Ad Group "[name]" | Shared list "[name]"
- **Reason:** [Why this is bad traffic — intent class, zero conversions, etc.]
- **Triggering keyword:** [Which targeted keyword(s) caused this match, if known from keyword_view]
- **Spend wasted:** $[amount] over [period]
- **Collateral risk:** [What good traffic could be blocked — or "none identified"]
- **Reversibility:** Easy (remove negative)

### Negative 2: "[keyword]"
- **Match type:**
- **Scope:**
- **Reason:**
- **Triggering keyword:**
- **Spend wasted:**
- **Collateral risk:**
- **Reversibility:** Easy

[... repeat for each negative to add]

---

## Section B: Negatives to REMOVE

Existing negatives that may be blocking valuable traffic. These should be reviewed and removed or narrowed.

### Remove 1: "[keyword]"
- **Current match type:** [phrase | exact | broad]
- **Current scope:** Campaign "[name]" | Ad Group "[name]" | Shared list "[name]"
- **Reason to remove:** [Why this negative is harmful — blocking valuable traffic, overly broad, outdated]
- **Evidence:** [What traffic is being blocked? Estimated opportunity cost? Did keyword_view show low impressions on terms this negative might suppress?]
- **Risk of removal:** [What bad traffic might return if removed]
- **Alternative:** [If not full removal — narrow to exact match? Move to different scope? Replace with more specific negative?]

### Remove 2: "[keyword]"
- **Current match type:**
- **Current scope:**
- **Reason to remove:**
- **Evidence:**
- **Risk of removal:**
- **Alternative:**

[... repeat for each negative to remove]

---

## Section C: Negatives to NARROW or MOVE

Existing negatives that aren't wrong, but are scoped too broadly or placed at the wrong level.

### Narrow 1: "[keyword]"
- **Current state:** [match type] at [scope]
- **Proposed change:** [new match type] at [new scope]
- **Reason:** [Why the current scope is too aggressive]
- **Example of blocked good traffic:** [Specific queries being suppressed]

[... repeat for each]

---

## Apply Manifest

The manifest is what `gads-apply.sh plan` reads; the prose above is for humans.
Leave `approved_by` / `approved_at` as placeholders: `plan` refuses the draft
until a human approves it and fills them in (name + ISO time). Agents never fill
them unless the user explicitly says they approve this draft.

```json
{
  "draft_version": "0.3",
  "customer_id": "[10-digit CID]",
  "approved_by": "<name — filled by the approving human>",
  "approved_at": "<ISO time, e.g. 2026-12-07T12:00:00Z>",
  "actions": [
    {
      "id": "n1",
      "type": "ADD_NEGATIVE_CAMPAIGN",
      "risk": "low",
      "reason": "[short reason <= 240 chars]",
      "targets": {
        "campaign_name": "[Campaign Name]",
        "keyword_text": "[keyword]",
        "match_type": "PHRASE"
      }
    },
    {
      "id": "n2",
      "type": "ADD_NEGATIVE_ADGROUP",
      "risk": "low",
      "reason": "[short reason <= 240 chars]",
      "targets": {
        "campaign_name": "[Campaign Name]",
        "adgroup_name": "[Ad Group Name]",
        "keyword_text": "[keyword]",
        "match_type": "EXACT"
      }
    }
  ]
}
```

- Only Section A (additions) is apply-eligible. Removals and narrows (Sections B/C) stay manual.
- One action per negative; ids must be unique. `match_type` is `EXACT`, `PHRASE`, or `BROAD`.

## Dependencies
- [e.g., "Apply structure changes from 2026-03-14-acme-plumbing-structure.md first" or "None"]

## Confidence
[High / Medium / Low] — [reasoning]

## Review
- [ ] Evidence checked
- [ ] Collateral risk checked
- [ ] Dependencies checked
- **Decision:** approve | defer | reject
- **Decision reason:** ____
- **Reviewed by:** ____
- **Reviewed on:** ____
- **Applied on:** ____
- **Notes:** ____
