# Google Ads Copilot — Architecture

## The Big Picture

Google Ads Copilot is an AI agent that compounds learning over time. It reads search behavior, maps intent, surfaces waste, and proposes precise corrective actions — all grounded in real account data.

Not a dashboard replacement. Not a bid optimizer. A strategist with memory.

### Architecture: Read → Draft → Apply

```
┌─────────────────────────────────────────────────────────────┐
│                    Google Ads Copilot                        │
│                                                             │
│  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐      │
│  │  READ LAYER  │→ │  DRAFT LAYER │→ │  APPLY LAYER │      │
│  │              │  │              │  │              │      │
│  │ Live account │  │ Proposed     │  │ Controlled   │      │
│  │ data via MCP │  │ actions in   │  │ write-back   │      │
│  │ (read-only)  │  │ staging docs │  │ plan→commit  │      │
│  └──────────────┘  └──────────────┘  └──────────────┘      │
│         ↕                  ↕                ↕               │
│  ┌──────────────────────────────────────────────────┐      │
│  │              WORKSPACE MEMORY                     │      │
│  │     workspace/ads/ — persistent learning          │      │
│  └──────────────────────────────────────────────────┘      │
└─────────────────────────────────────────────────────────────┘
```

---

## Layer 1: READ (Live Today)

### What it is
The read layer pulls live account data using the **official `googleads/google-ads-mcp` MCP server** (pinned to `google-ads-mcp==0.0.6`). Since 0.0.6 the server can also write; this kit ships `data/google-ads-mcp.tools_config.yaml`, which enables only the `customers`, `search`, and `metadata` namespaces. All writes go through the audited apply layer instead. The kit's own scripts (`scripts/gads-doctor.sh`, `scripts/search-terms-retrieval.sh`, …) call the Google Ads REST API directly through `scripts/lib/http.sh`.

### What it provides
| Tool | Purpose |
|------|---------|
| `search_search` | Execute GAQL queries — campaigns, ad groups, search terms, conversions, budgets, assets, anything queryable |
| `customers_list_accessible_customers` | Discover which accounts/customer IDs the authenticated user can access |
| `metadata_get_resource_metadata` | Look up a resource's fields before querying it |

Hosts may show these with a server prefix (e.g. `mcp__google-ads-mcp__search_search`). The `search_search` tool accepts any valid [GAQL query](https://developers.google.com/google-ads/api/docs/query/overview), which means the copilot can pull:
- Campaign and ad group performance
- Search terms reports (the core of intent analysis)
- Conversion action configuration
- Budget and bid strategy details
- RSA asset performance
- Audience segments
- Change history
- Account-level settings

### Connected Mode vs Export Mode

**Connected Mode** (recommended)
- MCP server is configured with OAuth credentials (the developer token is optional — sunset by Google)
- Skills pull live data directly via GAQL queries
- Search terms, conversions, performance — all live
- Intent Map updates from real-time query data
- This is the primary mode

**Export Mode** (fallback)
- User pastes or uploads CSV/screenshots from Google Ads UI
- All analysis skills still work, just with static data
- Useful when: no API access yet, one-time audits, client accounts you can't connect
- Workspace memory still compounds across sessions

Both modes use the same analytical engine. Connected mode just feeds it live data instead of manual exports.

### How it connects

The `google-ads-mcp` server runs locally via `pipx`, pinned to `google-ads-mcp==0.0.6` with the kit's read-only tools config. Exact `claude mcp add` / `codex mcp add` commands and the JSON fallback are in [`data/mcp-config.md`](data/mcp-config.md).

Requirements:
- OAuth 2.0 credentials (`authorized_user` JSON; service-account ADC works for the MCP read layer only)
- A Google Cloud project with the Google Ads API enabled (`GOOGLE_CLOUD_PROJECT`)
- `pipx` installed
- No developer token (optional; sunset by Google)

### Why read-only is strategically strong

1. **Zero risk to live campaigns.** No accidental bid changes, no paused campaigns, no broken tracking. The copilot reads. That's it.

2. **Faster to deploy.** Read access is enough to start. No write-permission reviews, no billing setup for mutate calls.

3. **Trust is earned.** The agent proves its analytical value before it touches anything. You (or a client) see the quality of recommendations before granting write access. This is how you build trust with real money on the line.

4. **The hard part is the thinking, not the clicking.** The bottleneck in Google Ads management is never "I couldn't click the button." It's "I didn't know what to do." A system that tells you exactly what to change — with evidence — is 90% of the value even if the human clicks the buttons.

5. **Regulatory and client safety.** For agency use, read-only access to client accounts is a much easier conversation than write access. Clients who'd never grant API write access will happily share read access.

6. **Data compounds, actions are one-time.** The Intent Map, the query patterns, the learnings — these persist and get smarter. A negative keyword, once added, is done. The analytical layer is where compound value lives.

---

## Layer 2: DRAFT (Live Today)

### What it is
The draft layer turns audit findings and analysis into **concrete, staged proposed actions** written to the workspace as reviewable documents. These are not vague recommendations — they are specific, executable proposals with all the details needed to implement them.

### How it works

Every skill that produces actionable findings writes to the drafts system:

```
workspace/ads/drafts/
├── 2026-03-14-acme-plumbing-negatives.md   # Specific negatives to add
├── 2026-03-14-acme-plumbing-structure.md   # Structure changes to make
├── 2026-03-12-acme-plumbing-rsa-refresh.md # RSA copy changes
├── 2026-03-10-acme-plumbing-budget-realloc.md
├── _batch-2026-03-14-acme-plumbing.md      # Audit packet for one multi-draft run
├── _summary.md                           # Current prioritized backlog view
└── _index.md                             # Draft queue with status
```

### Draft document format

Every draft follows a standard shape:

```markdown
# Draft: [Action Type] — [Date]
Status: proposed | approved | applied | rejected | superseded

## Summary
One paragraph: what this proposes and why.

## Evidence
What data/analysis led to this recommendation.
Link to findings, search terms, intent map entries.

## Proposed Actions
### Action 1: [Specific thing]
- **Type:** add_negative | pause_campaign | adjust_budget | update_rsa | restructure | ...
- **Target:** Campaign / Ad Group / Account level
- **Detail:** Exact keyword, exact match type, exact scope
- **Risk:** What could go wrong
- **Reversibility:** Easy / Moderate / Hard

### Action 2: ...

## Dependencies
Actions that should happen before or after this one.

## Confidence
High / Medium / Low — with reasoning.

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
```

### Draft types

| Draft Type | Triggered By | Contains |
|------------|-------------|----------|
| `negatives` | search-terms, intent-map, audit | Exact negative keywords, match types, scopes, risk notes |
| `structure` | structure, audit, plan | Campaign/ad group splits, merges, routing changes |
| `rsa-refresh` | rsas, search-terms | New headlines, descriptions, pin recommendations |
| `budget-realloc` | budget, daily, audit | Specific $/% shifts between campaigns |
| `tracking-fix` | tracking, audit | Conversion action changes, tag fixes |
| `pmax-containment` | pmax, audit | Exclusion lists, asset group changes |

### Why drafts matter

- **Audit trail.** Every change recommendation is dated, evidenced, and trackable.
- **Review before action.** The human signs off (`approved_by` / `approved_at` in the manifest) before anything moves.
- **Batch operations.** Accumulate a week's worth of recommendations, review them together, apply the best ones.
- **Learning feedback.** After applying a draft, the agent can check whether the change actually helped — feeding back into the workspace memory.

---

## Layer 3: APPLY (Live)

### What it is
The apply layer executes approved draft actions against the Google Ads REST API (pinned version in `data/api-versions.json`, `v26` as of 2026-12-07) with controlled, audited writes. Scope: campaign and ad-group negatives, keyword and ad-group pauses, and bounded campaign daily budget changes. Full contract: [`APPLY-LAYER.md`](APPLY-LAYER.md).

### Safety model

```
Draft (proposed) → Human approves (approved_by/approved_at) → plan (validateOnly, confirm code)
      → human confirms the code → commit (re-check live state, mutate, verify, log) → undo (plan → commit)
```

Six invariants hold everywhere (verbatim in `APPLY-LAYER.md`, `CLAUDE.md`, `AGENTS.md`, and the apply skill): only `commit` changes an account; commits need a fresh plan from an approved draft whose code the human confirmed; live state is re-checked before every mutation; every mutation is validated, verified, and logged; every change has a reversal record; agents never invent a confirmation. `GADS_READ_ONLY=1` is a global kill switch.

### Write actions by value-to-risk (1–3 are live; 4–5 are not built)

These are ordered by value-to-risk ratio — the actions where automation saves the most time with the least danger:

#### 1. Add Negative Keywords
- **Risk:** Low (easily reversible — just remove the negative)
- **Value:** High (the #1 most common recommendation from search terms analysis)
- **Complexity:** Simple API call — `KeywordPlanNegativeKeyword` or campaign/ad group level negatives
- **Why first:** This is what operators do most often after reviewing search terms. The copilot already identifies them precisely. Automating the "add these 12 negatives at phrase match to campaign X" step saves real time.

#### 2. Pause / Enable Campaigns or Ad Groups
- **Risk:** Low-medium (easily reversible — just re-enable)
- **Value:** Medium (useful for seasonal, budget, or performance-based decisions)
- **Complexity:** Simple status toggle
- **Why second:** Straightforward, reversible, and the draft layer already identifies when things should be paused.

#### 3. Adjust Campaign Budgets
- **Risk:** Medium (money moves, but bounded by daily budget caps)
- **Value:** High (budget reallocation is a core operator action)
- **Complexity:** Single field update per campaign
- **Why third:** The budget skill already recommends specific dollar shifts. Automating "move $50/day from campaign A to campaign B" is precise and auditable.

#### 4. Update RSA Assets (Add/Remove Headlines & Descriptions)
- **Risk:** Medium (affects ad serving, but old assets remain until removed)
- **Value:** High (RSA refresh from buyer language is a signature copilot strength)
- **Complexity:** Moderate — requires asset creation and ad association
- **Why fourth:** The copilot generates RSA copy from real query language. The gap between "here are 5 headlines worth testing" and "they're live in ad group X" is pure friction.

#### 5. Create/Update Shared Negative Keyword Lists
- **Risk:** Low (reversible, and shared lists are cleaner than campaign-level negatives)
- **Value:** High (scales negative management across campaigns)
- **Complexity:** Moderate — list CRUD + campaign association
- **Why fifth:** This extends action #1 from tactical (add 12 negatives to one campaign) to structural (maintain organized negative lists across the account).

### Actions deliberately NOT in the first batch

| Action | Why Not Yet |
|--------|-------------|
| Create new campaigns | Too structural, too many parameters, too much risk of getting it wrong |
| Change bid strategies | Affects smart bidding learning, hard to reverse cleanly |
| Modify audience targeting | Complex interactions, hard to predict downstream effects |
| Create/modify extensions | Lower leverage, rarely the bottleneck |
| Asset group changes (PMax) | PMax is too opaque for confident automated changes |

---

## Product Framing

### The Pitch
**"An AI Google Ads operator for Claude Code and Codex that manages accounts through search intent, not bid automation."**

It's a skill package — not a SaaS product. Install it into Claude Code, Codex, or any agent that reads `SKILL.md` folders and your AI gets the strategic framework + persistent workspace memory to manage Google Ads accounts like a senior strategist.

### For Agencies
Connect client accounts (read-only) → instant strategic visibility. Every audit finding becomes a concrete draft. The weekly draft review replaces "what should we do" meetings. The Intent Map builds institutional knowledge that survives team turnover.

### Positioning
Most Google Ads tools are dashboard replacers, bid optimizers, or rule engines. This is none of those:

- **Intent-first** — reads search behavior, not just metrics
- **Memory** — compounds learning across sessions, never starts over
- **Decision-oriented** — every output ends in "what to do," not "what happened"
- **Human-in-the-loop** — nothing changes without review and approval
- **Works anywhere** — live API or manual exports, same engine

---

## File Structure

```
google-ads-copilot/
├── README.md  ARCHITECTURE.md  APPLY-LAYER.md  OPERATOR-PLAYBOOK.md  DEMO-WORKFLOW.md
├── CLAUDE.md  AGENTS.md  CHANGELOG.md  VERSION  LICENSE
├── install.sh  uninstall.sh
├── google-ads/                     # Orchestrator skill (becomes the installed kit home)
│   ├── SKILL.md
│   └── references/                 # Strategic playbooks (+ optional StealAds reference)
├── references -> google-ads/references   # so <kit> = repo root works in a checkout
├── skills/google-ads-*/SKILL.md    # 15 sub-skills (connect, daily, search-terms, intent-map,
│                                   #   negatives, tracking, structure, rsas, budget,
│                                   #   plan, audit, landing-review, draft-summary, pmax, apply)
├── agents/                         # Subagents (installed as ~/.claude/agents/google-ads-*.md)
├── data/                           # MCP config + tools_config.yaml, api-versions.json,
│                                   #   GAQL recipes, credential templates
├── drafts/                         # DRAFTS.md, ACTION-MANIFEST.md, templates/
├── scripts/
│   ├── lib/                        # env.sh, http.sh (offline guard + mock), gaql.sh
│   ├── apply-layer/                # gads-apply / gads-undo / review / status / auth / smoke test
│   ├── gads-doctor.sh  gads-home.sh  check-api-version.sh  build-examples.sh
│   ├── list-customers.sh  search-terms-retrieval.sh  negative-inventory.sh
│   └── package/build-release.sh
├── workspace-template/ads/         # Seed for a project's workspace/ads/
├── examples/                       # Hand-written analyses + generated apply transcripts
├── evals/                          # Offline evals (python3 evals/run.py)
├── tests/                          # Offline test suite (tests/run.sh), fixtures
└── .github/workflows/              # ci.yml, api-version-watch.yml
```

Installed, everything except the sub-skills lands in one kit home
(`~/.claude/skills/google-ads/` by default); each sub-skill gets its own
top-level skill directory. The user's `workspace/ads/` stays in their project.

### What changed from v0.1
1. **Added `data/`** — MCP configuration docs, GAQL query recipes, export format specs
2. **Added `drafts/`** — Draft system documentation and templates for each action type
3. **Added `workspace-template/ads/drafts/`** — Per-account draft queue
4. **Architecture doc** — This file, explaining the three-layer model
5. **Updated skills** — Each skill now documents its data source (MCP query or export) and draft output

---

## Implementation Sequence

### Phase 1: Read Layer (Now)
- [x] Analytical skills exist and work with export data
- [x] Document MCP server setup for connected mode
- [x] Write GAQL recipe library for each skill's data needs
- [x] Add connected-mode data fetching instructions to each skill
- [x] Test with real accounts via `google-ads-mcp` (multiple live accounts validated)
- [x] Connected-mode onboarding skill (`google-ads-connect`)
- [x] Customer discovery and selection flow
- [x] Health check scripts (`scripts/test-mcp.sh`, `scripts/list-customers.sh`)
- [x] Date range fallback protocol for dormant/sparse accounts
- [x] keyword_view supplementation for search-terms and negatives analysis
- [x] Fix env var docs (`GOOGLE_CLOUD_PROJECT`, not `GOOGLE_PROJECT_ID`)

### Phase 2: Draft Layer (Now)
- [x] Define draft document format
- [x] Create draft templates for each action type
- [x] Update each skill to output drafts when actionable findings exist
- [x] Build draft index/queue system in workspace
- [x] Add draft review workflow to daily operator
- [x] Add "negatives to remove/narrow/move" sections to negative draft template
- [x] Tighten tracking confidence rubric with explicit thresholds
- [x] Account-slug naming for drafts (e.g., `2026-03-14-acme-plumbing-negatives.md`)
- [x] Batch summary file for multi-draft audit runs
- [x] Draft review checklist UX improvements

### Phase 3: Apply Layer (Live)
- [x] Write actions: negatives, pauses, bounded campaign budgets
- [x] Two-phase plan → commit with validateOnly, confirm codes, 15-minute expiry, drift checks
- [x] Audit trail, locked reversal registry, undo with the same plan → commit flow
- [x] Offline test suite with a mocked HTTP layer; CI on Linux + macOS (bash 3.2)
- [ ] Expanded write scope (shared negative lists, RSA assets) as confidence accumulates

---

## Decision Log

| Date | Decision | Reasoning |
|------|----------|-----------|
| 2026-03-14 | Use `googleads/google-ads-mcp` for read layer | Official Google implementation, read-only by design, actively maintained, uses standard GAQL |
| 2026-03-14 | Support both connected and export modes | Maximizes reach — some accounts can't do API, but the analysis is still valuable |
| 2026-03-14 | Draft layer uses markdown files in workspace | Keeps everything in the workspace memory system, human-readable, version-controllable |
| 2026-03-14 | Apply layer starts with smallest blast radius | Negatives + pauses first. Prove safety model before expanding write scope. |
| 2026-03-14 | Negative keywords are the first write action | Highest frequency recommendation, lowest risk, most easily reversible |
| 2026-12-07 | Two-phase plan → commit; manifest + approval required | Agents must not be able to self-confirm; every change is validated, drift-checked, and reversible |
| 2026-12-07 | Pin `google-ads-mcp==0.0.6` with a read-only tools config | 0.0.6 added write tools; this kit writes only through its audited apply layer |
