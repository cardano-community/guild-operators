#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154,SC2317,SC2329
# Kept configuration of a cnode deployment. A plain refresh leaves the
# operator's config and topology as they are and records what this release
# would change; -s u moves them from PraosMode to GenesisMode in place,
# keeping everything else they set and a backup; -s f replaces them. The peer
# snapshot and checkpoints are installed every time. cnode.sh only warns. A
# Dijkstra genesis the network corrected before its fork is updated the same way.
# Amaru's environment file follows the same rule, tested in
# amaru-config-update.sh.
set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

# shellcheck source=../../scripts/cnode-helper-scripts/guild-deploy.sh
. "${ROOT_DIR}/scripts/cnode-helper-scripts/guild-deploy.sh"
# shellcheck source=../../scripts/cnode-helper-scripts/deploy-cnode.sh
. "${ROOT_DIR}/scripts/cnode-helper-scripts/deploy-cnode.sh"

WARNINGS="${TEST_ROOT}/warnings"
log_progress() { :; }
log_info() { :; }
log_ok() { :; }
log_warn() { printf '%s\n' "$*" >> "${WARNINGS}"; }
err_exit() { fail "err_exit: $*"; }

NODE_HOME="${TEST_ROOT}/node"
FILES="${NODE_HOME}/files"

# Preview's files with another config, as a release could ship them: with a trust
# threshold, as the network pin tool sets one for a small peer snapshot, and the
# same in the nested format of cardano-node 12.
SHIPPED="${TEST_ROOT}/shipped"
mkdir -p "${SHIPPED}/threshold" "${SHIPPED}/nested"
cp "${ROOT_DIR}/files/configs/cnode/preview/"*.json "${SHIPPED}/threshold/"
cp "${ROOT_DIR}/files/configs/cnode/preview/"*.json "${SHIPPED}/nested/"
jq '.MinBigLedgerPeersForTrustedState = 3' "${ROOT_DIR}/files/configs/cnode/preview/config.json" > "${SHIPPED}/threshold/config.json"
jq '{Version: 2, MinNodeVersion, Configuration: {
    Consensus: {ConsensusMode},
    HermodTracing: {TraceOptions, TraceOptionNodeName},
    Network: {MinBigLedgerPeersForTrustedState},
    Protocol: with_entries(select(.key | endswith("GenesisFile") and . != "DijkstraGenesisFile")),
    Testing: {DijkstraGenesisFile}
  }}' "${SHIPPED}/threshold/config.json" > "${SHIPPED}/nested/config.json"

# Stage the shipped files for $1 as a refresh does: *.json.tmp with this
# deployment's paths.
stage() { # $1 = network, or one of the folders in SHIPPED
  local source="${ROOT_DIR}/files/configs/cnode/$1" name
  [[ ! -d "${SHIPPED}/$1" ]] || source="${SHIPPED}/$1"
  for name in alonzo-genesis.json byron-genesis.json conway-genesis.json shelley-genesis.json \
              dijkstra-genesis.json topology.json config.json peer-snapshot.json checkpoints.json; do
    [[ -f "${source}/${name}" ]] || continue
    sed -e "s@/opt/cardano/cnode@${NODE_HOME}@g" "${source}/${name}" > "${FILES}/${name}.tmp"
  done
  sed -e "s@/opt/cardano/cnode@${NODE_HOME}@g" "${source}/db-sync-config.json" > "${FILES}/dbsync.json.tmp"
}

# A deployment made before the switch: the shipped files as they were, in
# PraosMode with bootstrap peers and the old LedgerDB layout, plus the
# operator's own relays and settings.
old_deployment() { # $1 = network
  rm -rf -- "${NODE_HOME}" "${WARNINGS}"
  mkdir -p "${FILES}"
  NETWORK="$1"
  stage "$1"
  local name
  for name in alonzo-genesis.json byron-genesis.json conway-genesis.json shelley-genesis.json dijkstra-genesis.json dbsync.json; do
    [[ -f "${FILES}/${name}.tmp" ]] && cp "${FILES}/${name}.tmp" "${FILES}/${name}"
  done
  jq 'if has("Configuration") then .Configuration.Consensus.ConsensusMode = "PraosMode"
      else .ConsensusMode = "PraosMode" end |
      walk(if type == "object" then del(.CheckpointsFile, .MinBigLedgerPeersForTrustedState) else . end) |
      if (.LedgerDB.Snapshots | type) == "object" then .LedgerDB = (.LedgerDB | del(.Snapshots)) + .LedgerDB.Snapshots else . end |
      .MempoolCapacityBytesOverride = 12345' \
    "${FILES}/config.json.tmp" > "${FILES}/config.json"
  jq '.bootstrapPeers = [{address: "backbone.example", port: 3001}] |
      del(.peerSnapshotFile) | .useLedgerAfterSlot = 1 |
      .localRoots = [{accessPoints: [{address: "relay.operator.example", port: 6000}], advertise: false, trustable: false, valency: 1}]' \
    "${FILES}/topology.json.tmp" > "${FILES}/topology.json"
}

# refresh [u]: a refresh, with -s u when asked.
refresh() {
  CNODE_DEPLOY_UPDATE_CONFIG=N
  [[ "${1:-}" != u ]] || CNODE_DEPLOY_UPDATE_CONFIG=Y
  cd "${FILES}"
  cnode_deploy_install_network_files
  cd "${TEST_ROOT}"
  [[ -z "$(find "${FILES}" -name '*.tmp' -o -name '*.migrated')" ]] || fail "staged files were left behind"
}

backups() { find "${FILES}" -name '*_bkp*' | wc -l | tr -d ' '; }

# --- a mainnet relay ---------------------------------------------------------------
CNODE_DEPLOY_FORCE_CONFIG="N"
old_deployment mainnet
shipped_ulas="$(jq -r '.useLedgerAfterSlot' "${FILES}/topology.json.tmp")"
cp "${FILES}/shelley-genesis.json" "${TEST_ROOT}/operator-genesis.json"
jq '.operatorMark = true' "${TEST_ROOT}/operator-genesis.json" > "${FILES}/shelley-genesis.json"
config="${FILES}/config.json"
topology="${FILES}/topology.json"

# A plain refresh changes neither file, says what -s u would do, and records it.
cp "${config}" "${TEST_ROOT}/kept-config.json"
cp "${topology}" "${TEST_ROOT}/kept-topology.json"
refresh
cmp -s "${config}" "${TEST_ROOT}/kept-config.json" || fail "a plain refresh changed config.json"
cmp -s "${topology}" "${TEST_ROOT}/kept-topology.json" || fail "a plain refresh changed topology.json"
[[ "$(backups)" == "0" ]] || fail "a plain refresh made backups"
[[ "${PROFILE_PENDING_CONFIG_FILES}" == "files/config.json files/topology.json" ]] ||
  fail "the pending files were not recorded: '${PROFILE_PENDING_CONFIG_FILES}'"
[[ "${PROFILE_PENDING_CONFIG_REASON}" == "GenesisMode: the public bootstrap peers are being shut down" ]] ||
  fail "the pending reason was not recorded: '${PROFILE_PENDING_CONFIG_REASON}'"
grep -qF "config.json and topology.json still need these changes" "${WARNINGS}" ||
  fail "a plain refresh did not warn about the pending changes"
grep -qF -- "-s u" "${WARNINGS}" || fail "the warning does not name -s u"
cmp -s "${FILES}/peer-snapshot.json" "${ROOT_DIR}/files/configs/cnode/mainnet/peer-snapshot.json" ||
  fail "a plain refresh did not install the peer snapshot"

# The manifest carries the record for gLiveView and cnode.sh.
dispatcher_detect_node_version() { printf '11.1.3'; }
NODE_IMPLEMENTATION=cnode BRANCH=test G_ACCOUNT=cardano-community NODE_SERVICE=cnode
DEPLOYMENT_FILE="${NODE_HOME}/.deployment.json"
dispatcher_write_manifest deployed N
[[ "$(jq -c '.pendingConfigUpdate' "${DEPLOYMENT_FILE}")" == \
   '{"reason":"GenesisMode: the public bootstrap peers are being shut down","files":["files/config.json","files/topology.json"]}' ]] ||
  fail "the manifest does not record the pending update: $(jq -c '.pendingConfigUpdate' "${DEPLOYMENT_FILE}")"
grep -qF "${NODE_HOME}/scripts/guild-deploy.sh -s u" <<< "$(dispatcher_pending_config_report)" ||
  fail "the end of the deployment does not repeat the pending update"

# -s u makes the changes.
stage mainnet
rm -f "${WARNINGS}"
refresh u
[[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "-s u left files pending"
dispatcher_write_manifest deployed N
jq -e 'has("pendingConfigUpdate") | not' "${DEPLOYMENT_FILE}" >/dev/null || fail "the manifest still records a pending update after -s u"
[[ -z "$(dispatcher_pending_config_report)" ]] || fail "the end of the deployment reports a pending update after -s u"
[[ "$(jq -r '.ConsensusMode' "${config}")" == "GenesisMode" ]] || fail "mainnet config is not in GenesisMode"
[[ "$(jq -r '.CheckpointsFile' "${config}")" == "${FILES}/checkpoints.json" ]] || fail "mainnet config does not use the checkpoints"
[[ "$(jq -r '.MempoolCapacityBytesOverride' "${config}")" == "12345" ]] || fail "the operator's own setting was lost"
jq -e 'has("PeerSharing") | not' "${config}" >/dev/null || fail "peer sharing was set on a relay that reads ledger peers"
[[ "$(jq -c '.LedgerDB.Snapshots' "${config}")" == '{"NumOfDiskSnapshots":2,"SlotOffset":0,"SnapshotInterval":43200}' ]] ||
  fail "LedgerDB snapshot options did not move into LedgerDB.Snapshots"
jq -e '.LedgerDB | has("NumOfDiskSnapshots", "SnapshotInterval", "SlotOffset") | not' "${config}" >/dev/null ||
  fail "LedgerDB snapshot options are set twice, which the node refuses"
jq -e 'has("bootstrapPeers") | not' "${topology}" >/dev/null || fail "bootstrap peers are still there"
[[ "$(jq -r '.localRoots[0].accessPoints[0].address' "${topology}")" == "relay.operator.example" ]] || fail "the operator's relay was lost"
[[ "$(jq -r '.localRoots[0].trustable' "${topology}")" == "false" ]] || fail "a relay's local roots were made trustable"
[[ "$(jq -r '.peerSnapshotFile' "${topology}")" == "peer-snapshot.json" ]] || fail "no peer snapshot in the topology"
[[ "$(jq -r '.useLedgerAfterSlot' "${topology}")" == "${shipped_ulas}" ]] || fail "useLedgerAfterSlot does not follow the snapshot"
cmp -s "${FILES}/peer-snapshot.json" "${ROOT_DIR}/files/configs/cnode/mainnet/peer-snapshot.json" || fail "peer snapshot not installed"
cmp -s "${FILES}/checkpoints.json" "${ROOT_DIR}/files/configs/cnode/mainnet/checkpoints.json" || fail "checkpoints not installed"
jq -e '.operatorMark' "${FILES}/shelley-genesis.json" >/dev/null || fail "an existing genesis file was replaced without -s f"
[[ "$(backups)" == "2" ]] || fail "expected a backup of config.json and topology.json, found $(backups)"
[[ "$(jq -r '.ConsensusMode' "$(find "${FILES}" -name 'config.json_bkp*')")" == "PraosMode" ]] || fail "the backup is not the old config"

jq -e 'has("DijkstraGenesisFile") | not' "${config}" >/dev/null || fail "mainnet got a Dijkstra genesis, which it does not have yet"

# A second refresh changes nothing, makes no new backups and has nothing pending.
before="$(cat "${config}" "${topology}" | sha256sum)"
stage mainnet
refresh u
[[ "$(cat "${config}" "${topology}" | sha256sum)" == "${before}" ]] || fail "a second refresh changed the files"
[[ "$(backups)" == "2" ]] || fail "a second refresh made new backups"
stage mainnet
refresh
[[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "an updated deployment still has files pending"

# A newer snapshot is no change to make: the topology keeps its slot.
jq '.useLedgerAfterSlot = 1000' "${topology}" > "${topology}.next" && mv "${topology}.next" "${topology}"
stage mainnet
refresh
[[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "an older useLedgerAfterSlot made the topology pending"
stage mainnet
refresh u
[[ "$(jq -r '.useLedgerAfterSlot' "${topology}")" == "1000" ]] || fail "-s u moved useLedgerAfterSlot of a topology that reads the snapshot"
jq ".useLedgerAfterSlot = ${shipped_ulas}" "${topology}" > "${topology}.next" && mv "${topology}.next" "${topology}"

# A config that cannot be read is reported on a plain refresh, and stops -s u.
stage mainnet
printf 'not json\n' > "${config}"
rm -f "${WARNINGS}"
refresh 2>/dev/null
grep -qF "Could not read config.json" "${WARNINGS}" || fail "an unreadable config.json was not reported"
stage mainnet
( refresh u ) 2>/dev/null && fail "-s u went on with an unreadable config.json"
rm -f -- "${FILES}"/*.tmp "${FILES}"/*.migrated

# --- a block producer: ledger peers off, only its own relays -------------------------
old_deployment preprod
jq '.useLedgerAfterSlot = -1 | .publicRoots = [] |
    .localRoots = [
      {accessPoints: [{address: "relay1.operator.example", port: 6000}], advertise: false, trustable: true, valency: 1},
      {accessPoints: [{address: "relay2.operator.example", port: 6000}], advertise: false, trustable: false, valency: 1}
    ]' "${FILES}/topology.json" > "${FILES}/topology.next" && mv "${FILES}/topology.next" "${FILES}/topology.json"
refresh u
topology="${FILES}/topology.json"
jq -e '[.localRoots[].trustable] | all' "${topology}" >/dev/null || fail "a block producer's local roots are not all trustable"
[[ "$(jq -r '.useLedgerAfterSlot' "${topology}")" == "-1" ]] || fail "a block producer's ledger peers were turned on"
jq -e 'has("peerSnapshotFile") | not' "${topology}" >/dev/null || fail "a block producer got a peer snapshot"
jq -e 'has("bootstrapPeers") | not' "${topology}" >/dev/null || fail "a block producer kept bootstrap peers"
[[ "$(jq '.localRoots | length' "${topology}")" == "2" ]] || fail "a block producer's relays changed"
jq -e 'has("CheckpointsFile") | not' "${FILES}/config.json" >/dev/null || fail "preprod has no checkpoints to use"
[[ ! -e "${FILES}/checkpoints.json" ]] || fail "preprod got a checkpoints file"

# With ledger peers off, a node without pool keys syncs only when peer sharing is
# off too. -s u turns it off in either config layout and keeps the operator's own
# value; a plain refresh does not ask for it, because pool keys turn it off as well.
for spec in preprod:.PeerSharing nested:.Configuration.Network.PeerSharing; do
  network="${spec%%:*}" key="${spec#*:}"
  old_deployment "${network}"
  jq '.useLedgerAfterSlot = -1' "${FILES}/topology.json" > "${FILES}/next" && mv "${FILES}/next" "${FILES}/topology.json"
  refresh u
  jq -e "${key} == false" "${config}" >/dev/null || fail "${network}: -s u left peer sharing on with ledger peers off"
  jq "${key} = true" "${config}" > "${FILES}/next" && mv "${FILES}/next" "${config}"
  stage "${network}"
  refresh u
  jq -e "${key} == true" "${config}" >/dev/null || fail "${network}: -s u replaced the operator's PeerSharing"
  jq "del(${key})" "${config}" > "${FILES}/next" && mv "${FILES}/next" "${config}"
  stage "${network}"
  refresh
  [[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "${network}: a config without PeerSharing is pending"
done

# A block producer without local roots has nobody to sync from: leave it and say so.
old_deployment preprod
jq '.useLedgerAfterSlot = -1 | .localRoots = []' "${FILES}/topology.json" > "${FILES}/topology.next" &&
  mv "${FILES}/topology.next" "${FILES}/topology.json"
cp "${FILES}/topology.json" "${TEST_ROOT}/peerless.json"
refresh u
cmp -s "${FILES}/topology.json" "${TEST_ROOT}/peerless.json" || fail "a topology without peers was changed"
grep -qF "has no local roots" "${WARNINGS}" || fail "a topology without peers was not reported"

# --- a shipped trust threshold, in either config layout -------------------------------
old_deployment threshold
refresh u
[[ "$(jq -r '.ConsensusMode' "${FILES}/config.json")" == "GenesisMode" ]] || fail "the flat config is not in GenesisMode"
[[ "$(jq -r '.MinBigLedgerPeersForTrustedState' "${FILES}/config.json")" == "3" ]] ||
  fail "the flat config did not get the shipped trust threshold"

old_deployment nested
refresh u
[[ "$(jq -r '.Configuration.Consensus.ConsensusMode' "${FILES}/config.json")" == "GenesisMode" ]] || fail "the nested config is not in GenesisMode"
[[ "$(jq -r '.Configuration.Network.MinBigLedgerPeersForTrustedState' "${FILES}/config.json")" == "3" ]] ||
  fail "the nested config did not get the shipped trust threshold"
jq -e 'has("ConsensusMode") | not' "${FILES}/config.json" >/dev/null || fail "a flat key was added to a nested config"

# A config in another layout than the shipped one is left alone, with a warning.
old_deployment nested
jq '{ConsensusMode: "PraosMode", Protocol: "Cardano"}' "${FILES}/config.json" > "${FILES}/config.next" &&
  mv "${FILES}/config.next" "${FILES}/config.json"
refresh u
[[ "$(jq -r '.ConsensusMode' "${FILES}/config.json")" == "PraosMode" ]] || fail "a config in another layout was changed"
grep -qF "another layout" "${WARNINGS}" || fail "a config in another layout was not reported"

# --- the Dijkstra genesis cardano-node 12 needs ---------------------------------------
# A config from before that release names none. A plain refresh installs the file,
# leaves the config alone and says why it has to change; -s u adds the key.
old_deployment preview
jq 'del(.DijkstraGenesisFile)' "${FILES}/config.json" > "${FILES}/config.next" && mv "${FILES}/config.next" "${FILES}/config.json"
rm -f "${FILES}/dijkstra-genesis.json"
cp "${FILES}/config.json" "${TEST_ROOT}/no-dijkstra.json"
refresh
cmp -s "${FILES}/config.json" "${TEST_ROOT}/no-dijkstra.json" || fail "a plain refresh added the Dijkstra genesis to config.json"
cmp -s "${FILES}/dijkstra-genesis.json" "${ROOT_DIR}/files/configs/cnode/preview/dijkstra-genesis.json" || fail "the Dijkstra genesis was not installed"
[[ "${PROFILE_PENDING_CONFIG_REASON}" == "cardano-node 12 does not start unless config.json names a Dijkstra genesis. GenesisMode: the public bootstrap peers are being shut down" ]] ||
  fail "the reason leaves out the Dijkstra genesis: '${PROFILE_PENDING_CONFIG_REASON}'"
grep -qF "config.json names no Dijkstra genesis" "${WARNINGS}" || fail "the missing Dijkstra genesis was not reported"
stage preview
refresh u
[[ "$(jq -r '.DijkstraGenesisFile' "${FILES}/config.json")" == "${FILES}/dijkstra-genesis.json" ]] || fail "-s u did not add the Dijkstra genesis"
[[ "$(jq -r '.ConsensusMode' "${FILES}/config.json")" == "GenesisMode" ]] || fail "-s u added only the Dijkstra genesis"
[[ "$(backups)" == "2" ]] || fail "expected one backup of each file, found $(backups)"
cmp -s "$(find "${FILES}" -name 'config.json_bkp*')" "${TEST_ROOT}/no-dijkstra.json" || fail "the backup is not the operator's config"

# Only the genesis is missing: GenesisMode is no reason, and one that is named
# already stays, wherever it is.
jq 'del(.DijkstraGenesisFile)' "${FILES}/config.json" > "${FILES}/config.next" && mv "${FILES}/config.next" "${FILES}/config.json"
stage preview
refresh
[[ "${PROFILE_PENDING_CONFIG_FILES}|${PROFILE_PENDING_CONFIG_REASON}" == \
   "files/config.json|cardano-node 12 does not start unless config.json names a Dijkstra genesis" ]] ||
  fail "pending for the Dijkstra genesis alone: '${PROFILE_PENDING_CONFIG_FILES}|${PROFILE_PENDING_CONFIG_REASON}'"
jq '.DijkstraGenesisFile = "/operator/dijkstra.json"' "${FILES}/config.json" > "${FILES}/config.next" && mv "${FILES}/config.next" "${FILES}/config.json"
stage preview
refresh u
[[ "$(jq -r '.DijkstraGenesisFile' "${FILES}/config.json")" == "/operator/dijkstra.json" ]] || fail "-s u replaced the operator's Dijkstra genesis"

# The nested format has the key under Testing, and under Protocol from version 5.
for spec in 2:Testing 5:Protocol; do
  old_deployment nested
  jq --argjson version "${spec%%:*}" '.Version = $version | del(.Configuration.Testing.DijkstraGenesisFile, .Configuration.Testing.DijkstraGenesisHash)' \
    "${FILES}/config.json" > "${FILES}/config.next" && mv "${FILES}/config.next" "${FILES}/config.json"
  refresh u
  [[ "$(jq -c '[paths(scalars) | select(.[-1] == "DijkstraGenesisFile")]' "${FILES}/config.json")" == \
     "[[\"Configuration\",\"${spec#*:}\",\"DijkstraGenesisFile\"]]" ]] || fail "format version ${spec%%:*}: the Dijkstra genesis is in the wrong place"
done

# --- a corrected Dijkstra genesis -------------------------------------------------------
# cardano-node 12.0.1 corrected minPoolMargin before preview forked. A plain refresh
# keeps the installed file and says so; -s u installs the shipped one, byte for byte,
# because the node checks its hash.
shipped_genesis="${ROOT_DIR}/files/configs/cnode/preview/dijkstra-genesis.json"
[[ "$(jq -c '.minPoolMargin' "${shipped_genesis}")" == "0" ]] || fail "preview ships the old minimum pool margin"
old_deployment preview
refresh u
rm -f "${FILES}"/*_bkp* "${WARNINGS}"
sed 's/"minPoolMargin": 0,/"minPoolMargin": 0.015,/' "${shipped_genesis}" > "${FILES}/dijkstra-genesis.json"
cp "${FILES}/dijkstra-genesis.json" "${TEST_ROOT}/old-genesis.json"
! cmp -s "${TEST_ROOT}/old-genesis.json" "${shipped_genesis}" || fail "the old genesis is the shipped one"
stage preview
refresh
cmp -s "${FILES}/dijkstra-genesis.json" "${TEST_ROOT}/old-genesis.json" || fail "a plain refresh replaced the Dijkstra genesis"
[[ "${PROFILE_PENDING_CONFIG_FILES}|${PROFILE_PENDING_CONFIG_REASON}" == \
   "files/dijkstra-genesis.json|preview corrected its Dijkstra genesis, and a node with the old one can leave the chain after the hard fork" ]] ||
  fail "pending for a corrected genesis: '${PROFILE_PENDING_CONFIG_FILES}|${PROFILE_PENDING_CONFIG_REASON}'"
grep -qF "preview corrected its Dijkstra genesis" "${WARNINGS}" || fail "the corrected genesis was not reported"
stage preview
refresh u
cmp -s "${FILES}/dijkstra-genesis.json" "${shipped_genesis}" || fail "-s u did not install the corrected genesis"
[[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "-s u left the corrected genesis pending"
[[ "$(backups)" == "1" ]] || fail "expected one backup, of the genesis, found $(backups)"
cmp -s "$(find "${FILES}" -name 'dijkstra-genesis.json_bkp*')" "${TEST_ROOT}/old-genesis.json" || fail "the backup is not the old genesis"
stage preview
refresh
[[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "the corrected genesis is still pending"

# A restarted testnet is another chain: its Shelley genesis differs too, and the
# deployment keeps every genesis file until -s f.
old_deployment preview
refresh u
rm -f "${WARNINGS}"
for name in shelley-genesis.json dijkstra-genesis.json; do
  jq '.oldChain = true' "${FILES}/${name}" > "${FILES}/genesis.next" && mv "${FILES}/genesis.next" "${FILES}/${name}"
done
for mode in "" u; do
  stage preview
  refresh ${mode}
  jq -e '.oldChain' "${FILES}/dijkstra-genesis.json" >/dev/null || fail "a restarted network replaced the Dijkstra genesis alone"
  [[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "a restarted network's genesis is pending: ${PROFILE_PENDING_CONFIG_FILES}"
done

# --- only the missing file is installed --------------------------------------------
old_deployment preview
rm -f "${FILES}/conway-genesis.json"
cp "${FILES}/topology.json" "${TEST_ROOT}/preview-topology.json"
refresh
[[ -f "${FILES}/conway-genesis.json" ]] || fail "a missing genesis file was not installed"
[[ "$(jq -r '.localRoots[0].accessPoints[0].address' "${FILES}/topology.json")" == "relay.operator.example" ]] ||
  fail "a missing genesis file replaced the operator's topology"

# --- a forced overwrite installs the shipped files ------------------------------------
old_deployment mainnet
CNODE_DEPLOY_FORCE_CONFIG="Y"
refresh u
CNODE_DEPLOY_FORCE_CONFIG="N"
[[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "-s f left files pending"
cmp -s "${FILES}/topology.json" <(sed -e "s@/opt/cardano/cnode@${NODE_HOME}@g" "${ROOT_DIR}/files/configs/cnode/mainnet/topology.json") ||
  fail "-s f did not install the shipped topology"
[[ "$(jq -r '.MempoolCapacityBytesOverride' "${FILES}/config.json")" == "67108864" ]] || fail "-s f did not install the shipped config"

# --- a new deployment ----------------------------------------------------------------
rm -rf -- "${NODE_HOME}"
mkdir -p "${FILES}"
NETWORK=preview
stage preview
refresh
for name in alonzo-genesis.json byron-genesis.json conway-genesis.json dijkstra-genesis.json shelley-genesis.json \
            topology.json config.json dbsync.json peer-snapshot.json checkpoints.json; do
  [[ -f "${FILES}/${name}" ]] || fail "a new deployment has no ${name}"
done
[[ "$(backups)" == "0" ]] || fail "a new deployment made backups"

# --- cnode.sh before every start ----------------------------------------------------
# It only warns: the node starts as it is, also under systemd.
eval "$(sed -n '/^check_genesis_topology() {/,/^}/p' "${ROOT_DIR}/scripts/cnode-helper-scripts/cnode.sh")"
eval "$(sed -n '/^check_pending_config() {/,/^}/p' "${ROOT_DIR}/scripts/cnode-helper-scripts/cnode.sh")"
declare -F check_genesis_topology check_pending_config >/dev/null || fail "cnode.sh has no start checks"
rm -rf -- "${NODE_HOME}"
mkdir -p "${FILES}" "${NODE_HOME}/priv/pool/pool1"
CONFIG="${FILES}/config.json"
TOPOLOGY="${FILES}/topology.json"
POOL_FOLDER="${NODE_HOME}/priv/pool" POOL_NAME="pool1"
POOL_OPCERT_FILENAME="op.cert" POOL_VRF_SK_FILENAME="vrf.skey" POOL_HOTKEY_SK_FILENAME="hot.skey"
touch "${POOL_FOLDER}/pool1/op.cert" "${POOL_FOLDER}/pool1/vrf.skey" "${POOL_FOLDER}/pool1/hot.skey"
cp "${ROOT_DIR}/files/configs/cnode/preprod/config.json" "${CONFIG}"
jq '.useLedgerAfterSlot = -1 | .bootstrapPeers = [{address: "backbone.example", port: 3001}]' \
  "${ROOT_DIR}/files/configs/cnode/preprod/topology.json" > "${TOPOLOGY}"
cp "${TOPOLOGY}" "${TEST_ROOT}/bp-untrusted.json"
output="$(check_genesis_topology)" || fail "check_genesis_topology failed, which would stop the start"
grep -qF "may wait in PreSyncing" <<< "${output}" || fail "cnode.sh did not warn about untrusted local roots"
grep -qF -- "-s u" <<< "${output}" || fail "cnode.sh did not say how to fix the topology"
cmp -s "${TOPOLOGY}" "${TEST_ROOT}/bp-untrusted.json" || fail "cnode.sh changed the topology"
[[ "$(backups)" == "0" ]] || fail "cnode.sh made a backup"
jq 'del(.bootstrapPeers) | .localRoots[].trustable = true' "${TOPOLOGY}" > "${TOPOLOGY}.next" && mv "${TOPOLOGY}.next" "${TOPOLOGY}"
[[ -z "$(check_genesis_topology)" ]] || fail "cnode.sh warned about a topology that is right"

# A block producer that reads ledger peers is told, not changed.
jq '.useLedgerAfterSlot = 100' "${TOPOLOGY}" > "${TOPOLOGY}.next" && mv "${TOPOLOGY}.next" "${TOPOLOGY}"
cp "${TOPOLOGY}" "${TEST_ROOT}/bp-relay-layout.json"
grep -qF "connects to public relays" <<< "$(check_genesis_topology)" || fail "cnode.sh did not warn about a block producer on ledger peers"
cmp -s "${TOPOLOGY}" "${TEST_ROOT}/bp-relay-layout.json" || fail "cnode.sh changed a block producer that reads ledger peers"

# PraosMode, as in a config.json that was not moved over, is left alone.
jq '.ConsensusMode = "PraosMode"' "${ROOT_DIR}/files/configs/cnode/preprod/config.json" > "${CONFIG}"
jq '.useLedgerAfterSlot = -1 | .localRoots[].trustable = false' "${TOPOLOGY}" > "${TOPOLOGY}.next" && mv "${TOPOLOGY}.next" "${TOPOLOGY}"
cp "${TOPOLOGY}" "${TEST_ROOT}/praos-topology.json"
[[ -z "$(check_genesis_topology)" ]] || fail "cnode.sh spoke about a PraosMode node"
cmp -s "${TOPOLOGY}" "${TEST_ROOT}/praos-topology.json" || fail "cnode.sh changed a PraosMode topology"

# The genesis hashes are written before every start, the Dijkstra one next to the
# file it belongs to in each config format. dbsync.sh has the same function.
CCLI="${TEST_ROOT}/fake-cli"
printf '#!/usr/bin/env bash\ncase "$*" in *dijkstra*) echo d1;; *byron*) echo b1;; *) echo c1;; esac\n' > "${CCLI}"
chmod 0755 "${CCLI}"
BYRON_GENESIS_JSON="${FILES}/byron-genesis.json" GENESIS_JSON="${FILES}/shelley-genesis.json"
ALONZO_GENESIS_JSON="${FILES}/alonzo-genesis.json" CONWAY_GENESIS_JSON="${FILES}/conway-genesis.json"
DIJKSTRA_GENESIS_JSON="${FILES}/dijkstra-genesis.json"
printf '{}\n' > "${DIJKSTRA_GENESIS_JSON}"
for script in cnode.sh dbsync.sh; do
  eval "$(sed -n '/^check_config_sanity() {/,/^}/p' "${ROOT_DIR}/scripts/cnode-helper-scripts/${script}")"
  for spec in flat Testing Protocol; do
    if [[ "${spec}" == "flat" ]]; then
      cp "${ROOT_DIR}/files/configs/cnode/preview/config.json" "${CONFIG}"
      jq '. + {ByronGenesisHash: "b1", ShelleyGenesisHash: "c1", AlonzoGenesisHash: "c1", ConwayGenesisHash: "c1", DijkstraGenesisHash: "d1"}' "${CONFIG}" > "${TEST_ROOT}/expected.json"
    else
      jq -n --arg s "${spec}" '{Configuration: ({Protocol: {ConwayGenesisFile: "c"}, Testing: {}} | .[$s].DijkstraGenesisFile = "d")}' > "${CONFIG}"
      jq --arg s "${spec}" '.Configuration.Protocol += {ByronGenesisHash: "b1", ShelleyGenesisHash: "c1", AlonzoGenesisHash: "c1", ConwayGenesisHash: "c1"} |
        .Configuration[$s].DijkstraGenesisHash = "d1"' "${CONFIG}" > "${TEST_ROOT}/expected.json"
    fi
    check_config_sanity
    [[ "$(jq -cS . "${CONFIG}")" == "$(jq -cS . "${TEST_ROOT}/expected.json")" ]] || fail "${script}: genesis hashes in a ${spec} config: $(jq -c . "${CONFIG}")"
    # With the right hashes in place the file is not written again: gLiveView takes
    # a config.json that is newer than the node for a change that needs a restart.
    # A rewrite puts a new file in its place, so it would lose the second name.
    ln -f "${CONFIG}" "${TEST_ROOT}/same-config"
    check_config_sanity
    [[ "${CONFIG}" -ef "${TEST_ROOT}/same-config" ]] || fail "${script}: rewrote a ${spec} config that has the right genesis hashes"
  done
done

# The pending update the last refresh recorded.
CNODE_HOME="${NODE_HOME}"
[[ -z "$(check_pending_config)" ]] || fail "cnode.sh warned without a manifest"
jq -n '{schemaVersion: 1, pendingConfigUpdate: {reason: "GenesisMode: test", files: ["files/config.json", "files/topology.json"]}}' \
  > "${NODE_HOME}/.deployment.json"
output="$(check_pending_config)" || fail "check_pending_config failed, which would stop the start"
[[ "${output}" == "WARN: files/config.json, files/topology.json still need this release's changes (GenesisMode: test). Run guild-deploy.sh -s u"* ]] ||
  fail "cnode.sh pending warning: ${output}"
jq '.pendingConfigUpdate.files = ["files/topology.json"]' "${NODE_HOME}/.deployment.json" > "${TEST_ROOT}/m" &&
  mv "${TEST_ROOT}/m" "${NODE_HOME}/.deployment.json"
[[ "$(check_pending_config)" == "WARN: files/topology.json still needs this release's changes"* ]] || fail "cnode.sh pending warning for one file"
jq 'del(.pendingConfigUpdate)' "${NODE_HOME}/.deployment.json" > "${TEST_ROOT}/m" && mv "${TEST_ROOT}/m" "${NODE_HOME}/.deployment.json"
[[ -z "$(check_pending_config)" ]] || fail "cnode.sh warned without a pending update"

printf 'cnode-genesis-migration: PASS\n'
