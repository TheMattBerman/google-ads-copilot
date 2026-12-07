#!/usr/bin/env bash
# Google Ads Copilot environment. `gads-auth.sh --init` copies this file to
# ~/.config/google-ads-copilot/env.sh (mode 600). Edit that copy, never this one,
# then: source ~/.config/google-ads-copilot/env.sh

# OAuth "authorized_user" JSON (client_id, client_secret, refresh_token).
# `gcloud auth application-default login --scopes=...` writes one to
# ~/.config/gcloud/application_default_credentials.json — you can point at that.
export GOOGLE_APPLICATION_CREDENTIALS="$HOME/.config/google-ads-copilot/credentials.json"

# Google Cloud project that owns the OAuth client (its API access level applies).
export GOOGLE_CLOUD_PROJECT="your-google-cloud-project-id"

# Optional: manager (MCC) account id when you access client accounts through it.
# export GOOGLE_ADS_LOGIN_CUSTOMER_ID="1234567890"

# Optional — sunset by Google in Sept 2026; leave unset. If set it is sent but ignored.
# export GOOGLE_ADS_DEVELOPER_TOKEN=""

# Optional kit settings:
# export GADS_OPERATOR="Your Name"        # name written to the audit trail
# export GADS_READ_ONLY=1                 # kill switch: every commit and the smoke test refuse
# export GADS_API_VERSION=v26             # override the pinned Google Ads API version
