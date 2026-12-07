# Apply Layer — CLI Scripts

The safe-write path from approved drafts to Google Ads API mutations. Design and
contract: [`APPLY-LAYER.md`](../../APPLY-LAYER.md).

```
approved draft ──► plan ──► human confirms code ──► commit ──► verify ──► audit ──► (undo: plan ──► commit)
                   (validateOnly, no changes)       (re-check live state per action)
```

## Scripts

| Script | Purpose |
|--------|---------|
| `gads-apply.sh` | `plan` / `commit` / `convert` / `review` / `--parse-only` |
| `gads-undo.sh` | `plan` / `commit` / `--list` for reversals |
| `gads-review.sh` | Local draft review — action breakdown + risk, no API calls |
| `gads-status.sh` | Operator overview — connection, drafts, reversals |
| `gads-auth.sh` | Credentials check, token refresh, `--init` scaffolding |
| `gads-smoke-test.sh` | Owner-run live write-cycle check (`--live negative|budget`) |
| `lib/config.sh` | API version pin, limits, GAQL escaping |
| `lib/parse-draft.sh` | Strict Apply Manifest validation; legacy parse for `review`/`convert` |
| `lib/plan.sh` | Plan files, checksums, confirm codes, expiry |
| `lib/api-mutate.sh` | Mutations (with optional `validateOnly`) via `scripts/lib/http.sh` |
| `lib/api-verify.sh` | Lookups and verification by resource name |
| `lib/audit-write.sh` | Session logs, `_log.md`, locked/atomic reversal registry |
| `lib/token-refresh.sh` | OAuth2 refresh with a private, keyed cache |

Shared libraries in `scripts/lib/`: `env.sh` (workspace/state/clock resolution),
`http.sh` (the only HTTP client; offline guard and mock), `gaql.sh` (searchStream).

## Prerequisites

- `bash` (3.2+), `jq`, `curl` ≥ 7.55
- An `authorized_user` credentials JSON — `gads-auth.sh --init` creates
  `~/.config/google-ads-copilot/{credentials.json,env.sh}` from the templates
- `GOOGLE_CLOUD_PROJECT` / `GOOGLE_ADS_LOGIN_CUSTOMER_ID` as needed. The developer
  token is optional (sunset by Google); leave it unset.
- `workspace/ads/account.md` in your project with `- Customer ID:`

## Quick start

```bash
./scripts/apply-layer/gads-auth.sh --init          # once; then edit the two files
source ~/.config/google-ads-copilot/env.sh
./scripts/gads-doctor.sh --customer <CID>          # checks everything, read-only

./scripts/apply-layer/gads-review.sh workspace/ads/drafts/<draft>.md   # local only
./scripts/apply-layer/gads-apply.sh plan workspace/ads/drafts/<draft>.md
#   … prints the dry-run table, CONFIRM CODE: 1a2b3c4d, and the commit command
./scripts/apply-layer/gads-apply.sh commit <plan-id> --confirm 1a2b3c4d

./scripts/apply-layer/gads-undo.sh --list
./scripts/apply-layer/gads-undo.sh plan <rev-id>
./scripts/apply-layer/gads-undo.sh commit <undo-plan-id> --confirm <code>
```

Legacy drafts without an `## Apply Manifest`: `gads-apply.sh convert <draft>`
prints a proposed block to review and paste in.

## API version

The pin and sunset dates live in [`data/api-versions.json`](../../data/api-versions.json)
and the default in `lib/config.sh` (a test keeps them equal). `scripts/check-api-version.sh`
fails within 90 days of the pinned version's sunset; CI runs it weekly. To upgrade,
bump both, run `tests/run.sh`, and run the owner smoke test.

## Endpoints

| Endpoint | Operations |
|----------|-----------|
| `customers/{cid}/campaignCriteria:mutate` | create / remove campaign negatives |
| `customers/{cid}/adGroupCriteria:mutate` | create / remove ad-group negatives; keyword status |
| `customers/{cid}/adGroups:mutate` | ad-group status |
| `customers/{cid}/campaignBudgets:mutate` | `amount_micros` |
| `customers/{cid}/googleAds:searchStream` | lookups, pre-state, verification |
| `customers:listAccessibleCustomers` | account discovery |

## Design constraints

1. bash + curl + jq only; bash 3.2 compatible (macOS).
2. Writes go only through this layer — never through the MCP server.
3. Every mutation is `validateOnly`-checked at plan time and re-checked against live state at commit.
4. The audit trail is written per action, not batched.
5. Lookup errors abort a plan; a failed action in a commit doesn't block the rest (exit 4 = partial).
6. All GAQL string values are escaped.
7. Tests never touch the network: `GADS_HTTP_MOCK_DIR` + `GADS_OFFLINE=1` (see `tests/`).

The repo ships only credential templates
(`data/google-ads-adc-authorized-user.template.json`, `data/google-ads-mcp.test.env.example.sh`).
