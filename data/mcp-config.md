# MCP Server Configuration — Google Ads Copilot

## Overview

Google Ads Copilot reads live account data through Google's official **`googleads/google-ads-mcp`** server, pinned to **`google-ads-mcp==0.0.6`** (PyPI, 2026-11-02; built on the `google-ads` Python library ≥ 33, Python ≥ 3.10).

**Repo:** https://github.com/googleads/google-ads-mcp
**Docs:** https://developers.google.com/google-ads/api/docs/developer-toolkit/mcp-server

The upstream server is **no longer read-only by default**: it ships write tools for assets and labels (Propose & Confirm with `validate_only` + checksum). This kit turns those off with [`google-ads-mcp.tools_config.yaml`](google-ads-mcp.tools_config.yaml). Every live write this kit makes goes through the audited `gads-*` apply layer (plan → confirm code → commit → verify → log → undo), never through MCP.

The helper scripts in `<kit>/scripts/` (`gads-doctor.sh`, `list-customers.sh`, `search-terms-retrieval.sh`, `negative-inventory.sh`) don't need the MCP server at all: they call the Google Ads REST API (pinned version in [`api-versions.json`](api-versions.json)) with the same credentials.

## Tools (0.0.6)

| Tool | Purpose |
|------|---------|
| `search_search` | Run a structured GAQL query (`customer_id, fields, resource, conditions, orderings, limit, login_customer_id`) |
| `customers_list_accessible_customers` | List customer IDs the authenticated user can access |
| `metadata_get_resource_metadata` | Describe a resource's selectable/filterable fields |
| `assets_*`, `labels_*` | Write tools — **disabled** by this kit's tools config |

Hosts may show these with a server prefix (e.g. `mcp__google-ads-mcp__search_search`). Match on the suffix. If only the old unprefixed tools (a plain `search`, and the customer-listing tool without its `customers_` prefix) exist, you're on an old server; update to 0.0.6.

Use `metadata_get_resource_metadata` before querying an unfamiliar resource instead of guessing fields.

## Setup

### 1. Google Cloud project + API access
- Enable the Google Ads API in the Cloud project that owns your OAuth client: https://console.cloud.google.com/apis/library/googleads.googleapis.com
- **Developer tokens are optional** — Google sunset them in Sept 2026 (sent tokens are ignored, and a future major version will reject them). Leave `GOOGLE_ADS_DEVELOPER_TOKEN` unset.
- API access levels now belong to the **Cloud project**. A project with only Test Account Access gets `CLOUD_PROJECT_NOT_APPROVED_FOR_PRODUCTION` on v25+. Fix: apply for **Explorer Access** on the Google Ads API Overview page in Cloud Console.

### 2. OAuth credentials (authorized_user)

```bash
# Download your OAuth client JSON (Desktop app) first, then:
gcloud auth application-default login \
  --scopes=https://www.googleapis.com/auth/adwords,https://www.googleapis.com/auth/cloud-platform \
  --client-id-file=YOUR_CLIENT_JSON_FILE
```

This writes `~/.config/gcloud/application_default_credentials.json`, an `authorized_user` JSON (client_id, client_secret, refresh_token). Both the MCP server and the apply layer can use it directly.

Service-account ADC works for the **MCP read layer only**. The apply layer (`gads-*.sh`) needs an `authorized_user` refresh-token JSON.

Scaffold the kit's private config (mode 600, never overwrites):

```bash
<kit>/scripts/apply-layer/gads-auth.sh --init
# edit ~/.config/google-ads-copilot/env.sh (and credentials.json, or point
# GOOGLE_APPLICATION_CREDENTIALS at the gcloud file), then:
source ~/.config/google-ads-copilot/env.sh
<kit>/scripts/gads-doctor.sh
```

| Variable | Required | Notes |
|---|---|---|
| `GOOGLE_APPLICATION_CREDENTIALS` | yes | absolute path to the authorized_user JSON |
| `GOOGLE_CLOUD_PROJECT` | for MCP | the project that owns the OAuth client |
| `GOOGLE_ADS_MCP_TOOLS_CONFIG` | for MCP | absolute path to `<kit>/data/google-ads-mcp.tools_config.yaml` |
| `GOOGLE_ADS_LOGIN_CUSTOMER_ID` | optional | manager (MCC) id, digits only |
| `GOOGLE_ADS_DEVELOPER_TOKEN` | optional — sunset by Google in Sept 2026; leave unset | ignored by the API if sent |

### 3. Install `pipx`

```bash
brew install pipx   # or: python3 -m pip install --user pipx && pipx ensurepath
```

### 4. Register the MCP server

**Claude Code**
```bash
claude mcp add google-ads-mcp --scope user \
  -e GOOGLE_APPLICATION_CREDENTIALS=/abs/path/credentials.json \
  -e GOOGLE_CLOUD_PROJECT=your-project-id \
  -e GOOGLE_ADS_MCP_TOOLS_CONFIG=$HOME/.claude/skills/google-ads/data/google-ads-mcp.tools_config.yaml \
  -- pipx run --spec google-ads-mcp==0.0.6 google-ads-mcp
```

**Codex**
```bash
codex mcp add google-ads-mcp \
  --env GOOGLE_APPLICATION_CREDENTIALS=/abs/path/credentials.json \
  --env GOOGLE_CLOUD_PROJECT=your-project-id \
  --env GOOGLE_ADS_MCP_TOOLS_CONFIG=$HOME/.codex/skills/google-ads/data/google-ads-mcp.tools_config.yaml \
  -- pipx run --spec google-ads-mcp==0.0.6 google-ads-mcp
```

(Flag syntax checked against `claude mcp add --help` and `codex mcp add --help`, December 2026.) Add `GOOGLE_ADS_LOGIN_CUSTOMER_ID=…` the same way if you work through a manager account.

**Any other MCP host** — use [`google-ads-mcp.config.template.json`](google-ads-mcp.config.template.json):

```json
{
  "mcpServers": {
    "google-ads-mcp": {
      "command": "pipx",
      "args": ["run", "--spec", "google-ads-mcp==0.0.6", "google-ads-mcp"],
      "env": {
        "GOOGLE_APPLICATION_CREDENTIALS": "/ABSOLUTE/PATH/TO/credentials.json",
        "GOOGLE_CLOUD_PROJECT": "your-google-cloud-project-id",
        "GOOGLE_ADS_MCP_TOOLS_CONFIG": "/ABSOLUTE/PATH/TO/<kit>/data/google-ads-mcp.tools_config.yaml"
      }
    }
  }
}
```

### 5. Verify
- `<kit>/scripts/gads-doctor.sh --customer <CID>` — credentials, token refresh, accessible accounts, a campaign query, API-version sunset warning.
- In your agent: "What customers do I have access to?" → `customers_list_accessible_customers`.

## Troubleshooting

| Problem | Fix |
|---------|-----|
| `CLOUD_PROJECT_NOT_APPROVED_FOR_PRODUCTION` | Apply for Explorer Access for the Cloud project that owns your OAuth client |
| "Google Ads API vNN is not available (sunset?)" | Pull the latest kit, or set `GADS_API_VERSION` to a live version from `api-versions.json` |
| "No credentials found" | Check the `GOOGLE_APPLICATION_CREDENTIALS` path |
| "Customer not accessible" | The signed-in user needs access to that account |
| "Manager account required" | Set `GOOGLE_ADS_LOGIN_CUSTOMER_ID` |
| Only old unprefixed tools (plain `search`, no `customers_` prefix) | Old server — re-register with `google-ads-mcp==0.0.6` |
| `pipx` not found | Install pipx (step 3) |

## Security notes

- With the kit's tools config, the MCP server exposes read tools only. Without it, 0.0.6 can create assets and manage labels — always set `GOOGLE_ADS_MCP_TOOLS_CONFIG`.
- Credentials stay local. The apply layer keeps tokens out of process arguments and caches them in `~/.cache/google-ads-copilot/` (mode 600).
- No data leaves your machine except to the Google Ads API.
