# Google Ads Copilot

> **Public Alpha — Builder Preview**
> An AI Google Ads operator for Claude Code and Codex that manages accounts through search intent, not bid automation. Read → Draft → Apply, with every live change planned, confirmed, verified, logged, and reversible. This is an early release for builders and agencies who want to try the intent-first approach.

Most Google Ads problems are not bid problems.
They are **intent-mixing problems**.

Your account is buying different kinds of searches — buyers, comparison shoppers, researchers, job seekers, freebie hunters — and mixing them together. When that happens, bids optimize against noise, RSAs get generic, good traffic subsidizes bad traffic, and every budget decision is distorted.

Google Ads Copilot is an AI agent that reads search behavior, builds a durable Intent Map, finds waste, isolates signal, and turns what the account is learning into structure, copy, and scale decisions. Every recommendation is staged as a reviewable draft. Nothing changes without your approval.

Not a dashboard. Not a bid optimizer. Not a generic audit checklist.

**A strategist with memory.**

---

## How It Works

```
READ  →  DRAFT  →  APPLY
```

| Layer | What happens |
|-------|-------------|
| **Read** | Pull live account data via Google's official `google-ads-mcp` MCP server (pinned to 0.0.6 with a read-only tools config). Or work with manual CSV exports — same analytical engine either way. |
| **Draft** | Every actionable finding becomes a concrete proposal — specific negatives, structure changes, budget moves, RSA directions — staged for human review. |
| **Apply** | Controlled write-back for approved drafts. Live scope: **add negative keywords**, **pause keywords/ad groups**, and **campaign daily budget changes** with guardrails. `plan` (validated server-side, no changes) → you confirm the code → `commit` (drift-checked, verified, logged) → undo with the same flow. |

**See [ARCHITECTURE.md](ARCHITECTURE.md) for the full design, safety model, and roadmap.**

---

## Two Ways to Run It

### Connected Mode (recommended)
Connect the MCP server with OAuth credentials and the agent pulls live data automatically — search terms, keywords, conversions, budgets, everything via GAQL. No developer token needed.

You get: live account data, automatic account discovery, date-range fallback for sparse accounts, cross-referencing search terms against targeted keywords, and health detection out of the box.

**Setup:** [Install](#install) → [connect](#connected-mode-setup) → `/google-ads connect setup`.

### Export Mode (zero setup)
Paste a CSV from Google Ads. The analytical engine is the same — you just feed it manually. Good for one-off audits or accounts where you don't have API access yet.

Both modes produce the same quality of analysis and drafts.

---

## What It Can Do

15 skills across three layers. The full operator workflow is in [OPERATOR-PLAYBOOK.md](OPERATOR-PLAYBOOK.md).

### Run the Account
| Command | What happens |
|---------|-------------|
| `/google-ads connect` | Set up, health check, pick an account |
| `/google-ads daily` | What matters today — bleeding campaigns, waste, opportunities |
| `/google-ads audit` | Full strategic review across all layers |
| `/google-ads draft-summary` | See what's queued, prioritized, with dependencies mapped |

### Analyze
| Command | What happens |
|---------|-------------|
| `/google-ads search-terms` | Find waste, signal, messaging clues, routing problems. For PMax-heavy accounts, falls back to query-row visibility mode when classic Search-term rows are unavailable |
| `/google-ads intent-map` | Build the account's durable intent model |
| `/google-ads negatives` | Specific negatives with scope, risk, and collateral notes |
| `/google-ads tracking` | Is the account trustworthy enough to optimize? |
| `/google-ads structure` | Campaign/ad group restructuring recommendations |
| `/google-ads rsas` | RSA directions from actual buyer language |
| `/google-ads budget` | Budget/scaling decisions grounded in signal quality |
| `/google-ads plan` | Plan or rebuild account architecture from scratch |
| `/google-ads pmax` | PMax analysis through the intent contamination lens |
| `/google-ads landing-review` | Landing page diagnosis — tracking vs UX vs both |

### Act
| Command | What happens |
|---------|-------------|
| `/google-ads apply [draft]` | Plan an approved draft, then commit after you confirm the code — verified and logged |
| `/google-ads undo [rev-id]` | Reverse an applied action (same plan → confirm → commit flow) |
| `/google-ads apply log` | Full audit trail of everything applied |

---

## Why This Exists

Most Google Ads tools report metrics, enforce generic best practices, or automate bids. None of them think about what the account is *actually buying*.

Google Ads Copilot starts from search intent — what people typed, what they meant, and whether the account structure reflects that reality.

| | What it means |
|---|---|
| **Intent-first** | Reads search behavior, not just metrics |
| **Memory** | Compounds learning across sessions — never starts from scratch |
| **Decision-oriented** | Every output ends in "what to do," not "what happened" |
| **Draft-staged** | Concrete proposals you can read, approve, or reject |
| **Human-in-the-loop** | Nothing changes without your explicit confirmation |
| **Safe writes** | Smallest blast radius first, full audit trail, instant undo |
| **Works anywhere** | Live API or manual exports — same engine |

---

## Install

```bash
git clone https://github.com/TheMattBerman/google-ads-copilot.git
cd google-ads-copilot
./install.sh                     # Claude Code: ~/.claude/skills (+ subagents in ~/.claude/agents)
./install.sh --codex             # also install for Codex: ${CODEX_HOME:-~/.codex}/skills
./install.sh --target <dir>      # any other agent that reads SKILL.md folders
./install.sh --dry-run           # show what would change
./uninstall.sh                   # same flags; removes only what install.sh created
```

This installs a kit home (`<target>/google-ads/`: the orchestrator skill plus references, data,
templates, and scripts) and one skill folder per sub-skill (`<target>/google-ads-*/`).

**Your workspace lives in your project folder (`workspace/ads/`), not in the install dir.** Run your
agent from the project you want the account memory in. Upgrading or uninstalling never touches it.

Upgrading from an older install? If `install.sh` warns about a workspace under an old install
directory, move it into your project with the `mv` command it prints — it holds your reversal
registry, which undo needs.

### Try It in 5 Minutes (export mode)
1. `./install.sh`
2. Export search terms from Google Ads (last 30 days, CSV)
3. `/google-ads search-terms` → paste your data
4. Check `workspace/ads/drafts/` for what it found

### Connected Mode Setup
1. Create your config files (mode 600, never overwritten):
   ```bash
   ~/.claude/skills/google-ads/scripts/apply-layer/gads-auth.sh --init
   ```
   This writes `~/.config/google-ads-copilot/credentials.json` (an `authorized_user` OAuth JSON —
   or point `GOOGLE_APPLICATION_CREDENTIALS` at the file `gcloud auth application-default login`
   writes) and `~/.config/google-ads-copilot/env.sh`. Fill them in, then `source` the env file.
2. Check everything (read-only):
   ```bash
   ~/.claude/skills/google-ads/scripts/gads-doctor.sh --customer <CID>
   ```
3. Register the MCP server (pinned, read-only tools config):
   ```bash
   # Claude Code
   claude mcp add google-ads-mcp --scope user \
     -e GOOGLE_APPLICATION_CREDENTIALS=/abs/path/credentials.json \
     -e GOOGLE_CLOUD_PROJECT=your-project-id \
     -e GOOGLE_ADS_MCP_TOOLS_CONFIG=$HOME/.claude/skills/google-ads/data/google-ads-mcp.tools_config.yaml \
     -- pipx run --spec google-ads-mcp==0.0.6 google-ads-mcp

   # Codex
   codex mcp add google-ads-mcp \
     --env GOOGLE_APPLICATION_CREDENTIALS=/abs/path/credentials.json \
     --env GOOGLE_CLOUD_PROJECT=your-project-id \
     --env GOOGLE_ADS_MCP_TOOLS_CONFIG=$HOME/.codex/skills/google-ads/data/google-ads-mcp.tools_config.yaml \
     -- pipx run --spec google-ads-mcp==0.0.6 google-ads-mcp
   ```
   Other hosts and details: [data/mcp-config.md](data/mcp-config.md).
4. `/google-ads connect setup` → discovers your accounts, picks one, writes `workspace/ads/account.md`
5. `/google-ads daily` or `/google-ads audit` → live data flows automatically
6. Review drafts → approve → plan → confirm → commit → verify

The repo does not ship any real credentials. Only templates are committed.

**Environment variables:**
| Variable | Required | Notes |
|----------|----------|-------|
| `GOOGLE_APPLICATION_CREDENTIALS` | Yes | Path to an `authorized_user` OAuth JSON (default `~/.config/google-ads-copilot/credentials.json`) |
| `GOOGLE_CLOUD_PROJECT` | For MCP | Google Cloud project ID that owns the OAuth client |
| `GOOGLE_ADS_LOGIN_CUSTOMER_ID` | If MCC | Manager account ID (dashes are stripped) |
| `GOOGLE_ADS_DEVELOPER_TOKEN` | No | Optional — sunset by Google in Sept 2026; leave unset |
| `GADS_WORKSPACE` | No | Workspace dir (default `./workspace/ads`; `--workspace DIR` wins) |
| `GADS_OPERATOR` | No | Name recorded in the audit trail (default: `git config user.name`, then `$USER`) |
| `GADS_API_VERSION` | No | Override the pinned API version (`v26`); see `data/api-versions.json` |
| `GADS_READ_ONLY` | No | `1` = kill switch: every commit and the smoke test refuse |

### Applying a draft

A draft is applied only after a human approves it (fills `approved_by` / `approved_at` in its
`## Apply Manifest`). The agent then runs:

```text
$ gads-apply.sh plan workspace/ads/drafts/2026-12-07-acme-plumbing-negatives.md
…dry-run table: every action, its live pre-state, and Google's validateOnly result…
CONFIRM CODE: 3f9c2a1b   (expires in 15 minutes)
Commit with: gads-apply.sh commit plan-20261207-… --confirm 3f9c2a1b

you> confirm 3f9c2a1b

$ gads-apply.sh commit plan-20261207-… --confirm 3f9c2a1b
…each action: live state re-checked → mutated → verified → logged, with a reversal id…
```

Full generated transcripts: [examples/apply-workflow-example.md](examples/apply-workflow-example.md),
[examples/negative-apply-undo-example.md](examples/negative-apply-undo-example.md),
[examples/budget-apply-example.md](examples/budget-apply-example.md).

### Safety

The apply layer enforces six invariants ([APPLY-LAYER.md](APPLY-LAYER.md)): only `commit` changes an
account; every commit needs a fresh plan from an approved draft whose code you confirmed; live state
is re-checked before each mutation; every mutation is validated, verified, and logged; every change
is reversible; agents never invent your confirmation. The scripts never read a confirmation from
stdin, so an agent can't pipe one in.

For a second, harness-level gate, make Claude Code ask you before any commit. In `~/.claude/settings.json`
(or the project's `.claude/settings.json`):

```json
{ "permissions": { "ask": [
    "Bash(*gads-apply.sh commit*)", "Bash(*gads-undo.sh commit*)", "Bash(*gads-smoke-test.sh*)"
] } }
```

Claude Code checks `ask` rules before `allow` rules, so these prompt even if a broader allow rule matches,
including inside compound commands and after `VAR=…` prefixes (per the
[permissions docs](https://code.claude.com/docs/en/permissions), December 2026). The patterns expect
`commit` right after the script name, which is how the apply skill calls it. This is a guard rail, not a
security boundary: a renamed copy of the script would not match.

In Codex, run with an approval policy that asks before untrusted commands (e.g. `--ask-for-approval untrusted`).
`GADS_READ_ONLY=1` turns every write path off.

### Works with StealAds (optional)

If you have the [StealAds](https://stealads.ai) connector, `/google-ads rsas` can pull competitor Meta ad messaging as extra evidence. Read-only; no credits are spent by this kit. See [google-ads/references/competitor-messaging-stealads.md](google-ads/references/competitor-messaging-stealads.md).

### Install from a Release Bundle

```bash
./scripts/package/build-release.sh                   # → dist/google-ads-copilot-$(cat VERSION).tar.gz
./install.sh dist/google-ads-copilot-$(cat VERSION).tar.gz
./install.sh /path/to/google-ads-copilot-$(cat VERSION)   # an unpacked bundle works too
```

**See [DEMO-WORKFLOW.md](DEMO-WORKFLOW.md) for a guided walkthrough of the full cycle.**

---

## Workspace Memory

Every session compounds. The agent writes to `workspace/ads/` — a persistent knowledge base that survives between runs:

| File | Purpose |
|------|---------|
| `account.md` | Account profile and setup |
| `goals.md` | Business objectives and KPIs |
| `intent-map.md` | Durable model of search behavior |
| `queries.md` | Query patterns and clusters |
| `negatives.md` | Exclusion history |
| `winners.md` | What's working and why |
| `tests.md` | Active tests and hypotheses |
| `findings.md` | Analytical notes |
| `change-log.md` | What was changed and when |
| `learnings.md` | What the account has taught us |
| `drafts/` | Staged action proposals |
| `audit-trail/` | Apply session logs + reversal registry |

Draft filenames use `YYYY-MM-DD-[account-slug]-[type].md`. Multi-draft audit runs also produce `_batch-YYYY-MM-DD-[account-slug].md` as a durable audit packet, while `_summary.md` remains the live prioritized backlog snapshot.

---

## Package Structure

```text
google-ads-copilot/
├── README.md                    # This file
├── ARCHITECTURE.md              # Three-layer design doc
├── APPLY-LAYER.md               # Apply layer contract (plan/commit, invariants, audit, undo)
├── OPERATOR-PLAYBOOK.md         # Full operator workflow loop
├── DEMO-WORKFLOW.md             # Guided walkthrough
├── CLAUDE.md  AGENTS.md         # Rules for coding agents working on this repo
├── CHANGELOG.md  VERSION  LICENSE
├── install.sh  uninstall.sh
│
├── google-ads/                  # Orchestrator skill (installed as the kit home)
│   ├── SKILL.md
│   └── references/              # Strategic playbooks
│
├── skills/                      # 15 sub-skills, each installed as its own skill folder
│   ├── google-ads-apply/        google-ads-audit/        google-ads-budget/
│   ├── google-ads-connect/      google-ads-daily/        google-ads-draft-summary/
│   ├── google-ads-intent-map/   google-ads-landing-review/  google-ads-negatives/
│   ├── google-ads-plan/         google-ads-pmax/         google-ads-rsas/
│   └── google-ads-search-terms/ google-ads-structure/    google-ads-tracking/
│
├── agents/                      # Subagents (Claude Code)
├── scripts/
│   ├── lib/                     # env.sh, http.sh (offline guard + mock), gaql.sh
│   ├── apply-layer/             # Write-path CLI (bash + curl + jq)
│   ├── gads-doctor.sh           # Read-only health check
│   ├── list-customers.sh        # Account discovery
│   └── package/                 # Release bundles
├── data/                        # MCP config, API versions, GAQL recipes, templates
├── drafts/                      # Draft templates per action type
├── examples/                    # Example outputs (apply transcripts are generated)
├── evals/                       # Offline evals (python3 evals/run.py)
├── tests/                       # Offline test suite (tests/run.sh)
├── .github/workflows/           # CI (Linux + macOS bash 3.2), API version watch
└── workspace-template/          # Blank workspace for new accounts
```

---

## Apply Scope

| Action | Status | Risk | Undo |
|--------|--------|------|------|
| Add campaign-level negative keyword | ✅ Live | Low | Remove the negative |
| Add ad-group-level negative keyword | ✅ Live | Low | Remove the negative |
| Pause keyword | ✅ Live | Low | Re-enable keyword |
| Pause ad group | ✅ Live | Medium | Re-enable ad group |
| Set campaign daily budget | ✅ Live | Medium | Restore the prior `amount_micros` |

Budget applies are limited to non-shared campaign daily budgets, with hard guardrails: max 30% per action, min meaningful delta, a 7-day per-campaign cooldown (undone changes still count), tracking confidence gate, pending-tracking-draft block, budget-neutral default, and `--confirm-budgets` on commit.

**Still excluded:** shared budgets, bid strategy changes, campaign creation, RSA edits, enabling paused entities, deletions.

---

## What's Next

This is a public alpha. The analytical engine and apply layer are solid — tested on real accounts with real money. Current next steps:

- Expanded write actions after budget apply proves out
- More example walkthroughs from real (anonymized) accounts
- Broader eval coverage for decision quality and write-path regressions
- A Claude Code plugin package

If you're running Google Ads for clients or your own business, try it. Break it. Tell me what's missing.

---

## License

See [LICENSE](LICENSE).
