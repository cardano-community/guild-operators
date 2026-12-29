#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016,SC2034,SC2329
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"

fail() {
  printf 'deployment layout test failed: %s\n' "$1" >&2
  exit 1
}

for implementation in cnode dingo amaru; do
  release_file="${ROOT_DIR}/files/node-implementations/${implementation}/release.json"
  [[ -s "${release_file}" ]] ||
    fail "missing ${implementation} release metadata"
done

jq -e '
    .schemaVersion == 1 and
    .implementation == "cnode" and
    (.version |
      type == "string" and
      test("^[0-9]+([.][0-9]+){1,3}([+-][A-Za-z0-9.-]+)?$")) and
    (.artifacts | keys == ["linux-aarch64", "linux-x86_64"]) and
    all(.artifacts[];
      keys == ["sha256", "url"] and
      (.url | type == "string" and startswith("https://")) and
      (.sha256 | type == "string" and test("^[0-9a-f]{64}$"))
    )
  ' "${ROOT_DIR}/files/node-implementations/cnode/release.json" >/dev/null ||
    fail "invalid cnode release metadata"

for implementation in dingo amaru; do
  release_file="${ROOT_DIR}/files/node-implementations/${implementation}/release.json"
  jq -e --arg implementation "${implementation}" '
    .schemaVersion == 1 and
    .implementation == $implementation and
    (.github | type == "string" and
      test("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")) and
    (.assets | keys == ["linux-aarch64", "linux-x86_64"]) and
    all(.assets[];
      type == "string" and
      length > 0 and
      (test("[[:space:]]") | not)
    ) and
    # Rolling, or pinned with artifacts after the newest release failed its check.
    (if .version == "latest"
     then (has("artifacts") | not)
     else (.artifacts | keys == ["linux-aarch64", "linux-x86_64"])
     end)
  ' "${release_file}" >/dev/null ||
    fail "invalid rolling ${implementation} release metadata"
done

for profile in \
  "${ROOT_DIR}/scripts/cnode-helper-scripts/deploy-cnode.sh" \
  "${ROOT_DIR}/scripts/dingo-helper-scripts/deploy-dingo.sh" \
  "${ROOT_DIR}/scripts/amaru-helper-scripts/deploy-amaru.sh"; do
  if grep -Eq \
    '^(# *User Variables|#?(G_ACCOUNT|NODE_IMPLEMENTATION|NETWORK|BRANCH|NODE_PARENT|NODE_NAME|NODE_PORT|CURL_TIMEOUT|DOWNLOAD_TIMEOUT|UPDATE_CHECK|SUDO)=)' \
    "${profile}"; then
    fail "$(basename "${profile}") contains dispatcher-owned user variables"
  fi
done

for profile in \
  "${ROOT_DIR}/scripts/cnode-helper-scripts/deploy-cnode.sh" \
  "${ROOT_DIR}/scripts/dingo-helper-scripts/deploy-dingo.sh" \
  "${ROOT_DIR}/scripts/amaru-helper-scripts/deploy-amaru.sh"; do
  grep -q 'dispatcher_run_package_command' "${profile}" ||
    fail "$(basename "${profile}") bypasses compact package-manager output"
  grep -q 'dispatcher_install_cardano_hw_cli' "${profile}" ||
    fail "$(basename "${profile}") does not expose the common hardware-wallet installer"
  grep -q 'dispatcher_install_cardano_signer' "${profile}" ||
    fail "$(basename "${profile}") does not expose the common Cardano Signer installer"
done

grep -q '^# User Variables' \
  "${ROOT_DIR}/scripts/cnode-helper-scripts/guild-deploy.sh" ||
  fail "guild-deploy.sh does not own the common user-variable block"

COMMON_RELEASE="${ROOT_DIR}/files/node-implementations/common/release.json"
CNODE_RELEASE="${ROOT_DIR}/files/node-implementations/cnode/release.json"
jq -e '
  .schemaVersion == 1 and
  .scope == "guild-tools" and
  .tools["cardano-hw-cli"] == {
    version: "1.19.1",
    artifacts: {
      "linux-x86_64": {
        url: "https://github.com/vacuumlabs/cardano-hw-cli/releases/download/v1.19.1/cardano-hw-cli-1.19.1_linux-x64.tar.gz",
        sha256: "089349ebcfe2a465e301faaf077fa094f6db859e92aab56f256f325295b76474"
      },
      "linux-aarch64": {
        url: "https://github.com/vacuumlabs/cardano-hw-cli/releases/download/v1.19.1/cardano-hw-cli-1.19.1_linux-arm64.tar.gz",
        sha256: "b980200f7c96c2c950ea6f0a79ed81280afd1c037ee3d71c4b8855a4ffad686b"
      }
    }
  } and
  (.supportArtifacts.hardwareWalletRules.ledger |
    (.url | test("^https://raw[.]githubusercontent[.]com/LedgerHQ/udev-rules/[0-9a-f]{40}/add_udev_rules[.]sh$")) and
    (.sha256 | test("^[0-9a-f]{64}$"))) and
  (.supportArtifacts.hardwareWalletRules.trezor |
    .url == "https://data.trezor.io/udev/51-trezor.rules" and
    (.sha256 | test("^[0-9a-f]{64}$")))
' "${COMMON_RELEASE}" >/dev/null ||
  fail "Cardano Hardware CLI is not pinned to its reviewed release artifacts"
# CNTools needs Cardano Signer 1.24.0 or newer on every implementation.
jq -e '
  (.tools["cardano-signer"] |
    .version == "latest" and
    .github == "gitmachtl/cardano-signer" and
    (.minimumVersion | split(".") | map(tonumber)) >= [1, 24, 0] and
    (.assets | keys == ["linux-aarch64", "linux-x86_64"])) and
  ($cnode[0].tools | has("cardano-signer") | not)
' --slurpfile cnode "${CNODE_RELEASE}" "${COMMON_RELEASE}" >/dev/null ||
  fail "Cardano Signer is not a common latest-release tool with a 1.24.0 floor"
jq -e '
  (.managedInstallers.openblockperf.version == "latest" or
   (.managedInstallers.openblockperf.version | test("^[0-9]+([.][0-9]+){1,3}$"))) and
  (.managedInstallers.openblockperf.installer.url |
    test("^https://raw[.]githubusercontent[.]com/cardano-foundation/openblockperf/[0-9a-f]{40}/blockperf-install[.]sh$")) and
  (.managedInstallers.openblockperf.installer.sha256 | test("^[0-9a-f]{64}$")) and
  ($cnode[0] | has("managedInstallers") | not)
' --slurpfile cnode "${CNODE_RELEASE}" "${COMMON_RELEASE}" >/dev/null ||
  fail "openBlockPerf is not a common checksum-pinned installer"
jq -e '
  (
    [
      .. |
      objects |
      keys[] |
      select(
        . == "checksumSource" or
        . == "experimentalDeployment" or
        . == "filename" or
        . == "prerelease" or
        . == "provides" or
        . == "publishedAt" or
        . == "release" or
        . == "releasePolicy" or
        . == "upstreamChecksumManifest"
      )
    ] |
    length == 0
  ) and
  (.tools | to_entries | all(
    if .value.version == "latest" then
      (.value.github | type == "string") and
      (.value.assets | type == "object" and length > 0) and
      (.value | has("artifacts") | not)
    else
      (.value.artifacts | type == "object" and length > 0) and
      (.value | has("assets") | not)
    end
  )) and
  (.build.toolchain | all(
    type == "string" and
    test("^[0-9]+([.][0-9]+){1,3}([+-][A-Za-z0-9.-]+)?$")
  ))
' "${CNODE_RELEASE}" >/dev/null ||
  fail "cnode release metadata contains redundant or malformed fields"

(
  # shellcheck source=../../scripts/cnode-helper-scripts/deploy-cnode.sh
  . "${ROOT_DIR}/scripts/cnode-helper-scripts/deploy-cnode.sh"
  cnode_deploy_validate_release_metadata "${CNODE_RELEASE}"
) || fail "runtime validator rejected compact cnode release metadata"

# On a network every node implementation installs the same cardano-cli build, the
# only one CNTools runs there.
eval "$(sed -n '/^cntools_transaction_cli_version_into() {/,/^}/p' \
  "${ROOT_DIR}/scripts/common-helper-scripts/cntools/lib/transaction.sh")"
cli_pin() { # $1 = implementation, $2 = network
  local manifests=("${ROOT_DIR}/files/node-implementations/$1/release.json")
  local overlay="${ROOT_DIR}/files/node-implementations/$1/networks/$2.json"
  [[ ! -f "${overlay}" ]] || manifests+=("${overlay}")
  jq -ecs 'reduce .[] as $manifest ({}; . * $manifest) | .companions["cardano-cli"]' "${manifests[@]}"
}
for spec in cnode:mainnet,preprod,preview,dijkstra,musashi dingo:mainnet,preprod,preview,dijkstra,musashi amaru:mainnet,preprod,preview; do
  implementation="${spec%%:*}"
  for CNTOOLS_NETWORK in $(tr ',' ' ' <<< "${spec#*:}"); do
    cntools_transaction_cli_version_into cntools_cli
    [[ "$(cli_pin "${implementation}" "${CNTOOLS_NETWORK}" | jq -r '.version')" == "${cntools_cli}" ]] ||
      fail "${implementation} on ${CNTOOLS_NETWORK} does not install the cardano-cli CNTools runs there (${cntools_cli})"
    [[ "$(cli_pin "${implementation}" "${CNTOOLS_NETWORK}")" == "$(cli_pin cnode "${CNTOOLS_NETWORK}")" ]] ||
      fail "${implementation} and cnode install different cardano-cli builds on ${CNTOOLS_NETWORK}"
  done
done
unset CNTOOLS_NETWORK

(
  # shellcheck source=../../scripts/dingo-helper-scripts/deploy-dingo.sh
  . "${ROOT_DIR}/scripts/dingo-helper-scripts/deploy-dingo.sh"
  dingo_deploy_validate_release_metadata \
    "${ROOT_DIR}/files/node-implementations/dingo/release.json"
) || fail "runtime validator rejected compact Dingo release metadata"

(
  # shellcheck source=../../scripts/amaru-helper-scripts/deploy-amaru.sh
  . "${ROOT_DIR}/scripts/amaru-helper-scripts/deploy-amaru.sh"
  amaru_deploy_validate_release_metadata \
    "${ROOT_DIR}/files/node-implementations/amaru/release.json"
) || fail "runtime validator rejected compact Amaru release metadata"

if grep -Eq 'get-ghcup[.]haskell[.]org|ghcup upgrade' \
  "${ROOT_DIR}/scripts/cnode-helper-scripts/deploy-cnode.sh"; then
  fail "cnode source-build bootstrap still bypasses pinned GHCup metadata"
fi
if grep -Eq \
  'LedgerHQ/udev-rules/master|curl.*https://data[.]trezor[.]io' \
  "${ROOT_DIR}/scripts/cnode-helper-scripts/deploy-cnode.sh"; then
  fail "hardware-wallet support still downloads mutable privileged rules"
fi
[[ ! -e "${ROOT_DIR}/scripts/common-helper-scripts/cntools.library" ]] ||
  fail "retired legacy cntools.library still exists"
[[ ! -e "${ROOT_DIR}/scripts/cnode-helper-scripts/topologyUpdater.sh" ]] ||
  fail "retired topologyUpdater.sh still exists"
[[ -x "${ROOT_DIR}/scripts/common-helper-scripts/cntools.sh" ]] ||
  fail "public CNTools launcher is missing or not executable"
bash -n "${ROOT_DIR}/scripts/common-helper-scripts/cntools.sh" ||
  fail "public CNTools launcher failed shell validation"

[[ ! -e "${ROOT_DIR}/files/node-deps.json" ]] ||
  fail "legacy node-deps.json still exists"

expected_config_names="$(
  printf '%s\n' \
    alonzo-genesis.json \
    byron-genesis.json \
    config.json \
    conway-genesis.json \
    db-sync-config.json \
    peer-snapshot.json \
    shelley-genesis.json \
    submitapi.json \
    topology.json |
    LC_ALL=C sort
)"

# Every network runs GenesisMode and ships a peer snapshot; mainnet and preview
# also ship the checkpoints the book publishes for them. The networks in the
# Dijkstra era, and preview, which is ready to fork to it, ship its genesis.
config_names_for() { # $1 = network
  case "$1" in
    preprod) printf '%s\n' ${expected_config_names} ;;
    mainnet) printf '%s\n' ${expected_config_names} checkpoints.json ;;
    preview) printf '%s\n' ${expected_config_names} dijkstra-genesis.json checkpoints.json ;;
    dijkstra|musashi) printf '%s\n' ${expected_config_names} dijkstra-genesis.json ;;
  esac | LC_ALL=C sort
}

for network in mainnet preprod preview dijkstra musashi; do
  canonical_dir="${ROOT_DIR}/files/configs/cnode/${network}"
  [[ -d "${canonical_dir}" ]] ||
    fail "missing canonical cnode configuration for ${network}"
  [[ ! -e "${ROOT_DIR}/files/configs/${network}" ]] ||
    fail "legacy cnode configuration path still exists for ${network}"

  canonical_names="$(find "${canonical_dir}" -maxdepth 1 -type f -exec basename {} \; | LC_ALL=C sort)"
  [[ "${canonical_names}" == "$(config_names_for "${network}")" ]] ||
    fail "canonical cnode configuration file set is incomplete for ${network}"

  config="${canonical_dir}/config.json"
  topology="${canonical_dir}/topology.json"
  # The config names a Dijkstra genesis exactly where one is shipped.
  dijkstra_genesis=""
  [[ ! -f "${canonical_dir}/dijkstra-genesis.json" ]] || dijkstra_genesis="/opt/cardano/cnode/files/dijkstra-genesis.json"
  [[ "$(jq -r '[.. | objects | .DijkstraGenesisFile? | strings] | join(" ")' "${config}")" == "${dijkstra_genesis}" ]] ||
    fail "${network} config and its Dijkstra genesis file do not belong together"
  mode="$(jq -r '(.Configuration.Consensus // .).ConsensusMode' "${config}")"
  [[ "${mode}" == "GenesisMode" ]] || fail "${network} is not in GenesisMode"
  jq -e 'has("bootstrapPeers") | not' "${topology}" >/dev/null || fail "${network} still has bootstrap peers"
  [[ "$(jq -r '.peerSnapshotFile' "${topology}")" == "peer-snapshot.json" ]] ||
    fail "${network} topology does not read the peer snapshot next to it"
  # The node refuses to start with a snapshot of another network or one older
  # than useLedgerAfterSlot.
  jq -e --argjson magic "$(jq -r '.networkMagic' "${canonical_dir}/shelley-genesis.json")" \
        --argjson ulas "$(jq -r '.useLedgerAfterSlot' "${topology}")" \
    '.NetworkMagic == $magic and .Point.blockPointSlot >= $ulas and $ulas >= 0' \
    "${canonical_dir}/peer-snapshot.json" >/dev/null ||
    fail "${network} peer snapshot does not match its genesis and useLedgerAfterSlot"
  # A fresh node waits for this many reachable big ledger peers before it syncs.
  relays="$(jq '[.bigLedgerPools[].relays[]] | unique | length' "${canonical_dir}/peer-snapshot.json")"
  trusted="$(jq -r '(.Configuration.Network // .).MinBigLedgerPeersForTrustedState // 5' "${config}")"
  (( relays >= trusted )) || fail "${network} waits for ${trusted} big ledger peers, but its snapshot has ${relays} relays"
  jq -e '[.. | objects | has("CheckpointsFileHash")] | any | not' "${config}" >/dev/null ||
    fail "${network} config ships a checkpoints hash"
  if [[ -f "${canonical_dir}/checkpoints.json" ]]; then
    [[ "$(jq -r '[.. | objects | .CheckpointsFile? | strings][0] // empty' "${config}")" == "/opt/cardano/cnode/files/checkpoints.json" ]] ||
      fail "${network} ships checkpoints its config does not use"
  else
    jq -e '[.. | objects | has("CheckpointsFile")] | any | not' "${config}" >/dev/null ||
      fail "${network} config names checkpoints it does not ship"
  fi
done

(
  # shellcheck source=../../scripts/cnode-helper-scripts/guild-deploy.sh
  . "${ROOT_DIR}/scripts/cnode-helper-scripts/guild-deploy.sh"
  # shellcheck source=../../scripts/cnode-helper-scripts/deploy-cnode.sh
  . "${ROOT_DIR}/scripts/cnode-helper-scripts/deploy-cnode.sh"

  GIT_SOURCE_ROOT="${ROOT_DIR}"
  NETWORK="preview"
  output_file="$(mktemp "${TMPDIR:-/tmp}/cnode-config-output.XXXXXX")"
  trap 'rm -f -- "${output_file}"' EXIT

  curl() {
    fail "cnode configuration attempted network access: $*"
  }

  cnode_deploy_fetch_network_config "config.json" "${output_file}" ||
    fail "canonical cnode configuration snapshot copy failed"
  cmp -s "${ROOT_DIR}/files/configs/cnode/preview/config.json" "${output_file}" ||
    fail "cnode configuration used the wrong snapshot path"
)

for profile in \
  "${ROOT_DIR}/scripts/cnode-helper-scripts/deploy-cnode.sh" \
  "${ROOT_DIR}/scripts/dingo-helper-scripts/deploy-dingo.sh" \
  "${ROOT_DIR}/scripts/amaru-helper-scripts/deploy-amaru.sh"; do
  if grep -q 'URL_RAW' "${profile}"; then
    fail "$(basename "${profile}") still reads Guild payloads from raw URLs"
  fi
  grep -q 'dispatcher_preflight_cntools_tree' "${profile}" ||
    fail "$(basename "${profile}") does not preflight the modular CNTools tree"
  grep -q 'dispatcher_preflight_cntools_launcher' "${profile}" ||
    fail "$(basename "${profile}") does not preflight the public CNTools launcher"
  grep -q 'dispatcher_install_cntools_tree' "${profile}" ||
    fail "$(basename "${profile}") does not install the modular CNTools tree"
  grep -q 'dispatcher_install_cntools_launcher' "${profile}" ||
    fail "$(basename "${profile}") does not install the public CNTools launcher"
  if grep -q 'common-helper-scripts/cntools[.]library' "${profile}"; then
    fail "$(basename "${profile}") still deploys cntools.library"
  fi
  if grep -Eq 'updateWithCustomConfig "topologyUpdater[.]sh"|cnode-helper-scripts/topologyUpdater[.]sh' "${profile}"; then
    fail "$(basename "${profile}") still deploys topologyUpdater.sh"
  fi
  tree_line="$(grep -n 'dispatcher_install_cntools_tree' "${profile}" | tail -1 | cut -d: -f1)"
  launcher_line="$(grep -n 'dispatcher_install_cntools_launcher' "${profile}" | tail -1 | cut -d: -f1)"
  [[ -n "${tree_line}" && -n "${launcher_line}" &&
     "${tree_line}" -lt "${launcher_line}" ]] ||
    fail "$(basename "${profile}") installs the launcher before the CNTools tree"
done

for implementation in dingo amaru; do
  profile="${ROOT_DIR}/scripts/${implementation}-helper-scripts/deploy-${implementation}.sh"
  preflight_line="$(grep -n "${implementation}_deploy_preflight_snapshot || return 1" "${profile}" | tail -n 1 | cut -d: -f1)"
  layout_line="$(grep -n "${implementation}_deploy_prepare_layout || return 1" "${profile}" | tail -n 1 | cut -d: -f1)"
  [[ -n "${preflight_line}" && -n "${layout_line}" &&
     "${preflight_line}" -lt "${layout_line}" ]] ||
    fail "${implementation} does not preflight its complete snapshot before target layout"
done

cnode_preflight_line="$(grep -n 'run_step "Guild source preflight"' \
  "${ROOT_DIR}/scripts/cnode-helper-scripts/deploy-cnode.sh" | cut -d: -f1)"
cnode_populate_line="$(grep -n 'run_step "Scripts and configuration"' \
  "${ROOT_DIR}/scripts/cnode-helper-scripts/deploy-cnode.sh" | cut -d: -f1)"
[[ -n "${cnode_preflight_line}" && -n "${cnode_populate_line}" &&
   "${cnode_preflight_line}" -lt "${cnode_populate_line}" ]] ||
  fail "cnode does not preflight its complete snapshot before target mutation"

GLIVEVIEW="${ROOT_DIR}/scripts/common-helper-scripts/gLiveView.sh"
grep -Fq 'glv_cell "$1" "Tip gap"' "${GLIVEVIEW}" ||
  fail "gLiveView does not show the normalized Tip gap with the chain figures"
if grep -Eq 'Tip [(](ref|diff)[)]' "${GLIVEVIEW}"; then
  fail "gLiveView still renders the retired Tip ref/diff fields"
fi
grep -Fq '"Node & network"' "${GLIVEVIEW}" ||
  fail "gLiveView does not provide the Node & network page"
grep -Fq 'glv_production_cells' "${GLIVEVIEW}" ||
  fail "gLiveView does not provide the shared block-production figures"
grep -Fq 'glv_metric_cell "$1" leader_sched_slots' "${GLIVEVIEW}" ||
  fail "gLiveView does not show normalized block-production metrics"
grep -Fq '"? Help"' "${GLIVEVIEW}" ||
  fail "gLiveView does not advertise its help"
[[ "$(grep -c '^# Do NOT modify code below' "${GLIVEVIEW}")" == "1" ]] ||
  fail "gLiveView needs exactly one user-variables marker for script updates"
grep -q '^GLV_VERSION=v[0-9]' "${GLIVEVIEW}" ||
  fail "gLiveView does not state its version for the update check"
grep -Fq \
  'https://cardano-community.github.io/guild-operators/Scripts/gliveview' \
  "${GLIVEVIEW}" ||
  fail "gLiveView built-in information does not link to the detailed guide"

GLIVEVIEW_DOCS="${ROOT_DIR}/docs/Scripts/gliveview.md"
for documentation_heading in \
  '## Common live sections' \
  '### cardano-node / cnode' \
  '### Dingo' \
  '### Amaru'; do
  grep -Fq "${documentation_heading}" "${GLIVEVIEW_DOCS}" ||
    fail "gLiveView documentation is missing ${documentation_heading}"
done
for documented_metric in \
  'Tip gap' 'Disk util' 'Op cert' 'Conns' 'Alert' 'Sync' \
  'Goroutines' 'Valid fail' 'Replay err' 'Lost' 'Keys' \
  'Proc CPU' 'Tx reject' 'Hdr delay' 'Fetch wait'; do
  grep -Fq "| ${documented_metric} |" "${GLIVEVIEW_DOCS}" ||
    fail "gLiveView documentation is missing metric: ${documented_metric}"
done
if grep -Eq '^!\[' "${GLIVEVIEW_DOCS}"; then
  fail "gLiveView documentation contains a dashboard image that can drift"
fi

printf 'deployment layout tests passed\n'
