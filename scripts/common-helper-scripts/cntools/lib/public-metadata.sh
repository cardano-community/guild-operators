#!/usr/bin/env bash
# Optional unauthenticated anchor reads; hash original bytes before rendering.
# shellcheck disable=SC2034
CNTOOLS_PUBLIC_METADATA_FILE='' CNTOOLS_PUBLIC_METADATA_HASH='' CNTOOLS_PUBLIC_METADATA_ERROR=''

# Documents whose bytes matched their on-chain hash, named by that hash, so a
# stored one never goes stale. Unused ones go after 90 days.
cntools_public_metadata_cache_directory() {
  local base="${CNTOOLS_ROOT:-}" directory=''
  [[ "${base}" == /* && "${base}" != / && -d "${base}" && ! -L "${base}" && -O "${base}" ]] || return 1
  cntools_filesystem_path_components_safe "${base}" || return 1
  for directory in "${base}/.cache" "${base}/.cache/anchors"; do
    if [[ ! -e "${directory}" && ! -L "${directory}" ]]; then
      (umask 077; mkdir -- "${directory}") 2>/dev/null || return 1
    fi
    [[ -d "${directory}" && ! -L "${directory}" && -O "${directory}" && -w "${directory}" ]] || return 1
    cntools_theme_private_path "${directory}" || return 1
  done
  printf '%s' "${directory}"
}

# The cached document for <hash>, when there is one of at most <limit> bytes.
cntools_public_metadata_cache_read() {
  local hash="${1,,}" limit="$2" directory='' file=''
  [[ "${hash}" =~ ^[0-9a-f]{64}$ ]] || return 1
  directory="$(cntools_public_metadata_cache_directory)" || return 1
  file="${directory}/${hash}.json"
  [[ -f "${file}" && ! -L "${file}" && -O "${file}" ]] && cntools_theme_private_path "${file}" &&
    cntools_wallet_safe_regular_file "${file}" "${limit}" &&
    jq -se 'length == 1 and (.[0] | type == "object")' "${file}" >/dev/null 2>&1 || return 1
  # Its age counts from the last use.
  touch -- "${file}" 2>/dev/null || true
  CNTOOLS_PUBLIC_METADATA_FILE="${file}" CNTOOLS_PUBLIC_METADATA_HASH="${hash}" CNTOOLS_PUBLIC_METADATA_ERROR=''
  cntools_wallet_log CACHE "Published metadata hash=${hash} verified=Y source=cache"
}

# Keeps a copy of <file>, whose bytes matched <hash>.
cntools_public_metadata_cache_write() {
  local file="$1" hash="${2,,}" directory='' stage='' target=''
  [[ "${hash}" =~ ^[0-9a-f]{64}$ ]] || return 1
  directory="$(cntools_public_metadata_cache_directory)" || return 1
  target="${directory}/${hash}.json"
  [[ ! -L "${target}" && ( ! -e "${target}" || -f "${target}" ) ]] || return 1
  stage="$(umask 077; mktemp "${directory}/.anchor.XXXXXX")" || return 1
  if cat -- "${file}" > "${stage}" && mv -f -- "${stage}" "${target}"; then
    find "${directory}" -maxdepth 1 -type f \( -name '*.json' -mtime +90 -o -name '.anchor.*' -mtime +1 \) \
      -exec rm -f -- {} + 2>/dev/null || true
    return 0
  fi
  rm -f -- "${stage}"
  return 1
}

# Downloads <url> and hashes it; ipfs:// goes through each gateway of Settings
# → IPFS Gateways in turn until one returns a JSON object (whose bytes match
# <expected> when given). Returns 3 when bytes came but none matched.
cntools_public_metadata_fetch() {
  local url="$1" expected="${2:-}" limit="${3:-262144}" content='' gateway='' candidate='' status=0 mismatch=N
  local CNTOOLS_HTTP_PUBLIC_METADATA=Y
  local -a gateways=() candidates=()
  CNTOOLS_PUBLIC_METADATA_FILE='' CNTOOLS_PUBLIC_METADATA_HASH=''
  CNTOOLS_PUBLIC_METADATA_ERROR='Published metadata could not be downloaded or verified. See the API/command log.'
  if [[ "${url}" != ipfs://* ]]; then
    cntools_public_metadata_fetch_url "$@"; return $?
  fi
  content="${url#ipfs://}"; content="${content#ipfs/}"
  [[ "${content}" =~ ^[A-Za-z0-9]{32,120}(/[A-Za-z0-9._~-]+)*$ && "/${content}/" != */../* && "/${content}/" != */./* ]] || return 1
  cntools_ipfs_gateways_into gateways || return 1
  for gateway in "${gateways[@]}"; do candidates+=("${gateway}${content}"); done
  for candidate in "${candidates[@]}"; do
    status=0
    cntools_public_metadata_fetch_url "${candidate}" "${expected}" "${limit}" || status=$?
    ((status != 0)) || return 0
    ((status != 3)) || mismatch=Y
    cntools_wallet_log QUERY "IPFS gateway gave no usable metadata url=${candidate} status=${status} http=${CNTOOLS_HTTP_LAST_STATUS:-none}"
  done
  if [[ "${mismatch}" == Y ]]; then
    CNTOOLS_PUBLIC_METADATA_ERROR='The published bytes do not match the on-chain metadata hash. Content was not displayed.'
    return 3
  fi
  CNTOOLS_PUBLIC_METADATA_ERROR='No IPFS gateway returned the metadata. Check Settings → IPFS Gateways and the API/command log.'
  return 1
}

# Why the download of <url> failed, from the last request's outcome.
cntools_public_metadata_failure_into() {
  local _pmf_output="$1" _pmf_url="$2" _pmf_limit="$3" _pmf_host='' _pmf_reason=''
  _pmf_host="${_pmf_url#*://}"; _pmf_host="${_pmf_host%%[/?#]*}"
  case "${CNTOOLS_HTTP_LAST_STATUS:-}" in
    curl:6) _pmf_reason="its host ${_pmf_host} was not found" ;;
    curl:7) _pmf_reason="${_pmf_host} refused the connection" ;;
    curl:28) _pmf_reason="${_pmf_host} did not answer within ${CNTOOLS_CURL_TIMEOUT:-10} seconds" ;;
    curl:63) _pmf_reason="it is larger than $((_pmf_limit / 1024)) KiB" ;;
    curl:*) _pmf_reason="the connection to ${_pmf_host} failed (curl error ${CNTOOLS_HTTP_LAST_STATUS#curl:})" ;;
    [0-9][0-9][0-9]) _pmf_reason="${_pmf_host} answered HTTP ${CNTOOLS_HTTP_LAST_STATUS}" ;;
    *) _pmf_reason='the request was not made' ;;
  esac
  printf -v "${_pmf_output}" 'Published metadata could not be downloaded: %s. See the API/command log.' "${_pmf_reason}"
}

# One HTTP(S) download of the metadata; same arguments and results as
# cntools_public_metadata_fetch. With <expected>, a document already verified
# against it comes from the cache instead.
cntools_public_metadata_fetch_url() {
  local url="$1" expected="${2:-}" limit="${3:-262144}" fetched='' output='' errors='' status=0
  CNTOOLS_PUBLIC_METADATA_FILE='' CNTOOLS_PUBLIC_METADATA_HASH=''
  CNTOOLS_PUBLIC_METADATA_ERROR='Published metadata could not be downloaded or verified. See the API/command log.'
  [[ "${CNTOOLS_MODE:-offline}" != offline && "${url}" =~ ^https?://[^[:space:]]+$ &&
     "${url}" != *'@'* && ! "${url}" =~ [[:cntrl:]] && ( -z "${expected}" || "${expected}" =~ ^[0-9a-fA-F]{64}$ ) &&
     "${limit}" =~ ^[0-9]{1,7}$ && -x "${CNTOOLS_CLI:-}" ]] || return 1
  [[ -z "${expected}" ]] || ! cntools_public_metadata_cache_read "${expected}" "${limit}" || return 0
  cntools_wallet_query_temp_file fetched && cntools_wallet_query_temp_file output &&
    cntools_wallet_query_temp_file errors || return 1
  # Deliberately no Koios token or user-supplied authorization headers.
  if ! cntools_api_request GET "${url}" "${fetched}" --header 'Accept: application/json' \
      --location --max-redirs 3 --proto '=http,https' --proto-redir '=https' --max-filesize "${limit}"; then
    cntools_public_metadata_failure_into CNTOOLS_PUBLIC_METADATA_ERROR "${url}" "${limit}"; return 1
  fi
  if ! cntools_wallet_safe_regular_file "${fetched}" "${limit}"; then
    CNTOOLS_HTTP_LAST_STATUS=curl:63
    cntools_public_metadata_failure_into CNTOOLS_PUBLIC_METADATA_ERROR "${url}" "${limit}"; return 1
  fi
  if ! jq -se 'length == 1 and (.[0] | type == "object")' "${fetched}" >/dev/null 2>&1; then
    CNTOOLS_PUBLIC_METADATA_ERROR='Published metadata could not be used: the download is not a JSON object. See the API/command log.'
    return 1
  fi
  cntools_wallet_query_run_cli "${output}" "${errors}" "${CNTOOLS_CLI}" hash anchor-data --file-binary "${fetched}" || status=$?
  if ((status != 0)); then
    cntools_wallet_query_log_failure 'Metadata byte hashing failed' "${status}" "${errors}" "${output}"; return 1
  fi
  CNTOOLS_PUBLIC_METADATA_HASH="$(< "${output}")"
  [[ "${CNTOOLS_PUBLIC_METADATA_HASH}" =~ ^[0-9a-f]{64}$ ]] || return 1
  CNTOOLS_PUBLIC_METADATA_FILE="${fetched}"
  if [[ -n "${expected}" && "${CNTOOLS_PUBLIC_METADATA_HASH}" != "${expected,,}" ]]; then
    CNTOOLS_PUBLIC_METADATA_ERROR='The published bytes do not match the on-chain metadata hash. Content was not displayed.'
    cntools_wallet_log WARN "Metadata hash mismatch url=${url} expected=${expected} actual=${CNTOOLS_PUBLIC_METADATA_HASH}"
    return 3
  fi
  CNTOOLS_PUBLIC_METADATA_ERROR=''
  cntools_wallet_log QUERY "Published metadata url=${url} hash=${CNTOOLS_PUBLIC_METADATA_HASH} verified=$([[ -n "${expected}" ]] && printf Y || printf N)"
  [[ -z "${expected}" ]] || cntools_public_metadata_cache_write "${fetched}" "${CNTOOLS_PUBLIC_METADATA_HASH}" ||
    cntools_wallet_log WARN "Could not cache published metadata hash=${CNTOOLS_PUBLIC_METADATA_HASH}"
}

cntools_public_metadata_render() {
  local field='' value='' title='Published metadata · verified bytes, untrusted content'
  [[ "${2:-Y}" == Y ]] || title='Downloaded metadata · hashed bytes, untrusted content'
  {
    while IFS=$'\037' read -r field value; do
      [[ -n "${field}" ]] || continue
      cntools_table_pair "${field}" "${value}"
    done < <(jq -r '[paths(scalars) as $p | select(getpath($p) != null) |
      [($p|map(tostring)|join(" / ")),(getpath($p)|tostring)] |
      map(gsub("[\u0000-\u001f\u007f]";" ")) | join("\u001f")] |
      if length <= 400 then .[] else .[:400][],"…\u001fRemaining fields omitted" end' "$1")
  } | cntools_table_render "${title}"
}

# True when this anchor can be downloaded and checked against its hash here.
# A proposer's URL with control characters (terminal escapes) never is.
cntools_public_metadata_verifiable() {
  [[ "${CNTOOLS_MODE:-offline}" != offline && -n "$1" && "$2" =~ ^[0-9a-fA-F]{64}$ && ! "$1" =~ [[:cntrl:][:space:]] ]] &&
    [[ "$1" =~ ^https?://[^[:space:]]+$ || "$1" == ipfs://* ]]
}

# Downloads, verifies and shows the anchor (no prompt).
cntools_public_metadata_verify() {
  local url="$1" expected="$2" limit="${3:-262144}" status=0
  [[ "${url}" != ipfs://* ]] || cntools_ui_render_status info "IPFS content is fetched through $(cntools_ipfs_gateways_hosts) (Settings → IPFS Gateways) and checked against the on-chain byte hash."
  [[ "${url}" != http://* ]] || cntools_ui_render_status warn 'This URL uses unencrypted HTTP. Only the matching on-chain hash establishes byte integrity.'
  cntools_ui_spin_function 'Downloading and verifying published metadata…' cntools_public_metadata_fetch "${url}" "${expected}" "${limit}" || status=$?
  if ((status != 0)); then
    cntools_ui_render_status warn "${CNTOOLS_PUBLIC_METADATA_ERROR}"; return 0
  fi
  cntools_public_metadata_render "${CNTOOLS_PUBLIC_METADATA_FILE}"
}

# Asks before downloading. Same arguments as cntools_public_metadata_verify;
# returns 130 on Ctrl+C, otherwise 0 whether or not it was downloaded.
cntools_public_metadata_offer() {
  local url="$1" expected="$2" status=0 shown=''
  [[ "${CNTOOLS_MODE:-offline}" != offline && -n "${url}" && "${expected}" =~ ^[0-9a-fA-F]{64}$ ]] || return 0
  if ! cntools_public_metadata_verifiable "${url}" "${expected}"; then
    cntools_ui_render_status info 'This anchor is not a public HTTP(S) URL. Download it independently and compare its exact byte hash.'; return 0
  fi
  # Shown in a prompt: never raw third-party text.
  cntools_text_sanitize_into shown "${url}" || shown='the anchor URL'
  cntools_ui_confirm "Download and verify published metadata from ${shown}?" false || status=$?
  ((status != 130)) || return 130
  ((status == 0)) || return 0
  cntools_public_metadata_verify "$@"
}

# Hash for an anchor URL the user publishes (DRep metadata, vote rationale).
# Keeps the URL across failed attempts. Quick tries the download first when
# online, falling back to asking. Returns 1 on Cancel.
# Usage: OUTPUT URL NOUN LABEL FILE_HASHER [DOWNLOAD_LIMIT] [FILE_NOTE]
cntools_public_metadata_anchor_hash_into() {
  local pm_output="$1" pm_url="$2" pm_noun="$3" pm_label="$4" pm_hasher="$5" pm_limit="${6:-262144}" pm_note="${7:-}"
  local pm_method='' pm_hash='' pm_file='' pm_status=0 pm_auto=N
  local -a pm_methods=('Hash local JSON file' 'Enter known hash')
  [[ "${pm_output}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] && declare -F "${pm_hasher}" >/dev/null || return 2
  if [[ "${CNTOOLS_MODE:-offline}" != offline ]]; then
    pm_methods=('Download published JSON' "${pm_methods[@]}")
    ! cntools_flow_quick || pm_auto=Y
  fi
  while true; do
    if [[ "${pm_auto}" == Y ]]; then
      pm_auto=N pm_method='Download published JSON'
      cntools_wallet_log CHOICE "${pm_noun} hash method default=download flow=quick"
    else
      cntools_ui_choose pm_method "${pm_label} hash" "${pm_methods[@]}" Cancel || return $?
      cntools_wallet_log CHOICE "${pm_noun} hash method=${pm_method}"
    fi
    pm_status=0
    case "${pm_method}" in
      Cancel) return 1 ;;
      'Download published JSON')
        [[ "${pm_url}" != ipfs://* ]] || cntools_ui_render_status info "IPFS content is fetched through $(cntools_ipfs_gateways_hosts) (Settings → IPFS Gateways)."
        if ! cntools_ui_spin_function "Downloading and hashing published ${pm_noun}…" cntools_public_metadata_fetch "${pm_url}" '' "${pm_limit}"; then
          cntools_ui_render_status warn "${CNTOOLS_PUBLIC_METADATA_ERROR} Choose another way to hash it."; continue
        fi
        pm_hash="${CNTOOLS_PUBLIC_METADATA_HASH}"
        # Quick uses them at once, so the content table would only flash by.
        if ! cntools_flow_quick; then
          cntools_public_metadata_render "${CNTOOLS_PUBLIC_METADATA_FILE}" N || return 2
          cntools_ui_confirm 'Use these published bytes and hash?' false || pm_status=$?
          ((pm_status == 0)) || { ((pm_status == 130)) && return 130; continue; }
        fi
        ;;
      'Hash local JSON file')
        cntools_ui_pick_path pm_file "${pm_label} JSON file" 'Choose the exact published JSON bytes; the file is not uploaded.' || pm_status=$?
        ((pm_status == 0)) || { ((pm_status == 1)) && continue; return "${pm_status}"; }
        # The hasher's own reason only: never a stale error, and none left behind.
        CNTOOLS_TRANSACTION_ERROR=''
        if ! cntools_ui_spin_function "Hashing ${pm_noun}…" "${pm_hasher}" pm_hash "${pm_file}"; then
          cntools_ui_render_status warn "${CNTOOLS_TRANSACTION_ERROR:-Could not hash that ${pm_noun} file.}"
          CNTOOLS_TRANSACTION_ERROR=''; continue
        fi
        # A warning, so the build and review redraws repeat it until answered.
        [[ -z "${pm_note}" ]] || cntools_ui_render_status warn "${pm_note}"
        ;;
      'Enter known hash')
        cntools_ui_input pm_hash "${pm_label} hash" '64 hexadecimal characters (Blake2b-256)' || pm_status=$?
        ((pm_status == 0)) || { ((pm_status == 1)) && continue; return "${pm_status}"; }
        pm_hash="${pm_hash,,}"
        [[ "${pm_hash}" =~ ^[0-9a-f]{64}$ ]] || { cntools_ui_render_status warn 'Enter exactly 64 hexadecimal characters.'; continue; }
        ;;
      *) return 2 ;;
    esac
    printf -v "${pm_output}" '%s' "${pm_hash}"
    return 0
  done
}
