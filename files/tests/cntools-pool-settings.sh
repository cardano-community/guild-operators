#!/usr/bin/env bash
# CNTools pool settings checks: every reason a pool registration or update is
# refused is named (the relay, the setting and how to fix it), the list is
# empty exactly when the parameters are accepted, quoted relay IP addresses
# from Koios (db-sync 13.8.0.0 and dijkstra-0-0, cardano-db-sync#2182) are
# unquoted on arrival, and refused saved settings say why. Functions are
# loaded from the libraries; no CLI, node or Koios is needed.
# shellcheck disable=SC2034 # Library state is set here and read by the libraries.
set -o pipefail

if (( BASH_VERSINFO[0] < 5 )); then
  printf 'cntools pool settings tests skipped: Bash 5+ required\n'
  exit 0
fi
command -v jq >/dev/null 2>&1 || { printf 'cntools pool settings tests skipped: jq is not installed\n'; exit 0; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="${REPO_ROOT}/scripts/common-helper-scripts/cntools/lib"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-cntools-pool-settings.XXXXXX")"
trap 'rm -rf "${TEST_ROOT}"' EXIT
failures=0
fail() { printf 'FAIL: %s\n' "$*" >&2; failures=$((failures + 1)); }
assert_eq() { [[ "$1" == "$2" ]] || fail "$3: expected '$2', got '$1'"; }
assert_has() { [[ "$1" == *"$2"* ]] || fail "$3: '$2' not in '$1'"; }

cntools_log() { :; }
# shellcheck source=/dev/null
for library in number bech32 transaction pool pool-key pool-inspect pool-parameters pool-registration pool-registration-ui pool-config; do
  . "${LIB}/${library}.sh" || { printf 'FAIL: cannot load %s\n' "${library}" >&2; exit 1; }
done
LOGGED=''
cntools_transaction_log() { LOGGED+="$1 $2"$'\n'; }
cntools_wallet_register_set_error() { CNTOOLS_WALLET_REGISTER_ERROR="$1"; }

HASH_A="$(printf 'a%.0s' {1..56})" HASH_B="$(printf 'b%.0s' {1..56})" META_HASH="$(printf 'c%.0s' {1..64})"

# ── relays ───────────────────────────────────────────────────────────────────
while IFS='|' read -r relay expected; do
  [[ -n "${relay}" ]] || continue
  problem='unset'; cntools_pool_relay_problem_into problem "${relay}"
  assert_eq "${problem}" "${expected}" "relay ${relay}"
  status=0; cntools_pool_relay_valid "${relay}" || status=1
  assert_eq "${status}" "$([[ -z "${expected}" ]] && printf 0 || printf 1)" "relay_valid agrees for ${relay}"
done <<'CASES'
{"type":"ip","ipv4":"95.216.188.94","ipv6":"","port":6000}|
{"type":"ip","ipv4":"\"95.216.188.94\"","ipv6":"","port":6000}|the IPv4 address "95.216.188.94" contains quote marks
{"type":"ip","ipv4":"256.1.1.1","ipv6":"","port":3001}|the IPv4 address 256.1.1.1 is not valid
{"type":"ip","ipv4":"","ipv6":"2001:db8::1","port":3001}|
{"type":"ip","ipv4":"","ipv6":"\"2001:db8::1\"","port":3001}|the IPv6 address "2001:db8::1" contains quote marks
{"type":"ip","ipv4":"","ipv6":"2001:db8::zz","port":3001}|the IPv6 address 2001:db8::zz is not valid
{"type":"ip","ipv4":"","ipv6":"","port":3001}|it has no IP address
{"type":"ip","ipv4":"1.2.3.4","ipv6":"","port":0}|the port must be a whole number from 1 to 65,535
{"type":"ip","ipv4":"1.2.3.4","ipv6":"","port":3001.5}|the port must be a whole number from 1 to 65,535
{"type":"dns","dns":"relay.example.com","port":3001}|
{"type":"dns","dns":"bad_name.example.com","port":3001}|the DNS name bad_name.example.com is not valid: use at most 64 characters of letters, digits, hyphens and dots
{"type":"srv","dns":"_cardano._tcp.example.com"}|
{"type":"srv","dns":"bad..example.com"}|the SRV name bad..example.com is not valid: use at most 64 characters of letters, digits, hyphens and dots (underscores are allowed)
{"type":"dns","dns":"relay.example.com"}|its record is incomplete
{"type":"ip","ipv4":null,"ipv6":"","port":3001}|its record is incomplete
{"type":"tor","dns":"x"}|it is not a DNS, SRV or IP relay
"relay.example.com"|it is not a DNS, SRV or IP relay
CASES
text=''
cntools_pool_relay_text_into text '{"type":"ip","ipv4":"\"95.216.188.94\"","ipv6":"","port":6000}'
assert_eq "${text}" '"95.216.188.94":6000' "a quoted relay reads as it is stored"
cntools_pool_relay_text_into text '{"type":"dns","dns":["x"],"port":1}'
assert_eq "${text}" 'an unreadable relay' "a malformed relay record still has a text"
cntools_pool_relay_problem_into problem "{\"type\":\"ip\",\"ipv4\":\"1.2.3.4$(printf 'x%.0s' {1..100})\",\"ipv6\":\"\",\"port\":1}"
(( ${#problem} < 120 )) || fail "a long relay value is shortened in the reason (${#problem} characters)"

# ── metadata ─────────────────────────────────────────────────────────────────
long_url="https://example.com/$(printf 'p%.0s' {1..109})"
while IFS='|' read -r metadata expected; do
  [[ -n "${metadata}" ]] || continue
  problem='unset'; cntools_pool_metadata_problem_into problem "${metadata}"
  assert_eq "${problem}" "${expected}" "metadata ${metadata}"
  status=0; cntools_pool_metadata_valid "${metadata}" || status=1
  assert_eq "${status}" "$([[ -z "${expected}" ]] && printf 0 || printf 1)" "metadata_valid agrees for ${metadata}"
done <<CASES
null|
{"url":"https://example.com/pool.json","hash":"${META_HASH}"}|
{"url":"https://example.com/pool.json","hash":null}|the metadata hash is missing
{"url":null,"hash":"${META_HASH}"}|the metadata URL is missing
{"url":"https://example.com/pool.json","hash":"${META_HASH^^}"}|the metadata hash is not 64 lowercase hexadecimal characters
{"url":"ftp://example.com/pool.json","hash":"${META_HASH}"}|the metadata URL must start with http:// or https:// and contain no spaces
{"url":"${long_url}","hash":"${META_HASH}"}|the metadata URL has 129 characters; at most 128 are allowed
{"url":"https://example.com/pool.json"}|the metadata record is incomplete
CASES

# ── the whole settings: problems are listed exactly when they are refused ────
CNTOOLS_NETWORK=preprod CNTOOLS_POOL_REG_HEX="${HASH_A}" CNTOOLS_POOL_REG_VRF_HASH="${META_HASH}"
reset_settings() {
  CNTOOLS_POOL_REG_PLEDGE=1000000 CNTOOLS_POOL_REG_COST=170000000 CNTOOLS_POOL_REG_MIN_COST=170000000
  CNTOOLS_POOL_REG_MARGIN=1000000/100000000 CNTOOLS_POOL_REG_MIN_MARGIN=0
  CNTOOLS_POOL_REG_REWARD_HASH="${HASH_A}" CNTOOLS_POOL_REG_REWARD_VKEY=/keys/stake.vkey CNTOOLS_POOL_REG_REWARD_LABEL=DIJ
  CNTOOLS_POOL_REG_OWNERS="[{\"label\":\"DIJ\",\"hash\":\"${HASH_A}\",\"vkey\":\"/keys/stake.vkey\"}]"
  CNTOOLS_POOL_REG_RELAYS='[{"type":"ip","ipv4":"95.216.188.94","ipv6":"","port":6000},{"type":"dns","dns":"relay.example.com","port":3001}]'
  CNTOOLS_POOL_REG_METADATA="{\"url\":\"https://example.com/pool.json\",\"hash\":\"${META_HASH}\"}"
}
check_settings() {
  local name="$1" expected="$2" problems='' status=0
  problems="$(cntools_pool_parameters_problems)" || fail "${name}: the problem list failed"
  cntools_pool_parameters_json >/dev/null 2>&1 || status=1
  if [[ -z "${expected}" ]]; then
    assert_eq "${problems}" '' "${name}: no problems"
    assert_eq "${status}" 0 "${name}: parameters accepted"
  else
    assert_has "${problems}" "${expected}" "${name}"
    assert_eq "${status}" 1 "${name}: parameters refused"
  fi
}
reset_settings; check_settings 'complete settings' ''
reset_settings; CNTOOLS_POOL_REG_RELAYS='[{"type":"ip","ipv4":"\"95.216.188.94\"","ipv6":"","port":6000}]'
check_settings 'a quoted relay IP (the reported case)' 'Relay 1 ("95.216.188.94":6000): the IPv4 address "95.216.188.94" contains quote marks. Choose Relays, remove it and add it again.'
reset_settings; CNTOOLS_POOL_REG_RELAYS='[{"type":"dns","dns":"relay.example.com","port":3001},{"type":"ip","ipv4":"","ipv6":"","port":1}]'
check_settings 'the second relay is named' 'Relay 2 (:1): it has no IP address.'
reset_settings; CNTOOLS_POOL_REG_RELAYS='[]'; check_settings 'no relays (a private pool)' ''
reset_settings; CNTOOLS_POOL_REG_RELAYS='{}'; check_settings 'a relay list that is not a list' 'Relays: the relay list cannot be read.'
reset_settings; CNTOOLS_POOL_REG_MIN_COST=340000000
check_settings 'cost below the minimum' "Fixed cost: $(cntools_number_format_lovelace 170000000) is below this network's minimum of $(cntools_number_format_lovelace 340000000). Choose Fixed cost to raise it."
reset_settings; CNTOOLS_POOL_REG_COST=abc; check_settings 'cost not a number' 'Fixed cost: not a valid ADA amount.'
reset_settings; CNTOOLS_POOL_REG_PLEDGE=-1; check_settings 'pledge not a number' 'Pledge: not a valid ADA amount.'
reset_settings; CNTOOLS_POOL_REG_MIN_MARGIN=0.05
check_settings 'margin below the minimum' "Margin: 1 % is below this network's minimum of 5 %. Choose Margin to raise it."
reset_settings; CNTOOLS_POOL_REG_MARGIN=2; check_settings 'margin above 100 %' 'Margin: not a valid percentage.'
reset_settings; CNTOOLS_POOL_REG_REWARD_HASH=''; check_settings 'no reward account' 'Reward account: none selected.'
reset_settings; CNTOOLS_POOL_REG_REWARD_VKEY=''
check_settings 'reward public key missing' 'Reward account (DIJ): its public key is not here. Choose Reward account to select its wallet or stake public key.'
reset_settings; CNTOOLS_POOL_REG_REWARD_VKEY='' CNTOOLS_POOL_REG_REWARD_LABEL="${HASH_A}"
check_settings 'an unknown reward account' "Reward account (Unknown account · ${HASH_A})"
reset_settings; CNTOOLS_POOL_REG_OWNERS='[]'; check_settings 'no owners' 'Owners: none selected.'
reset_settings; CNTOOLS_POOL_REG_OWNERS="[{\"label\":\"DIJ\",\"hash\":\"${HASH_A}\",\"vkey\":\"/k\"},{\"label\":\"${HASH_B}\",\"hash\":\"${HASH_B}\",\"vkey\":\"\"}]"
check_settings 'owner public key missing' "Owner 2 (Unknown owner · ${HASH_B}): its public key is not here. Choose Owners, select it and Supply public key, or remove it."
reset_settings; CNTOOLS_POOL_REG_OWNERS="[{\"label\":\"DIJ\",\"hash\":\"${HASH_A}\",\"vkey\":\"/k\"},{\"label\":\"DIJ\",\"hash\":\"${HASH_A}\",\"vkey\":\"/k\"}]"
check_settings 'an owner twice' 'Owners: an owner is listed twice.'
reset_settings; CNTOOLS_POOL_REG_OWNERS='[{"label":"x","hash":"zz","vkey":"/k"}]'; check_settings 'an invalid owner hash' 'Owner 1: not a valid stake key hash.'
reset_settings; CNTOOLS_POOL_REG_OWNERS='["x"]'; check_settings 'an unreadable owner' 'Owner 1: the record cannot be read.'
reset_settings; CNTOOLS_POOL_REG_OWNERS='{}'; check_settings 'an owner list that is not a list' 'Owners: the owner list cannot be read.'
reset_settings; CNTOOLS_POOL_REG_METADATA="{\"url\":\"https://example.com/pool.json\",\"hash\":null}"
check_settings 'metadata without a hash' 'Metadata: the metadata hash is missing. Choose Metadata to enter it again.'
reset_settings; CNTOOLS_POOL_REG_METADATA=null; check_settings 'no metadata' ''
reset_settings; CNTOOLS_POOL_REG_COST=1 CNTOOLS_POOL_REG_REWARD_VKEY=''
CNTOOLS_POOL_REG_RELAYS='[{"type":"ip","ipv4":"\"1.2.3.4\"","ipv6":"","port":1}]'
problems="$(cntools_pool_parameters_problems)"
assert_eq "$(wc -l <<< "${problems}" | tr -d ' ')" 3 "every problem is listed, one line each"

# ── Done names the problems; the table marks the rows ────────────────────────
STATUS_SHOWN=''
cntools_ui_render_status() { STATUS_SHOWN="$1|$2"; }
reset_settings; CNTOOLS_POOL_REG_MIN_COST=340000000
CNTOOLS_POOL_REG_RELAYS='[{"type":"ip","ipv4":"\"95.216.188.94\"","ipv6":"","port":6000}]'
LOGGED=''; cntools_pool_registration_problems_warn
assert_has "${STATUS_SHOWN}" "warn|Fix these settings first:"$'\n'"• Fixed cost: $(cntools_number_format_lovelace 170000000) is below" "Done shows each problem as a bullet"
assert_has "${STATUS_SHOWN}" $'\n• Relay 1 ("95.216.188.94":6000)' "Done names the relay"
assert_has "${LOGGED}" 'Pool settings refused: Fixed cost' "the refusal is logged"
TABLE=''
cntools_table_pair() { TABLE+="$1|$2|$3"$'\n'; }
CNTOOLS_POOL_REG_RELAYS='[{"type":"ip","ipv4":"\"95.216.188.94\"","ipv6":"","port":6000},{"type":"dns","dns":"relay.example.com","port":3001}]'
cntools_pool_registration_relay_rows
assert_has "${TABLE}" 'Relay 1|"95.216.188.94":6000 · not accepted: the IPv4 address "95.216.188.94" contains quote marks|warning' "an invalid relay row is marked"
assert_has "${TABLE}" 'Relay 2|relay.example.com:3001|identifier' "a valid relay row is unchanged"
TABLE=''; CNTOOLS_POOL_REG_RELAYS='[]'; cntools_pool_registration_relay_rows
assert_eq "${TABLE}" $'Relays|None · private pool|muted\n' "no relays"
unset -f cntools_ui_render_status cntools_table_pair

# ── certificate building names the problems too ──────────────────────────────
reset_settings; CNTOOLS_WALLET_REGISTER_OPERATION=pool-modify CNTOOLS_WALLET_REGISTER_ERROR=''
CNTOOLS_POOL_REG_RELAYS='[{"type":"ip","ipv4":"\"95.216.188.94\"","ipv6":"","port":6000}]' CNTOOLS_POOL_REG_MIN_MARGIN=0.05
status=0; cntools_pool_registration_certificate_create || status=$?
assert_eq "${status}" 1 "certificate creation refuses invalid settings"
assert_has "${CNTOOLS_WALLET_REGISTER_ERROR}" "Margin: 1 % is below this network's minimum of 5 %." "the build error names the margin"
assert_has "${CNTOOLS_WALLET_REGISTER_ERROR}" ' Relay 1 ("95.216.188.94":6000)' "the build error names the relay on the same line"
[[ "${CNTOOLS_WALLET_REGISTER_ERROR}" != *$'\n'* ]] || fail "the build error is one paragraph"

# ── Koios: quoted relay IP addresses are unquoted on arrival ─────────────────
CNTOOLS_POOL_NAMES=(DIJ OTHER) CNTOOLS_POOL_IDS=(pool1dij pool1other) CNTOOLS_POOL_HEX_IDS=("${HASH_A}" "${HASH_B}")
koios_pool() {
  jq -cn --arg id "$1" --arg hex "$2" --argjson relays "$3" '{pool_id_bech32:$id,pool_id_hex:$hex,pool_status:"registered",retiring_epoch:null,
    pledge:"1000000",fixed_cost:"170000000",margin:0.01,owners:[],relays:$relays,meta_json:null}'
}
quoted_relays='[{"dns":null,"srv":null,"ipv4":"\"95.216.188.94\"","ipv6":null,"port":6000},
  {"dns":null,"srv":null,"ipv4":null,"ipv6":"\"2001:db8::1\"","port":6001},
  {"dns":"relay.example.com","srv":null,"ipv4":null,"ipv6":null,"port":3001},
  {"dns":null,"srv":null,"ipv4":"\"1.2.3.4","ipv6":null,"port":1}]'
plain_relays='[{"dns":null,"srv":null,"ipv4":"5.6.7.8","ipv6":null,"port":3001}]'
jq -s . <(koios_pool pool1dij "${HASH_A}" "${quoted_relays}") <(koios_pool pool1other "${HASH_B}" "${plain_relays}") > "${TEST_ROOT}/pool_info.json"
cntools_pool_inspect_reset; LOGGED=''
cntools_pool_inspect_koios_parse "${TEST_ROOT}/pool_info.json" 0 1 || fail "the Koios response parses"
assert_eq "$(jq -c '[.relays[] | [.ipv4, .ipv6, .dns]]' <<< "${CNTOOLS_POOL_CURRENT[0]}")" \
  '[["95.216.188.94",null,null],[null,"2001:db8::1",null],[null,null,"relay.example.com"],["\"1.2.3.4",null,null]]' \
  "quoted IPv4 and IPv6 lose their quotes; other values stay as Koios sent them"
assert_eq "${CNTOOLS_POOL_CURRENT[1]}" "$(koios_pool pool1other "${HASH_B}" "${plain_relays}")" "a record without quotes is kept as it is"
assert_has "${LOGGED}" 'Koios returned quoted relay IP addresses pool=pool1dij' "the unquoting is logged"
[[ "${LOGGED}" != *pool1other* ]] || fail "nothing is logged for a pool without quotes"
assert_eq "${CNTOOLS_POOL_CHAIN_STATUS[0]}" Registered "the pool is registered"

# ── saved settings say why they are not used ─────────────────────────────────
cntools_pool_file_name_into() { printf -v "$1" '%s' pool.config; }
cntools_transaction_snapshot_into() { printf -v "$1" '%s' "$2"; }
cntools_pool_config_record_into() { printf -v "$1" '%s' "$(jq -c '{label,hash,vkey:"/k",source:"",address:""}' <<< "$2")"; }
cntools_pool_reward_record_use() { :; }
CNTOOLS_POOL_DIRECTORIES=("${TEST_ROOT}") CNTOOLS_POOL_REG_INDEX=0 CNTOOLS_POOL_REG_ID=pool1dij
save_config() {
  jq -n --arg hash "${HASH_A}" --argjson relays "$1" --argjson metadata "$2" --arg network "${3:-preprod}" \
    '{schema:1,network:$network,poolId:"pool1dij",pledgeLovelace:"1000000",costLovelace:"170000000",margin:"1000000/100000000",
      owners:[{label:"DIJ",hash:$hash}],reward:{label:"DIJ",hash:$hash},relays:$relays,metadata:$metadata}' > "${TEST_ROOT}/pool.config"
}
reset_settings
save_config '[{"type":"ip","ipv4":"\"95.216.188.94\"","ipv6":"","port":6000}]' null
cntools_pool_config_load && fail "saved settings with a quoted relay are refused"
assert_eq "${CNTOOLS_POOL_CONFIG_ERROR}" 'Saved relay 1 ("95.216.188.94":6000): the IPv4 address "95.216.188.94" contains quote marks.' "saved relay reason"
save_config '[]' "{\"url\":\"https://example.com/p.json\",\"hash\":null}"
cntools_pool_config_load && fail "saved settings without a metadata hash are refused"
assert_eq "${CNTOOLS_POOL_CONFIG_ERROR}" 'Saved metadata: the metadata hash is missing.' "saved metadata reason"
save_config '[]' null mainnet
cntools_pool_config_load && fail "saved settings of another network are refused"
assert_eq "${CNTOOLS_POOL_CONFIG_ERROR}" 'The saved settings belong to another pool or network.' "saved network reason"
printf 'not json' > "${TEST_ROOT}/pool.config"
cntools_pool_config_load && fail "a saved file that is not JSON is refused"
assert_eq "${CNTOOLS_POOL_CONFIG_ERROR}" 'The saved settings file pool.config is not valid JSON.' "saved JSON reason"
save_config '[{"type":"dns","dns":"relay.example.com","port":3001}]' null
cntools_pool_config_load || fail "valid saved settings load: ${CNTOOLS_POOL_CONFIG_ERROR}"
assert_eq "${CNTOOLS_POOL_CONFIG_ERROR}" '' "no reason for valid saved settings"
assert_eq "$(jq -c '.[0]' <<< "${CNTOOLS_POOL_REG_RELAYS}")" '{"type":"dns","dns":"relay.example.com","port":3001}' "the saved relay is applied"
cntools_pool_config_reject 'Saved owner {} is & missing.' 'a&b{}' && fail "reject returns 1"
assert_eq "${CNTOOLS_POOL_CONFIG_ERROR}" 'Saved owner a&b{} is & missing.' "a value is put in once, literally"

if (( failures != 0 )); then
  printf '%s cntools pool settings test(s) failed\n' "${failures}" >&2
  exit 1
fi
printf 'cntools pool settings tests passed\n'
