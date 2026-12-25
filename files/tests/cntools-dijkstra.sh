#!/usr/bin/env bash
# CNTools with cardano-cli 11.9 and the Dijkstra era: only 11.9's certificate
# field names, pool-state layout and BLS key files are accepted, the
# per-transaction era, the review guard against Dijkstra-only fields, the
# minimum pool margin and the pool's BLS key in a registration. Functions are
# loaded from the libraries; no CLI or node is needed.
set -o pipefail

if (( BASH_VERSINFO[0] < 5 )); then
  printf 'cntools dijkstra tests skipped: Bash 5+ required\n'
  exit 0
fi
command -v jq >/dev/null 2>&1 || { printf 'cntools dijkstra tests skipped: jq is not installed\n'; exit 0; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="${REPO_ROOT}/scripts/common-helper-scripts/cntools/lib"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-cntools-dijkstra.XXXXXX")"
trap 'rm -rf "${TEST_ROOT}"' EXIT
failures=0
fail() { printf 'FAIL: %s\n' "$*" >&2; failures=$((failures + 1)); }
assert_eq() { [[ "$1" == "$2" ]] || fail "$3: expected '$2', got '$1'"; }

cntools_log() { :; }
# shellcheck source=/dev/null
for library in number bech32 transaction pool-id pool pool-key pool-query pool-inspect pool-ui pool-parameters pool-registration pool-registration-keys pool-retirement; do
  . "${LIB}/${library}.sh" || { printf 'FAIL: cannot load %s\n' "${library}" >&2; exit 1; }
done
cntools_transaction_log() { :; }
cntools_table_pair() { printf '%s|%s\n' "$1" "$2"; }
cntools_wallet_register_set_error() { CNTOOLS_WALLET_REGISTER_ERROR="$1"; }

# ── margins ──────────────────────────────────────────────────────────────────
for case in "0|0/1" "1|1/1" "0.035|7/200" "0.05|1/20" "7500000/100000000|3/40" "12345678/100000000|6172839/50000000" \
            "100000000/100000000|1/1" "0/100000000|0/1"; do
  assert_eq "$(cntools_pool_margin_rational "${case%%|*}")" "${case#*|}" "margin ${case%%|*} as cardano-cli 11.9 shows it"
done
cntools_pool_margin_rational 2 >/dev/null && fail "a margin above 1 has a fraction"
cntools_pool_margin_meets_minimum 1500000/100000000 0.015 || fail "1.5 % meets a 1.5 % minimum"
cntools_pool_margin_meets_minimum 1499999/100000000 0.015 && fail "1.499999 % meets a 1.5 % minimum"
cntools_pool_margin_meets_minimum 0.02 0.015 || fail "a decimal margin above the minimum"
cntools_pool_margin_meets_minimum 0 0 || fail "no minimum below protocol 12"

# ── BLS key files ────────────────────────────────────────────────────────────
cntools_pool_public_file_safe() { [[ -f "$1" && ! -L "$1" ]]; }
SKEY_CBOR="5820$(printf 'ab%.0s' {1..32})" VKEY_CBOR="58c0$(printf 'cd%.0s' {1..192})"
MINIMAL=bls12-381-BLS-Signature-Minimal-Signature-Size OLD=bls12-381-BLS-Signature-Mininimal-Signature-Size
for case in "BlsSigningKey_${MINIMAL}|signing|${SKEY_CBOR}|0" "BlsVerificationKey_${MINIMAL}|verification|${VKEY_CBOR}|0" \
            "BlsSigningKey_${OLD}|signing|${SKEY_CBOR}|1" "BlsVerificationKey_${OLD}|verification|5860$(printf 'cd%.0s' {1..96})|1" \
            "BlsVerificationKey_${MINIMAL}|verification|5860$(printf 'cd%.0s' {1..96})|1"; do
  IFS='|' read -r type kind cbor expected <<< "${case}"
  jq -n --arg type "${type}" --arg cbor "${cbor}" '{type:$type,description:"",cborHex:$cbor}' > "${TEST_ROOT}/bls.key"
  status=0; cntools_pool_key_validate "${TEST_ROOT}/bls.key" bls "${kind}" || status=$?
  assert_eq "${status}" "${expected}" "a ${type} file (0 = accepted)"
done

# ── Dijkstra-only fields ─────────────────────────────────────────────────────
for case in '{"era":"Conway","fee":"1 Lovelace"}|' \
            '{"direct deposits":null,"sub-transactions":null,"account balance intervals":null,"starting account balance intervals":null}|' \
            '{"direct deposits":{"stake_test1x":5},"sub-transactions":null}|direct deposits' \
            '{"direct deposits":null,"sub-transactions":[{"inputs":[]}],"account balance intervals":{"a":1}}|sub-transactions, account balance intervals'; do
  cntools_transaction_view_dijkstra_extras_into extras "${case%%|*}" || fail "extras of ${case%%|*}"
  assert_eq "${extras}" "${case#*|}" "Dijkstra-only fields in ${case%%|*}"
done

# ── era of a file and of the network ─────────────────────────────────────────
for case in "Tx DijkstraEra|dijkstra" "TxWitness DijkstraEra|dijkstra" "Unwitnessed Tx DijkstraEra|dijkstra" \
            "Tx ConwayEra|latest" "TxWitness ConwayEra|latest"; do
  printf '{"type":"%s","description":"","cborHex":"00"}\n' "${case%%|*}" > "${TEST_ROOT}/envelope.json"
  cntools_transaction_file_era_into era "${TEST_ROOT}/envelope.json"
  assert_eq "${era}" "${case#*|}" "era of a ${case%%|*} file"
done
printf '{"protocolVersion":{"major":12,"minor":0}}\n' > "${TEST_ROOT}/protocol-12.json"
printf '{"protocolVersion":{"major":10,"minor":2}}\n' > "${TEST_ROOT}/protocol-10.json"
cntools_protocol_major_into major "${TEST_ROOT}/protocol-12.json" && assert_eq "${major}" 12 "protocol major"
cntools_transaction_era_dijkstra_available "${TEST_ROOT}/protocol-12.json" || fail "Dijkstra features at protocol 12"
cntools_transaction_era_dijkstra_available "${TEST_ROOT}/protocol-10.json" && fail "Dijkstra features at protocol 10"
assert_eq "${CNTOOLS_TRANSACTION_ERA}" latest "transactions are Conway-era by default"

# ── pool registration review ─────────────────────────────────────────────────
CNTOOLS_NETWORK=preprod
CNTOOLS_WALLET_REGISTER_OPERATION=pool-register
CNTOOLS_POOL_REG_HEX="$(printf 'a1%.0s' {1..28})"
CNTOOLS_POOL_REG_VRF_HASH="$(printf 'b2%.0s' {1..32})"
CNTOOLS_POOL_REG_PLEDGE=1000000000 CNTOOLS_POOL_REG_COST=170000000 CNTOOLS_POOL_REG_MIN_COST=170000000
CNTOOLS_POOL_REG_MARGIN=2000000/100000000 CNTOOLS_POOL_REG_MIN_MARGIN=0.015
CNTOOLS_POOL_REG_REWARD_HASH="$(printf 'c3%.0s' {1..28})" CNTOOLS_POOL_REG_REWARD_VKEY=/dev/null
CNTOOLS_POOL_REG_OWNERS="[{\"hash\":\"${CNTOOLS_POOL_REG_REWARD_HASH}\",\"vkey\":\"/dev/null\"}]"
CNTOOLS_POOL_REG_RELAYS='[]' CNTOOLS_POOL_REG_METADATA=null CNTOOLS_POOL_EXTRA_EXPECTED='[]'
CNTOOLS_WALLET_REGISTER_INPUTS=("$(printf '0%.0s' {1..64})#0")
CNTOOLS_WALLET_REGISTER_BASE_ADDRESS=addr_test1xyz CNTOOLS_WALLET_REGISTER_EXPIRY=99999 CNTOOLS_WALLET_REGISTER_FEE=200000
BLS_PUBLIC="$(printf 'd4%.0s' {1..192})" BLS_PROOF="$(printf 'e5%.0s' {1..96})"
pool_bech32=''; reward_bech32=''
cntools_bech32_encode_into pool_bech32 "${CNTOOLS_POOL_REG_HEX}" pool
cntools_bech32_encode_into reward_bech32 "e0${CNTOOLS_POOL_REG_REWARD_HASH}" stake_test
assert_eq "$(cntools_pool_parameters_view_json | jq -c '{"pool id", "vrf key hash", margin, "reward account"}')" \
  "{\"pool id\":\"${pool_bech32}\",\"vrf key hash\":\"${CNTOOLS_POOL_REG_VRF_HASH}\",\"margin\":\"1/50\",\"reward account\":\"${reward_bech32}\"}" \
  "pool parameters in the 11.9 names"
# A decoded body built from the expected parameters; $1 = BLS key JSON or null.
pool_view() {
  local params=''
  params="$(cntools_pool_parameters_view_json | jq -c --argjson bls "$1" 'if $bls == null then . else . + {"bls key": $bls} end')"
  jq -cn --argjson params "${params}" --arg input "${CNTOOLS_WALLET_REGISTER_INPUTS[0]}" --arg address "${CNTOOLS_WALLET_REGISTER_BASE_ADDRESS}" '
    {certificates:[{"Pool registration":{"pool params":$params}}], inputs:[$input], fee:"200000 Lovelace",
     "validity range":{"upper bound":99999,"lower bound":null}, outputs:[{address:$address,datum:null,"reference script":null}],
     withdrawals:null, mint:null, metadata:null, "collateral inputs":[], "reference inputs":[], voters:{},
     "governance actions":[], treasuryDonation:0, currentTreasuryValue:null}'
}
cntools_transaction_view_into() { local -n _view="$1"; _view="${FIXTURE_VIEW}"; }
bls="{\"blsPubKey\":\"${BLS_PUBLIC}\",\"blsPossessionProof\":\"${BLS_PROOF}\"}"
CNTOOLS_POOL_REG_BLS_EXPECTED=null
FIXTURE_VIEW="$(pool_view null)"
cntools_pool_registration_validate_body body || fail "a Conway-era registration without a BLS key"
FIXTURE_VIEW="$(pool_view "${bls}")"
cntools_pool_registration_validate_body body && fail "a BLS key CNTools did not put there"
CNTOOLS_POOL_REG_BLS_EXPECTED="{\"blsPubKey\":\"${BLS_PUBLIC}\"}"
cntools_pool_registration_validate_body body || fail "a Dijkstra-era registration with the pool's BLS key"
FIXTURE_VIEW="$(pool_view "{\"blsPubKey\":\"$(printf 'f6%.0s' {1..192})\",\"blsPossessionProof\":\"${BLS_PROOF}\"}")"
cntools_pool_registration_validate_body body && fail "another BLS key"
FIXTURE_VIEW="$(pool_view "{\"blsPubKey\":\"${BLS_PUBLIC}\",\"blsPossessionProof\":\"$(printf 'e5%.0s' {1..48})\"}")"
cntools_pool_registration_validate_body body && fail "a proof of possession in the format of cardano-cli 11.8"
FIXTURE_VIEW="$(pool_view null)"
cntools_pool_registration_validate_body body && fail "a registration that drops the BLS key"
CNTOOLS_POOL_REG_BLS_EXPECTED=null
FIXTURE_VIEW="$(pool_view null | jq -c '.certificates[0]["Pool registration"]["pool params"].pledge = 1')"
cntools_pool_registration_validate_body body && fail "another pledge"
FIXTURE_VIEW="$(pool_view null | jq -c '.certificates[0]["Pool registration"]["pool params"].margin = "1/49"')"
cntools_pool_registration_validate_body body && fail "another margin"
# The same registration as cardano-cli 11.6 and earlier decoded it.
FIXTURE_VIEW="$(pool_view null | jq -c --argjson old "$(cntools_pool_parameters_json)" '.certificates[0]["Pool registration"]["pool params"] = ($old + {blsKey: null})')"
cntools_pool_registration_validate_body body && fail "pool parameters in the field names of cardano-cli 11.6"

# ── pool-state of cardano-cli 11.9 ───────────────────────────────────────────
POOL_ID="${pool_bech32}" ACCOUNT="${CNTOOLS_POOL_REG_REWARD_HASH}" NEXT_ACCOUNT="$(printf 'c4%.0s' {1..28})"
CNTOOLS_POOL_IDS=("${POOL_ID}") CNTOOLS_POOL_HEX_IDS=("${CNTOOLS_POOL_REG_HEX}") CNTOOLS_POOL_REG_INDEX=0
# $1 = registered BLS key, $2 = BLS key of the pending parameters ("-" = no
# pending parameters), $3 = retirement epoch or null.
pool_state() {
  jq -n --arg pool "${CNTOOLS_POOL_REG_HEX}" --arg account "${ACCOUNT}" --arg next "${NEXT_ACCOUNT}" --arg vrf "${CNTOOLS_POOL_REG_VRF_HASH}" \
    --arg bls "$1" --arg pending "$2" --argjson retiring "$3" '
    {($pool): {accountId:{keyHash:$account}, blsKey:(if $bls == "" then null else {key:$bls,registeredIn:5} end), cost:340000000,
      delegators:null, deposit:500000000, margin:0.050, metadata:{hash:"7b7d",url:"https://example.com/p.json"}, numDelegators:3,
      owners:[$account], pledge:1000000, relays:[{"single host name":{dnsName:"relay.example.com",port:3002}}], retiring:$retiring, vrf:$vrf,
      futureStakePoolParams:(if $pending == "-" then null else {accountAddress:{credential:{keyHash:$next},network:"Testnet"},
        blsKey:(if $pending == "" then null else {blsPossessionProof:"00",blsPubKey:$pending} end), cost:341000000, margin:0.050, metadata:null,
        owners:[$account], pledge:2000000, poolId:$pool, relays:[], vrf:$vrf} end)}}' > "${TEST_ROOT}/pool-state.json"
}
read_state() {
  CNTOOLS_POOL_CURRENT=() CNTOOLS_POOL_FUTURE=() CNTOOLS_POOL_RETIREMENT=() CNTOOLS_POOL_CHAIN_STATUS=() CNTOOLS_POOL_CHAIN_SOURCE=()
  cntools_pool_inspect_local_parse 0 "${TEST_ROOT}/pool-state.json" && cntools_pool_registration_state_into CNTOOLS_POOL_REG_STATE
}
OTHER_KEY="$(printf 'f6%.0s' {1..192})"
CNTOOLS_WALLET_REGISTER_OPERATION=pool-modify
pool_state "${BLS_PUBLIC}" - null
read_state || fail "a registered pool: ${CNTOOLS_WALLET_REGISTER_ERROR}"
assert_eq "$(jq -c '[.current.pledgeLovelace,.current.costLovelace,.current.margin,.current.reward,.current.metadata.url,.current.blsKey[0:4],.pending]' <<< "${CNTOOLS_POOL_REG_STATE}")" \
  "[\"1000000\",\"340000000\",\"0.05\",\"${ACCOUNT}\",\"https://example.com/p.json\",\"d4d4\",{}]" "the parameters in force"
assert_eq "$(cntools_pool_registration_bls_registered)" "${BLS_PUBLIC}" "the registered BLS key"
cntools_pool_parse_local "${TEST_ROOT}/pool-state.json" "${POOL_ID}" "${CNTOOLS_POOL_REG_HEX}" || fail "the status of a registered pool"
assert_eq "${CNTOOLS_POOL_STATUS}:${CNTOOLS_POOL_RETIRING}" "registered:" "a registered pool"
out="$(cntools_pool_settings_rows "${CNTOOLS_POOL_CURRENT[0]}" local)"
[[ "${out}" == *"BLS key"*"d4d4d4d4d4d4d4d4…"* && "${out}" == *"Pool deposit"* ]] || fail "Pool Show does not list the BLS key: ${out}"
pool_state "" "${OTHER_KEY}" 300
read_state || fail "a pool with a pending update"
assert_eq "$(cntools_pool_registration_bls_registered)" "${OTHER_KEY}" "a pending BLS key counts as registered"
assert_eq "$(cntools_pool_registration_chain_settings | jq -c '[.pledgeLovelace,.costLovelace,.reward,.metadata]')" \
  "[\"2000000\",\"341000000\",\"${NEXT_ACCOUNT}\",null]" "Modify starts from the pending parameters"
cntools_pool_parse_local "${TEST_ROOT}/pool-state.json" "${POOL_ID}" "${CNTOOLS_POOL_REG_HEX}"
assert_eq "${CNTOOLS_POOL_STATUS}:${CNTOOLS_POOL_RETIRING}" "retiring:300" "a retiring pool"
pool_state "${BLS_PUBLIC}" "" null
read_state && assert_eq "$(cntools_pool_registration_bls_registered)" "" "a pending update that removes the BLS key"
# cardano-cli 11.8 nests the same values and prints the BLS key compressed.
SHORT_KEY="$(printf 'd4%.0s' {1..96})"
for pending in - "" "${OTHER_KEY:0:192}"; do
  pool_state "${SHORT_KEY}" "${pending}" 300
  # 11.9 repeats no deposit in the pending parameters, 11.8 does.
  jq 'def old($account; $key): {spsPledge:.pledge,spsCost:.cost,spsMargin:.margin,spsVrf:.vrf,spsOwners:.owners,spsRelays:.relays,spsMetadata:.metadata,
        spsDeposit:500000000,spsDelegators:[],spsAccountId:$account,spsBlsKey:(if $key == null then null else {bksKey:{blsPubKey:$key,blsPossessionProof:"00"}} end)};
    .[] |= {poolParams:old(.accountId; .blsKey.key), futurePoolParams:(.futureStakePoolParams | if . == null then null else old(.accountAddress.credential; .blsKey.blsPubKey) end), retiring}' \
    "${TEST_ROOT}/pool-state.json" > "${TEST_ROOT}/pool-state-11.8.json"
  read_state || fail "the 11.9 layout, pending '${pending:0:8}'"
  expected="${CNTOOLS_POOL_CURRENT[0]}|${CNTOOLS_POOL_FUTURE[0]}|${CNTOOLS_POOL_RETIREMENT[0]}|${CNTOOLS_POOL_CHAIN_STATUS[0]}|${CNTOOLS_POOL_REG_STATE}"
  cp "${TEST_ROOT}/pool-state-11.8.json" "${TEST_ROOT}/pool-state.json"
  read_state || fail "the 11.8 layout, pending '${pending:0:8}'"
  assert_eq "${CNTOOLS_POOL_CURRENT[0]}|${CNTOOLS_POOL_FUTURE[0]}|${CNTOOLS_POOL_RETIREMENT[0]}|${CNTOOLS_POOL_CHAIN_STATUS[0]}|${CNTOOLS_POOL_REG_STATE}" \
    "${expected}" "both layouts give the same pool, pending '${pending:0:8}'"
  cntools_pool_parse_local "${TEST_ROOT}/pool-state-11.8.json" "${POOL_ID}" "${CNTOOLS_POOL_REG_HEX}" || fail "a pool status in the 11.8 layout"
  assert_eq "${CNTOOLS_POOL_STATUS}:${CNTOOLS_POOL_RETIRING}" "retiring:300" "a retiring pool in the 11.8 layout"
done
# A layout CNTools doesn't know is refused, not read as empty.
jq '.[] |= {poolParams}' "${TEST_ROOT}/pool-state-11.8.json" > "${TEST_ROOT}/pool-state-unknown.json"
cntools_pool_inspect_local_parse 0 "${TEST_ROOT}/pool-state-unknown.json" && fail "pool details in an unknown layout"
cntools_pool_parse_local "${TEST_ROOT}/pool-state-unknown.json" "${POOL_ID}" "${CNTOOLS_POOL_REG_HEX}" 2>/dev/null && fail "a pool status in an unknown layout"
# Koios names the key bls_key; a Koios without the column reports none.
CNTOOLS_POOL_CHAIN_SOURCE=('Koios API') CNTOOLS_POOL_CHAIN_STATUS=(Registered)
CNTOOLS_POOL_CURRENT=("$(jq -cn --arg reward "${reward_bech32}" --arg vrf "${CNTOOLS_POOL_REG_VRF_HASH}" --arg bls "${BLS_PUBLIC}" \
  '{reward_addr:$reward,owners:[$reward],pledge:"1",fixed_cost:"1",margin:0,vrf_key_hash:$vrf,relays:[],meta_url:null,meta_hash:null,retiring_epoch:null,bls_key:$bls}')")
cntools_wallet_reward_credential_into() { printf -v "$1" '%s' "${CNTOOLS_POOL_REG_REWARD_HASH}"; }
cntools_pool_registration_state_into CNTOOLS_POOL_REG_STATE && assert_eq "$(cntools_pool_registration_bls_registered)" "${BLS_PUBLIC}" "the BLS key from Koios"

# ── the BLS key of a registration ────────────────────────────────────────────
mkdir -p "${TEST_ROOT}/pool"
CNTOOLS_POOL_DIRECTORIES=("${TEST_ROOT}/pool") CNTOOLS_POOL_REG_ID=pool1test
CNTOOLS_WALLET_REGISTER_PROTOCOL_FILE="${TEST_ROOT}/protocol-12.json"
bls_file() { jq -n --arg type "$1" --arg cbor "$2" '{type:$type,description:"",cborHex:$cbor}' > "$3"; }
cntools_pool_registration_bls_generate() {
  bls_file "BlsSigningKey_${MINIMAL}" "${SKEY_CBOR}" "$1/bls.skey"; bls_file "BlsVerificationKey_${MINIMAL}" "58c0${BLS_PUBLIC}" "$1/bls.vkey"
}
# Modify: Done refuses a registration without changes, so a BLS key the pool
# doesn't have yet must count as one, before and after the build.
cntools_pool_registration_settings_canonical() { printf '%s' "$1"; }
cntools_pool_registration_current_settings() { printf '{"pledge":%s}' "${CURRENT_PLEDGE:-1}"; }
CNTOOLS_POOL_REG_BASELINE='{"pledge":1}'
# $1 = state, $2 = expected era, $3 = start of the review text, $4 = name,
# $5 = expected changes
era_case() {
  CNTOOLS_POOL_REG_STATE="$1" CNTOOLS_POOL_REG_BLS_NOTE=''
  cntools_pool_registration_bls_preview_into preview role
  cntools_pool_registration_changes_into changes; assert_eq "${changes}" "${5:-}" "$4: changes before the build"
  cntools_pool_registration_era_select || { fail "$4: ${CNTOOLS_WALLET_REGISTER_ERROR}"; return; }
  assert_eq "${CNTOOLS_TRANSACTION_ERA}" "$2" "$4: era"
  cntools_pool_registration_changes_into changes; assert_eq "${changes}" "${5:-}" "$4: changes after the build"
  [[ "${CNTOOLS_POOL_REG_BLS_NOTE}" == "$3"* && "${preview}" == "$3"* ]] || fail "$4: preview '${preview}', review '${CNTOOLS_POOL_REG_BLS_NOTE}'"
}
cntools_pool_registration_hardware_signer() { return 1; }
for network in preview musashi; do
  CNTOOLS_NETWORK="${network}" CNTOOLS_WALLET_REGISTER_OPERATION=pool-register; rm -f "${TEST_ROOT}"/pool/bls.*
  era_case '{"registered":false}' dijkstra "New · created in bls.skey" "${network}: a new pool gets a BLS key" "BLS key"
  assert_eq "${CNTOOLS_POOL_REG_BLS_SKEY}|${CNTOOLS_POOL_REG_BLS_EXPECTED}" "${TEST_ROOT}/pool/bls.skey|{\"blsPubKey\":\"${BLS_PUBLIC}\"}" "${network}: the key in the certificate"
  CNTOOLS_WALLET_REGISTER_OPERATION=pool-modify
  era_case '{"registered":true,"current":{"blsKey":null},"pending":{}}' dijkstra "Added · " "${network}: a pool without a BLS key" "BLS key"
  era_case "{\"registered\":true,\"current\":{\"blsKey\":\"${BLS_PUBLIC}\"},\"pending\":{}}" dijkstra "Kept · " "${network}: the same BLS key"
  era_case "{\"registered\":true,\"current\":{\"blsKey\":\"${OTHER_KEY}\"},\"pending\":{}}" dijkstra "Replaces the registered key · " "${network}: another BLS key" "BLS key"
done
CURRENT_PLEDGE=2
era_case '{"registered":true,"current":{"blsKey":null},"pending":{}}' dijkstra "Added · " "another pledge and a BLS key" "Pledge, BLS key"
CURRENT_PLEDGE=1
# With cardano-cli 11.8 a registration stays Conway-era, creates no key, and is
# refused when it would remove one.
rm -f "${TEST_ROOT}"/pool/bls.*
for CNTOOLS_NETWORK in preprod dijkstra; do
  CNTOOLS_WALLET_REGISTER_OPERATION=pool-register
  era_case '{"registered":false}' latest "None · CNTools registers BLS keys with cardano-cli 11.9 only" "${CNTOOLS_NETWORK}: a new pool"
  CNTOOLS_WALLET_REGISTER_OPERATION=pool-modify
  era_case '{"registered":true,"current":{"blsKey":null},"pending":{}}' latest "None · " "${CNTOOLS_NETWORK}: a pool without a BLS key"
  [[ -z "$(ls "${TEST_ROOT}/pool")" ]] || fail "${CNTOOLS_NETWORK}: a BLS key was created with cardano-cli 11.8"
  CNTOOLS_POOL_REG_BLS_NOTE='' CNTOOLS_POOL_REG_STATE="{\"registered\":true,\"current\":{\"blsKey\":\"${SHORT_KEY}\"},\"pending\":{}}"
  cntools_pool_registration_bls_preview_into preview role
  assert_eq "${preview%% ·*}:${role}" "Would be removed:warning" "${CNTOOLS_NETWORK}: the preview of a registration that removes the key"
  cntools_pool_registration_era_select && fail "${CNTOOLS_NETWORK}: a modification that would remove the BLS key"
  [[ "${CNTOOLS_WALLET_REGISTER_ERROR}" == *"would remove it. Leave the pool unchanged"* ]] || fail "${CNTOOLS_NETWORK}: the refusal does not explain itself"
done
CNTOOLS_NETWORK=preview
cntools_pool_registration_bls_generate "${TEST_ROOT}/pool"
cntools_pool_registration_hardware_signer() { return 0; }
era_case '{"registered":true,"current":{"blsKey":null},"pending":{}}' latest "None · hardware wallets" "a hardware signer"
CNTOOLS_POOL_REG_STATE="{\"registered\":true,\"current\":{\"blsKey\":\"${BLS_PUBLIC}\"},\"pending\":{}}"
cntools_pool_registration_era_select && fail "a hardware signer's modification that would remove the BLS key"
[[ "${CNTOOLS_WALLET_REGISTER_ERROR}" == *"would remove the key"* ]] || fail "the refusal does not explain itself"
cntools_pool_registration_hardware_signer() { return 1; }
bls_file "BlsSigningKey_${OLD}" "${SKEY_CBOR}" "${TEST_ROOT}/pool/bls.skey"
cntools_pool_registration_era_select && fail "a BLS key made by cardano-cli 11.8"
[[ "${CNTOOLS_WALLET_REGISTER_ERROR}" == *"Move both out of the pool folder"* ]] || fail "the old BLS key files are not explained"
CNTOOLS_WALLET_REGISTER_PROTOCOL_FILE="${TEST_ROOT}/protocol-10.json"
era_case '{"registered":false}' latest "" "below protocol 12"
assert_eq "${CNTOOLS_POOL_REG_BLS_NOTE}${preview}" "" "no BLS row below protocol 12"
CNTOOLS_WALLET_REGISTER_OPERATION=pool-register

CNTOOLS_POOL_REG_MARGIN=1000000/100000000
cntools_pool_parameters_json >/dev/null && fail "a margin below the network minimum builds"
CNTOOLS_POOL_REG_MIN_MARGIN=0
cntools_pool_parameters_json >/dev/null || fail "the same margin below protocol 12"

# ── a node without the pool query ────────────────────────────────────────────
# Dingo answers cardano-cli 11.9's pool query on Musashi only. Koios is asked
# instead when it is set up; without it the check fails.
(
  POOL_HEX="${CNTOOLS_POOL_REG_HEX}" POOL_BECH="${POOL_ID}"
  jq -n --arg id "${POOL_BECH}" --arg hex "${POOL_HEX}" --arg stake "stake_test1uqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq0kxc5e" '[{
    pool_id_bech32:$id,pool_id_hex:$hex,pool_status:"registered",retiring_epoch:null,pledge:"1",fixed_cost:"340000000",
    margin:0.05,vrf_key_hash:("ab"*32),reward_addr:$stake,owners:[$stake],relays:[],meta_url:null,meta_hash:null,meta_json:null}]' > "${TEST_ROOT}/pool-info.json"
  cntools_transaction_temp_file() { printf -v "$1" '%s' "${TEST_ROOT}/temporary-$1"; }
  cntools_transaction_network_arguments_into() { :; }
  cntools_transaction_run_cli() { return 1; }
  cntools_transaction_log_cli_failure() { :; }
  cntools_wallet_reward_credential_into() { printf -v "$1" '%s' "${POOL_HEX}"; }
  cntools_wallet_query_http() { printf 'x' >> "${TEST_ROOT}/koios-asked"; cp "${TEST_ROOT}/pool-info.json" "$3"; }
  CNTOOLS_NETWORK=preprod CNTOOLS_WALLET_REGISTER_BACKEND=local CNTOOLS_WALLET_REGISTER_OPERATION=pool-modify CNTOOLS_POOL_REG_INDEX=0
  CNTOOLS_POOL_IDS=("${POOL_BECH}") CNTOOLS_POOL_HEX_IDS=("${POOL_HEX}") CNTOOLS_POOL_NAMES=(pool)
  CNTOOLS_KOIOS_ENABLED=N CNTOOLS_KOIOS_API=''
  cntools_pool_query "${POOL_BECH}" "${POOL_HEX}" local && fail "a pool check without a node answer and without Koios"
  cntools_pool_registration_query_state_into state && fail "a registration check without a node answer and without Koios"
  [[ ! -e "${TEST_ROOT}/koios-asked" ]] || fail "Koios was asked although it is off"
  CNTOOLS_KOIOS_ENABLED=Y CNTOOLS_KOIOS_API=https://koios.example/api/v1
  cntools_pool_query "${POOL_BECH}" "${POOL_HEX}" local || fail "Koios was not asked for the target pool"
  assert_eq "${CNTOOLS_POOL_STATUS}" registered "the target pool from Koios"
  for CNTOOLS_WALLET_REGISTER_OPERATION in pool-modify pool-retire; do
    state=''
    cntools_pool_registration_query_state_into state || fail "Koios was not asked for the registration (${CNTOOLS_WALLET_REGISTER_OPERATION})"
    assert_eq "$(jq -c '.registered' <<< "${state}")" true "the registration from Koios (${CNTOOLS_WALLET_REGISTER_OPERATION})"
  done
  (( failures == 0 ))
) || failures=$((failures + 1))

if (( failures > 0 )); then
  printf '%s cntools dijkstra checks failed\n' "${failures}" >&2
  exit 1
fi
printf 'cntools dijkstra tests passed\n'
