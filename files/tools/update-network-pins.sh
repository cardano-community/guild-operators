#!/usr/bin/env bash
# Update a network's data from what its operators publish.
#
#   files/tools/update-network-pins.sh <mainnet|preprod|preview>
#     [--summary FILE] [--notice FILE]
#
# Every network gets its peer snapshot, useLedgerAfterSlot and checkpoints from
# the book, copied into this repository, and always runs GenesisMode without
# bootstrap peers.
#
# Only the network data and the genesis files change: the config and the binary
# pins are Guild's own. The genesis files are compared and copied byte for byte.
# A genesis the book's config names and Guild's doesn't is not added, as it needs
# a config entry and a node that reads it: the summary and the notice say so. The
# notice is also written when nothing else changed; its first line is a title.
#
# Nothing in the repository changes unless every step succeeds. The working
# tree is left for a person, or the pins workflow, to review. Running it twice
# in a row changes nothing.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
BOOK_BASE="${PINS_BOOK_BASE:-https://book.world.dev.cardano.org/environments}"
NODE_FILES="/opt/cardano/cnode/files"
# The node's default for MinBigLedgerPeersForTrustedState.
DEFAULT_TRUSTED_PEERS=5

die() {
  printf 'update-network-pins: %s\n' "$*" >&2
  exit 1
}

USAGE="usage: update-network-pins.sh <mainnet|preprod|preview> [--summary FILE] [--notice FILE]"
NETWORK="${1:-}"
SUMMARY=""
NOTICE=""
(( $# == 0 )) || shift
while (( $# > 0 )); do
  case "$1" in
    --summary) SUMMARY="${2:?--summary needs a file}" ;;
    --notice) NOTICE="${2:?--notice needs a file}" ;;
    *) die "${USAGE}" ;;
  esac
  shift 2
done
case "${NETWORK}" in
  mainnet|preprod|preview) BOOK_URL="${BOOK_BASE}/${NETWORK}" ;;
  *) die "${USAGE}" ;;
esac

CONFIG_DIR="${ROOT}/files/configs/cnode/${NETWORK}"
[[ -d "${CONFIG_DIR}" ]] || die "no configuration for ${NETWORK} in this checkout"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/guild-network-pins.XXXXXX")"
trap 'rm -rf -- "${STAGE}"' EXIT
mkdir "${STAGE}/book" "${STAGE}/new"

fetch() { # $1 = URL, $2 = destination
  curl --fail --silent --show-error --location --retry 2 --max-time 600 \
    --output "$2" "$1"
}

# Formatting alone, such as 2 and 2.0, must not count as a change.
canonical() {
  jq -S 'walk(if type == "number" then . + 0 else . end)' "$1"
}

same_json() {
  [[ -f "$1" && -f "$2" ]] && [[ "$(canonical "$1")" == "$(canonical "$2")" ]]
}

CONFIG_CHANGED=()
CONFIG_REMOVED=()
GENESIS_CHANGED=()
GENESIS_NEW=()

# Stage $1 (a file in ${STAGE}) as the new copy of $2 (its name in CONFIG_DIR)
# when it differs from what the repository has.
stage_if_changed() {
  if ! same_json "$1" "${CONFIG_DIR}/$2"; then
    cp "$1" "${STAGE}/new/$2"
    CONFIG_CHANGED+=("$2")
  fi
}

# ---- what the network publishes ----------------------------------------------
fetch "${BOOK_URL}/config.json" "${STAGE}/book/config.json" ||
  die "could not read the ${NETWORK} config from the book"
fetch "${BOOK_URL}/topology.json" "${STAGE}/book/topology.json" ||
  die "could not read the ${NETWORK} topology from the book"
jq -e . "${STAGE}/book/config.json" >/dev/null || die "the book's config is not valid JSON"
jq -e . "${STAGE}/book/topology.json" >/dev/null || die "the book's topology is not valid JSON"

# ---- genesis files ----------------------------------------------------------------
genesis_files() {
  jq -r '[.. | objects | to_entries[] | select(.key | endswith("GenesisFile")) | .value | split("/") | last] | .[]' "$1"
}

# The hash the book's config gives for a genesis file, if it gives one. The Byron
# hash is not taken from the bytes of the file, so there is none to compare.
published_hash() { # $1 = file name
  [[ "$1" != "byron-genesis.json" ]] || return 0
  jq -r --arg key "${1%%-*}genesishash" '
    [.. | objects | to_entries[] | select((.key | ascii_downcase) == $key) | .value | strings][0] // empty
  ' "${STAGE}/book/config.json"
}

GUILD_GENESIS_FILES="$(genesis_files "${CONFIG_DIR}/config.json")" || die "could not read ${NETWORK}'s config"
BOOK_GENESIS_FILES="$(genesis_files "${STAGE}/book/config.json")" ||
  die "could not read the genesis files in the book's ${NETWORK} config"
while IFS= read -r name; do
  [[ -n "${name}" ]] || continue
  grep -qxF -- "${name}" <<< "${GUILD_GENESIS_FILES}" || GENESIS_NEW+=("${name}")
done <<< "${BOOK_GENESIS_FILES}"

# The genesis files must be the published bytes: nodes and Dingo's database check
# the hash of the file as it is.
for path in "${CONFIG_DIR}"/*-genesis.json; do
  [[ -f "${path}" ]] || continue
  name="${path##*/}"
  fetch "${BOOK_URL}/${name}" "${STAGE}/book/${name}" ||
    die "could not read ${name} for ${NETWORK} from the book"
  jq -e . "${STAGE}/book/${name}" >/dev/null || die "the book's ${name} is not valid JSON"
  cmp -s "${STAGE}/book/${name}" "${path}" && continue
  hash="$(published_hash "${name}")" || die "could not read the hash of ${name} in the book's config"
  [[ -z "${hash}" || "$(b2sum -l 256 < "${STAGE}/book/${name}" | cut -d' ' -f1)" == "${hash}" ]] ||
    die "the book's ${NETWORK} ${name} does not match the hash in the book's config"
  cp "${STAGE}/book/${name}" "${STAGE}/new/${name}"
  CONFIG_CHANGED+=("${name}")
  GENESIS_CHANGED+=("${name}")
done

# A network can correct the genesis of a later era before it gets there; only
# another Byron or Shelley genesis means a new chain.
RESPIN="N"
for name in ${GENESIS_CHANGED[@]+"${GENESIS_CHANGED[@]}"}; do
  [[ ! "${name}" =~ ^(byron|shelley)- ]] || RESPIN="Y"
done

# ---- peer snapshot ----------------------------------------------------------------
# The network magic comes from the genesis this change deploys.
MAGIC_SOURCE="${CONFIG_DIR}/shelley-genesis.json"
[[ -f "${STAGE}/new/shelley-genesis.json" ]] && MAGIC_SOURCE="${STAGE}/new/shelley-genesis.json"
MAGIC="$(jq -er '.networkMagic | numbers' "${MAGIC_SOURCE}")" || die "no networkMagic in ${NETWORK}'s shelley-genesis.json"

fetch "${BOOK_URL}/peer-snapshot.json" "${STAGE}/book/peer-snapshot.json" ||
  die "could not read peer-snapshot.json for ${NETWORK} from the book"
jq -e . "${STAGE}/book/peer-snapshot.json" >/dev/null || die "the book's peer-snapshot.json is not valid JSON"
BOOK_ULAS="$(jq -er '.useLedgerAfterSlot | numbers' "${STAGE}/book/topology.json")" ||
  die "the book's ${NETWORK} topology has no useLedgerAfterSlot"
(( BOOK_ULAS >= 0 )) || die "the book's ${NETWORK} topology turns ledger peers off (useLedgerAfterSlot ${BOOK_ULAS})"

# The node refuses to start with a snapshot of another network, or one older
# than useLedgerAfterSlot.
jq -e --argjson magic "${MAGIC}" --argjson ulas "${BOOK_ULAS}" '
  .NetworkMagic == $magic
  and (.NodeToClientVersion | type == "number")
  and (.Point | type == "object")
  and (.Point.blockPointHash | type == "string")
  and (.Point.blockPointSlot | type == "number")
  and .Point.blockPointSlot >= $ulas
  and ([.bigLedgerPools[]?.relays[]?] | length > 0)
' "${STAGE}/book/peer-snapshot.json" >/dev/null ||
  die "the book's ${NETWORK} peer snapshot is not usable: it must be for network magic ${MAGIC}, name a point at or after useLedgerAfterSlot ${BOOK_ULAS}, and list relays"

snapshot_slot() { jq -r '.Point.blockPointSlot // "none"' "$1" 2>/dev/null || printf 'none'; }
snapshot_pools() { jq -r '.bigLedgerPools | length' "$1" 2>/dev/null || printf 'none'; }
snapshot_relays() { jq -r '[.bigLedgerPools[].relays[]] | unique | length' "$1" 2>/dev/null || printf 'none'; }

OLD_SNAPSHOT="${CONFIG_DIR}/peer-snapshot.json"
OLD_SLOT="$(snapshot_slot "${OLD_SNAPSHOT}")"
OLD_POOLS="$(snapshot_pools "${OLD_SNAPSHOT}")"
OLD_RELAYS="$(snapshot_relays "${OLD_SNAPSHOT}")"
OLD_ULAS="$(jq -r '.useLedgerAfterSlot // "none"' "${CONFIG_DIR}/topology.json")"
SNAPSHOT="${STAGE}/book/peer-snapshot.json"
ULAS="${BOOK_ULAS}"
SNAPSHOT_NOTE=""
# A book that went back to an older snapshot is not followed. After a respin the
# slots start again, so the old chain's snapshot is no use, whatever its slot.
if [[ "${RESPIN}" == "Y" ]]; then
  [[ "${OLD_SLOT}" =~ ^[0-9]+$ ]] && (( OLD_SLOT > $(snapshot_slot "${SNAPSHOT}") )) &&
    SNAPSHOT_NOTE="The genesis changed, so the book's snapshot of the new chain replaces the old chain's, although its slot is lower."
elif [[ "${OLD_SLOT}" =~ ^[0-9]+$ && "${OLD_ULAS}" =~ ^[0-9]+$ ]] &&
   (( OLD_SLOT > $(snapshot_slot "${SNAPSHOT}") )); then
  SNAPSHOT="${OLD_SNAPSHOT}"
  ULAS="${OLD_ULAS}"
  SNAPSHOT_NOTE="The book's snapshot is older than the one in this repository, so the repository keeps its own."
fi
stage_if_changed "${SNAPSHOT}" "peer-snapshot.json"
NEW_SLOT="$(snapshot_slot "${SNAPSHOT}")"
NEW_POOLS="$(snapshot_pools "${SNAPSHOT}")"
NEW_RELAYS="$(snapshot_relays "${SNAPSHOT}")"

# ---- checkpoints --------------------------------------------------------------------
CHECKPOINTS_FILE="$(jq -r '[.. | objects | .CheckpointsFile? | strings][0] // empty' "${STAGE}/book/config.json")"
if [[ -n "${CHECKPOINTS_FILE}" ]]; then
  [[ "${CHECKPOINTS_FILE##*/}" == "checkpoints.json" ]] ||
    die "the book's ${NETWORK} config names checkpoints file ${CHECKPOINTS_FILE##*/}; this repository deploys checkpoints.json"
  fetch "${BOOK_URL}/checkpoints.json" "${STAGE}/book/checkpoints.json" ||
    die "could not read checkpoints.json for ${NETWORK} from the book"
  jq -e '.checkpoints | arrays | length > 0' "${STAGE}/book/checkpoints.json" >/dev/null ||
    die "the book's ${NETWORK} checkpoints.json lists no checkpoints"
  stage_if_changed "${STAGE}/book/checkpoints.json" "checkpoints.json"
elif [[ -f "${CONFIG_DIR}/checkpoints.json" ]]; then
  CONFIG_REMOVED+=("checkpoints.json")
fi

# ---- config ---------------------------------------------------------------------------
# A fresh node leaves PreSyncing only once this many big ledger peers are active.
# Each distinct relay in the snapshot is one peer, so a snapshot with fewer
# relays than the threshold would leave every new node waiting forever.
TRUSTED="${DEFAULT_TRUSTED_PEERS}"
TRUSTED_NOTE=""
if (( NEW_RELAYS < DEFAULT_TRUSTED_PEERS )); then
  TRUSTED="${NEW_RELAYS}"
  TRUSTED_NOTE="The snapshot has only ${NEW_RELAYS} distinct relay addresses, fewer than the ${DEFAULT_TRUSTED_PEERS} big ledger peers a node waits for before it syncs, so MinBigLedgerPeersForTrustedState is set to ${TRUSTED}. A fresh node then trusts the snapshot's relays alone."
fi

# Guild's own config, with only the network data the book decides: GenesisMode on
# every network, and no hashes Guild doesn't need.
jq --arg checkpoints "${CHECKPOINTS_FILE:+${NODE_FILES}/checkpoints.json}" \
  --argjson trusted "${TRUSTED}" --argjson default "${DEFAULT_TRUSTED_PEERS}" '
  if $checkpoints == "" then del(.CheckpointsFile) else .CheckpointsFile = $checkpoints end |
  del(.CheckpointsFileHash) |
  .ConsensusMode = "GenesisMode" |
  if $trusted == $default and (.MinBigLedgerPeersForTrustedState // $default) == $default
  then del(.MinBigLedgerPeersForTrustedState)
  else .MinBigLedgerPeersForTrustedState = $trusted end
' "${CONFIG_DIR}/config.json" > "${STAGE}/config.json" || die "could not update ${NETWORK}'s config"
stage_if_changed "${STAGE}/config.json" "config.json"

# ---- topology: the book's ledger settings with Guild's local roots --------------------
jq --slurpfile guild "${CONFIG_DIR}/topology.json" --argjson ulas "${ULAS}" '
  del(.bootstrapPeers) |
  .localRoots = $guild[0].localRoots |
  .peerSnapshotFile = "peer-snapshot.json" |
  .useLedgerAfterSlot = $ulas
' "${STAGE}/book/topology.json" > "${STAGE}/topology.json" ||
  die "could not apply Guild's local roots to the book's topology"
stage_if_changed "${STAGE}/topology.json" "topology.json"

# ---- everything worked, so update the checkout ----------------------------------
for path in "${STAGE}/new"/*; do
  [[ -e "${path}" ]] || continue
  cp "${path}" "${CONFIG_DIR}/${path##*/}"
done
for name in ${CONFIG_REMOVED[@]+"${CONFIG_REMOVED[@]}"}; do
  rm -f -- "${CONFIG_DIR:?}/${name}"
done

if [[ ${#GENESIS_NEW[@]} -gt 0 ]]; then
  book_node="$(jq -r '.MinNodeVersion // empty' "${STAGE}/book/config.json")"
  {
    printf 'The config of %s in the [book](%s/config.json) names `%s`, and the one here does not yet. ' \
      "${NETWORK}" "${BOOK_URL}" "${GENESIS_NEW[*]}"
    [[ -z "${book_node}" ]] || printf 'The book asks for cardano-node `%s` or later. ' "${book_node}"
    printf 'This config and its node pin are kept by hand, so a person has to add it:\n\n'
    for name in "${GENESIS_NEW[@]}"; do
      printf -- '- Copy %s/%s to `files/configs/cnode/%s`, byte for byte.\n' "${BOOK_URL}" "${name}" "${NETWORK}"
    done
    printf -- '- Name it in `config.json` there, and pin a cardano-node that reads it.\n'
    printf -- '- `files/tests/dingo-config-update.sh` then names what Dingo needs.\n'
  } > "${STAGE}/notice.md"
  if [[ -n "${NOTICE}" ]]; then
    {
      printf 'Network pins: the book adds %s to %s\n\n' "${GENESIS_NEW[*]}" "${NETWORK}"
      cat "${STAGE}/notice.md"
    } > "${NOTICE}"
  fi
fi

if [[ ${#CONFIG_CHANGED[@]} -eq 0 && ${#CONFIG_REMOVED[@]} -eq 0 ]]; then
  printf '%s is up to date: peer snapshot at slot %s.\n' "${NETWORK}" "${NEW_SLOT}"
  if [[ -z "${NOTICE}" && -f "${STAGE}/notice.md" ]]; then
    printf '\n'
    cat "${STAGE}/notice.md"
  fi
  exit 0
fi

{
  printf '## %s network data\n\n' "${NETWORK}"
  printf 'Copied from %s.\n\n' "${BOOK_URL}"
  if [[ ${#GENESIS_CHANGED[@]} -gt 0 && "${RESPIN}" == "N" ]]; then
    printf '**The genesis changed (`%s`).** ' "${GENESIS_CHANGED[*]}"
    printf 'Nodes with different genesis files can end up on different chains, so check before you merge:\n\n'
    printf -- '- Does the change match what the network or the node release announced?\n'
    printf -- '- A plain `guild-deploy.sh` refresh keeps the genesis files a deployment has; only `-s f` replaces them all. Operators have to be told.\n'
    printf -- '- A Dingo database only opens with the genesis files it was made with.\n\n'
  fi
  if [[ ${#GENESIS_NEW[@]} -gt 0 ]]; then
    printf '**Not in this update: a new genesis file.** '
    cat "${STAGE}/notice.md"
    printf '\n'
  fi
  printf '| Peer snapshot | Now | Proposed |\n| --- | --- | --- |\n'
  printf '| Slot | %s | %s |\n' "${OLD_SLOT}" "${NEW_SLOT}"
  printf '| useLedgerAfterSlot | %s | %s |\n' "${OLD_ULAS}" "${ULAS}"
  printf '| Big ledger pools | %s | %s |\n' "${OLD_POOLS}" "${NEW_POOLS}"
  printf '| Distinct relays | %s | %s |\n\n' "${OLD_RELAYS}" "${NEW_RELAYS}"
  [[ -z "${SNAPSHOT_NOTE}" ]] || printf '%s\n\n' "${SNAPSHOT_NOTE}"
  [[ -z "${TRUSTED_NOTE}" ]] || printf '%s\n\n' "${TRUSTED_NOTE}"
  if [[ ${#CONFIG_CHANGED[@]} -gt 0 ]]; then
    printf 'Config files changed: `%s`\n\n' "${CONFIG_CHANGED[*]}"
  fi
  if [[ ${#CONFIG_REMOVED[@]} -gt 0 ]]; then
    printf 'Config files removed: `%s`\n\n' "${CONFIG_REMOVED[*]}"
  fi
  if [[ "${RESPIN}" == "Y" ]]; then
    printf '**Respin: the genesis changed (`%s`).** ' "${GENESIS_CHANGED[*]}"
    printf 'Operators need new config files and a new chain database, not just a redeploy:\n\n'
    printf '```bash\n./guild-deploy.sh -s df -n %s -t %s\n```\n\n' "${NETWORK}" "${NETWORK}"
    printf 'Then stop the service, delete its `db` folder and start it again.\n\n'
  fi
  printf 'Existing deployments pick up the peer snapshot and checkpoints on their next `guild-deploy.sh` refresh.\n'
} > "${STAGE}/summary.md"
if [[ -n "${SUMMARY}" ]]; then
  cp "${STAGE}/summary.md" "${SUMMARY}"
else
  cat "${STAGE}/summary.md"
fi
