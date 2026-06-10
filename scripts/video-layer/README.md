# Video Layer — Video Campaign Validation & Build Specs

## Why This Exists

The existing apply-layer (`scripts/apply-layer/`) handles Search campaign mutations (negatives, pauses, budgets). When we tried to extend that same path to Video/YouTube campaign targeting, we hit a Google Ads API limitation:

```
MUTATE_NOT_ALLOWED — Mutates are not allowed for the requested resource.
trigger: VIDEO
```

This affects the VIDEO targeting mutation endpoints we tested — including `validateOnly: true` dry-run probes. The error occurs on:
- `adGroupCriteria:mutate` (audience targeting on VIDEO ad groups)
- `campaignCriteria:mutate` (geo/language targeting on VIDEO campaigns)
- targeting mutations against existing VIDEO campaign/ad-group resources through this apply path

**Read-only queries work fine.** Some VIDEO writes may be supported by Google Ads API, but they are outside the current safe apply-layer contract until separately proven. Treat UI/Editor build as the fallback for targeting setup.

## What This Layer Does

Instead of trying to mutate VIDEO targeting resources through the Search-oriented apply-layer, this layer:

1. **Validates plans locally** — JSON schema checks for completeness and safety
2. **Runs read-only account checks** — Verifies the account, videos, and referenced user-list audiences; lists existing custom audiences for context
3. **Probes validateOnly** — Attempts API dry runs, catches `MUTATE_NOT_ALLOWED` gracefully, and reports it as an expected platform limitation (not an error)
4. **Produces a verified build spec** — The plan JSON is the source of truth for Google Ads Scripts or manual UI/Editor build

## Usage

```bash
# Schema validation only (no network)
./video-validate.sh plans/example-video-validation.json --local-only

# Schema + read-only account checks
./video-validate.sh plans/example-video-validation.json --read-only

# Full validation including validateOnly API probes
./video-validate.sh plans/example-video-validation.json
```

### Prerequisites

Same env vars as the apply-layer:
- `GOOGLE_APPLICATION_CREDENTIALS` — Path to authorized_user JSON
- `GOOGLE_ADS_DEVELOPER_TOKEN` — Google Ads API developer token
- `GOOGLE_ADS_LOGIN_CUSTOMER_ID` — Manager account ID (if applicable)
- `jq` installed

## Plan JSON Format

See `plans/example-video-validation.json` for a complete sanitized example. Key fields:

```json
{
  "customer_id": "...",
  "campaigns": [
    {
      "name": "...",
      "channel_type": "VIDEO",
      "status": "PAUSED",
      "daily_budget_usd": 21.43,
      "video_url": "https://youtu.be/...",
      "geo_targets": [{"country": "US", "geo_target_constant": "2840"}],
      "languages": [{"code": "en", "language_constant": "1000"}],
      "network": {"youtube": true, "content_network": false},
      "custom_segments": [...],
      "audience_user_lists": [...]
    }
  ],
  "api_limitations": {
    "validate_only_blocked": true,
    "error": "MUTATE_NOT_ALLOWED ..."
  }
}
```

## Known API Limitations

### MUTATE_NOT_ALLOWED for VIDEO Resources

**Scope:** Targeting mutate operations (including `validateOnly`) against existing VIDEO campaign/ad-group resources through the REST path used by this copilot.

**Root cause:** The Google Ads API restricts at least some VIDEO campaign targeting mutations through the standard endpoints we tested. VIDEO campaigns have different write constraints than SEARCH campaigns.

**May work via API, but outside the current safe contract until separately validated:**
- Creating VIDEO campaigns (the campaign shell itself)
- Setting campaign budgets
- Creating ad groups within VIDEO campaigns
- Creating video ads

**What does NOT work via API (returns MUTATE_NOT_ALLOWED):**
- Adding audience/user-list targeting criteria to VIDEO ad groups
- Adding geo targeting criteria to VIDEO campaigns (in some configurations)
- Adding language targeting criteria to VIDEO campaigns (in some configurations)
- Modifying targeting on existing VIDEO campaigns

**What we haven't tested yet:**
- `customAudiences:mutate` for creating custom segments (separate from campaign targeting)
- Campaign-level audience targeting vs ad-group-level
- Whether Google Ads Editor uses a different API path that succeeds

### Programmatic Fallback: Google Ads Scripts

Google's official Video campaign docs say the Google Ads API only supports fetching/reporting for existing Video campaigns, but **Google Ads Scripts can manage existing YouTube-based video campaigns**: existing campaigns, video ad groups, ads, targeting, and reports. Scripts cannot create Video campaigns from scratch.

Practical workflow:

1. Create the Video campaign shell manually in Google Ads UI if it does not exist yet, and keep it PAUSED.
2. Use Google Ads Scripts (`AdsApp.videoCampaigns()`, `campaign.videoAdGroups()`, `newVideoAdGroupBuilder()`, `newVideoAd()`, targeting APIs) to add/manage ad groups, ads, and targeting.
3. Run the script in **Preview mode** first. Preview mode simulates AdsApp changes without modifying live campaign data.
4. If preview output is clean and payment/approval is confirmed, run the script live or finish the build in UI.

Docs:
- Google Ads API Video overview: `https://developers.google.com/google-ads/api/docs/video/overview`
- Google Ads Scripts Video campaigns: `https://developers.google.com/google-ads/scripts/docs/campaigns/video-campaigns`
- Google Ads Scripts Preview mode: `https://developers.google.com/google-ads/scripts/docs/preview`

### Manual Fallback: Google Ads UI / Editor Build

When API mutations are blocked:

1. Use `video-validate.sh --read-only` to verify all inputs
2. Open Google Ads UI for the target CID
3. Create campaigns PAUSED, following the plan JSON as a build spec
4. Verify each setting matches the plan
5. Screenshot final settings for audit trail
6. Enable only after payment confirmation

## Do NOT Use apply-layer for Video Campaigns

The scripts in `scripts/apply-layer/` (gads-apply.sh, gads-undo.sh, etc.) are designed for Search campaign mutations only. They are not validated for VIDEO campaigns and can fail with `MUTATE_NOT_ALLOWED` on VIDEO targeting. Always use this video-layer for YouTube/Video work, then build through Google Ads Scripts preview/live flow or UI/Editor.

## File Structure

```
scripts/video-layer/
  video-validate.sh          # Main validation script (3 levels)
  README.md                  # This file
  lib/
    video-api.sh             # API helpers (read + validateOnly)
    validate-plan.sh         # Local schema validation
  plans/
    example-video-validation.json   # Sanitized example validation plan
```
