---
name: google-ads-structure
description: >
  Recommend Google Ads campaign and ad group structure based on intent separation, routing
  problems, brand/non-brand boundaries, competitor isolation, and landing-page fit. Uses
  live data (google-ads-mcp) or works with manual exports. Produces structure drafts. Use
  when the user asks how campaigns or ad groups should be organized.
---

# Google Ads Structure

> **Kit files.** `<kit>` is the `google-ads` skill directory: `~/.claude/skills/google-ads` (Claude Code), `~/.codex/skills/google-ads` (Codex), or the repo root in a git checkout. Find it with `<kit>/scripts/gads-home.sh` if unsure. **Workspace** (`workspace/ads/`) is always relative to the user's current project directory, never inside `<kit>`.

Read first:
- `<kit>/references/operator-thesis.md`
- `<kit>/references/intent-map.md`
- `<kit>/references/query-patterns.md`
- `<kit>/references/structure-playbook.md`
- `<kit>/references/deliverable-templates.md`

Read workspace if available:
- `workspace/ads/account.md`
- `workspace/ads/goals.md`
- `workspace/ads/intent-map.md`
- `workspace/ads/queries.md`
- `workspace/ads/winners.md`
- `workspace/ads/change-log.md`
- `workspace/ads/learnings.md`

---

## Data Acquisition

### Connected Mode (MCP available)

Pull via the `search` tool on `google-ads-mcp`:

**Primary: Ad group structure with performance:**
```sql
SELECT
  campaign.name,
  campaign.advertising_channel_type,
  ad_group.name,
  ad_group.status,
  ad_group.type,
  metrics.impressions,
  metrics.clicks,
  metrics.cost_micros,
  metrics.conversions,
  metrics.cost_per_conversion
FROM ad_group
WHERE campaign.status = 'ENABLED'
  AND ad_group.status = 'ENABLED'
  AND segments.date DURING LAST_30_DAYS
ORDER BY campaign.name, ad_group.name
```

**Primary: Keywords per ad group (intent mixing check):**
```sql
SELECT
  campaign.name,
  ad_group.name,
  ad_group_criterion.keyword.text,
  ad_group_criterion.keyword.match_type,
  ad_group_criterion.status,
  metrics.impressions,
  metrics.clicks,
  metrics.cost_micros,
  metrics.conversions
FROM keyword_view
WHERE campaign.status = 'ENABLED'
  AND ad_group.status = 'ENABLED'
  AND segments.date DURING LAST_30_DAYS
ORDER BY campaign.name, ad_group.name
```

**Supplementary: Search terms (to verify routing):**
```sql
SELECT
  search_term_view.search_term,
  campaign.name,
  ad_group.name,
  metrics.cost_micros,
  metrics.conversions
FROM search_term_view
WHERE segments.date DURING LAST_30_DAYS
ORDER BY metrics.cost_micros DESC
LIMIT 300
```

See `<kit>/data/gaql-recipes.md` for additional queries.

### Export Mode (no MCP)

Ask the user for:
- Campaign list with types, budgets, bid strategies
- Ad group list with campaign parent
- Keywords per ad group (at least the main ones)
- Search terms report helps but is not strictly required

---

## Process
1. **Announce mode** (connected/export).
2. Identify where unlike intent is currently mixed.
3. Determine whether the problem is better solved by split, merge, or routing.
4. Evaluate whether current campaign and ad group boundaries reflect real commercial meaning.
5. Recommend actions: keep / clean up / split / merge / route / rebuild.
6. Update workspace memory.

## Core Questions
- What traffic types are wrongly sharing one optimization bucket?
- Where is generic structure hiding high-intent signal?
- Where are negatives doing patchwork for a deeper structure problem?
- What structure would make bidding, copy, LPs, and reporting cleaner?

## Draft Output

### Structure Draft
**Trigger:** Analysis identifies intent mixing with measurable performance impact.

Create using `<kit>/drafts/templates/structure-draft.md`:
- Write to `workspace/ads/drafts/YYYY-MM-DD-[account-slug]-structure.md`
- Specify: current state, proposed state, keywords to move, budget impact, risk, reversibility
- Note dependencies on other drafts (e.g., "Add negatives first to prevent traffic bleed during restructure")
- Update `workspace/ads/drafts/_index.md`

Structure drafts themselves are not apply-eligible. If the restructure includes pausing keywords or ad groups, put those in a separate pause draft from `<kit>/drafts/templates/pause-draft.md`.

**Apply Manifest (required for apply-eligible drafts).** Negative, pause, and budget drafts must end with the template's `## Apply Manifest` JSON block (schema `0.3`): the real customer ID, one action per change, and campaign / ad group names, keyword text, and match types exactly as they appear in the account. Leave `approved_by` / `approved_at` as placeholders — only the human approves. `gads-apply.sh plan` reads only the manifest, so keep it consistent with the prose. Schema: `<kit>/drafts/ACTION-MANIFEST.md`.

### Always update workspace memory:
- `workspace/ads/findings.md` — structural observations
- `workspace/ads/change-log.md` — if recommending changes
- `workspace/ads/intent-map.md` — if routing analysis reveals new intent classes

## Rules
- Do not split just because the account feels messy.
- Do not over-segment thin volume.
- Recommend routing when negatives can solve the problem more cleanly than new structure.
- Distinguish between cleanup and full rebuild.
