# Google Ads MCP Setup Checklist

Full instructions: [mcp-config.md](mcp-config.md).

## Machine-side prerequisites
- [ ] `pipx` installed
- [ ] Google Cloud CLI (`gcloud`) installed, or another way to produce an `authorized_user` credentials JSON
- [ ] `google-ads-mcp==0.0.6` registered (`claude mcp add …` / `codex mcp add …` / host JSON config)
- [ ] `GOOGLE_ADS_MCP_TOOLS_CONFIG` points at `<kit>/data/google-ads-mcp.tools_config.yaml` (read-only tools)

## Google-side prerequisites
- [ ] Google Cloud project with the Google Ads API enabled (the project that owns your OAuth client)
- [ ] Explorer Access (or better) for that project — Test Account Access gives `CLOUD_PROJECT_NOT_APPROVED_FOR_PRODUCTION`
- [ ] OAuth credentials / ADC configured
- [ ] Optional MCC login customer ID if needed
- [ ] Developer token: optional — sunset by Google in Sept 2026; leave unset

## First live test
1. `<kit>/scripts/gads-doctor.sh` — all green
2. Call `customers_list_accessible_customers` from your agent
3. Choose the target customer ID
4. Run a simple campaign query (`search_search`, resource `campaign`)
5. Run a search terms query

## Success criteria
- Account list returns
- GAQL queries return live data
- `/google-ads daily` and `/google-ads search-terms` can operate in connected mode
