#!/usr/bin/env bash
# CNTools IPFS gateways: Settings → IPFS Gateways keeps an ordered list (the
# built-in one until changed), typed addresses are normalized or refused, and
# ipfs:// metadata is downloaded through each gateway in turn until one gives
# a JSON object with the expected hash. HTTP is stubbed; nothing goes online.
# shellcheck disable=SC2034 # Library state is set here and read by the libraries.
set -o pipefail

if (( BASH_VERSINFO[0] < 5 )); then
  printf 'cntools ipfs gateway tests skipped: Bash 5+ required\n'
  exit 0
fi
command -v jq >/dev/null 2>&1 || { printf 'cntools ipfs gateway tests skipped: jq is not installed\n'; exit 0; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CNTOOLS_ROOT_SOURCE="${REPO_ROOT}/scripts/common-helper-scripts/cntools"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-cntools-ipfs.XXXXXX")"
trap 'rm -rf "${TEST_ROOT}"' EXIT
# The settings file's path is checked component by component; macOS's
# temporary directory sits behind a symbolic link.
TEST_ROOT="$(cd "${TEST_ROOT}" && pwd -P)"
failures=0
fail() { printf 'FAIL: %s\n' "$*" >&2; failures=$((failures + 1)); }
assert_eq() { [[ "$1" == "$2" ]] || fail "$3: expected '$2', got '$1'"; }

cntools_log() { :; }
CNTOOLS_ROOT="${TEST_ROOT}/cntools"; mkdir -p "${CNTOOLS_ROOT}"
# shellcheck source=/dev/null
for f in core/theme core/settings lib/filesystem lib/public-metadata; do
  . "${CNTOOLS_ROOT_SOURCE}/${f}.sh" || { printf 'FAIL: cannot load %s\n' "${f}" >&2; exit 1; }
done
PINATA=https://gateway.pinata.cloud/ipfs/ FILEBASE=https://ipfs.filebase.io/ipfs/

# ── the list and its settings ────────────────────────────────────────────────
cntools_settings_init
[[ "${CNTOOLS_SETTINGS_FILE}" == "${TEST_ROOT}/cntools/.state/"* ]] || {
  printf 'FAIL: the settings file is not in the test folder: %s\n' "${CNTOOLS_SETTINGS_FILE:-unset}" >&2; exit 1; }
gateways=()
cntools_ipfs_gateways_into gateways
assert_eq "${gateways[*]}" "${PINATA} ${FILEBASE}" "the built-in gateways until changed"
assert_eq "$(cntools_ipfs_gateways_hosts)" "gateway.pinata.cloud, then ipfs.filebase.io" "the hosts named in notices"
assert_eq "$(cntools_settings_json | jq -c 'has("ipfsGateways")')" false "nothing saved until changed"

for case in "https://example.org/ipfs/|https://example.org/ipfs/" "https://Example.ORG|https://example.org/ipfs/" \
            "example.org|https://example.org/ipfs/" "https://example.org/ipfs|https://example.org/ipfs/" \
            "https://example.org:8443/ipfs//|https://example.org:8443/ipfs/" "https://example.org/gw/ipfs/|https://example.org/gw/ipfs/" \
            "https://example.org/ipfs/QmQJM9FmVs1HHeqz4PBEhizicsuXEp3VkdEMjqApG7KsBT|https://example.org/ipfs/" \
            "https://example.org/ipfs/bafkreifjauoqsvxj5sm5i4ubsn23wb3uakx2iqujvbdxq4iqr2533yztum|https://example.org/ipfs/" \
            "http://example.org/ipfs/|" "ftp://example.org/ipfs/|" "https://user@example.org/ipfs/|" \
            "https://example.org/ipfs/?x=1|" "https://example.org/ip fs/|" "https://example.org/ipfs/#top|" "|"; do
  IFS='|' read -r typed expected <<< "${case}"
  normalized=''
  cntools_ipfs_gateway_normalize_into normalized "${typed}" || normalized=''
  assert_eq "${normalized}" "${expected}" "typed '${typed}'"
done

cntools_ipfs_gateways_valid "" || fail "an empty list means the built-in one"
cntools_ipfs_gateways_valid "${PINATA} ${PINATA}" && fail "a repeated gateway is accepted"
cntools_ipfs_gateways_valid "${PINATA}  ${FILEBASE}" && fail "a double space is accepted"
cntools_ipfs_gateways_valid "https://a.test/ipfs/ https://b.test/ipfs/ https://c.test/ipfs/ https://d.test/ipfs/ https://e.test/ipfs/ https://f.test/ipfs/" &&
  fail "six gateways are accepted"
cntools_ipfs_gateways_valid "http://a.test/ipfs/" && fail "plain HTTP is accepted"
cntools_ipfs_gateways_save "http://a.test/ipfs/" && fail "plain HTTP is saved"

cntools_ipfs_gateways_save "${FILEBASE} https://example.org/ipfs/" || fail "save a list of my own"
assert_eq "$(jq -c .ipfsGateways "${CNTOOLS_SETTINGS_FILE}")" "[\"${FILEBASE}\",\"https://example.org/ipfs/\"]" "my list is saved in order"
CNTOOLS_IPFS_GATEWAYS=''
cntools_settings_reload || fail "reload settings"
cntools_ipfs_gateways_into gateways
assert_eq "${gateways[*]}" "${FILEBASE} https://example.org/ipfs/" "my list is loaded"
cntools_ipfs_gateways_save "${PINATA} ${FILEBASE}" || fail "save the built-in list"
assert_eq "$(jq -c 'has("ipfsGateways")' "${CNTOOLS_SETTINGS_FILE}")" false "the built-in list is saved as no list"
assert_eq "${CNTOOLS_IPFS_GATEWAYS}" "" "and is the built-in list again"

for bad in '["http://a.test/ipfs/"]' '["https://a.test/ipfs"]' '["https://a.test/ipfs/","https://a.test/ipfs/"]' '[]' '"https://a.test/ipfs/"' \
           '["https://a.test/ipfs/?x=1"]'; do
  jq --argjson bad "${bad}" '.ipfsGateways = $bad' "${CNTOOLS_SETTINGS_FILE}" > "${TEST_ROOT}/bad.json"
  cp "${TEST_ROOT}/bad.json" "${CNTOOLS_SETTINGS_FILE}"
  cntools_settings_file_valid "${CNTOOLS_SETTINGS_FILE}" && fail "a saved list ${bad} is accepted"
done
jq 'del(.ipfsGateways)' "${CNTOOLS_SETTINGS_FILE}" > "${TEST_ROOT}/good.json" && cp "${TEST_ROOT}/good.json" "${CNTOOLS_SETTINGS_FILE}"
cntools_settings_reload || fail "reload a file without a list"

# Another session saves while this one restores the built-in list: both stay.
cntools_ipfs_gateways_save "https://example.org/ipfs/" || fail "save one gateway"
jq '.coinSelection.strategy = "fewest-inputs"' "${CNTOOLS_SETTINGS_FILE}" > "${TEST_ROOT}/other.json"
cp "${TEST_ROOT}/other.json" "${CNTOOLS_SETTINGS_FILE}"
cntools_ipfs_gateways_save '' || fail "restore the built-in list"
assert_eq "$(jq -c '[has("ipfsGateways"), .coinSelection.strategy]' "${CNTOOLS_SETTINGS_FILE}")" '[false,"fewest-inputs"]' \
  "a restore removes the list and keeps the other session's change"
# And the other way round: a list saved here survives another session's save.
cntools_settings_reload || fail "reload after the merge"
cntools_ipfs_gateways_save "https://example.org/ipfs/" || fail "save one gateway again"
jq '.interaction.defaultTtlSeconds = 600' "${CNTOOLS_SETTINGS_FILE}" > "${TEST_ROOT}/other.json"
cp "${TEST_ROOT}/other.json" "${CNTOOLS_SETTINGS_FILE}"
cntools_ipfs_gateways_save "${FILEBASE} https://example.org/ipfs/" || fail "add a gateway"
assert_eq "$(jq -c '[.ipfsGateways, .interaction.defaultTtlSeconds]' "${CNTOOLS_SETTINGS_FILE}")" \
  "[[\"${FILEBASE}\",\"https://example.org/ipfs/\"],600]" "an added gateway merges with the other session's change"
cntools_ipfs_gateways_save '' || fail "back to the built-in list"

# ── downloads through the gateways ───────────────────────────────────────────
# Stubbed transport: each host answers as ANSWER[host] says. A body file holds
# its hash in .h, which the stub CLI prints as the anchor hash.
CNTOOLS_MODE=light CNTOOLS_TMP_DIR="${TEST_ROOT}/tmp"; mkdir -p "${CNTOOLS_TMP_DIR}"
CNTOOLS_CLI="${TEST_ROOT}/cardano-cli"
# shellcheck disable=SC2016 # The stub's own "$@", expanded when it runs.
printf '#!/usr/bin/env bash\njq -r .h "${@: -1}"\n' > "${CNTOOLS_CLI}"; chmod +x "${CNTOOLS_CLI}"
GOOD="$(printf 'a%.0s' {1..64})" BAD="$(printf 'b%.0s' {1..64})"
CID=bafkreifjauoqsvxj5sm5i4ubsn23wb3uakx2iqujvbdxq4iqr2533yztum
declare -A ANSWER=()
CALLS=()
cntools_wallet_log() { :; }
cntools_wallet_query_temp_file() { printf -v "$1" '%s' "$(mktemp "${CNTOOLS_TMP_DIR}/q.XXXXXX")"; }
cntools_wallet_safe_regular_file() { [[ -f "$1" && ! -L "$1" ]]; }
cntools_wallet_query_run_cli() { local out="$1" err="$2"; shift 2; "$@" > "${out}" 2> "${err}"; }
cntools_wallet_query_log_failure() { :; }
cntools_api_request() {
  local url="$2" file="$3" host=''
  host="${url#https://}"; host="${host%%/*}"
  CALLS+=("${url}")
  case "${ANSWER[${host}]:-down}" in
    good) printf '{"h":"%s"}' "${GOOD}" > "${file}"; CNTOOLS_HTTP_LAST_STATUS=200 ;;
    other) printf '{"h":"%s"}' "${BAD}" > "${file}"; CNTOOLS_HTTP_LAST_STATUS=200 ;;
    html) printf '<html>gone</html>' > "${file}"; CNTOOLS_HTTP_LAST_STATUS=200 ;;
    429) CNTOOLS_HTTP_LAST_STATUS=429; return 22 ;;
    *) CNTOOLS_HTTP_LAST_STATUS=curl:28; return 28 ;;
  esac
}
fetch() { local status=0; CALLS=(); cntools_public_metadata_fetch "$@" || status=$?; printf '%s' "${status}"; }

ANSWER=([gateway.pinata.cloud]=429 [ipfs.filebase.io]=good)
assert_eq "$(fetch "ipfs://${CID}" "${GOOD}"; printf ' %s' "${CALLS[@]}")" "0 ${PINATA}${CID} ${FILEBASE}${CID}" \
  "a refusing first gateway falls through to the next"
fetch "ipfs://${CID}" "${GOOD}" >/dev/null
assert_eq "$(jq -r .h "${CNTOOLS_PUBLIC_METADATA_FILE}")" "${GOOD}" "the second gateway's bytes are used"
ANSWER=([gateway.pinata.cloud]=good [ipfs.filebase.io]=good)
assert_eq "$(fetch "ipfs://ipfs/${CID}" "${GOOD}"; printf ' %s' "${CALLS[@]}")" "0 ${PINATA}${CID}" \
  "ipfs://ipfs/<CID> works and stops at the first gateway that answers"
ANSWER=([gateway.pinata.cloud]=html [ipfs.filebase.io]=good)
assert_eq "$(fetch "ipfs://${CID}" "${GOOD}")" 0 "a page that is not JSON falls through"
ANSWER=([gateway.pinata.cloud]=other [ipfs.filebase.io]=good)
assert_eq "$(fetch "ipfs://${CID}" "${GOOD}")" 0 "wrong bytes from one gateway fall through to matching ones"
ANSWER=([gateway.pinata.cloud]=other [ipfs.filebase.io]=other)
fetch "ipfs://${CID}" "${GOOD}" >/dev/null
assert_eq "$(fetch "ipfs://${CID}" "${GOOD}")" 3 "bytes that never match are a mismatch"
assert_eq "${CNTOOLS_PUBLIC_METADATA_ERROR}" "The published bytes do not match the on-chain metadata hash. Content was not displayed." \
  "the mismatch is reported"
ANSWER=([gateway.pinata.cloud]=429 [ipfs.filebase.io]=down)
fetch "ipfs://${CID}" "${GOOD}" >/dev/null
assert_eq "$(fetch "ipfs://${CID}" "${GOOD}")" 1 "no gateway answers"
assert_eq "${CNTOOLS_PUBLIC_METADATA_ERROR}" "No IPFS gateway returned the metadata. Check Settings → IPFS Gateways and the API/command log." \
  "the failure names the setting"
ANSWER=([gateway.pinata.cloud]=429 [ipfs.filebase.io]=good)
assert_eq "$(fetch "ipfs://${CID}" '')" 0 "a download without an expected hash also falls through"
ANSWER=([example.org]=good)
assert_eq "$(fetch "https://example.org/meta.json" "${GOOD}"; printf ' %s' "${CALLS[@]}")" "0 https://example.org/meta.json" \
  "an HTTPS anchor is downloaded once, from its own host"
assert_eq "$(fetch "ipfs://../../etc/passwd" "${GOOD}"; printf ' %s' "${#CALLS[@]}")" "1 0" "a malformed IPFS link is not requested"
cntools_ipfs_gateways_save "https://example.org/ipfs/ ${FILEBASE}" || fail "save my own order"
ANSWER=([example.org]=good [ipfs.filebase.io]=good)
assert_eq "$(fetch "ipfs://${CID}" "${GOOD}"; printf ' %s' "${CALLS[@]}")" "0 https://example.org/ipfs/${CID}" "my own order is used"
cntools_ipfs_gateways_save '' || fail "back to the built-in list"

# ── the gateway test in Settings → IPFS Gateways ─────────────────────────────
# shellcheck source=/dev/null
. "${CNTOOLS_ROOT_SOURCE}/modules/root/settings/ipfs-gateways/action.sh" || { printf 'FAIL: cannot load the action\n' >&2; exit 1; }
for case in "good|0|Answers" "429|1|Refused: HTTP 429 (rate limited or closed to programs)" \
            "down|1|No answer within 10 seconds"; do
  IFS='|' read -r reply expected result <<< "${case}"
  ANSWER=([test.example]="${reply}")
  status=0; cntools_ipfs_action_test_one https://test.example/ipfs/ || status=$?
  assert_eq "${status}|${CNTOOLS_IPFS_TEST_RESULTS[https://test.example/ipfs/]}" "${expected}|${result}" "a gateway that is ${reply}"
done
assert_eq "${CALLS[-1]}" "https://test.example/ipfs/bafkqaaa" "the test asks for the empty identity CID"

if (( failures > 0 )); then
  printf 'cntools ipfs gateway tests: %d failure(s)\n' "${failures}" >&2
  exit 1
fi
printf 'cntools ipfs gateway tests passed\n'
