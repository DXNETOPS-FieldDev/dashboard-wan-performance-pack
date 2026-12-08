#!/usr/bin/env bash
#
# netops-dashboard-util.sh — Manage and migrate Grafana dashboards across NetOps Portal
# embedded Grafana and Standalone Enterprise Grafana instances.
#
# Explicit Target Selection:
#   Set TARGET_TYPE in dashboard-connection.properties or environment:
#     - TARGET_TYPE=netops-grafana     : Target NetOps Portal embedded Grafana
#     - TARGET_TYPE=standalone-grafana : Target Standalone Enterprise Grafana instance
#
# Supported Import Scenarios:
#   a. GitHub -> NetOps Portal Embedded Grafana
#   b. GitHub -> Standalone Enterprise Grafana
#   c. Standalone Enterprise Grafana -> NetOps Portal Embedded Grafana
#   d. Standalone Enterprise Grafana -> Standalone Enterprise Grafana
#   e. NetOps Portal Embedded Grafana -> NetOps Portal Embedded Grafana
#
# Portal-to-Portal import (scenario e):
#   Pass a source URL that contains /pc/grafana (e.g.
#   https://source-portal.example.com:8182/pc/grafana) and it's detected
#   automatically -- no different command syntax than any other live-source
#   import. Requires SOURCE_PORTAL_PASSWORD (and optionally SOURCE_PORTAL_USER,
#   default 'admin') to be set, since Portal's own gateway only accepts a
#   session obtained via its SSO login, not a token/basic-auth header. See
#   SECTION C2 in dashboard-connection.properties.example.
#
# Commands:
#   list [target-folder | source-url | github-url | local-dir]
#   find <keyword>
#   import <source> [folder-or-dir]
#   datasources [grafana-url]
#   export <dashboard-uid> <out-file.json>
#   move <dashboard-uid> <target-folder>
#   delete <uid-or-title>
#   logout
#
# find <keyword>:
#   Searches dashboard TITLES across every folder on the target and prints
#   uid + folder + title -- the quick way to find a specific dashboard's uid
#   (list only shows one folder's dashboards, or folder names/uids, at a
#   time).
#
# import <live-grafana-source-url> [source-folder-title-or-uid|dashboard-title-or-uid|all]:
#   Pulls the dashboards in the named source folder AND any of its
#   subfolders (each dashboard's own folder structure is mirrored on the
#   target). If the given name/uid doesn't match a folder, it's tried
#   against a single dashboard's title/uid instead -- so you can pull just
#   one dashboard without importing its whole containing folder. Omit the
#   folder to be shown a table of the source's folders and asked to pick
#   one, or type 'all' explicitly to import every dashboard on the instance
#   -- there is no silent "import everything" default, since a wrong/missing
#   filter here would otherwise dump unrelated dashboards into your target.
#
# --batch flag (any import command):
#   Skips the per-datasource interactive prompt. Instead, reads the
#   datasource mapping from DATASOURCE_MAP_FILE (env var or
#   dashboard-connection.properties -- see datasource-map.json.example for
#   the format), prints one summary of the source/target and the resolved
#   mapping, and asks a single confirmation before writing anything. Useful
#   when a batch has many distinct datasources and answering a prompt per
#   one is tedious. In a non-interactive shell (no tty), even that single
#   confirmation is skipped and the import proceeds automatically.
#
set -euo pipefail

# ---------------------------------------------------------------------------
# --debug / --batch Flags
# ---------------------------------------------------------------------------
DEBUG="${DEBUG:-0}"
BATCH_MODE=0
args=()
for a in "$@"; do
  if [[ "$a" == "--debug" ]]; then
    DEBUG=1
  elif [[ "$a" == "--batch" ]]; then
    BATCH_MODE=1
  else
    args+=("$a")
  fi
done
# The "${array[@]+"${array[@]}"}" form (not just "${array[@]}") is required
# for compatibility with bash 3.2 -- macOS's default system bash, which
# treats expanding an EMPTY array under `set -u` as an unbound-variable
# error (fixed in bash 4.4+, but 3.2 is still what `env bash` resolves to
# on an unmodified Mac). Without this guard, running this script with no
# extra arguments (e.g. just --debug, or no args at all) crashes immediately
# on macOS's stock bash instead of showing usage.
set -- "${args[@]+"${args[@]}"}"

dbg() { [[ "$DEBUG" == "1" ]] && echo "[DEBUG] $*" >&2 || true; }

# ---------------------------------------------------------------------------
# Configuration Loader
# ---------------------------------------------------------------------------
load_properties_file() {
  local file="$1"
  [[ -f "$file" ]] || return 0
  local line key value
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="$(printf '%s' "$line" | sed 's/^[[:space:]]*//')"
    [[ -z "$line" ]] && continue
    [[ "$line" == \#* ]] && continue
    [[ "$line" != *=* ]] && continue
    key="${line%%=*}"
    value="${line#*=}"
    key="$(printf '%s' "$key" | sed 's/[[:space:]]*$//')"
    value="$(printf '%s' "$value" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    [[ -z "$key" ]] && continue
    if [[ "$value" == \"*\" && "$value" == *\" ]]; then value="${value#\"}"; value="${value%\"}"; fi
    if [[ "$value" == \'*\' && "$value" == *\' ]]; then value="${value#\'}"; value="${value%\'}"; fi
    [[ -z "${!key:-}" ]] && export "$key=$value"
  done < "$file"
}

DASHBOARD_PROPERTIES_FILE="${DASHBOARD_PROPERTIES_FILE:-./dashboard-connection.properties}"
load_properties_file "$DASHBOARD_PROPERTIES_FILE"

# Core Target Type Verification
TARGET_TYPE="${TARGET_TYPE:-}"

verify_target_configuration() {
  if [[ -z "$TARGET_TYPE" ]]; then
    die "TARGET_TYPE is not set in dashboard-connection.properties or environment. Set TARGET_TYPE=netops-grafana or TARGET_TYPE=standalone-grafana."
  fi

  case "$(lc "$TARGET_TYPE")" in
    netops-grafana)
      PORTAL_HOST="${PORTAL_HOST:-}"
      PORTAL_USER="${PORTAL_USER:-admin}"
      PORTAL_PASSWORD="${PORTAL_PASSWORD:-}"
      PORTAL_SCHEME="${PORTAL_SCHEME:-https}"
      SSO_SCHEME="${SSO_SCHEME:-$PORTAL_SCHEME}"
      
      [[ -n "$PORTAL_HOST" ]] || die "TARGET_TYPE=netops-grafana requires PORTAL_HOST to be set in dashboard-connection.properties."
      
      if [[ "$PORTAL_SCHEME" == "http" ]]; then PORTAL_PORT="${PORTAL_PORT:-8181}"; else PORTAL_PORT="${PORTAL_PORT:-8182}"; fi
      if [[ "$SSO_SCHEME" == "http" ]]; then SSO_PORT="${SSO_PORT:-8381}"; else SSO_PORT="${SSO_PORT:-8382}"; fi

      PORTAL_BASE="${PORTAL_SCHEME}://${PORTAL_HOST}:${PORTAL_PORT}"
      SSO_BASE="${SSO_SCHEME}://${PORTAL_HOST}:${SSO_PORT}"
      GW="${PORTAL_BASE}/pc/grafana"
      ;;
    standalone-grafana)
      TARGET_GRAFANA_URL="${TARGET_GRAFANA_URL:-}"
      [[ -n "$TARGET_GRAFANA_URL" ]] || die "TARGET_TYPE=standalone-grafana requires TARGET_GRAFANA_URL to be set in dashboard-connection.properties."
      ;;
    *)
      die "Invalid TARGET_TYPE '${TARGET_TYPE}'. Must be set to 'netops-grafana' or 'standalone-grafana'."
      ;;
  esac
}

COOKIE_JAR="${COOKIE_JAR:-$HOME/.netops-dashboards-session-cookies}"
# Separate cookie jar for a NetOps Portal *source* -- kept distinct from the
# target's jar so importing Portal-to-Portal (even the same instance acting
# as both) never mixes up the two sessions.
SOURCE_COOKIE_JAR="${SOURCE_COOKIE_JAR:-$HOME/.netops-dashboards-source-session-cookies}"
CURL_OPTS=(-sk --connect-timeout 10)
[[ "$DEBUG" == "1" ]] && CURL_OPTS=(-sk --connect-timeout 10 -v)

# ---------------------------------------------------------------------------
# Core Utilities
# ---------------------------------------------------------------------------
die() { echo "Error: $*" >&2; exit 1; }

# Lowercases a string. Portable across every bash version (3.2 through
# 5.x+) -- the shorter "${var,,}" syntax only exists in bash 4.0+, and
# macOS ships 3.2 as its system bash by default, so relying on it would
# break for any customer who hasn't separately installed a newer bash.
lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

json_str() { python3 -c "import json,sys; print(json.dumps(sys.argv[1]))" "$1"; }

print_table() {
  python3 -c "
import json, sys, textwrap

MAX_COL_WIDTH = 60  # wrap any cell longer than this instead of stretching the table

data = json.load(sys.stdin)
headers, rows = data['headers'], data['rows']
if not rows:
    print('(none found)')
    sys.exit(0)

def wrap_cell(cell):
    text = str(cell)
    return textwrap.wrap(text, width=MAX_COL_WIDTH) or ['']

wrapped_headers = [wrap_cell(h) for h in headers]
wrapped_rows = [[wrap_cell(c) for c in r] for r in rows]

widths = [max(len(line) for line in h) for h in wrapped_headers]
for wrow in wrapped_rows:
    for i, lines in enumerate(wrow):
        widths[i] = max(widths[i], max(len(line) for line in lines))

def fmt_line(cells):
    return '  '.join(str(c).ljust(widths[i]) for i, c in enumerate(cells))

def print_wrapped(wrow):
    height = max(len(lines) for lines in wrow)
    for line_idx in range(height):
        print(fmt_line([lines[line_idx] if line_idx < len(lines) else '' for lines in wrow]))

print_wrapped(wrapped_headers)
print(fmt_line(['-' * w for w in widths]))
for wrow in wrapped_rows:
    print_wrapped(wrow)
"
}

# ---------------------------------------------------------------------------
# Target Dispatch Gateway (Explicit NetOps Portal vs. Standalone Enterprise)
# ---------------------------------------------------------------------------

need_portal_password() {
  [[ -n "$PORTAL_PASSWORD" ]] || die "Set PORTAL_PASSWORD in dashboard-connection.properties before connecting to NetOps Portal."
}

do_portal_login() {
  need_portal_password
  rm -f "$COOKIE_JAR"
  echo "Authenticating against NetOps Portal SSO (${SSO_BASE})..."
  dbg "POST ${SSO_BASE}/sso/sign-in-process.jsp (txtUsername=${PORTAL_USER})"
  local resp
  resp=$(curl "${CURL_OPTS[@]}" -c "$COOKIE_JAR" -b "$COOKIE_JAR" -L \
    "${SSO_BASE}/sso/sign-in-process.jsp" \
    --data-urlencode "txtSsoProductCode=pc" \
    --data-urlencode "txtSsoRedirectUrl=${GW}/api/health" \
    --data-urlencode "txtUsername=${PORTAL_USER}" \
    --data-urlencode "txtPassword=${PORTAL_PASSWORD}") \
    || die "Failed to connect to NetOps Portal SSO at ${SSO_BASE}. Verify the host is online and reachable."

  chmod 600 "$COOKIE_JAR" 2>/dev/null || true
  echo "$resp" | python3 -c "import json,sys; d=json.load(sys.stdin); assert d.get('database')=='ok'" 2>/dev/null \
    || die "Login failed. Response from NetOps Portal SSO was: $resp"
  echo "Logged in to NetOps Portal as ${PORTAL_USER} @ ${PORTAL_HOST}"
}

session_valid() {
  [[ -f "$COOKIE_JAR" ]] || return 1
  local code
  code=$(curl "${CURL_OPTS[@]}" -b "$COOKIE_JAR" -o /dev/null -w '%{http_code}' "${GW}/api/user" 2>/dev/null || echo "000")
  [[ "$code" == "200" ]]
}

ensure_session() {
  verify_target_configuration
  if [[ "$(lc "$TARGET_TYPE")" == "standalone-grafana" ]]; then return 0; fi
  if ! session_valid; then
    echo "Connecting to NetOps Portal at ${PORTAL_HOST}..."
    do_portal_login
  fi
}

target_auth_header() {
  if [[ -n "${TARGET_GRAFANA_TOKEN:-}" ]]; then
    echo "Authorization: Bearer ${TARGET_GRAFANA_TOKEN}"
  elif [[ -n "${TARGET_GRAFANA_USER:-}" && -n "${TARGET_GRAFANA_PASSWORD:-}" ]]; then
    echo "Authorization: Basic $(printf '%s:%s' "$TARGET_GRAFANA_USER" "$TARGET_GRAFANA_PASSWORD" | base64 | tr -d '\n')"
  else
    echo ""
  fi
}

# Runs a curl invocation and validates the HTTP response before returning
# the body. Dies with a clear message on connection failure or a non-2xx
# status -- in particular, a 3xx here almost always means a Portal session
# expired mid-run and got redirected to a login page, which would otherwise
# silently hand an empty/HTML body to a downstream json.load and crash with
# a confusing raw traceback.
http_call() {
  local description="$1"; shift
  local resp http_code body
  resp=$(curl "$@" -w $'\n__HTTP_STATUS__%{http_code}') \
    || die "Failed to reach ${description}."
  http_code="${resp##*__HTTP_STATUS__}"
  body="${resp%$'\n'__HTTP_STATUS__*}"
  if [[ "$http_code" -ge 300 ]] 2>/dev/null; then
    if [[ "$http_code" -lt 400 ]]; then
      die "${description} responded with a redirect (HTTP ${http_code}) instead of data -- this usually means the session expired mid-run. Run '$0 logout' and try again."
    fi
    die "${description} returned HTTP ${http_code}."
  fi
  echo "$body"
}

target_get() {
  local path="$1"
  verify_target_configuration
  if [[ "$(lc "$TARGET_TYPE")" == "standalone-grafana" ]]; then
    local base="${TARGET_GRAFANA_URL%/}"
    dbg "GET (Target Enterprise Grafana) ${base}${path}"
    local auth
    auth=$(target_auth_header)
    if [[ -n "$auth" ]]; then
      http_call "Target Enterprise Grafana at ${base}" "${CURL_OPTS[@]}" -H "$auth" "${base}${path}"
    else
      http_call "Target Enterprise Grafana at ${base}" "${CURL_OPTS[@]}" "${base}${path}"
    fi
  else
    dbg "GET (Target NetOps Portal) ${GW}${path}"
    http_call "NetOps Portal at ${GW}" "${CURL_OPTS[@]}" -b "$COOKIE_JAR" "${GW}${path}"
  fi
}

# Cheap existence check that doesn't go through target_get/http_call --
# a 404 here is an expected, normal outcome (dashboard doesn't exist yet),
# not an error to die on.
target_dashboard_exists() {
  local uid="$1" code
  if [[ "$(lc "$TARGET_TYPE")" == "standalone-grafana" ]]; then
    local base="${TARGET_GRAFANA_URL%/}" auth
    auth=$(target_auth_header)
    if [[ -n "$auth" ]]; then
      code=$(curl "${CURL_OPTS[@]}" -H "$auth" -o /dev/null -w '%{http_code}' "${base}/api/dashboards/uid/${uid}" 2>/dev/null) || code="000"
    else
      code=$(curl "${CURL_OPTS[@]}" -o /dev/null -w '%{http_code}' "${base}/api/dashboards/uid/${uid}" 2>/dev/null) || code="000"
    fi
  else
    code=$(curl "${CURL_OPTS[@]}" -b "$COOKIE_JAR" -o /dev/null -w '%{http_code}' "${GW}/api/dashboards/uid/${uid}" 2>/dev/null) || code="000"
  fi
  [[ "$code" == "200" ]]
}

target_post() {
  local path="$1" payload="$2"
  verify_target_configuration
  if [[ "$(lc "$TARGET_TYPE")" == "standalone-grafana" ]]; then
    local base="${TARGET_GRAFANA_URL%/}"
    dbg "POST (Target Enterprise Grafana) ${base}${path}"
    local auth
    auth=$(target_auth_header)
    if [[ -n "$auth" ]]; then
      http_call "Target Enterprise Grafana at ${base}" "${CURL_OPTS[@]}" -H "$auth" -X POST "${base}${path}" -H "Content-Type: application/json" -d "$payload"
    else
      http_call "Target Enterprise Grafana at ${base}" "${CURL_OPTS[@]}" -X POST "${base}${path}" -H "Content-Type: application/json" -d "$payload"
    fi
  else
    dbg "POST (Target NetOps Portal) ${GW}${path}"
    http_call "NetOps Portal at ${GW}" "${CURL_OPTS[@]}" -b "$COOKIE_JAR" -X POST "${GW}${path}" -H "Content-Type: application/json" -d "$payload"
  fi
}

target_del() {
  local path="$1"
  verify_target_configuration
  if [[ "$(lc "$TARGET_TYPE")" == "standalone-grafana" ]]; then
    local base="${TARGET_GRAFANA_URL%/}"
    dbg "DELETE (Target Enterprise Grafana) ${base}${path}"
    local auth
    auth=$(target_auth_header)
    if [[ -n "$auth" ]]; then
      curl "${CURL_OPTS[@]}" -H "$auth" -X DELETE "${base}${path}"
    else
      curl "${CURL_OPTS[@]}" -X DELETE "${base}${path}"
    fi
  else
    dbg "DELETE (Target NetOps Portal) ${GW}${path}"
    curl "${CURL_OPTS[@]}" -b "$COOKIE_JAR" -X DELETE "${GW}${path}"
  fi
}

list_target_folders_recursive() {
  local parent_uid="${1:-}"
  local path="/api/folders"
  [[ -n "$parent_uid" ]] && path="/api/folders?parentUid=${parent_uid}"
  local resp
  resp=$(target_get "$path")
  echo "$resp" | python3 -c "
import json, sys
try:
    for f in json.load(sys.stdin):
        print(json.dumps(f))
except Exception: pass
"
  while IFS= read -r child_uid; do
    [[ -n "$child_uid" ]] || continue
    list_target_folders_recursive "$child_uid"
  done < <(echo "$resp" | python3 -c "
import json, sys
try:
    for f in json.load(sys.stdin):
        print(f['uid'])
except Exception: pass
")
}

resolve_target_folder_uid() {
  local arg="$1"
  local match
  match=$(list_target_folders_recursive | python3 -c "
import json, sys
target = '''$arg'''
match = None
for line in sys.stdin:
    f = json.loads(line)
    if match is None and (f['uid'] == target or f['title'].lower() == target.lower()):
        match = f['uid']
if match:
    print(match)
")
  [[ -n "$match" ]] || return 1
  echo "$match"
}

find_or_create_target_folder() {
  local title="$1" parent_uid="${2:-}"
  local list_path="/api/folders"
  [[ -n "$parent_uid" ]] && list_path="/api/folders?parentUid=${parent_uid}"
  local uid
  uid=$(target_get "$list_path" | python3 -c "
import json, sys
title = '''$title'''
try:
    for f in json.load(sys.stdin):
        if f.get('title') == title:
            print(f['uid']); break
except Exception: pass
")
  if [[ -n "$uid" ]]; then
    echo "$uid"
    return
  fi
  local body title_json
  title_json=$(json_str "$title")
  if [[ -n "$parent_uid" ]]; then
    body="{\"title\": ${title_json}, \"parentUid\": \"${parent_uid}\"}"
  else
    body="{\"title\": ${title_json}}"
  fi
  uid=$(target_post "/api/folders" "$body" | python3 -c "import json,sys; print(json.load(sys.stdin)['uid'])")
  echo "$uid"
}

ensure_target_nested_folder_tree() {
  local -a path_parts=("$@")
  local current_parent=""
  local created_uid=""

  for folder_name in "${path_parts[@]+"${path_parts[@]}"}"; do
    [[ -n "$folder_name" ]] || continue
    created_uid=$(find_or_create_target_folder "$folder_name" "$current_parent")
    current_parent="$created_uid"
  done
  echo "$created_uid"
}

# ---------------------------------------------------------------------------
# Source Access Functions (Standalone Enterprise Grafana, NetOps Portal, or GitHub)
# ---------------------------------------------------------------------------
src_auth_header() {
  if [[ -n "${SOURCE_GRAFANA_TOKEN:-}" ]]; then
    echo "Authorization: Bearer ${SOURCE_GRAFANA_TOKEN}"
  elif [[ -n "${SOURCE_GRAFANA_USER:-}" && -n "${SOURCE_GRAFANA_PASSWORD:-}" ]]; then
    echo "Authorization: Basic $(printf '%s:%s' "$SOURCE_GRAFANA_USER" "$SOURCE_GRAFANA_PASSWORD" | base64 | tr -d '\n')"
  else
    echo ""
  fi
}

# A NetOps Portal's embedded Grafana is only reachable through Portal's own
# /pc/grafana gateway, which ignores Authorization headers entirely and only
# accepts a session cookie obtained via Portal's SSO login (confirmed
# empirically: Basic/Bearer auth against that gateway always gets a 302 to
# the SSO login page, regardless of the header's value). So a source URL
# that looks like a Portal gateway needs a completely different auth path
# than a plain standalone Grafana -- detected here by the URL shape alone,
# so the existing `import <live-grafana-url> ...` command syntax doesn't
# have to change at all: point it at a Portal gateway URL instead of a
# plain Grafana URL and this kicks in automatically.
src_is_portal_url() {
  [[ "$1" == *"/pc/grafana"* ]]
}

# Derives the source Portal's SSO base URL from its gateway URL (same host,
# different port -- same convention as the target's PORTAL_PORT/SSO_PORT).
# SOURCE_SSO_SCHEME/SOURCE_SSO_PORT are optional overrides for non-standard
# deployments; by default the scheme matches the gateway URL's own scheme
# and the port follows Portal's standard 8382 (https) / 8381 (http).
src_portal_sso_base() {
  local source_url="$1"
  python3 -c "
import sys
from urllib.parse import urlparse
u = urlparse('$source_url')
scheme = u.scheme or 'https'
sso_scheme = '${SOURCE_SSO_SCHEME:-}' or scheme
sso_port = '${SOURCE_SSO_PORT:-}'
if not sso_port:
    sso_port = '8382' if sso_scheme == 'https' else '8381'
print(f'{sso_scheme}://{u.hostname}:{sso_port}')
"
}

need_source_portal_password() {
  [[ -n "${SOURCE_PORTAL_PASSWORD:-}" ]] || die "This source (${1}) looks like a NetOps Portal gateway URL (/pc/grafana). Set SOURCE_PORTAL_PASSWORD (and optionally SOURCE_PORTAL_USER, default 'admin') to import from it."
}

do_source_portal_login() {
  local source_url="$1"
  need_source_portal_password "$source_url"
  local sso_base user
  sso_base=$(src_portal_sso_base "$source_url")
  user="${SOURCE_PORTAL_USER:-admin}"
  rm -f "$SOURCE_COOKIE_JAR"
  # These status lines MUST go to stderr, not stdout: do_source_portal_login
  # runs inside src_get, which callers invoke via $(...) command substitution
  # to capture the actual API response. Anything printed to stdout here would
  # get silently mixed into that captured data on a cold-session first call,
  # corrupting it before it's even parsed as JSON.
  echo "Authenticating against source NetOps Portal SSO (${sso_base})..." >&2
  dbg "POST ${sso_base}/sso/sign-in-process.jsp (txtUsername=${user})"
  local resp
  resp=$(curl "${CURL_OPTS[@]}" -c "$SOURCE_COOKIE_JAR" -b "$SOURCE_COOKIE_JAR" -L \
    "${sso_base}/sso/sign-in-process.jsp" \
    --data-urlencode "txtSsoProductCode=pc" \
    --data-urlencode "txtSsoRedirectUrl=${source_url}/api/health" \
    --data-urlencode "txtUsername=${user}" \
    --data-urlencode "txtPassword=${SOURCE_PORTAL_PASSWORD}") \
    || die "Failed to connect to source NetOps Portal SSO at ${sso_base}. Verify the host is online and reachable."

  chmod 600 "$SOURCE_COOKIE_JAR" 2>/dev/null || true
  echo "$resp" | python3 -c "import json,sys; d=json.load(sys.stdin); assert d.get('database')=='ok'" 2>/dev/null \
    || die "Source Portal login failed. Response from source NetOps Portal SSO was: $resp"
  echo "Logged in to source NetOps Portal as ${user}" >&2
}

source_session_valid() {
  local source_url="$1"
  [[ -f "$SOURCE_COOKIE_JAR" ]] || return 1
  local code
  code=$(curl "${CURL_OPTS[@]}" -b "$SOURCE_COOKIE_JAR" -o /dev/null -w '%{http_code}' "${source_url}/api/user" 2>/dev/null || echo "000")
  [[ "$code" == "200" ]]
}

ensure_source_session() {
  local source_url="$1"
  if ! source_session_valid "$source_url"; then
    do_source_portal_login "$source_url"
  fi
}

src_get() {
  local base="$1" path="$2"
  dbg "GET (source) ${base}${path}"
  local resp http_code body

  if src_is_portal_url "$base"; then
    ensure_source_session "$base"
    resp=$(curl "${CURL_OPTS[@]}" -b "$SOURCE_COOKIE_JAR" -w $'\n__HTTP_STATUS__%{http_code}' "${base}${path}") \
      || die "Failed to reach ${base}${path}. Check URL and network connectivity."
  else
    local auth
    auth=$(src_auth_header)
    if [[ -n "$auth" ]]; then
      resp=$(curl "${CURL_OPTS[@]}" -H "$auth" -w $'\n__HTTP_STATUS__%{http_code}' "${base}${path}") \
        || die "Failed to reach ${base}${path}. Check URL and network connectivity."
    else
      resp=$(curl "${CURL_OPTS[@]}" -w $'\n__HTTP_STATUS__%{http_code}' "${base}${path}") \
        || die "Failed to reach ${base}${path}. Check URL and network connectivity."
    fi
  fi

  http_code="${resp##*__HTTP_STATUS__}"
  body="${resp%$'\n'__HTTP_STATUS__*}"
  if [[ "$http_code" -ge 300 ]] 2>/dev/null; then
    if [[ "$http_code" -lt 400 ]] && src_is_portal_url "$base"; then
      die "Source Portal returned a redirect (HTTP ${http_code}) for ${base}${path} -- the source session expired mid-run. Re-run the command (it will log in again automatically)."
    fi
    die "Source returned HTTP ${http_code} for ${base}${path}"
  fi
  echo "$body"
}

src_list_folders_recursive() {
  local base="$1" parent_uid="${2:-}"
  local path="/api/folders"
  [[ -n "$parent_uid" ]] && path="/api/folders?parentUid=${parent_uid}"
  local resp
  resp=$(src_get "$base" "$path")
  echo "$resp" | python3 -c "
import json, sys
try:
    for f in json.load(sys.stdin):
        print(json.dumps(f))
except Exception: pass
"
  while IFS= read -r child_uid; do
    [[ -n "$child_uid" ]] || continue
    src_list_folders_recursive "$base" "$child_uid"
  done < <(echo "$resp" | python3 -c "
import json, sys
try:
    for f in json.load(sys.stdin):
        print(f['uid'])
except Exception: pass
")
}

src_get_folder_ancestry() {
  local base="$1" target_folder_uid="$2"
  local all_folders_json
  all_folders_json=$(src_list_folders_recursive "$base")

  echo "$all_folders_json" | python3 -c "
import json, sys
target_uid = '''$target_folder_uid'''
rows = [json.loads(line) for line in sys.stdin]
by_uid = {r['uid']: r for r in rows}

path = []
curr = by_uid.get(target_uid)
while curr:
    path.append(curr['title'])
    p_uid = curr.get('parentUid')
    curr = by_uid.get(p_uid) if p_uid else None

print('\n'.join(reversed(path)))
"
}

# Resolves a folder filter (title or uid) to the set of folder uids that
# should be considered a match: the folder itself plus every descendant
# folder underneath it. Without this, filtering by a parent folder would
# silently skip dashboards sitting in its subfolders. Prints one uid per
# line; returns 1 with no output if the filter doesn't match any folder.
src_resolve_matching_folder_uids() {
  local base="$1" filter="$2"
  src_list_folders_recursive "$base" | python3 -c "
import json, sys
rows = [json.loads(line) for line in sys.stdin]
target = '''$filter'''.lower()
root = None
for r in rows:
    if r['uid'].lower() == target or r['title'].lower() == target:
        root = r['uid']
        break
if root is None:
    sys.exit(1)

children = {}
for r in rows:
    p = r.get('parentUid')
    if p:
        children.setdefault(p, []).append(r['uid'])

matched = {root}
stack = [root]
while stack:
    u = stack.pop()
    for c in children.get(u, []):
        if c not in matched:
            matched.add(c)
            stack.append(c)

print('\n'.join(matched))
"
}

download_and_extract_archive() {
  local url="$1" auth_header="${2:-}"
  local tmpdir
  tmpdir=$(mktemp -d)

  local auth_args=()
  [[ -n "$auth_header" ]] && auth_args=(-H "Authorization: $auth_header")
  curl -skL -f "${auth_args[@]+"${auth_args[@]}"}" --connect-timeout 10 "$url" -o "$tmpdir/archive" \
    || die "Failed to download ${url}"

  if python3 -c "import sys; sys.exit(0 if open('$tmpdir/archive','rb').read(4) == b'PK\x03\x04' else 1)" 2>/dev/null; then
    python3 -c "import zipfile; zipfile.ZipFile('$tmpdir/archive').extractall('$tmpdir')" \
      || die "Failed to extract zip archive from ${url}"
  else
    tar -xzf "$tmpdir/archive" -C "$tmpdir" 2>/dev/null \
      || die "Failed to extract ${url} as tar.gz"
  fi
  rm -f "$tmpdir/archive"

  local extracted_dir
  extracted_dir=$(find "$tmpdir" -mindepth 1 -maxdepth 1 -type d | head -1)
  [[ -n "$extracted_dir" ]] || die "Downloaded archive from ${url} didn't contain a top-level directory."
  echo "$extracted_dir"
}

# ---------------------------------------------------------------------------
# Multi-Datasource Pre-Import Scan & Mapping Engine
# ---------------------------------------------------------------------------
DS_MAP_JSON="{}"

inspect_batch_datasources() {
  local batch_file_list="$1"
  python3 -c "
import json, os, sys
files = [line.strip() for line in open('$batch_file_list') if line.strip()]
BUILTIN = {'-- grafana --', '-- mixed --', '-- dashboard --', 'grafana', 'mixed', 'dashboard'}
ds_map = {}  # (uid, type) -> set of dashboard titles that reference it

def walk(o, label):
    if isinstance(o, dict):
        if 'datasource' in o:
            ds = o['datasource']
            key = None
            if isinstance(ds, dict):
                u, t = str(ds.get('uid') or '').strip(), str(ds.get('type') or '').strip()
                if u and u.lower() not in BUILTIN:
                    key = (u, t or 'unknown')
            elif isinstance(ds, str):
                s = ds.strip()
                if s and s.lower() not in BUILTIN:
                    key = (s, 'unknown')
            if key:
                ds_map.setdefault(key, set()).add(label)
        for v in o.values(): walk(v, label)
    elif isinstance(o, list):
        for v in o: walk(v, label)

for f in files:
    try:
        data = json.load(open(f))
        dash = data.get('dashboard', data) if isinstance(data, dict) else data
        if isinstance(dash, dict):
            label = dash.get('title') or os.path.basename(f)
            walk(dash, label)
    except Exception: pass

out = [{'uid': u, 'type': t, 'used_by': sorted(labels)} for (u, t), labels in sorted(ds_map.items())]
print(json.dumps(out))
"
}

# Batch mode (--batch): resolves the datasource mapping from a JSON file
# instead of prompting per-datasource, then shows one summary and asks a
# single confirmation before any writes happen. Sets the global DS_MAP_JSON,
# same contract as the interactive path. Dies loudly if the map file is
# missing/invalid, or if it references a target datasource that doesn't
# exist -- a misconfigured mapping file should fail clearly, not silently
# skip.
resolve_datasource_mapping_from_file() {
  local detected_ds_json="$1" target_ds_json="$2" source_url="$3" source_ds_json="${4:-[]}"

  [[ -n "${DATASOURCE_MAP_FILE:-}" ]] || die "--batch requires DATASOURCE_MAP_FILE to be set (env var or dashboard-connection.properties) pointing at a JSON file of {\"<source-datasource-name>\": \"<target-uid-or-name>\"}. See datasource-map.json.example."
  [[ -f "$DATASOURCE_MAP_FILE" ]] || die "DATASOURCE_MAP_FILE '$DATASOURCE_MAP_FILE' not found."

  echo
  echo "=== Batch mode: resolving datasource mapping from ${DATASOURCE_MAP_FILE} ==="
  if [[ "$(lc "$TARGET_TYPE")" == "standalone-grafana" ]]; then
    echo "Target: standalone-grafana @ ${TARGET_GRAFANA_URL}"
  else
    echo "Target: netops-grafana @ ${PORTAL_HOST}"
  fi
  [[ -n "$source_url" ]] && echo "Source: ${source_url}"
  echo

  local result
  result=$(python3 -c "
import json, sys

src_ds = json.loads('''$detected_ds_json''')
tgt_ds = json.loads('''$target_ds_json''')
source_live_ds = json.loads('''$source_ds_json''')
by_uid_live = {d['uid']: d for d in source_live_ds if 'uid' in d}

try:
    with open('''$DATASOURCE_MAP_FILE''') as f:
        file_map = json.load(f)
except json.JSONDecodeError as e:
    print(json.dumps({'error': f\"DATASOURCE_MAP_FILE is not valid JSON: {e}\"}))
    sys.exit(0)

if not isinstance(file_map, dict):
    print(json.dumps({'error': 'DATASOURCE_MAP_FILE must be a JSON object mapping source datasource name -> target uid/name.'}))
    sys.exit(0)

# Case-insensitive lookup -- names are meant to be easy to type, and this
# also means the same file works unmodified against dev/uat/prod as long as
# each environment names its datasources consistently.
file_map_ci = {str(k).lower(): v for k, v in file_map.items()}

def resolve_target(ident):
    for t in tgt_ds:
        if t['uid'] == ident or t['name'].lower() == str(ident).lower():
            return t
    return None

mapping = {}
rows = []
bad_entries = []
for item in src_ds:
    s_uid = item['uid']
    s_type = item['type']
    used_by = ', '.join(item.get('used_by', [])) or '(unknown)'
    live_match = by_uid_live.get(s_uid)
    s_name = live_match['name'] if live_match else None
    identifier = f\"{s_name} (uid {s_uid})\" if s_name else s_uid

    # Prefer matching by name (the whole point: a name-based file can be
    # reused unmodified across environments where the same datasource name
    # exists with a different uid). Fall back to the raw uid/reference for
    # sources where we can't resolve a name (GitHub/local-file imports have
    # no live source to ask, and template-var references like '\${datasource}'
    # aren't a real datasource anyway).
    lookup_key = s_name.lower() if s_name and s_name.lower() in file_map_ci else None
    if lookup_key is None and s_uid.lower() in file_map_ci:
        lookup_key = s_uid.lower()

    if lookup_key is not None:
        target_ident = file_map_ci[lookup_key]
        chosen = resolve_target(target_ident)
        if chosen:
            mapping[s_uid] = {'uid': chosen['uid'], 'type': chosen['type']}
            rows.append([identifier, s_type, used_by, f\"{chosen['name']} (uid {chosen['uid']})\"])
        else:
            bad_entries.append(f\"'{identifier}' maps to '{target_ident}' in the mapping file, but no such target datasource exists\")
            rows.append([identifier, s_type, used_by, f\"ERROR: '{target_ident}' not found on target\"])
    else:
        rows.append([identifier, s_type, used_by, 'UNMAPPED (will import as-authored)'])

print(json.dumps({'mapping': mapping, 'rows': rows, 'bad_entries': bad_entries}))
" 2>&1) || die "Failed to process DATASOURCE_MAP_FILE: $result"

  local map_error
  map_error=$(echo "$result" | python3 -c "import json,sys; print(json.load(sys.stdin).get('error',''))" 2>/dev/null || true)
  [[ -z "$map_error" ]] || die "$map_error"

  echo "$result" | python3 -c "
import json, sys
d = json.load(sys.stdin)
print(json.dumps({'headers': ['SOURCE DS UID/NAME', 'EXPECTED PLUGIN TYPE', 'USED BY (dashboards)', 'RESOLVED TARGET'], 'rows': d['rows']}))
" | print_table
  echo

  local bad_count
  bad_count=$(echo "$result" | python3 -c "import json,sys; print(len(json.load(sys.stdin)['bad_entries']))")
  if [[ "$bad_count" -gt 0 ]]; then
    echo "$result" | python3 -c "import json,sys; [print('  -', e) for e in json.load(sys.stdin)['bad_entries']]"
    die "DATASOURCE_MAP_FILE references target datasource(s) that don't exist on this target. Fix the mapping file and re-run."
  fi

  if [[ -t 0 ]] && [[ -t 1 ]]; then
    local proceed
    read -r -p "Proceed with the import using the mapping above? [y/N] " proceed
    [[ "$(lc "$proceed")" == "y" ]] || die "Aborted by user. Edit DATASOURCE_MAP_FILE or the properties file and re-run."
  else
    echo "Non-interactive environment: proceeding automatically with the mapping above."
  fi

  # As with the interactive path, re-validate the session right before
  # returning -- the confirmation above can also take an arbitrary amount
  # of time if a human is reviewing it.
  ensure_session

  DS_MAP_JSON=$(echo "$result" | python3 -c "import json,sys; print(json.dumps(json.load(sys.stdin)['mapping']))")
}

resolve_batch_datasource_mapping() {
  local batch_file_list="$1" source_url="${2:-}"
  ensure_session

  # Warn before overwriting -- if a dashboard in this batch already exists
  # on the target, importing it replaces the whole thing, including
  # whatever datasource mapping was previously set on it there. Leaving a
  # datasource unmapped below would silently reset that dashboard back to
  # the source's raw/unmapped reference with no other warning.
  local batch_uids
  batch_uids=$(python3 -c "
import json
uids = []
for line in open('$batch_file_list'):
    f = line.strip()
    if not f:
        continue
    try:
        data = json.load(open(f))
        dash = data.get('dashboard', data) if isinstance(data, dict) else data
        if isinstance(dash, dict) and dash.get('uid'):
            uids.append(dash['uid'])
    except Exception:
        pass
print('\n'.join(uids))
")
  local total_with_uid=0 existing_count=0
  while IFS= read -r uid; do
    [[ -n "$uid" ]] || continue
    total_with_uid=$((total_with_uid + 1))
    target_dashboard_exists "$uid" && existing_count=$((existing_count + 1))
  done <<< "$batch_uids"

  if [[ "$existing_count" -gt 0 ]]; then
    echo "Note: ${existing_count} of ${total_with_uid} dashboard(s) in this batch already exist on the target and will be OVERWRITTEN (folder placement, panels, and datasource wiring all get replaced with what's in this batch)."
    echo "If you leave a datasource unmapped below, any mapping currently set on an existing target dashboard for that datasource will be reset to the source's raw/unmapped reference."
    echo
  fi

  echo "[1/3] Inspecting incoming dashboard batch for datasources..."
  local detected_ds_json
  detected_ds_json=$(inspect_batch_datasources "$batch_file_list")

  local count
  count=$(echo "$detected_ds_json" | python3 -c "import json,sys; print(len(json.load(sys.stdin)))")
  if [[ "$count" == "0" ]]; then
    echo "[2/3] No non-builtin datasources detected across batch."
    DS_MAP_JSON="{}"
    return 0
  fi

  # If we imported from a live source Grafana, look up each detected
  # datasource's own connection info there so the table below isn't just
  # bare uids -- makes it obvious which is which when several source
  # datasources share a type (e.g. two different MySQL hosts).
  local source_ds_json="[]"
  if [[ -n "$source_url" ]]; then
    source_ds_json=$(src_get "$source_url" "/api/datasources" 2>/dev/null) || source_ds_json="[]"
  fi

  echo
  echo "Detected ${count} distinct source datasource reference(s) across incoming dashboard batch:"
  echo "$detected_ds_json" | python3 -c "
import json, sys
ds = json.load(sys.stdin)
source_ds = json.loads('''$source_ds_json''')
by_uid = {d['uid']: d for d in source_ds if 'uid' in d}
def conn_info(d):
    jd = d.get('jsonData') or {}
    conn = d.get('url') or jd.get('host') or jd.get('server') or ''
    if d.get('database'): conn = f'{conn} db={d[\"database\"]}' if conn else f'db={d[\"database\"]}'
    return conn or '(none)'
rows = []
for d in ds:
    match = by_uid.get(d['uid'])
    used_by = ', '.join(d.get('used_by', [])) or '(unknown)'
    identifier = f\"{match['name']} (uid {d['uid']})\" if match else d['uid']
    rows.append([identifier, d['type'], conn_info(match) if match else '(not a live source datasource)', used_by])
print(json.dumps({'headers': ['SOURCE DATASOURCE', 'EXPECTED PLUGIN TYPE', 'CONNECTION', 'USED BY (dashboards)'], 'rows': rows}))
" | print_table
  echo

  echo "[2/3] Fetching configured datasources from target Grafana..."
  local target_ds_json
  target_ds_json=$(target_get "/api/datasources")
  local target_count
  target_count=$(echo "$target_ds_json" | python3 -c "
import json, sys
try:
    print(len(json.load(sys.stdin)))
except Exception:
    print(0)
")

  if [[ "$target_count" == "0" ]]; then
    echo "Warning: No configured datasources found on target Grafana instance."
    if [[ "$BATCH_MODE" == "1" ]]; then
      echo "Batch mode: proceeding with dashboards imported as-authored (nothing to map to)."
    elif [[ -t 0 ]] && [[ -t 1 ]]; then
      local proceed
      read -r -p "Dashboards will import with their original datasource references untouched, and will likely show 'datasource not found' until you create a matching datasource and remap manually. Proceed? [y/N] " proceed
      if [[ "$(lc "$proceed")" != "y" ]]; then
        die "Aborted. Create a target datasource first (e.g. via the Grafana UI), then re-run this import."
      fi
    else
      echo "Non-interactive environment: proceeding with dashboards imported as-authored."
    fi
    DS_MAP_JSON="{}"
    return 0
  fi

  echo "Configured Datasources available on Target Grafana:"
  echo "$target_ds_json" | python3 -c "
import json, sys
ds = json.load(sys.stdin)
def conn_info(d):
    jd = d.get('jsonData') or {}
    conn = d.get('url') or jd.get('host') or jd.get('server') or ''
    if d.get('database'): conn = f'{conn} db={d[\"database\"]}' if conn else f'db={d[\"database\"]}'
    return conn or '(none)'
rows = [[str(i + 1), d['uid'], d['name'], d['type'], conn_info(d)] for i, d in enumerate(ds)]
print(json.dumps({'headers': ['#', 'UID', 'NAME', 'TYPE', 'CONNECTION'], 'rows': rows}))
" | print_table
  echo

  if [[ "$BATCH_MODE" == "1" ]]; then
    resolve_datasource_mapping_from_file "$detected_ds_json" "$target_ds_json" "$source_url" "$source_ds_json"
    return 0
  fi

  if [[ ! -t 0 ]] || [[ ! -t 1 ]]; then
    echo "[3/3] Non-interactive environment: Importing dashboards as-authored."
    DS_MAP_JSON="{}"
    return 0
  fi

  echo "[3/3] Resolving interactive datasource mapping..."
  DS_MAP_JSON=$(python3 -c "
import json, sys

src_ds = json.loads('''$detected_ds_json''')
tgt_ds = json.loads('''$target_ds_json''')

ABORT_WORDS = {'abort', 'quit', 'q', 'cancel'}

mapping = {}

try:
    for item in src_ds:
        s_uid = item['uid']
        s_type = item['type']
        used_by = item.get('used_by', [])
        # Describe by which incoming dashboards use it, not the source's own
        # connection string -- source and target are different environments,
        # so a matching URL isn't meaningful and matching by uid/name isn't
        # readable. What matters to the user is which of their dashboards need
        # this mapped. Truncate long lists (e.g. a shared datasource used by
        # 20+ dashboards) so the prompt stays on a readable single line.
        if len(used_by) > 3:
            used_by_display = ', '.join(used_by[:3]) + f\", and {len(used_by) - 3} more\"
        else:
            used_by_display = ', '.join(used_by)
        descriptor = f\"used by {used_by_display}\" if used_by_display else f\"referenced as '{s_uid}'\"

        auto_pick = None
        for idx, t in enumerate(tgt_ds):
            if t['uid'].lower() == s_uid.lower() or t['name'].lower() == s_uid.lower():
                auto_pick = idx + 1
                break

        while True:
            prompt_str = f\"Map the '{s_type}' datasource ({descriptor}) to target [# or UID\"
            if auto_pick:
                prompt_str += f\", press Enter to accept auto-matched #{auto_pick}\"
            else:
                prompt_str += \", press Enter to leave this one unmapped/as-authored\"
            prompt_str += \", or 'abort' to cancel the whole import]: \"

            sys.stderr.write(prompt_str)
            sys.stderr.flush()
            raw_line = sys.stdin.readline()
            if raw_line == \"\":
                # stdin closed/EOF (e.g. piped input ran dry) -- stop asking, don't spin forever
                print(f\"  -> No more input available. Leaving '{s_uid}' as-authored.\", file=sys.stderr)
                break
            line = raw_line.strip()

            if line.lower() in ABORT_WORDS:
                print(\"Import aborted by user.\", file=sys.stderr)
                sys.exit(1)

            if not line and auto_pick:
                line = str(auto_pick)

            if not line:
                print(f\"  -> Leaving '{s_uid}' as-authored.\", file=sys.stderr)
                break

            chosen = None
            if line.isdigit():
                i = int(line) - 1
                if 0 <= i < len(tgt_ds):
                    chosen = tgt_ds[i]
            else:
                for t in tgt_ds:
                    if t['uid'] == line or t['name'].lower() == line.lower():
                        chosen = t
                        break

            if chosen:
                mapping[s_uid] = {'uid': chosen['uid'], 'type': chosen['type']}
                print(f\"  -> Mapped to target DS '{chosen['name']}' (UID: {chosen['uid']})\", file=sys.stderr)
                break
            else:
                print(f\"  -> '{line}' isn't a number or UID from the list above. Try again, or press Enter to leave unmapped.\", file=sys.stderr)
except KeyboardInterrupt:
    print(\"\nImport aborted by user (Ctrl+C).\", file=sys.stderr)
    sys.exit(1)

print(json.dumps(mapping))
")

  # The interactive prompts above can take an arbitrary amount of wall-clock
  # time (however long the user takes to answer). If the Portal session
  # expires while waiting, target_get/target_post would silently get an
  # empty redirect response instead of JSON and fail with a confusing
  # traceback in the write loop that follows -- re-validate (and silently
  # re-login if needed) right before returning to the caller.
  ensure_session
}

import_one_file() {
  local file="$1" folder_uid="$2" label="${3:-$(basename "$file")}"
  if [[ ! -f "$file" ]]; then
    printf '  %-50s MISSING\n' "$label"
    return 1
  fi
  local payload
  payload=$(python3 -c "
import json, sys
try:
    dash = json.load(open('$file'))
except Exception:
    sys.exit(1)

dash = dash.get('dashboard', dash) if isinstance(dash, dict) else dash
if not isinstance(dash, dict):
    sys.exit(1)

dash['id'] = None
ds_map = json.loads('''$DS_MAP_JSON''')

def remap(o):
    if isinstance(o, dict):
        if 'datasource' in o:
            ds = o['datasource']
            s_key = None
            if isinstance(ds, dict) and ds.get('uid'):
                s_key = str(ds.get('uid')).strip()
            elif isinstance(ds, str):
                s_key = ds.strip()
            
            if s_key and s_key in ds_map:
                o['datasource'] = {'type': ds_map[s_key]['type'], 'uid': ds_map[s_key]['uid']}
        for v in o.values(): remap(v)
    elif isinstance(o, list):
        for v in o: remap(v)

if ds_map:
    remap(dash)

print(json.dumps({'dashboard': dash, 'folderUid': '$folder_uid', 'overwrite': True}))
") || {
    printf '  %-50s SKIP (non-dashboard JSON)\n' "$label"
    return 0
  }

  local status
  status=$(target_post "/api/dashboards/db" "$payload" | python3 -c "import json,sys; print(json.load(sys.stdin).get('status','error'))")
  printf '  %-50s %s\n' "$label" "$status"
  [[ "$status" == "success" ]]
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

cmd_list() {
  local arg="${1:-}"

  # 1. Live Source Grafana URL
  if [[ "$arg" == http://* || "$arg" == https://* ]] && [[ "$arg" != *"github.com"* ]]; then
    echo "Connecting to source Grafana instance (${arg%/})..."
    src_list_folders_recursive "${arg%/}" | python3 -c "
import json, sys
rows = [json.loads(line) for line in sys.stdin]
by_uid = {r['uid']: r for r in rows}
def full_path(r):
    parts, seen, p = [r['title']], set(), r.get('parentUid')
    while p and p in by_uid and p not in seen:
        seen.add(p); parts.append(by_uid[p]['title']); p = by_uid[p].get('parentUid')
    return ' / '.join(reversed(parts))
print(json.dumps({'headers': ['UID', 'SOURCE FOLDER PATH'], 'rows': [[r['uid'], full_path(r)] for r in rows]}))
" | print_table
    return 0
  fi

  # 2. GitHub Repository URL
  if [[ "$arg" == *"github.com"* ]]; then
    local tarball_url="${arg%/}/archive/main.tar.gz"
    local auth_header=""
    [[ -n "${GITHUB_TOKEN:-}" ]] && auth_header="token ${GITHUB_TOKEN}"
    echo "Downloading GitHub repository archive..."
    local extracted_dir
    extracted_dir=$(download_and_extract_archive "$tarball_url" "$auth_header")
    trap "rm -rf '$(dirname "$extracted_dir")'" EXIT
    local manifest="${extracted_dir}/deploy/folder-map.json"
    if [[ -f "$manifest" ]]; then
      python3 -c "
import json
m = json.load(open('$manifest'))
print(f'Root Folder: {m.get(\"root\", \"(None)\")}')
for f in m.get('folders', []):
    print(f\"  - {f.get('title')} ({len(f.get('dashboards', []))} dashboards)\")
"
    else
      echo "No folder-map.json found in repository. Found dashboard files:"
      find "$extracted_dir" -type f -name "*.json" -exec basename {} \;
    fi
    return 0
  fi

  # 3. Local Directory
  if [[ -d "$arg" ]]; then
    echo "Dashboards in local directory '$arg':"
    for f in "$arg"/*.json; do
      [[ -e "$f" ]] && basename "$f"
    done
    return 0
  fi

  # 4. Default Target List
  ensure_session
  echo "Fetching folders from target Grafana..."
  if [[ -n "$arg" ]]; then
    local uid
    uid=$(resolve_target_folder_uid "$arg") || die "Folder not found: $arg"
    target_get "/api/search?folderUIDs=${uid}&type=dash-db" | python3 -c "
import json, sys
rows = json.load(sys.stdin)
out = [[d['uid'], d.get('folderTitle','(General)'), d['title']] for d in rows]
print(json.dumps({'headers': ['UID', 'FOLDER', 'TITLE'], 'rows': out}))
" | print_table
  else
    list_target_folders_recursive | python3 -c "
import json, sys
rows = [json.loads(line) for line in sys.stdin]
by_uid = {r['uid']: r for r in rows}
def full_path(r):
    parts, seen, p = [r['title']], set(), r.get('parentUid')
    while p and p in by_uid and p not in seen:
        seen.add(p); parts.append(by_uid[p]['title']); p = by_uid[p].get('parentUid')
    return ' / '.join(reversed(parts))
print(json.dumps({'headers': ['UID', 'TARGET FOLDER PATH'], 'rows': [[r['uid'], full_path(r)] for r in rows]}))
" | print_table
  fi
}

# Searches dashboard titles across every folder on the target -- the quick
# way to find a specific dashboard's uid (e.g. to export/move/delete it, or
# to import just that one dashboard from a live source) without listing
# every folder one at a time.
cmd_find() {
  local keyword="$1"
  ensure_session
  echo "Searching target dashboards for '${keyword}'..."
  local query_encoded
  query_encoded=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))" "$keyword")
  target_get "/api/search?type=dash-db&query=${query_encoded}" | python3 -c "
import json, sys
rows = json.load(sys.stdin)
out = [[d['uid'], d.get('folderTitle', '(General)'), d['title']] for d in rows]
print(json.dumps({'headers': ['UID', 'FOLDER', 'TITLE'], 'rows': out}))
" | print_table
}

cmd_import() {
  local src="${1:-}" opt2="${2:-}"
  local tmp_batch_file
  tmp_batch_file=$(mktemp)
  trap "rm -f '$tmp_batch_file'" EXIT

  # 1. Live Grafana Instance URL
  if [[ "$src" == http://* || "$src" == https://* ]] && [[ "$src" != *"github.com"* ]] && [[ "$src" != *".tar.gz" ]] && [[ "$src" != *".zip" ]]; then
    local source_url="${src%/}" source_filter="$opt2"

    if [[ -z "$source_filter" ]]; then
      if [[ -t 0 ]] && [[ -t 1 ]]; then
        echo "No source folder specified. Folders available on ${source_url}:"
        src_list_folders_recursive "$source_url" | python3 -c "
import json, sys
rows = [json.loads(line) for line in sys.stdin]
by_uid = {r['uid']: r for r in rows}
def full_path(r):
    parts, seen, p = [r['title']], set(), r.get('parentUid')
    while p and p in by_uid and p not in seen:
        seen.add(p); parts.append(by_uid[p]['title']); p = by_uid[p].get('parentUid')
    return ' / '.join(reversed(parts))
out = [[str(i + 1), r['uid'], full_path(r)] for i, r in enumerate(rows)]
print(json.dumps({'headers': ['#', 'UID', 'SOURCE FOLDER PATH'], 'rows': out}))
" | print_table
        echo
        local pick
        while true; do
          read -r -p "Pick a folder by number, UID, or title -- 'all' for every dashboard, or 'abort' to cancel: " pick
          [[ -n "$pick" ]] || die "No selection made. Re-run and pick a folder, or pass 'all' explicitly."
          if [[ "$(lc "$pick")" =~ ^(abort|quit|q|cancel)$ ]]; then
            die "Import aborted by user."
          fi
          if [[ "$(lc "$pick")" == "all" ]]; then
            source_filter=""
            echo "Importing ALL dashboards from ${source_url}."
            break
          fi
          if source_filter=$(src_list_folders_recursive "$source_url" | python3 -c "
import json, sys
rows = [json.loads(line) for line in sys.stdin]
sel = '''$pick'''
if sel.isdigit():
    i = int(sel) - 1
    if 0 <= i < len(rows):
        print(rows[i]['title']); sys.exit(0)
else:
    for r in rows:
        if r['uid'] == sel or r['title'].lower() == sel.lower():
            print(r['title']); sys.exit(0)
sys.exit(1)
"); then
            break
          fi
          echo "'$pick' isn't a number, UID, or title from the list above. Try again, or type 'all'/'abort'."
        done
      else
        die "usage: import <source-grafana-url> <source-folder-title-or-uid|all> -- no folder was given and this isn't an interactive terminal, so nothing is assumed. Pass a folder (or the literal 'all') explicitly."
      fi
    elif [[ "$(lc "$source_filter")" == "all" ]]; then
      source_filter=""
      echo "Importing ALL dashboards from ${source_url}."
    fi

    echo "Fetching dashboard catalog from source instance (${source_url})..."
    local dashboards
    dashboards=$(src_get "$source_url" "/api/search?type=dash-db")

    local tmp_dir
    tmp_dir=$(mktemp -d)
    trap "rm -rf '$tmp_dir'; rm -f '$tmp_batch_file'" EXIT

    local total_found=0
    total_found=$(echo "$dashboards" | python3 -c "import json,sys; print(len(json.load(sys.stdin)))")

    local matching_folder_uids="" single_dashboard_uid=""
    if [[ -n "$source_filter" ]]; then
      if matching_folder_uids=$(src_resolve_matching_folder_uids "$source_url" "$source_filter" 2>/dev/null); then
        :
      else
        # Not a folder -- try matching a single dashboard by title or uid,
        # so you can pull just one dashboard without importing its whole
        # containing folder. Reuses the search response already fetched
        # above, no extra call.
        single_dashboard_uid=$(echo "$dashboards" | python3 -c "
import json, sys
rows = json.load(sys.stdin)
sel = '''$source_filter'''
for d in rows:
    if d['uid'] == sel or d['title'].lower() == sel.lower():
        print(d['uid']); break
")
        [[ -n "$single_dashboard_uid" ]] || die "'$source_filter' isn't a known folder title/uid or dashboard title/uid on ${source_url}."
      fi
    fi

    # Grafana's search response already includes folderUid/folderTitle per
    # dashboard, so filtering doesn't need a per-dashboard detail fetch --
    # that used to fetch full detail for every dashboard on the instance
    # just to read its folder, then fetch matched ones AGAIN during import,
    # plus re-walk the entire source folder tree once per dashboard for
    # ancestry. Against a real remote server that's hundreds of redundant
    # round trips; here it's zero extra calls until we know what matched.
    local matched_uids matched_count
    if [[ -n "$single_dashboard_uid" ]]; then
      matched_uids="$single_dashboard_uid"
    else
      matched_uids=$(echo "$dashboards" | python3 -c "
import json, sys
rows = json.load(sys.stdin)
matching = set('''$matching_folder_uids'''.splitlines())
for d in rows:
    if matching and d.get('folderUid', '') not in matching:
        continue
    print(d['uid'])
")
    fi
    matched_count=$(echo "$matched_uids" | python3 -c "import sys; print(len([l for l in sys.stdin if l.strip()]))")
    echo "Source reports ${total_found} total dashboard(s); ${matched_count} match."

    if [[ "$matched_count" -eq 0 ]]; then
      echo "No dashboards matched '${source_filter}'. Folders available on ${source_url}:"
      src_list_folders_recursive "$source_url" | python3 -c "
import json, sys
rows = [json.loads(line) for line in sys.stdin]
by_uid = {r['uid']: r for r in rows}
def full_path(r):
    parts, seen, p = [r['title']], set(), r.get('parentUid')
    while p and p in by_uid and p not in seen:
        seen.add(p); parts.append(by_uid[p]['title']); p = by_uid[p].get('parentUid')
    return ' / '.join(reversed(parts))
out = [[r['uid'], full_path(r)] for r in rows]
print(json.dumps({'headers': ['UID', 'SOURCE FOLDER PATH'], 'rows': out}))
" | print_table
      die "Nothing to import -- check the folder name/uid and try again, or pass 'all'."
    fi

    echo "Downloading ${matched_count} matched dashboard(s)..."
    while IFS= read -r uid; do
      [[ -n "$uid" ]] || continue
      local detail fpath
      detail=$(src_get "$source_url" "/api/dashboards/uid/${uid}")
      fpath="${tmp_dir}/${uid}.json"
      echo "$detail" | python3 -c "
import json, sys
d = json.load(sys.stdin)
json.dump(d['dashboard'], open('$fpath', 'w'))
meta = {
    'folder_uid': d.get('meta', {}).get('folderUid') or '',
    'folder_title': d.get('meta', {}).get('folderTitle') or 'General',
    'dash_title': d['dashboard'].get('title', 'untitled'),
}
json.dump(meta, open('$fpath.meta', 'w'))
"
      echo "$fpath" >> "$tmp_batch_file"
    done <<< "$matched_uids"

    echo "Prepared ${matched_count} dashboard file(s) for import."

    resolve_batch_datasource_mapping "$tmp_batch_file" "$source_url"

    # Fetch the source folder tree once, reused below for every dashboard's
    # ancestry lookup instead of re-walking it per dashboard.
    local source_folders_json
    source_folders_json=$(src_list_folders_recursive "$source_url")

    local total=0 ok=0
    while IFS= read -r fpath; do
      [[ -f "$fpath" ]] || continue
      local uid folder_title folder_uid dash_title target_uid meta
      uid=$(basename "$fpath" .json)
      meta=$(cat "${fpath}.meta")
      folder_uid=$(echo "$meta" | python3 -c "import json,sys; print(json.load(sys.stdin)['folder_uid'])")
      folder_title=$(echo "$meta" | python3 -c "import json,sys; print(json.load(sys.stdin)['folder_title'])")
      dash_title=$(echo "$meta" | python3 -c "import json,sys; print(json.load(sys.stdin)['dash_title'])")

      total=$((total+1))
      if [[ -n "$folder_uid" ]]; then
        # Portable equivalent of `mapfile -t folder_path_parts < <(...)` --
        # mapfile/readarray are bash 4.0+ only and unavailable on macOS's
        # stock bash 3.2.
        folder_path_parts=()
        while IFS= read -r line; do
          folder_path_parts+=("$line")
        done < <(echo "$source_folders_json" | python3 -c "
import json, sys
target_uid = '''$folder_uid'''
rows = [json.loads(line) for line in sys.stdin]
by_uid = {r['uid']: r for r in rows}
path = []
curr = by_uid.get(target_uid)
while curr:
    path.append(curr['title'])
    p_uid = curr.get('parentUid')
    curr = by_uid.get(p_uid) if p_uid else None
print('\n'.join(reversed(path)))
")
        target_uid=$(ensure_target_nested_folder_tree "${folder_path_parts[@]+"${folder_path_parts[@]}"}")
      else
        target_uid=$(find_or_create_target_folder "$folder_title")
      fi

      import_one_file "$fpath" "$target_uid" "${dash_title} [${folder_title}]" && ok=$((ok+1))
    done < "$tmp_batch_file"

    echo "$ok/$total imported successfully from $source_url"
    return 0
  fi

  # 2. GitHub URL or Archive Tarball/Zip URL
  if [[ "$src" == *"github.com"* ]] || [[ "$src" == http://* || "$src" == https://* ]]; then
    local download_url="$src"
    if [[ "$src" == *"github.com"* ]]; then
      download_url="${src%/}/archive/main.tar.gz"
    fi
    local auth_header=""
    [[ -n "${GITHUB_TOKEN:-}" ]] && auth_header="token ${GITHUB_TOKEN}"

    echo "Downloading repository archive..."
    local extracted_dir
    extracted_dir=$(download_and_extract_archive "$download_url" "$auth_header")
    trap "rm -rf '$(dirname "$extracted_dir")'; rm -f '$tmp_batch_file'" EXIT

    local manifest="${extracted_dir}/deploy/folder-map.json"
    local dashboards_dir="${extracted_dir}/dashboards"

    if [[ -f "$manifest" && -d "$dashboards_dir" ]]; then
      cmd_import "$manifest" "$dashboards_dir"
      return 0
    else
      echo "Notice: No manifest found at deploy/folder-map.json."
      local target_folder_name
      target_folder_name="${opt2:-$(basename "${src%/}")}"
      local search_dir="$extracted_dir"
      if [[ -d "$dashboards_dir" ]]; then search_dir="$dashboards_dir"; fi

      find "$search_dir" -type f -name "*.json" > "$tmp_batch_file"
      resolve_batch_datasource_mapping "$tmp_batch_file"

      local target_uid
      target_uid=$(resolve_target_folder_uid "$target_folder_name") || target_uid=$(find_or_create_target_folder "$target_folder_name")

      local count=0 ok=0
      while IFS= read -r f; do
        [[ -f "$f" ]] || continue
        count=$((count+1))
        import_one_file "$f" "$target_uid" "$(basename "$f")" && ok=$((ok+1))
      done < "$tmp_batch_file"

      echo "$ok/$count imported successfully into folder '$target_folder_name'"
      return 0
    fi
  fi

  # 3. Local Hierarchy Manifest File (.json)
  if [[ "$src" == *.json && -f "$src" && -d "$opt2" ]]; then
    local manifest="$src" dashboards_dir="$opt2"
    find "$dashboards_dir" -type f -name "*.json" > "$tmp_batch_file"
    resolve_batch_datasource_mapping "$tmp_batch_file"

    local root_title root_uid
    root_title=$(python3 -c "import json; print(json.load(open('$manifest'))['root'])")
    root_uid=$(find_or_create_target_folder "$root_title")

    local total=0 ok=0
    while IFS= read -r fname; do
      [[ -n "$fname" ]] || continue
      total=$((total+1))
      import_one_file "$dashboards_dir/$fname" "$root_uid" "$fname" && ok=$((ok+1))
    done < <(python3 -c "import json; [print(f) for f in json.load(open('$manifest')).get('root_dashboards', [])]")

    local num_folders i=0
    num_folders=$(python3 -c "import json; print(len(json.load(open('$manifest'))['folders']))")
    while [[ "$i" -lt "$num_folders" ]]; do
      local sub_title sub_uid
      sub_title=$(python3 -c "import json; print(json.load(open('$manifest'))['folders'][$i]['title'])")
      sub_uid=$(find_or_create_target_folder "$sub_title" "$root_uid")
      while IFS= read -r fname; do
        [[ -n "$fname" ]] || continue
        total=$((total+1))
        import_one_file "$dashboards_dir/$fname" "$sub_uid" "$fname" && ok=$((ok+1))
      done < <(python3 -c "import json; [print(f) for f in json.load(open('$manifest'))['folders'][$i]['dashboards']]")
      i=$((i+1))
    done
    echo "$ok/$total imported successfully under '$root_title'"
    return 0
  fi

  # 4. Local Directory of JSON Files
  if [[ -d "$src" ]]; then
    [[ -n "$opt2" ]] || die "Usage: import <directory> <target-folder>"
    find "$src" -type f -name "*.json" > "$tmp_batch_file"
    resolve_batch_datasource_mapping "$tmp_batch_file"

    local target_uid
    target_uid=$(resolve_target_folder_uid "$opt2") || target_uid=$(find_or_create_target_folder "$opt2")
    local count=0 ok=0
    for f in "$src"/*.json; do
      [[ -e "$f" ]] || continue
      count=$((count+1))
      import_one_file "$f" "$target_uid" "$(basename "$f")" && ok=$((ok+1))
    done
    echo "$ok/$count imported into folder $target_uid"
    return 0
  fi

  # 5. Single Local JSON File
  if [[ -f "$src" ]]; then
    [[ -n "$opt2" ]] || die "Usage: import <file.json> <target-folder>"
    echo "$src" > "$tmp_batch_file"
    resolve_batch_datasource_mapping "$tmp_batch_file"

    local target_uid ok=0
    target_uid=$(resolve_target_folder_uid "$opt2") || target_uid=$(find_or_create_target_folder "$opt2")
    import_one_file "$src" "$target_uid" "$(basename "$src")" && ok=1
    echo "$ok/1 imported successfully into folder '$opt2'"
    return 0
  fi

  # 6. Grafana.com Numeric Dashboard ID
  if [[ "$src" =~ ^[0-9]+$ ]]; then
    [[ -n "$opt2" ]] || die "Usage: import <grafana-com-id> <target-folder>"
    local dash_id="$src" meta rev tmpfile
    echo "Downloading dashboard ${dash_id} from Grafana.com..."
    meta=$(curl -sk -f --connect-timeout 10 "https://grafana.com/api/dashboards/${dash_id}") \
      || die "Failed to fetch metadata for grafana.com dashboard ${dash_id}"
    rev=$(echo "$meta" | python3 -c "import json,sys; print(json.load(sys.stdin)['revision'])")
    tmpfile=$(mktemp)
    trap "rm -f '$tmpfile'" EXIT
    curl -sk -f --connect-timeout 10 "https://grafana.com/api/dashboards/${dash_id}/revisions/${rev}/download" -o "$tmpfile"
    
    echo "$tmpfile" > "$tmp_batch_file"
    resolve_batch_datasource_mapping "$tmp_batch_file"

    local target_uid
    target_uid=$(resolve_target_folder_uid "$opt2") || target_uid=$(find_or_create_target_folder "$opt2")
    import_one_file "$tmpfile" "$target_uid" "grafana.com/${dash_id} (rev ${rev})"
    return 0
  fi

  die "Invalid import source: '$src'"
}

cmd_datasources() {
  local arg="${1:-}"
  if [[ "$arg" == http://* || "$arg" == https://* ]]; then
    echo "Connecting to source Grafana instance (${arg%/})..."
    src_get "${arg%/}" "/api/datasources" | python3 -c "
import json, sys
rows = json.load(sys.stdin)
def conn_info(d):
    jd = d.get('jsonData') or {}
    conn = d.get('url') or jd.get('host') or jd.get('server') or ''
    if d.get('database'): conn = f'{conn} db={d[\"database\"]}' if conn else f'db={d[\"database\"]}'
    return conn or '(none)'
out = [[d['type'], d['uid'], d['name'], conn_info(d)] for d in rows]
print(json.dumps({'headers': ['TYPE', 'UID', 'NAME', 'CONNECTION'], 'rows': out}))
" | print_table
  else
    ensure_session
    echo "Fetching datasources from target Grafana..."
    target_get "/api/datasources" | python3 -c "
import json, sys
rows = json.load(sys.stdin)
def conn_info(d):
    jd = d.get('jsonData') or {}
    conn = d.get('url') or jd.get('host') or jd.get('server') or ''
    if d.get('database'): conn = f'{conn} db={d[\"database\"]}' if conn else f'db={d[\"database\"]}'
    return conn or '(none)'
out = [[d['type'], d['uid'], d['name'], conn_info(d)] for d in rows]
print(json.dumps({'headers': ['TYPE', 'UID', 'NAME', 'CONNECTION'], 'rows': out}))
" | print_table
  fi
}

cmd_delete() {
  local arg="$1"
  ensure_session
  echo "Resolving target folder or dashboard '${arg}'..."
  local uid
  if uid=$(resolve_target_folder_uid "$arg" 2>/dev/null); then
    read -r -p "Recursively delete folder '$arg' ($uid) and all dashboards in it? [yes/N] " confirm
    [[ "$confirm" == "yes" ]] || { echo "Cancelled."; exit 0; }
    echo "Deleting target folder ${uid}..."
    local resp
    resp=$(target_del "/api/folders/${uid}")
    echo "Successfully deleted folder $uid"
  else
    read -r -p "Delete dashboard '$arg'? [yes/N] " confirm
    [[ "$confirm" == "yes" ]] || { echo "Cancelled."; exit 0; }
    echo "Deleting target dashboard ${arg}..."
    local resp
    resp=$(target_del "/api/dashboards/uid/${arg}")
    echo "Successfully deleted dashboard $arg"
  fi
}

cmd_export() {
  local dash_uid="$1" outfile="$2"
  ensure_session
  echo "Exporting dashboard ${dash_uid}..."
  target_get "/api/dashboards/uid/${dash_uid}" | python3 -c "
import json, sys
json.dump(json.load(sys.stdin)['dashboard'], open('$outfile', 'w'), indent=2)
"
  echo "Saved to $outfile"
}

cmd_move() {
  local dash_uid="$1" folder_arg="$2"
  ensure_session
  echo "Resolving target folder '${folder_arg}'..."
  local uid
  uid=$(resolve_target_folder_uid "$folder_arg") || die "Folder not found: $folder_arg"
  echo "Moving dashboard ${dash_uid} to folder ${uid}..."
  local payload
  payload=$(target_get "/api/dashboards/uid/${dash_uid}")
  payload=$(echo "$payload" | python3 -c "
import json, sys
d = json.load(sys.stdin)
print(json.dumps({'dashboard': d['dashboard'], 'folderUid': '$uid', 'overwrite': True}))
")
  target_post "/api/dashboards/db" "$payload" | python3 -m json.tool
}

# ---------------------------------------------------------------------------
# Command Routing
# ---------------------------------------------------------------------------
cmd="${1:-}"; shift || true
case "$cmd" in
  list)        cmd_list "$@" ;;
  find)        [[ $# -ge 1 ]] || die "usage: find <keyword>"; cmd_find "$1" ;;
  import)      [[ $# -ge 1 ]] || die "usage: import <source> [folder-or-dir]"; cmd_import "$@" ;;
  datasources) cmd_datasources "$@" ;;
  export)      [[ $# -ge 2 ]] || die "usage: export <dashboard-uid> <out-file.json>"; cmd_export "$1" "$2" ;;
  move)        [[ $# -ge 2 ]] || die "usage: move <dashboard-uid> <target-folder>"; cmd_move "$1" "$2" ;;
  delete)      [[ $# -ge 1 ]] || die "usage: delete <uid-or-title>"; cmd_delete "$1" ;;
  logout)
    if [[ -f "$COOKIE_JAR" ]]; then
      rm -f "$COOKIE_JAR"
      echo "Removed $COOKIE_JAR"
    else
      echo "No cached session found (nothing to do)."
    fi
    ;;
  *)
    sed -n '2,/^[^#]/p' "$0" | sed '$d; s/^# \{0,1\}//'
    exit 1
    ;;
esac
