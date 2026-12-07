#!/usr/bin/env bash
# http.sh — the only HTTP layer in the kit (Google Ads REST + OAuth token).
#
#   envelope=$(gads_http METHOD PATH_OR_URL [BODY_FILE])   # rc 0 on 2xx, 1 otherwise, 3 offline
#   envelope=$(gads_http_form URL BODY_FILE)               # form POST, no auth (token refresh)
#   gads_error_summary "$envelope"                          # one-line error description
#   gads_is_duplicate_error "$envelope"                     # true iff a duplicate errorCode is present
#
# The envelope is one JSON object on stdout: {"http_code":N,"path":"...","body":<json or string>}.
# It is printed even when the call fails.
#
# Safety:
#   - Secrets never go on argv. Headers are written to a 0600 temp file and
#     passed as `curl -H @file`; bodies go as `--data-binary @file`.
#   - GADS_OFFLINE=1 without GADS_HTTP_MOCK_DIR aborts before any network call (rc 3).
#   - No retries on :mutate. searchStream / listAccessibleCustomers retry 3x on 429/5xx.
#
# Mock mode (tests/examples): set GADS_HTTP_MOCK_DIR. No curl is run. A request
# resolves to the first existing fixture of
#     <METHOD>__<path with / → _>__<sha256(canonical body)[:12]>.json
#     <METHOD>__<path with / → _>.json
# where <path> is relative to the API version base (e.g. customers_123_googleAds:searchStream)
# or host/path for absolute URLs (oauth2.googleapis.com_token). A fixture is
#     {"http_code":200,"body":{...}}                       a fixed response
#     {"sequence":[<fixture>,...]}                          nth call → nth entry (last repeats)
#     {"routes":[{"match":["substr",...],"not":[...],      first route whose substrings all occur
#                 "response":<fixture>}], "default":<fixture>}  in the canonical body
# Every request is appended to $GADS_HTTP_MOCK_DIR/requests.log as one JSON line
# with secrets replaced by <redacted>. No match → {"http_code":599,"body":"NO_FIXTURE <route>"}, rc 1.

if [ -n "${_GADS_HTTP_LOADED:-}" ]; then
  return 0 2>/dev/null || true
fi
_GADS_HTTP_LOADED=1

_gads_http_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../apply-layer/lib/config.sh
source "${_gads_http_dir}/../apply-layer/lib/config.sh"

# errorCode values (as "<errorCodeField>=<ENUM>") that mean "this already exists".
# Checked against the v26 reference on 2026-12-07:
#   https://developers.google.com/google-ads/api/reference/rpc/v26/MutateErrorEnum.MutateError
#   https://developers.google.com/google-ads/api/reference/rpc/v26/CriterionErrorEnum.CriterionError
# CriterionError has no keyword-duplicate value (only BID_MODIFIER_ALREADY_EXISTS /
# LISTING_GROUP_ALREADY_EXISTS, which this kit never creates), so the keyword
# duplicate signal is MutateError.RESOURCE_ALREADY_EXISTS. The plan step also
# reads existing negatives first and marks duplicates as noop before any write.
GADS_DUPLICATE_ERROR_CODES="mutateError=RESOURCE_ALREADY_EXISTS criterionError=LISTING_GROUP_ALREADY_EXISTS criterionError=BID_MODIFIER_ALREADY_EXISTS"

GADS_CLOUD_PROJECT_FIX="Your Google Cloud project only has Test Account Access. Apply for Explorer Access on the Google Ads API Overview page in Cloud Console (APIs & Services > Google Ads API), for the project that owns your OAuth client, then retry."

_gads_route_key() {
  # _gads_route_key METHOD ROUTE_PATH
  printf '%s__%s' "$1" "$(printf '%s' "$2" | tr '/' '_')"
}

_gads_canonical_body() {
  local body_file="$1"
  [ -n "$body_file" ] && [ -f "$body_file" ] || return 0
  jq -S -c . "$body_file" 2>/dev/null || cat "$body_file"
}

# Mock: resolve + log. Prints envelope, returns 0/1.
_gads_http_mock() {
  local method="$1" route_path="$2" body_file="$3" headers_json="$4"
  local dir="$GADS_HTTP_MOCK_DIR"
  local key canonical hash fixture=""
  key=$(_gads_route_key "$method" "$route_path")
  canonical=$(_gads_canonical_body "$body_file")
  hash=$(printf '%s' "$canonical" | gads_sha256 | cut -c1-12)

  # Log (redacted). Form bodies (token refresh) never carry secret values.
  local logged_body
  case "$route_path" in
    oauth2.googleapis.com/*)
      logged_body=$(printf '%s' "$canonical" | sed -E 's/(client_secret|refresh_token)=[^&]*/\1=<redacted>/g')
      ;;
    *) logged_body="$canonical" ;;
  esac
  printf '%s' "$logged_body" | jq -R -s -c \
    --arg method "$method" --arg path "$route_path" --arg route "${key}__${hash}" \
    --argjson headers "$headers_json" \
    '{method: $method, path: $path, route: $route, headers: $headers, body: (. as $b | try fromjson catch $b)}' \
    >> "$dir/requests.log"

  if [ -f "$dir/${key}__${hash}.json" ]; then
    fixture="$dir/${key}__${hash}.json"
  elif [ -f "$dir/${key}.json" ]; then
    fixture="$dir/${key}.json"
  fi

  if [ -z "$fixture" ]; then
    jq -n -c --arg r "${key}__${hash}" --arg p "$route_path" '{http_code: 599, path: $p, body: ("NO_FIXTURE " + $r)}'
    return 1
  fi

  # Resolve routes / sequences. State counters live in $dir/.mock-state.
  local state_dir="$dir/.mock-state" resolved route_id n
  mkdir -p "$state_dir"
  resolved=$(printf '%s' "$canonical" | jq -R -s -c --slurpfile f "$fixture" '
    . as $body | $f[0] as $fx
    | if ($fx | has("routes")) then
        ([$fx.routes | to_entries[]
          | select(all((.value.match // [])[]; . as $m | $body | contains($m)))
          | select(all((.value.not // [])[]; . as $m | ($body | contains($m)) | not))
         ] | first) as $hit
        | if $hit then {id: ("r" + ($hit.key | tostring)), fx: ($hit.value.response // $hit.value)}
          elif $fx.default then {id: "default", fx: $fx.default}
          else {id: "none", fx: null} end
      else {id: "top", fx: $fx} end')
  if [ "$(printf '%s' "$resolved" | jq -r '.fx == null')" = "true" ]; then
    jq -n -c --arg r "${key}__${hash}" --arg p "$route_path" '{http_code: 599, path: $p, body: ("NO_FIXTURE (no route matched) " + $r)}'
    return 1
  fi
  route_id="$(basename "$fixture" .json).$(printf '%s' "$resolved" | jq -r '.id')"
  route_id=$(printf '%s' "$route_id" | tr -c 'A-Za-z0-9._-' '_')
  n=0
  [ -f "$state_dir/$route_id" ] && n=$(cat "$state_dir/$route_id")
  printf '%s\n' "$((n + 1))" > "$state_dir/$route_id"

  local envelope
  envelope=$(printf '%s' "$resolved" | jq -c --argjson n "$n" --arg p "$route_path" '
    .fx as $fx
    | (if ($fx | has("sequence")) then $fx.sequence[([$n, ($fx.sequence | length) - 1] | min)] else $fx end)
    | {http_code: (.http_code // 200), path: $p, body: (.body // {})}')
  printf '%s\n' "$envelope"
  local code
  code=$(printf '%s' "$envelope" | jq -r '.http_code')
  [ "$code" -ge 200 ] && [ "$code" -lt 300 ]
}

# Real transport. Runs in a subshell so the temp-file trap is local.
_gads_http_exec() (
  method="$1"; url="$2"; route_path="$3"; body_file="$4"; content_type="$5"; token="$6"; retry="$7"
  hdr="" resp=""
  trap 'rm -f "$hdr" "$resp"' EXIT
  umask 077
  hdr=$(mktemp "${TMPDIR:-/tmp}/gads-hdr.XXXXXX")
  resp=$(mktemp "${TMPDIR:-/tmp}/gads-resp.XXXXXX")
  {
    [ -n "$token" ] && printf 'Authorization: Bearer %s\n' "$token"
    if [ -n "$token" ] && [ -n "${GOOGLE_ADS_DEVELOPER_TOKEN:-}" ]; then
      printf 'developer-token: %s\n' "$GOOGLE_ADS_DEVELOPER_TOKEN"
    fi
    if [ -n "$token" ] && [ -n "${GOOGLE_ADS_LOGIN_CUSTOMER_ID:-}" ]; then
      printf 'login-customer-id: %s\n' "$(gads_normalize_cid "$GOOGLE_ADS_LOGIN_CUSTOMER_ID" | tr -cd '0-9')"
    fi
    printf 'Content-Type: %s\n' "$content_type"
  } > "$hdr"

  attempts=1
  [ "$retry" = "1" ] && attempts=4
  i=0 code=000
  while [ "$i" -lt "$attempts" ]; do
    i=$((i + 1))
    if [ -n "$body_file" ]; then
      code=$(curl --silent --show-error --max-time 60 -X "$method" -H @"$hdr" \
        --data-binary @"$body_file" -o "$resp" -w '%{http_code}' "$url" 2>/dev/null) || code=000
    else
      code=$(curl --silent --show-error --max-time 60 -X "$method" -H @"$hdr" \
        -o "$resp" -w '%{http_code}' "$url" 2>/dev/null) || code=000
    fi
    case "$code" in
      429|5??|000) [ "$i" -lt "$attempts" ] && sleep $((i * 2)) && continue ;;
    esac
    break
  done
  [ -n "$code" ] || code=000
  body_json=$(jq -c . "$resp" 2>/dev/null || jq -R -s -c . "$resp")
  [ -n "$body_json" ] || body_json='""'
  printf '%s' "$body_json" | jq -c --argjson c "$((10#$code))" --arg p "$route_path" '{http_code: $c, path: $p, body: .}'
  [ "$code" -ge 200 ] 2>/dev/null && [ "$code" -lt 300 ]
)

_gads_http_dispatch() {
  # _gads_http_dispatch METHOD URL ROUTE_PATH BODY_FILE CONTENT_TYPE TOKEN RETRY
  local method="$1" url="$2" route_path="$3" body_file="$4" ctype="$5" token="$6" retry="$7"
  if [ -n "${GADS_HTTP_MOCK_DIR:-}" ]; then
    local headers
    headers=$(jq -n -c --arg ct "$ctype" --arg auth "$([ -n "$token" ] && echo 1)" \
      --arg dev "$([ -n "$token" ] && [ -n "${GOOGLE_ADS_DEVELOPER_TOKEN:-}" ] && echo 1)" \
      --arg login "$([ -n "$token" ] && printf '%s' "$(gads_normalize_cid "${GOOGLE_ADS_LOGIN_CUSTOMER_ID:-}")")" '
      {"Content-Type": $ct}
      + (if $auth == "1" then {"Authorization": "Bearer <redacted>"} else {} end)
      + (if $dev == "1" then {"developer-token": "<redacted>"} else {} end)
      + (if $login != "" then {"login-customer-id": $login} else {} end)')
    _gads_http_mock "$method" "$route_path" "$body_file" "$headers"
    return $?
  fi
  if [ "${GADS_OFFLINE:-0}" = "1" ]; then
    echo "ERROR: GADS_OFFLINE=1 and no GADS_HTTP_MOCK_DIR: refusing network call to ${route_path}" >&2
    jq -n -c --arg p "$route_path" '{http_code: 0, path: $p, body: "OFFLINE: network disabled (GADS_OFFLINE=1)"}'
    return 3
  fi
  _gads_http_exec "$method" "$url" "$route_path" "$body_file" "$ctype" "$token" "$retry"
}

gads_http() {
  local method="$1" target="$2" body_file="${3:-}"
  local url route_path
  case "$target" in
    http://*|https://*) url="$target"; route_path="${target#*://}" ;;
    *) route_path="${target#/}"; url="${GADS_API_BASE}/${route_path}" ;;
  esac

  if [ -z "${GADS_HTTP_MOCK_DIR:-}" ] && [ "${GADS_OFFLINE:-0}" = "1" ]; then
    _gads_http_dispatch "$method" "$url" "$route_path" "$body_file" "application/json" "" 0
    return $?
  fi

  local token rc=0
  token=$(get_access_token) || rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$token" ]; then
    jq -n -c --arg p "$route_path" '{http_code: 401, path: $p, body: "AUTH: could not obtain an access token (see error above)"}'
    [ "$rc" -eq 3 ] && return 3
    return 1
  fi

  local retry=0
  case "$route_path" in
    *googleAds:searchStream|*customers:listAccessibleCustomers) retry=1 ;;
  esac
  _gads_http_dispatch "$method" "$url" "$route_path" "$body_file" "application/json" "$token" "$retry"
}

gads_http_form() {
  local url="$1" body_file="$2"
  _gads_http_dispatch POST "$url" "${url#*://}" "$body_file" "application/x-www-form-urlencoded" "" 0
}

# POST a JSON string (convenience): writes it to a temp file first.
gads_http_json() {
  local method="$1" target="$2" json="$3" tmp rc=0
  tmp=$(umask 077 && mktemp "${TMPDIR:-/tmp}/gads-body.XXXXXX")
  printf '%s' "$json" > "$tmp"
  gads_http "$method" "$target" "$tmp" || rc=$?
  rm -f "$tmp"
  return "$rc"
}

gads_error_summary() {
  local envelope="$1"
  [ -n "$envelope" ] || { echo "no response"; return 0; }
  printf '%s' "$envelope" | jq -r --arg ver "$GADS_API_VERSION" --arg fix "$GADS_CLOUD_PROJECT_FIX" '
    . as $e
    | ($e.body) as $b
    | (if ($b | type) == "object" and ($b | has("error")) then $b.error
       elif ($b | type) == "array" and (($b[0]? // {}) | type) == "object" and (($b[0]? // {}) | has("error")) then $b[0].error
       else null end) as $err
    | (if $err then [($err.details // [])[]? | (.errors // [])[]?] else [] end) as $errs
    | (($errs[0].errorCode // {}) | to_entries | first) as $code
    | (if $err then [($err.details // [])[]? | .requestId? | select(. != null)] | first else null end) as $rid
    | ([
        "http_code=\($e.http_code)",
        (if $err and $err.status then "status=\($err.status)" else empty end),
        (if $code then "\($code.key)=\($code.value)" else empty end),
        (if $err then "message=" + (($errs[0].message // $err.message // "") | tojson)
         else "body=" + (($b | if type == "string" then . else tojson end)[0:200] | tojson) end),
        (if $rid then "requestId=\($rid)" else empty end)
      ] | join(" ")) as $line
    | if $e.http_code == 404 then
        "Google Ads API \($ver) is not available (sunset?). Update GADS_API_VERSION / pull the latest kit. [" + $line + "]"
      elif ($b | tostring | contains("CLOUD_PROJECT_NOT_APPROVED_FOR_PRODUCTION")) then
        "CLOUD_PROJECT_NOT_APPROVED_FOR_PRODUCTION: " + $fix + " [" + $line + "]"
      else $line end'
}

gads_is_duplicate_error() {
  local envelope="$1"
  printf '%s' "$envelope" | jq -e --arg codes "$GADS_DUPLICATE_ERROR_CODES" '
    ($codes | split(" ")) as $dups
    | [.. | objects | select(has("errorCode")) | .errorCode | to_entries[] | "\(.key)=\(.value)"]
    | any(.[]; . as $c | $dups | index($c) != null)' >/dev/null 2>&1
}

# shellcheck source=../apply-layer/lib/token-refresh.sh
source "${_gads_http_dir}/../apply-layer/lib/token-refresh.sh"
