---
name: google-ads-rsas
description: >
  Generate or refine Google Ads RSA recommendations using real buyer language from search
  terms, intent clusters, and winning modifiers. Uses live data (google-ads-mcp) or works
  with manual exports. Produces RSA refresh drafts. Use when the user wants new or better
  responsive search ad headlines and descriptions.
---

# Google Ads RSAs

> **Kit files.** `<kit>` is the `google-ads` skill directory: `~/.claude/skills/google-ads` (Claude Code), `~/.codex/skills/google-ads` (Codex), or the repo root in a git checkout. Find it with `<kit>/scripts/gads-home.sh` if unsure. **Workspace** (`workspace/ads/`) is always relative to the user's current project directory, never inside `<kit>`.

Read first:
- `<kit>/references/operator-thesis.md`
- `<kit>/references/query-patterns.md`
- `<kit>/references/intent-map.md`
- `<kit>/references/rsa-playbook.md`
- `<kit>/references/deliverable-templates.md`

Read workspace if available:
- `workspace/ads/account.md`
- `workspace/ads/goals.md`
- `workspace/ads/intent-map.md`
- `workspace/ads/queries.md`
- `workspace/ads/winners.md`
- `workspace/ads/assets.md`
- `workspace/ads/learnings.md`

---

## Data Acquisition

### Connected Mode (MCP available)

Pull via the `search` tool on `google-ads-mcp`:

**Primary: RSA asset performance:**
```sql
SELECT
  asset.text_asset.text,
  asset.type,
  ad_group_ad_asset_view.performance_label,
  ad_group_ad_asset_view.field_type,
  campaign.name,
  ad_group.name,
  metrics.impressions,
  metrics.clicks,
  metrics.conversions
FROM ad_group_ad_asset_view
WHERE segments.date DURING LAST_30_DAYS
  AND campaign.status = 'ENABLED'
ORDER BY metrics.impressions DESC
```

**Supplementary: Search terms (for buyer language extraction):**
```sql
SELECT
  search_term_view.search_term,
  campaign.name,
  metrics.conversions,
  metrics.clicks,
  metrics.cost_micros
FROM search_term_view
WHERE segments.date DURING LAST_30_DAYS
  AND metrics.conversions > 0
ORDER BY metrics.conversions DESC
LIMIT 200
```

**Retrieval ladder** — if the search-term query returns no rows, follow the shared retrieval ladder in `<kit>/data/search-term-retrieval.md`. In `pmax-fallback` mode, use rows for buyer-language extraction only (language signal, not per-term performance). In `limited` mode, rely on existing asset performance data for copy direction.

**Supplementary: RSA ad-level data:**
```sql
SELECT
  campaign.name,
  ad_group.name,
  ad_group_ad.ad.responsive_search_ad.headlines,
  ad_group_ad.ad.responsive_search_ad.descriptions,
  ad_group_ad.ad.final_urls,
  metrics.impressions,
  metrics.clicks,
  metrics.conversions
FROM ad_group_ad
WHERE ad_group_ad.ad.type = 'RESPONSIVE_SEARCH_AD'
  AND campaign.status = 'ENABLED'
  AND segments.date DURING LAST_30_DAYS
```

See `<kit>/data/gaql-recipes.md` for additional queries.

### Export Mode (no MCP)

Ask the user for:
- RSA asset report (headlines, descriptions, performance labels)
- Or RSA preview from the ads tab
- Search terms report (for buyer language extraction)

---

## Process
1. **Announce mode** (connected/export).
2. Identify the target query cluster or intent bucket.
3. For search-term buyer language, run the shared retrieval ladder (`<kit>/data/search-term-retrieval.md`). In `pmax-fallback`, use rows for language extraction only. In `limited`, rely on asset performance data.
4. Extract buyer language and repeated modifiers from converting search terms when available, or from PMax query rows when only language visibility is available.
5. Review current RSA assets: what's BEST, GOOD, LOW, UNRATED?
6. Determine the core promise and LP fit.
7. **Competitor messaging (optional).** Only if StealAds connector tools are available: follow `<kit>/references/competitor-messaging-stealads.md` (read-only, max 3 competitors). Record findings in `workspace/ads/competitor-messaging.md` and cite them as "Competitor messaging (Meta, via StealAds)", separate from buyer language. Skip silently if the connector isn't there.
8. Recommend RSA components: headline themes, description angles, message hierarchy.
9. Save outputs to workspace memory.

## Draft Output

### RSA Refresh Draft
**Trigger:** Analysis shows (a) LOW-performing assets that could be replaced, or (b) buyer language patterns not represented in current ads.

Create using `<kit>/drafts/templates/rsa-draft.md`:
- Write to `workspace/ads/drafts/YYYY-MM-DD-[account-slug]-rsa-refresh.md`
- Include specific headlines (≤30 chars) and descriptions (≤90 chars)
- Note pin recommendations (use sparingly)
- Note which assets to consider removing and why
- Source each new asset to the buyer language it came from
- If competitor messaging was used, fill `### Competitor Messaging Inputs (optional)` and cite it as "Competitor messaging (Meta, via StealAds)"
- Update `workspace/ads/drafts/_index.md`

### Always update workspace memory:
- `workspace/ads/assets.md` — current asset inventory and new recommendations
- `workspace/ads/winners.md` — high-performing query language
- `workspace/ads/queries.md` — buyer language patterns

## Rules
- Do not write generic ads for mixed intent.
- Use real query language where possible.
- Keep LP alignment explicit.
- If the intent bucket is weak or noisy, say so before generating ads.
