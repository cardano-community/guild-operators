#!/usr/bin/env bash
# CNTools IPFS gateways: Settings → IPFS Gateways keeps an ordered list (the
# built-in one until changed), typed addresses are normalized or refused, and
# ipfs:// metadata is downloaded through each gateway in turn until one gives
# a JSON object with the expected hash. Verified documents are cached by that
# hash, and proposal titles and metadata come from the anchors, not from
# Koios. HTTP is stubbed; nothing goes online.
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
            "https://example.org/ipfs/?x=1|" "https://example.org/ip fs/|" "https://example.org/ipfs/#top|" "https://exämple.org/ipfs/|" \
            "https://example.org/ïpfs/|" "|"; do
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
  local url="$2" file="$3" host='' answer=''
  host="${url#https://}"; host="${host%%/*}"
  CALLS+=("${url}")
  case "${ANSWER[${host}]:-down}" in
    good) printf '{"h":"%s"}' "${GOOD}" > "${file}"; CNTOOLS_HTTP_LAST_STATUS=200 ;;
    titled:*) answer="${ANSWER[${host}]#titled:}"
      printf '{"h":"%s","body":{"title":"Proposal %s"}}' "${answer}" "${answer:0:4}" > "${file}"; CNTOOLS_HTTP_LAST_STATUS=200 ;;
    list) printf '[1]' > "${file}"; CNTOOLS_HTTP_LAST_STATUS=200 ;;
    other) printf '{"h":"%s"}' "${BAD}" > "${file}"; CNTOOLS_HTTP_LAST_STATUS=200 ;;
    html) printf '<html>gone</html>' > "${file}"; CNTOOLS_HTTP_LAST_STATUS=200 ;;
    429) CNTOOLS_HTTP_LAST_STATUS=429; return 22 ;;
    *) CNTOOLS_HTTP_LAST_STATUS=curl:28; return 28 ;;
  esac
}
CACHE="${CNTOOLS_ROOT}/.cache/anchors"
# Each case downloads: nothing comes from the cache.
fetch() { local status=0; CALLS=(); rm -rf "${CACHE}"; cntools_public_metadata_fetch "$@" || status=$?; printf '%s' "${status}"; }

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
for case in "429|example.org answered HTTP 429" "down|example.org did not answer within 10 seconds"; do
  IFS='|' read -r reply reason <<< "${case}"
  ANSWER=([example.org]="${reply}")
  fetch "https://example.org/meta.json" "${GOOD}" >/dev/null
  assert_eq "${CNTOOLS_PUBLIC_METADATA_ERROR}" "Published metadata could not be downloaded: ${reason}. See the API/command log." \
    "an HTTPS anchor whose host is ${reply} says why"
done
ANSWER=([example.org]=html)
fetch "https://example.org/meta.json" "${GOOD}" >/dev/null
assert_eq "${CNTOOLS_PUBLIC_METADATA_ERROR}" "Published metadata could not be used: the download is not a JSON object. See the API/command log." \
  "a page that is not JSON says so"
cntools_ipfs_gateways_save "https://example.org/ipfs/ ${FILEBASE}" || fail "save my own order"
ANSWER=([example.org]=good [ipfs.filebase.io]=good)
assert_eq "$(fetch "ipfs://${CID}" "${GOOD}"; printf ' %s' "${CALLS[@]}")" "0 https://example.org/ipfs/${CID}" "my own order is used"
cntools_ipfs_gateways_save '' || fail "back to the built-in list"

# ── the cache of verified documents ──────────────────────────────────────────
# Prints the status and how many requests were made.
cached_fetch() { local status=0; CALLS=(); cntools_public_metadata_fetch "$@" || status=$?; printf '%s %s' "${status}" "${#CALLS[@]}"; }
rm -rf "${CACHE}"
ANSWER=([gateway.pinata.cloud]=good)
assert_eq "$(cached_fetch "ipfs://${CID}" "${GOOD}")" "0 1" "the first download goes online"
[[ -f "${CACHE}/${GOOD}.json" ]] || fail "a verified document is cached by its hash"
[[ -n "$(find "${CACHE}" -maxdepth 0 -perm 700)" && -n "$(find "${CACHE}/${GOOD}.json" -perm 600)" ]] ||
  fail "the cache is private"
ANSWER=()
assert_eq "$(cached_fetch "ipfs://${CID}" "${GOOD}")" "0 0" "a cached document needs no gateway"
cntools_public_metadata_fetch "ipfs://${CID}" "${GOOD}" || fail "read the cached document"
assert_eq "${CNTOOLS_PUBLIC_METADATA_FILE}|${CNTOOLS_PUBLIC_METADATA_HASH}" "${CACHE}/${GOOD}.json|${GOOD}" "the cached document is used"
assert_eq "$(cached_fetch "https://example.org/meta.json" "${GOOD^^}")" "0 0" "the hash names the document, whatever its link"
assert_eq "$(cached_fetch "ipfs://../../etc/passwd" "${GOOD}")" "1 0" "a malformed link fails even with a cached hash"
rm -rf "${CACHE}"
ANSWER=([gateway.pinata.cloud]=good)
assert_eq "$(cached_fetch "ipfs://${CID}" '')" "0 1" "a download without an expected hash"
[[ ! -e "${CACHE}" || -z "$(ls -A "${CACHE}")" ]] || fail "a document without an expected hash is not cached"
ANSWER=([gateway.pinata.cloud]=other [ipfs.filebase.io]=other)
assert_eq "$(cached_fetch "ipfs://${CID}" "${GOOD}")" "3 2" "bytes that do not match"
[[ -z "$(ls -A "${CACHE}" 2>/dev/null)" ]] || fail "bytes that do not match are not cached"
printf '[1]' > "${CACHE}/${GOOD}.json"; chmod 600 "${CACHE}/${GOOD}.json"
ANSWER=([gateway.pinata.cloud]=good)
assert_eq "$(cached_fetch "ipfs://${CID}" "${GOOD}")" "0 1" "a cached file that is not a JSON object is downloaded again"
assert_eq "$(jq -r .h "${CACHE}/${GOOD}.json")" "${GOOD}" "and replaced"
OLD="$(printf 'c%.0s' {1..64})" RECENT="$(printf 'd%.0s' {1..64})"
printf '{}' > "${CACHE}/${OLD}.json"; touch -t 202001010000 "${CACHE}/${OLD}.json"
printf '{}' > "${CACHE}/${RECENT}.json"
rm -f "${CACHE}/${GOOD}.json"
cached_fetch "ipfs://${CID}" "${GOOD}" >/dev/null
[[ ! -e "${CACHE}/${OLD}.json" && -e "${CACHE}/${RECENT}.json" ]] || fail "a document unused for 90 days goes at the next write"

# ── proposal titles and metadata from their anchors ──────────────────────────
# shellcheck source=/dev/null
. "${CNTOOLS_ROOT_SOURCE}/lib/governance-proposal.sh" || { printf 'FAIL: cannot load the proposal library\n' >&2; exit 1; }
cntools_transaction_log() { :; }
cntools_transaction_set_error() { CNTOOLS_TRANSACTION_ERROR="$1"; }
cntools_proposal_id_into() { printf -v "$1" 'gov_action_test%s' "$3"; }
H1="$(printf '1%.0s' {1..64})" H2="$(printf '2%.0s' {1..64})" H3="$(printf '3%.0s' {1..64})"
TX="$(printf 'e%.0s' {1..64})"
[[ "${CNTOOLS_PROPOSAL_KOIOS_SELECT}" == select=* && "${CNTOOLS_PROPOSAL_KOIOS_SELECT}" != *meta_json* ]] ||
  fail "Koios is not asked for proposal metadata"
jq -n --arg tx "${TX}" --arg hash "${H3}" --arg cid "${CID}" '[{proposal_id:null, proposal_tx_hash:$tx, proposal_index:0,
  proposal_type:"InfoAction", proposal_description:{tag:"InfoAction"}, deposit:100000000000, return_address:"stake_test1x",
  proposed_epoch:100, ratified_epoch:null, enacted_epoch:null, dropped_epoch:null, expired_epoch:null, expiration:110,
  meta_url:("ipfs://" + $cid), meta_hash:$hash, meta_json:{body:{title:"Indexed title"}}}]' > "${TEST_ROOT}/koios.json"
cntools_proposals_parse "${TEST_ROOT}/koios.json" koios 105 || fail "parse a Koios catalog: ${CNTOOLS_TRANSACTION_ERROR:-}"
assert_eq "$(jq -c '.[0] | [.title, .metadata, .anchor.url]' <<< "${CNTOOLS_PROPOSALS}")" "[null,null,\"ipfs://${CID}\"]" \
  "an indexed title from Koios is not used"

rm -rf "${CACHE}"
proposals() {
  jq -n --arg h1 "${H1}" --arg h2 "${H2}" --arg h3 "${H3}" --arg cid "${CID}" '[
    {id:"a", anchor:{url:"https://p1.example/a.json", dataHash:$h1}},
    {id:"b", anchor:{url:"https://p2.example/b.json", dataHash:$h2}},
    {id:"c", anchor:{url:("ipfs://" + $cid), dataHash:$h3}},
    {id:"d", anchor:{url:"ftp://p1.example/a.json", dataHash:$h1}},
    {id:"e", anchor:null}]'
}
ANSWER=([p1.example]="titled:${H1}" [p2.example]="titled:${BAD}" [gateway.pinata.cloud]=429 [ipfs.filebase.io]="titled:${H3}")
CNTOOLS_PROPOSALS="$(proposals)" CALLS=()
cntools_proposals_metadata_collect
assert_eq "$(jq -c 'map(.metadataStatus)' <<< "${CNTOOLS_PROPOSALS}")" '["verified","mismatch","verified","unavailable","unavailable"]' \
  "each proposal's metadata is downloaded and checked"
assert_eq "$(jq -c 'map(.title)' <<< "${CNTOOLS_PROPOSALS}")" '["Proposal 1111",null,"Proposal 3333",null,null]' \
  "titles come from the verified documents"
assert_eq "$(jq -r '.[0].metadata.body.title' <<< "${CNTOOLS_PROPOSALS}")" "Proposal 1111" "the document is kept for the details"
assert_eq "$(jq -r '.[1].metadataError' <<< "${CNTOOLS_PROPOSALS}")" \
  "The published bytes do not match the on-chain metadata hash. Content was not displayed." "a mismatch is explained"
assert_eq "${CALLS[*]}" "https://p1.example/a.json https://p2.example/b.json ${PINATA}${CID} ${FILEBASE}${CID}" \
  "an unusable link and no anchor make no requests"
ANSWER=()
CNTOOLS_PROPOSALS="$(proposals)"
cntools_proposals_metadata_collect
assert_eq "$(jq -c '[map(.metadataStatus), .[2].title]' <<< "${CNTOOLS_PROPOSALS}")" \
  '[["verified","failed","verified","unavailable","unavailable"],"Proposal 3333"]' "a later catalog reuses verified documents offline"
CNTOOLS_PROPOSAL_METADATA_SECONDS=0
rm -f "${CACHE}/${H3}.json"
CNTOOLS_PROPOSALS="$(proposals)" CALLS=()
cntools_proposals_metadata_collect
assert_eq "$(jq -c 'map(.metadataStatus)' <<< "${CNTOOLS_PROPOSALS}")" '["verified","pending","pending","unavailable","unavailable"]' \
  "past the time limit only cached documents are used"
assert_eq "${#CALLS[@]}" 0 "and nothing is requested"
assert_eq "$(jq -r '.[2].metadataError' <<< "${CNTOOLS_PROPOSALS}")" \
  "Not downloaded yet: the list took too long. It is tried again when the proposal is opened." "a waiting proposal says why"
CNTOOLS_PROPOSAL_METADATA_SECONDS=20
ANSWER=([gateway.pinata.cloud]="titled:${H3}")
index=''
cntools_proposal_index_into index c || fail "find a proposal by its ID"
cntools_proposal_metadata_load "${index}" || fail "load one proposal's metadata when it is opened"
assert_eq "$(jq -c '.[2] | [.metadataStatus, .title, .metadataError]' <<< "${CNTOOLS_PROPOSALS}")" '["verified","Proposal 3333",null]' \
  "an opened proposal gets its metadata"
CNTOOLS_MODE=offline
cntools_proposal_metadata_load 0 && fail "metadata is downloaded in offline mode"
assert_eq "$(jq -r '.[0].metadataError' <<< "${CNTOOLS_PROPOSALS}")" "Metadata is not downloaded in offline mode." "offline mode says why"
CNTOOLS_MODE=light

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
