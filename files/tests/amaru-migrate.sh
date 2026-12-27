#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154,SC2317,SC2329
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "${TEST_DIR}/../.." && pwd -P)"
TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-amaru-migrate.XXXXXX")"
trap 'rm -rf -- "${TEMP_ROOT}"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

assert_eq() {
  [[ "$1" == "$2" ]] || fail "$3: expected '$2', got '$1'"
}

assert_env() {
  local key="$1" expected="$2" actual
  actual="$(sed -n "s/^${key}=\"\\(.*\\)\"$/\\1/p" "${AMARU_MIGRATE_ENV_FILE}")"
  assert_eq "${actual}" "${expected}" "amaru.env ${key}"
}

# Layout: an Amaru deployment with the script and a cnode deployment next to it.
AMARU_HOME_DIR="${TEMP_ROOT}/opt/amaru"
CNODE_HOME_DIR="${TEMP_ROOT}/opt/cnode"
mkdir -p "${AMARU_HOME_DIR}/scripts/lib" "${AMARU_HOME_DIR}/files" "${CNODE_HOME_DIR}/files"
cp "${REPO_ROOT}/scripts/amaru-helper-scripts/migrate-from-cnode.sh" "${AMARU_HOME_DIR}/scripts/"
cp "${REPO_ROOT}/scripts/common-helper-scripts/lib/systemd.library" "${AMARU_HOME_DIR}/scripts/lib/"

write_amaru_env() {
  sed -e "s|@NODE_HOME@|${AMARU_HOME_DIR}|g" -e "s|@NODE_SERVICE@|amaru|g" \
    -e "s|@BINARY_PATH@|/bin/true|g" -e "s|@NODE_PORT@|3000|g" \
    "${REPO_ROOT}/files/configs/amaru/preview/amaru.env" > "${AMARU_HOME_DIR}/scripts/amaru.env"
}

write_cnode_manifest() {
  printf '{"schemaVersion":1,"deploymentStatus":"deployed","implementation":"%s","network":"%s","serviceName":"cnode"}\n' \
    "$1" "$2" > "${CNODE_HOME_DIR}/.deployment.json"
}

cat > "${CNODE_HOME_DIR}/files/topology.json" <<'EOF'
{"localRoots":[{"accessPoints":[{"address":"10.0.0.5","port":6000},{"address":"relay2.example.com","port":3001},{"address":"2001:db8::7","port":6000},{"address":"10.0.0.5","port":6000}]}],
 "publicRoots":[{"accessPoints":[{"address":"public.example.com","port":3001}]}]}
EOF

# Stubs for the system boundaries: systemctl, the launcher, both tips and the listening port.
CALLS="${TEMP_ROOT}/calls.log"
mkdir -p "${TEMP_ROOT}/bin"
cat > "${TEMP_ROOT}/bin/systemctl" <<EOF
#!/usr/bin/env bash
printf 'systemctl %s\n' "\$*" >> "${CALLS}"
EOF
cat > "${TEMP_ROOT}/bin/amaru.sh" <<EOF
#!/usr/bin/env bash
printf 'amaru.sh %s\n' "\$*" >> "${CALLS}"
EOF
chmod 0755 "${TEMP_ROOT}/bin/systemctl" "${TEMP_ROOT}/bin/amaru.sh"

export SYSTEMCTL_BIN="${TEMP_ROOT}/bin/systemctl" SUDO=N
AMARU_MIGRATE_LAUNCHER="${TEMP_ROOT}/bin/amaru.sh"
AMARU_MIGRATE_CNODE_HOME="${CNODE_HOME_DIR}"
AMARU_MIGRATE_POLL=0
AMARU_MIGRATE_VERIFY_TIMEOUT=3

# shellcheck source=/dev/null
. "${AMARU_HOME_DIR}/scripts/migrate-from-cnode.sh"
amaru_migrate_load_libraries

reset_case() {
  # The template sets no static peer and no limit, so one from an earlier case must not linger.
  unset AMARU_PEER AMARU_PEERS_MIX AMARU_PEERS_MAX_UPSTREAM AMARU_PEERS_MAX_DOWNSTREAM
  write_amaru_env
  write_cnode_manifest cnode preview
  rm -f -- "${CALLS}" "${AMARU_MIGRATE_STATE}"
  : > "${CALLS}"
  amaru_migrate_load_amaru_env
  amaru_migrate_check_cnode_deployment
}

relay_args() {
  printf '%s\n' run --topology "${CNODE_HOME_DIR}/files/topology.json" \
    --database-path "${CNODE_HOME_DIR}/db" --socket-path "${CNODE_HOME_DIR}/sockets/node.socket" \
    --port 6000 --config "${CNODE_HOME_DIR}/files/config.json"
}

# --- peer translation -------------------------------------------------------
assert_eq "$(amaru_migrate_local_roots "${CNODE_HOME_DIR}/files/topology.json")" \
  "10.0.0.5:6000,[2001:db8::7]:6000,relay2.example.com:3001" "localRoots as host:port, IPv6 bracketed, unique"
# The cnode template's unedited placeholders are not peers, and after the switch
# Amaru listens on cnode's port, so a loopback entry on it would be Amaru itself.
printf '%s\n' '{"localRoots":[{"accessPoints":[
  {"address":"127.0.0.1","port":6000,"description":"replace-this-with-BP"},
  {"address":"127.0.0.1","port":6002},{"address":"127.0.0.1","port":6001},{"address":"::1","port":6001},
  {"address":"10.0.0.9","port":6001}]}]}' > "${TEMP_ROOT}/placeholders.json"
assert_eq "$(amaru_migrate_local_roots "${TEMP_ROOT}/placeholders.json" 6001)" "10.0.0.9:6001,127.0.0.1:6002" \
  "placeholders and Amaru's own address are skipped"
assert_eq "$(amaru_migrate_merge_peers "a:1,b:2" "b:2,c:3")" "a:1,b:2,c:3" "merged peers keep order without duplicates"

# --- amaru.env editing ------------------------------------------------------
reset_case
amaru_migrate_set_env AMARU_PEERS_MAX_UPSTREAM "5"
assert_env AMARU_PEERS_MAX_UPSTREAM "5"
amaru_migrate_set_env AMARU_SUBMIT_API_LISTEN_ON "127.0.0.1:8090"
assert_env AMARU_SUBMIT_API_LISTEN_ON "127.0.0.1:8090"
grep -q '^#AMARU_SUBMIT_API_LISTEN_ON=' "${AMARU_MIGRATE_ENV_FILE}" &&
  fail "commented setting should be replaced, not duplicated"
amaru_migrate_set_env AMARU_TEST_ONLY "x|y&z"
assert_env AMARU_TEST_ONLY "x|y&z"

# --- deployment checks ------------------------------------------------------
reset_case
write_cnode_manifest dingo preview
amaru_migrate_check_cnode_deployment 2>/dev/null && fail "non-cnode deployment must be refused"
write_cnode_manifest cnode preprod
amaru_migrate_check_cnode_deployment 2>/dev/null && fail "network mismatch must be refused"
rm -f "${CNODE_HOME_DIR}/.deployment.json"
amaru_migrate_check_cnode_deployment 2>/dev/null && fail "missing manifest must be refused"

reset_case
amaru_migrate_cnode_args() { relay_args; printf '%s\n' --shelley-kes-key /x/hot.skey; }
amaru_migrate_read_cnode 2>/dev/null && fail "block producer must be refused"
amaru_migrate_cnode_args() { relay_args; }
amaru_migrate_read_cnode
assert_eq "${CNODE_PORT}" "6000" "cnode port from the node's command line"
assert_eq "${CNODE_SOCKET}" "${CNODE_HOME_DIR}/sockets/node.socket" "cnode socket from the node's command line"

# --- prepare: peers ------------------------------------------------------------
# Amaru keeps every static peer connected, outside its upstream limit, so only
# the peers are written; limits left at Amaru's defaults stay there.
amaru_migrate_configure_peers >/dev/null
assert_env AMARU_PEER "10.0.0.5:6000,[2001:db8::7]:6000,relay2.example.com:3001"
grep -qE '^AMARU_PEERS_(MIX|MAX_UPSTREAM|MAX_DOWNSTREAM)=' "${AMARU_MIGRATE_ENV_FILE}" &&
  fail "the migration should leave the peer mix and limits at Amaru's defaults"
compgen -G "${AMARU_HOME_DIR}/scripts/archive/amaru.env.*" >/dev/null || fail "amaru.env backup missing"

# Static peers the operator already set in amaru.env are kept after cnode's.
reset_case
amaru_migrate_set_env AMARU_PEER "relay9.example.com:3001"
amaru_migrate_load_amaru_env
amaru_migrate_configure_peers >/dev/null
assert_env AMARU_PEER "10.0.0.5:6000,[2001:db8::7]:6000,relay2.example.com:3001,relay9.example.com:3001"

# static!n in an operator's peer mix would drop the peers after the nth. A
# limit set too low for the public port is raised.
reset_case
amaru_migrate_set_env AMARU_PEERS_MIX "static!2@15m, inbound~6, ledger~3@24h"
amaru_migrate_set_env AMARU_PEERS_MAX_UPSTREAM "8"
amaru_migrate_set_env AMARU_PEERS_MAX_DOWNSTREAM "10"
amaru_migrate_load_amaru_env
amaru_migrate_configure_peers >/dev/null
assert_env AMARU_PEERS_MIX "static@15m, inbound~6, ledger~3@24h"
assert_env AMARU_PEERS_MAX_UPSTREAM "8"
assert_env AMARU_PEERS_MAX_DOWNSTREAM "50"

reset_case
printf '{"localRoots":[{"accessPoints":[{"address":"10.0.0.5","port":6000},{"address":"10.0.0.6","port":6000}]}]}\n' > "${TEMP_ROOT}/two.json"
CNODE_TOPOLOGY="${TEMP_ROOT}/two.json"
amaru_migrate_set_env AMARU_PEERS_MIX "static!2@15m, inbound~6, ledger~3@24h"
amaru_migrate_load_amaru_env
amaru_migrate_configure_peers >/dev/null
assert_env AMARU_PEER "10.0.0.5:6000,10.0.0.6:6000"
assert_env AMARU_PEERS_MIX "static!2@15m, inbound~6, ledger~3@24h"

# A cnode with only the template's placeholders leaves Amaru without static
# peers, which is fine: it finds them from its peer snapshot.
reset_case
printf '{"localRoots":[{"accessPoints":[{"address":"127.0.0.1","port":6000,"description":"replace-this-with-BP"}]}]}\n' \
  > "${TEMP_ROOT}/template.json"
CNODE_TOPOLOGY="${TEMP_ROOT}/template.json"
amaru_migrate_configure_peers >/dev/null || fail "a cnode without real local roots should still migrate"
grep -q '^AMARU_PEER=' "${AMARU_MIGRATE_ENV_FILE}" && fail "a static peer was set from placeholders"

reset_case
printf '{"localRoots":[{"accessPoints":[{"address":"10.0.0.5","port":6000}]}]}\n' > "${TEMP_ROOT}/one.json"
CNODE_TOPOLOGY="${TEMP_ROOT}/one.json"
amaru_migrate_set_env AMARU_PEERS_MAX_DOWNSTREAM "80"
amaru_migrate_load_amaru_env
amaru_migrate_configure_peers >/dev/null
assert_env AMARU_PEERS_MAX_DOWNSTREAM "80"

# --- prepare: refusals before anything changes ---------------------------------
reset_case
amaru_migrate_read_cnode
amaru_migrate_cnode_slot() { printf '1000\n'; }
amaru_migrate_amaru_slot() { printf '1000\n'; }
CNODE_PORT=3000
out="$(amaru_migrate_prepare 2>&1 || true)"
[[ "${out}" == *'cnode uses port 3000'* ]] || fail "a cnode on Amaru's port needs its own message"
printf 'own_listen=0.0.0.0:3001\n' > "${AMARU_MIGRATE_STATE}"
out="$(amaru_migrate_prepare 2>&1 || true)"
[[ "${out}" == *'already switched'* ]] || fail "prepare after a switch should say so"
rm -f -- "${AMARU_MIGRATE_STATE}"
CNODE_PORT=6000

amaru_migrate_cnode_slot() { return 1; }
amaru_migrate_prepare >/dev/null 2>&1 && fail "prepare must fail at once when cnode's tip cannot be read"
grep -q '^amaru.sh' "${CALLS}" && fail "prepare must not start Amaru when cnode's tip cannot be read"
amaru_migrate_cnode_slot() { printf '1000\n'; }

mkdir -p "${AMARU_DB_CHAIN}" && touch "${AMARU_DB_CHAIN}/partial"
amaru_migrate_prepare >/dev/null 2>&1 && fail "prepare must refuse a half-bootstrapped database"
grep -qx 'amaru.sh bootstrap' "${CALLS}" && fail "prepare must not bootstrap over a partial database"
rm -rf -- "${AMARU_DB_CHAIN}"

amaru_migrate_prepare >/dev/null
grep -qx 'amaru.sh bootstrap' "${CALLS}" || fail "prepare should bootstrap an empty Amaru"

# --- switch ------------------------------------------------------------------
reset_case
amaru_migrate_read_cnode
amaru_migrate_cnode_slot() { printf '1000\n'; }
amaru_migrate_amaru_slot() { printf '500\n'; }
amaru_migrate_switch 2>/dev/null && fail "switch must refuse while Amaru lags behind"
[[ -s "${CALLS}" ]] && fail "a refused switch must not touch any service"

reset_case
amaru_migrate_read_cnode
AMARU_SLOTS="${TEMP_ROOT}/slots"
printf '990\n' > "${AMARU_SLOTS}"
amaru_migrate_amaru_slot() { local s; s="$(cat "${AMARU_SLOTS}")"; printf '%s\n' "$(( s + 1 ))" > "${AMARU_SLOTS}"; printf '%s\n' "${s}"; }
amaru_migrate_port_listening() { [[ "$1" == "6000" ]]; }
amaru_migrate_switch >/dev/null
assert_env AMARU_PEERS_LISTEN_ON "0.0.0.0:6000"
assert_eq "$(sed -n 1p "${CALLS}")" "systemctl disable --now cnode.service" "cnode is stopped first"
grep -qx 'amaru.sh restart' "${CALLS}" || fail "Amaru not restarted on cnode's port"
grep -q '^own_listen=0.0.0.0:3000$' "${AMARU_MIGRATE_STATE}" || fail "state should record Amaru's own port"

# rollback after a successful switch restores Amaru's own port and cnode
: > "${CALLS}"
amaru_migrate_rollback >/dev/null
assert_env AMARU_PEERS_LISTEN_ON "0.0.0.0:3000"
grep -qx 'systemctl enable --now cnode.service' "${CALLS}" || fail "rollback should start cnode"
grep -qx 'systemctl disable --now amaru.service amaru-metrics.service' "${CALLS}" || fail "rollback should stop Amaru"
[[ -e "${AMARU_MIGRATE_STATE}" ]] && fail "rollback should clear the switch state"

# a switch whose verification fails rolls back on its own
reset_case
amaru_migrate_read_cnode
amaru_migrate_amaru_slot() { printf '995\n'; }
amaru_migrate_switch >/dev/null 2>&1 && fail "switch must fail when Amaru does not follow the chain"
assert_env AMARU_PEERS_LISTEN_ON "0.0.0.0:3000"
grep -qx 'systemctl enable --now cnode.service' "${CALLS}" || fail "failed switch should start cnode again"

# A failing amaru.env write after cnode is stopped must still roll back. Run it in its own shell:
# under `&& fail` or `||`, errexit would be off and hide the early exit the fix guards against.
reset_case
{
  printf 'set -euo pipefail\n'
  printf '. %q\n' "${AMARU_HOME_DIR}/scripts/migrate-from-cnode.sh"
  printf 'amaru_migrate_load_libraries; amaru_migrate_load_amaru_env; amaru_migrate_check_cnode_deployment\n'
  printf 'CNODE_PORT=6000 CNODE_SOCKET=/dev/null\n'
  printf 'amaru_migrate_cnode_slot() { echo 1000; }\n'
  printf 'amaru_migrate_amaru_slot() { echo 995; }\n'
  printf 'eval "$(declare -f amaru_migrate_set_env | sed 1s/amaru_migrate_set_env/amaru_migrate_set_env_real/)"\n'
  printf 'amaru_migrate_set_env() { [[ $1 != AMARU_PEERS_LISTEN_ON ]] || return 1; amaru_migrate_set_env_real "$@"; }\n'
  printf 'amaru_migrate_switch\n'
} > "${TEMP_ROOT}/switch-write-fails.sh"
AMARU_MIGRATE_LAUNCHER="${AMARU_MIGRATE_LAUNCHER}" AMARU_MIGRATE_CNODE_HOME="${CNODE_HOME_DIR}" \
  AMARU_MIGRATE_POLL=0 AMARU_MIGRATE_VERIFY_TIMEOUT=3 \
  bash "${TEMP_ROOT}/switch-write-fails.sh" >/dev/null 2>&1 && fail "switch must fail when amaru.env cannot be written"
grep -qx 'systemctl disable --now cnode.service' "${CALLS}" || fail "the write-failure case should get past stopping cnode"
grep -qx 'systemctl enable --now cnode.service' "${CALLS}" ||
  fail "a failed amaru.env write after stopping cnode must start cnode again"

# --- cnode's tip is queried with the network's cardano-cli arguments -----------
cat > "${TEMP_ROOT}/bin/cardano-cli" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" > "${TEMP_ROOT}/cli-args"
printf '{"slot":1234}\n'
EOF
chmod 0755 "${TEMP_ROOT}/bin/cardano-cli"
for case in "mainnet|--mainnet" "preprod|--testnet-magic 1" "preview|--testnet-magic 2"; do
  (
    # shellcheck source=/dev/null
    . "${AMARU_HOME_DIR}/scripts/migrate-from-cnode.sh"
    AMARU_MIGRATE_CLI="${TEMP_ROOT}/bin/cardano-cli"
    CNODE_NETWORK="${case%%|*}"
    CNODE_SOCKET="/run/cnode.socket"
    assert_eq "$(amaru_migrate_cnode_slot)" "1234" "${CNODE_NETWORK} cnode slot"
    assert_eq "$(< "${TEMP_ROOT}/cli-args")" "query tip ${case#*|} --socket-path /run/cnode.socket" \
      "${CNODE_NETWORK} cardano-cli arguments"
  )
done
(
  # shellcheck source=/dev/null
  . "${AMARU_HOME_DIR}/scripts/migrate-from-cnode.sh"
  CNODE_NETWORK="dijkstra"
  amaru_migrate_cnode_slot >/dev/null 2>&1 && fail "an unsupported network must not query cnode's tip"
  true
)

printf 'amaru migrate tests passed\n'
