#!/usr/bin/env bash
# CNTools' DRep and governance queries use the era the node's ledger is in. A
# node answers them only in that era: `latest` (Conway) fails on a network
# after the Dijkstra hard fork. cardano-cli is a stub that refuses the wrong
# era like the real one, and every key, hash and transaction is made up.
# shellcheck disable=SC2034 # Library state is set here and read by the libraries.
set -o pipefail

if (( BASH_VERSINFO[0] < 5 )); then
  printf 'cntools query era tests skipped: Bash 5+ required\n'
  exit 0
fi
command -v jq >/dev/null 2>&1 || { printf 'cntools query era tests skipped: jq is not installed\n'; exit 0; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CNTOOLS_SOURCE="${REPO_ROOT}/scripts/common-helper-scripts/cntools"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-cntools-query-era.XXXXXX")"
trap 'rm -rf "${TEST_ROOT}"' EXIT
TEST_ROOT="$(cd "${TEST_ROOT}" && pwd -P)"
failures=0
fail() { printf 'FAIL: %s\n' "$*" >&2; failures=$((failures + 1)); }
assert_eq() { [[ "$1" == "$2" ]] || fail "$3: expected '$2', got '$1'"; }

cntools_log() { :; }
# shellcheck source=/dev/null
for library in core/log lib/number lib/filesystem lib/bech32 lib/drep-id lib/wallet-query-transport lib/wallet-query-local \
               lib/transaction lib/drep-query lib/governance-proposal lib/wallet-remove; do
  . "${CNTOOLS_SOURCE}/${library}.sh" || { printf 'FAIL: cannot load %s\n' "${library}" >&2; exit 1; }
done
LOG="${TEST_ROOT}/log"
cntools_log() { printf '%s %s\n' "$1" "$2" >> "${LOG}"; }
cntools_wallet_log() { cntools_log "$@"; }
cntools_wallet_remove_log() { cntools_log "$@"; }
cntools_transaction_log() { cntools_log "$@"; }
cntools_transaction_temp_file() { local made=''; made="$(mktemp "${TEST_ROOT}/t.XXXXXX")" && printf -v "$1" '%s' "${made}"; }
cntools_wallet_query_temp_file() { cntools_transaction_temp_file "$1"; }
cntools_transaction_local_backend_ready() { return 0; }
cntools_wallet_query_local_socket_ready() { return 0; }
cntools_wallet_safe_regular_file() { [[ -f "$1" ]]; }

fill() { printf "${1}%.0s" $(seq "$2"); }
KEY="$(fill a1 28)" SCRIPT="$(fill 87 28)" POOL="$(fill e2 28)" TX="$(fill fb 32)" HASH="$(fill f6 32)"
CALLS="${TEST_ROOT}/calls"
export STUB_ROOT="${TEST_ROOT}" CALLS

# The records are what cardano-cli prints on a Dijkstra-era node; the shape is
# the same in Conway.
jq -n --arg key "${KEY}" --arg hash "${HASH}" \
  '[[{keyHash:$key},{anchor:{dataHash:$hash,url:"https://example.org/d.json"},deposit:9007199254740993,expiry:100}]]' |
  sed 's/900719925474099[0-9]/9007199254740993/' > "${TEST_ROOT}/keyHash.json"
jq -n --arg script "${SCRIPT}" '[[{scriptHash:$script},{anchor:null,deposit:1000000,expiry:100}]]' > "${TEST_ROOT}/scriptHash.json"
jq -n --arg tx "${TX}" --arg key "${KEY}" --arg script "${SCRIPT}" --arg pool "${POOL}" --arg hash "${HASH}" '
  def proposal($ix;$action): {actionId:{govActionIx:$ix,txId:$tx},committeeVotes:{},
    dRepVotes:{("keyHash-"+$key):"VoteYes",("scriptHash-"+$script):"Abstain"},stakePoolVotes:{($pool):"VoteNo"},
    expiresAfter:7,proposedIn:4,proposalProcedure:{anchor:{dataHash:$hash,url:"https://example.org/a.json"},
      deposit:100000000000,govAction:$action,returnAddr:{credential:{keyHash:$key},network:"Testnet"}}};
  {committee:{members:{},threshold:{denominator:3,numerator:2}},constitution:{},currentPParams:{},futurePParams:{},previousPParams:{},
   nextRatifyState:{enactedGovActions:[],expiredGovActions:[]},
   proposals:[proposal(0;{tag:"InfoAction"}),proposal(1;{contents:null,tag:"NoConfidence"}),
     proposal(2;{contents:[null,{major:13,minor:0}],tag:"HardForkInitiation"}),
     proposal(3;{contents:[null,{stakeAddressDeposit:1000000},null],tag:"ParameterChange"})]}' > "${TEST_ROOT}/gov-state.json"

CNTOOLS_CLI="${TEST_ROOT}/cardano-cli"
cat > "${CNTOOLS_CLI}" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$1 $2 $3" >> "${CALLS}"
era="$(< "${STUB_ROOT}/era")" group="$1"
[[ "${group}" != latest ]] || group=conway
case "$3" in
  tip) [[ -z "${era}" ]] || { jq -n --arg era "${era}" '{block:10,epoch:5,era:$era,slot:100}'; exit 0; }
       printf '{"block":10,"epoch":5,"slot":100}\n'; exit 0 ;;
esac
if [[ "${group}" != "${era,,}" ]]; then
  printf 'Command failed: %s\nError: An era mismatch occurred.\nSpecified query era: %s\nCurrent ledger era: %s\n' "$3" "${group^}" "${era}" >&2
  exit 1
fi
[[ ! -e "${STUB_ROOT}/empty" ]] || { printf '[]\n'; exit 0; }
case "$3 $4" in
  'gov-state '*) cat "${STUB_ROOT}/gov-state.json" ;;
  'drep-state --drep-script-hash') cat "${STUB_ROOT}/scriptHash.json" ;;
  'drep-state '*) cat "${STUB_ROOT}/keyHash.json" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "${CNTOOLS_CLI}"
CNTOOLS_SOCKET="${TEST_ROOT}/node.socket" CNTOOLS_TMP_DIR="${TEST_ROOT}" CNTOOLS_MODE=local
CNTOOLS_LOCAL_CLI_CAPABLE=true CNTOOLS_KOIOS_ENABLED=N CNTOOLS_NETWORK=dijkstra
calls() { paste -sd, - < "${CALLS}"; }
mkdir "${TEST_ROOT}/wallet" && printf '{}\n' > "${TEST_ROOT}/wallet/drep.vkey"

# ── the era of a query comes from the node ───────────────────────────────────
group=''
for case in Conway:latest Dijkstra:dijkstra Someday:someday; do
  printf '{"era":"%s"}\n' "${case%%:*}" > "${TEST_ROOT}/tip.json"
  cntools_query_era_into group "${TEST_ROOT}/tip.json" || fail "the era ${case%%:*} is accepted"
  assert_eq "${group}" "${case#*:}" "the command group of a ${case%%:*} node"
done
for tip in '{}' '{"era":null}' '{"era":""}' '{"era":"--help"}' '{"era":"Conway query"}' 'nonsense'; do
  printf '%s\n' "${tip}" > "${TEST_ROOT}/tip.json"
  group=none
  cntools_query_era_into group "${TEST_ROOT}/tip.json" && fail "a tip without a usable era is refused: ${tip}"
  assert_eq "${group}" none "a refused tip sets nothing: ${tip}"
done

# ── DReps and proposals, before and after the hard fork ──────────────────────
# One network going through its hard fork: only the node's answer changes.
key_id='' script_id=''
cntools_drep_bech32_into key_id "22${KEY}" drep || fail "a key DRep ID"
cntools_drep_bech32_into script_id "23${SCRIPT}" drep || fail "a script DRep ID"
for case in preprod:Conway:latest preprod:Dijkstra:dijkstra mainnet:Dijkstra:dijkstra mainnet:Someday:someday; do
  IFS=: read -r CNTOOLS_NETWORK era group <<< "${case}"
  printf '%s\n' "${era}" > "${TEST_ROOT}/era"
  name="${CNTOOLS_NETWORK} in ${era}"

  : > "${CALLS}"
  cntools_drep_query "${key_id}" key "${KEY}" local || fail "${name}: a key DRep: ${CNTOOLS_TRANSACTION_ERROR:-}"
  assert_eq "$(calls)" "latest query tip,${group} query drep-state" "${name}: the DRep commands"
  assert_eq "${CNTOOLS_DREP_STATUS} ${CNTOOLS_DREP_SOURCE}" "registered Local node" "${name}: the DRep is registered"
  assert_eq "$(jq -r '[.deposit,.expiry,.meta_url]|join(" ")' <<< "${CNTOOLS_DREP_DETAILS}")" \
    "9007199254740993 100 https://example.org/d.json" "${name}: the DRep's exact deposit, expiry and anchor"
  cntools_drep_query "${script_id}" script "${SCRIPT}" local || fail "${name}: a script DRep"
  assert_eq "${CNTOOLS_DREP_STATUS}" registered "${name}: the script DRep is registered"
  : > "${TEST_ROOT}/empty"
  cntools_drep_query "${key_id}" key "${KEY}" local; assert_eq "$? ${CNTOOLS_DREP_STATUS}" "4 not_registered" "${name}: no such DRep"
  CNTOOLS_WALLET_REMOVE_DREP_STATUS=''
  cntools_wallet_remove_query_drep_local "${TEST_ROOT}/wallet" || fail "${name}: Wallet → Remove without a DRep"
  assert_eq "${CNTOOLS_WALLET_REMOVE_DREP_STATUS}" not-registered "${name}: Wallet → Remove finds no DRep"
  rm "${TEST_ROOT}/empty"

  : > "${CALLS}"
  cntools_wallet_remove_query_drep_local "${TEST_ROOT}/wallet" || fail "${name}: Wallet → Remove"
  assert_eq "$(calls)" "latest query tip,${group} query drep-state" "${name}: the Wallet → Remove commands"
  assert_eq "${CNTOOLS_WALLET_REMOVE_DREP_STATUS}" registered "${name}: Wallet → Remove finds the DRep"

  : > "${CALLS}"
  cntools_proposals_query || fail "${name}: the proposals: ${CNTOOLS_TRANSACTION_ERROR:-}"
  assert_eq "$(calls)" "latest query tip,${group} query gov-state" "${name}: the proposal commands"
  assert_eq "${CNTOOLS_PROPOSAL_BACKEND} $(jq -r 'map(.type)|sort|join(",")' <<< "${CNTOOLS_PROPOSALS}")" \
    "local HardForkInitiation,InfoAction,NoConfidence,ParameterChange" "${name}: the proposals come from the node"
  assert_eq "$(jq -c '.[0].counts' <<< "${CNTOOLS_PROPOSALS}")" \
    '{"DRep":{"Yes":1,"No":0,"Abstain":1},"Committee":{"Yes":0,"No":0,"Abstain":0},"SPO":{"Yes":0,"No":1,"Abstain":0}}' \
    "${name}: the votes are counted"
done

# ── a node that names no era ─────────────────────────────────────────────────
: > "${TEST_ROOT}/era"; : > "${LOG}"; : > "${CALLS}"
cntools_drep_query "${key_id}" key "${KEY}" local && fail "no era: the DRep query fails"
assert_eq "${CNTOOLS_TRANSACTION_ERROR}" "The node did not report its ledger era, so its DRep state cannot be read." "no era: the DRep message"
cntools_proposals_query_backend local && fail "no era: the proposal query fails"
assert_eq "${CNTOOLS_TRANSACTION_ERROR}" "The node did not report its ledger era, so its governance state cannot be read." "no era: the proposal message"
cntools_wallet_remove_query_drep_local "${TEST_ROOT}/wallet" && fail "no era: the Wallet → Remove query fails"
grep -q '^ERROR The node did not report its ledger era' "${LOG}" || fail "no era: Wallet → Remove logs why"
assert_eq "$(calls)" "latest query tip,latest query tip,latest query tip" "no era: no state query is guessed"

# ── no script asks for governance state in a fixed era ───────────────────────
fixed="$(grep -rnE '(latest|conway|dijkstra)"? +query +(drep-state|gov-state|treasury|constitution|committee-state|proposals|ratify-state|drep-stake-distribution|spo-stake-distribution)' \
  "${REPO_ROOT}/scripts" "${REPO_ROOT}/files/docker" || true)"
[[ -z "${fixed}" ]] || fail "governance queries with a fixed era: ${fixed}"

if (( failures > 0 )); then
  printf 'cntools query era tests: %s failure(s)\n' "${failures}" >&2
  exit 1
fi
printf 'cntools query era tests passed\n'
