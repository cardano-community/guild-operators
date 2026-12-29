#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154,SC2317,SC2329
# Preview and the Dijkstra and Musashi testnets pin what they need on top of release.json.
set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

assert_eq() {
  [[ "$1" == "$2" ]] || fail "$3: expected '$2', got '$1'"
}

BASE_RELEASE="${ROOT_DIR}/files/node-implementations/cnode/release.json"

# shellcheck source=../../scripts/cnode-helper-scripts/guild-deploy.sh
. "${ROOT_DIR}/scripts/cnode-helper-scripts/guild-deploy.sh"
# shellcheck source=../../scripts/cnode-helper-scripts/deploy-cnode.sh
. "${ROOT_DIR}/scripts/cnode-helper-scripts/deploy-cnode.sh"
GIT_SOURCE_ROOT="${ROOT_DIR}"

log_progress() { :; }
log_info() { :; }
log_ok() { :; }
err_exit() { fail "err_exit: $*"; }

render_release() { # $1 = network, sets RELEASE
  NETWORK="$1"
  RELEASE="${TEST_ROOT}/$1-release.json"
  rm -f -- "${RELEASE}"
  cnode_deploy_render_release_metadata "${RELEASE}" || fail "$1 release metadata did not render"
  cnode_deploy_validate_release_metadata "${RELEASE}" || fail "$1 release metadata is invalid"
}

# --- other networks keep release.json unchanged --------------------------------
for network in mainnet preprod; do
  render_release "${network}"
  cmp -s "${BASE_RELEASE}" "${RELEASE}" || fail "${network} must use release.json as it is"
done
assert_eq "$(jq -er '.companions | has("cardano-db-sync")' "${BASE_RELEASE}")" "true" "release.json pins db-sync"

# --- pinned versions ------------------------------------------------------------
render_release dijkstra
assert_eq "$(jq -c '{version, artifacts}' "${RELEASE}")" "$(jq -c '{version, artifacts}' "${BASE_RELEASE}")" \
  "Dijkstra installs the shared cardano-node"
assert_eq "$(jq -er '.companions["cardano-cli"].version' "${RELEASE}")" "11.8.0.0" "Dijkstra cli"
assert_eq "$(jq -er '.companions | has("cardano-db-sync")' "${RELEASE}")" "false" "Dijkstra has no db-sync build"

# Preview is ready to fork to the Dijkstra era, which takes cardano-node 12.
render_release preview
assert_eq "$(jq -er '.version' "${RELEASE}")" "12.0.1" "preview node"
[[ "$(jq -er '.artifacts["linux-x86_64"].url' "${RELEASE}")" == */cardano-node/releases/download/12.0.1/* ]] ||
  fail "the preview node comes from the 12.0.1 release"
assert_eq "$(jq -er '.companions["cardano-cli"].version' "${RELEASE}")" "11.9.0.0" "preview cli"
# Only preview takes the db-sync pre-release for the Dijkstra era.
assert_eq "$(jq -er '.companions["cardano-db-sync"].version' "${RELEASE}")" "13.9.0.1" "preview db-sync"
assert_eq "$(jq -er '.companions["cardano-db-sync"].version' "${BASE_RELEASE}")" "13.8.0.0" "mainnet and preprod db-sync"
# Mithril supports a new era in a pre-release first, and preview is in it first.
assert_eq "$(jq -c .tools "${RELEASE}")" \
  "$(jq -c '.tools.mithril.channel = "numbered" | .tools' "${BASE_RELEASE}")" \
  "preview takes Mithril's pre-releases and keeps the other tools of release.json"

# Musashi follows the newest Leios release instead of pinning one.
render_release musashi
assert_eq "$(jq -er '.version' "${RELEASE}")" "latest" "Musashi node"
assert_eq "$(jq -er '.github' "${RELEASE}")" "input-output-hk/ouroboros-leios" "Musashi node comes from the Leios releases"
assert_eq "$(jq -er '.channel' "${RELEASE}")" "any" "Musashi takes Leios pre-releases too"
jq -e 'has("artifacts") or has("releaseTag") | not' "${RELEASE}" >/dev/null ||
  fail "Musashi kept a pinned node archive"
musashi_selects() { # $1 = architecture, $2 = release asset name
  jq -en --arg arch "$1" --arg name "$2" \
    'input.assets[$arch] as $selector | $name | test($selector)' "${RELEASE}" >/dev/null
}
musashi_selects linux-x86_64 cardano-node-leios-x86_64-linux.tar.gz ||
  fail "Musashi does not pick the Leios x86_64 archive"
musashi_selects linux-aarch64 cardano-node-leios-aarch64-linux.tar.gz ||
  fail "Musashi does not pick the Leios aarch64 archive"
! musashi_selects linux-x86_64 cardano-node-leios-x86_64-linux.sha256 ||
  fail "Musashi picks the checksum file as an archive"
! musashi_selects linux-aarch64 cardano-node-leios-aarch64-darwin.tar.gz ||
  fail "Musashi picks the macOS archive"
assert_eq "$(jq -er '.companions["cardano-cli"].version' "${RELEASE}")" "11.9.0.0" "Musashi cli"
assert_eq "$(jq -er '.companions | has("cardano-db-sync")' "${RELEASE}")" "false" "Musashi has no db-sync build"
assert_eq "$(jq -c '.companions["cardano-node-support"] | {version, artifacts}' "${RELEASE}")" \
  "$(jq -c '{version, artifacts}' "${BASE_RELEASE}")" "Musashi takes bech32 and cardano-submit-api from the shared cardano-node release"
assert_eq "$(jq -c '.tools' "${RELEASE}")" "$(jq -c '.tools' "${BASE_RELEASE}")" "tools stay in release.json"

# A missing overlay must not silently deploy the mainnet build.
( cnode_deploy_release_overlay_path() { printf 'files/node-implementations/cnode/networks/missing.json'; }
  NETWORK=dijkstra
  ! cnode_deploy_render_release_metadata "${TEST_ROOT}/missing-release.json" 2>/dev/null ||
    fail "a missing overlay should fail" )

# --- the Mithril release -----------------------------------------------------------
# mithril.library reads the same manifest as the deployer and must agree with it.
for name in mithril_release_manifest_path mithril_resolve_release_policy; do
  eval "$(sed -n "/^${name}() {/,/^}/p" "${ROOT_DIR}/scripts/cnode-helper-scripts/mithril.library")"
done
mithril_release() { # $1 = tag, $2 = published, $3 = pre-release, $4 = draft
  jq -n --arg tag "$1" --arg published "$2" --argjson prerelease "${3:-false}" --argjson draft "${4:-false}" '{
    tag_name: $tag, published_at: $published, prerelease: $prerelease, draft: $draft,
    assets: ["linux-x64", "linux-arm64", "macos-arm64"] | map("mithril-\($tag)-\(.).tar.gz") | map({
      name: .,
      browser_download_url: "https://github.com/IntersectMBO/mithril/releases/download/\($tag)/\(.)",
      digest: ("sha256:" + ("b" * 64))
    })
  }'
}
selects_mithril() { # $1 = network, $2 = expected tag, $3 = what is checked, stdin = releases as GitHub lists them
  local releases latest architecture asset
  releases="$(jq -s .)"
  latest="$(jq '[.[] | select(.draft or .prerelease | not)][0]' <<< "${releases}")"
  render_release "$1"
  (
    NODE_HOME="${TEST_ROOT}/mithril-node"
    CURL_TIMEOUT=60
    mkdir -p "${NODE_HOME}/files"
    cp "${RELEASE}" "${NODE_HOME}/files/cnode-release.json"
    curl() {
      local output=/dev/stdout url=""
      while (( $# )); do
        case "$1" in
          -o) output="$2"; shift 2 ;;
          -m|--config) shift 2 ;;
          -*) shift ;;
          *) url="$1"; shift ;;
        esac
      done
      case "${url}" in
        https://api.github.com/repos/IntersectMBO/mithril/releases/latest) printf '%s\n' "${latest}" > "${output}" ;;
        'https://api.github.com/repos/IntersectMBO/mithril/releases?per_page=20') printf '%s\n' "${releases}" > "${output}" ;;
        *) fail "unexpected request ${url}" ;;
      esac
    }
    for architecture in linux-x86_64:linux-x64 linux-aarch64:linux-arm64; do
      asset="mithril-$2-${architecture#*:}.tar.gz"
      cnode_deploy_resolve_tool mithril "${architecture%%:*}"
      assert_eq "${CNODE_RESOLVED_URL}" "https://github.com/IntersectMBO/mithril/releases/download/$2/${asset}" "$3"
    done
    mithril_resolve_release_policy || fail "mithril.library picked no release: $3"
    assert_eq "${MITHRIL_SELECTED_RELEASE}" "$2" "mithril.library: $3"
  ) || exit 1
}

# What Mithril listed after preview's hard fork, plus a draft and a later fix for the stable release.
mithril_list() {
  mithril_release 2701.0 2027-01-05T09:00:00Z false true
  mithril_release 2650.1-hotfix 2026-12-29T09:00:00Z
  mithril_release unstable 2026-12-28T17:43:24Z true
  mithril_release 2652.0-preview 2026-12-27T18:02:01Z true
  mithril_release 2650.0 2026-12-10T08:58:52Z
}
selects_mithril preview 2652.0-preview "preview takes the highest version, not the rolling build, a draft or a later fix of an older one" < <(mithril_list)
for network in mainnet preprod; do
  selects_mithril "${network}" 2650.1-hotfix "${network} takes the stable Mithril release" < <(mithril_list)
done
selects_mithril preview 2703.0 "preview returns to a stable Mithril release once it is newer" \
  < <(mithril_release 2703.0 2027-01-18T09:00:00Z; mithril_list)
selects_mithril preview 2652.0 "the final release wins over the pre-release with the same number" \
  < <(mithril_list; mithril_release 2652.0 2026-12-30T09:00:00Z)
# 2652.10 is newer than 2652.9.
selects_mithril preview 2652.10-pre "version numbers are compared as numbers" \
  < <(mithril_release 2652.9-pre 2027-01-02T09:00:00Z true; mithril_release 2652.10-pre 2027-01-01T09:00:00Z true)
# No release with a version number: nothing is installed.
if (err_exit() { exit 1; }; fail() { exit 1; }
    selects_mithril preview unstable "" < <(mithril_release unstable 2026-12-28T17:43:24Z true) 2>/dev/null); then
  fail "preview installed Mithril's rolling build"
fi

# --- CNTools runs exactly the cardano-cli release its network installs ------------
for name in cntools_transaction_cli_version_into cntools_transaction_cli_version_supported; do
  eval "$(sed -n "/^${name}() {/,/^}/p" "${ROOT_DIR}/scripts/common-helper-scripts/cntools/lib/transaction.sh")"
done
for network in mainnet preprod preview dijkstra musashi; do
  render_release "${network}"
  pinned="$(jq -er '.companions["cardano-cli"].version' "${RELEASE}")"
  CNTOOLS_NETWORK="${network}"
  for cli in 11.7.0.0 11.8.0.0 11.9.0.0 11.10.0.0 ""; do
    if [[ "${cli}" == "${pinned}" ]]; then
      cntools_transaction_cli_version_supported "${cli}" || fail "CNTools rejects ${network}'s cardano-cli ${cli}"
    else
      ! cntools_transaction_cli_version_supported "${cli}" || fail "CNTools accepts cardano-cli '${cli}' on ${network}, which installs ${pinned}"
    fi
  done
done

# --- CNTools maps both networks everywhere it maps a network ---------------------
# The transaction helpers read CNTools's one table of networks.
eval "$(grep -E '^CNTOOLS_TRANSACTION_NETWORKS=' "${ROOT_DIR}/scripts/common-helper-scripts/cntools/lib/transaction.sh")"
[[ -n "${CNTOOLS_TRANSACTION_NETWORKS:-}" ]] || fail "CNTools no longer defines CNTOOLS_TRANSACTION_NETWORKS"
for spec in \
  lib/transaction.sh:cntools_transaction_network_magic \
  lib/transaction.sh:cntools_transaction_network_arguments_into \
  lib/wallet-address.sh:cntools_wallet_address_network_arguments \
  lib/wallet-query-transport.sh:cntools_wallet_query_network_arguments \
  core/health.sh:cntools_health_reference_slot \
  core/health.sh:cntools_slot_datetime_into \
  core/health.sh:cntools_epoch_start_slot_into; do
  file="${spec%%:*}"
  definition="$(sed -n "/^${spec##*:}() {/,/^}/p" \
    "${ROOT_DIR}/scripts/common-helper-scripts/cntools/${file}")"
  [[ -n "${definition}" ]] || fail "CNTools no longer defines ${spec##*:}"
  eval "${definition}"
done
for spec in dijkstra:6:86400 musashi:164:21600; do
  IFS=: read -r network magic epoch_length <<< "${spec}"
  CNTOOLS_NETWORK="${network}"
  arguments=()
  cntools_transaction_network_arguments_into arguments "${network}" || fail "${network} has no transaction magic"
  assert_eq "${arguments[*]}" "--testnet-magic ${magic}" "${network} transaction magic"
  assert_eq "$(cntools_transaction_network_magic "${network}")" "${magic}" "${network} transaction package magic"
  cntools_wallet_address_network_arguments || fail "${network} has no address magic"
  assert_eq "${CNTOOLS_WALLET_ADDRESS_NETWORK_ARGS[*]}" "--testnet-magic ${magic}" "${network} address magic"
  cntools_wallet_query_network_arguments || fail "${network} has no query magic"
  assert_eq "${CNTOOLS_WALLET_NETWORK_ARGS[*]}" "--testnet-magic ${magic}" "${network} query magic"
  genesis="${ROOT_DIR}/files/configs/cnode/${network}/shelley-genesis.json"
  start="$(jq -er '.systemStart | fromdateiso8601' "${genesis}")"
  CNTOOLS_SHELLEY_GENESIS="${genesis}"
  assert_eq "$(cntools_health_reference_slot "${network}" "$((start + 1000))")" "1000" "${network} slot from its start"
  # A respin starts the network again: the deployment's genesis says when.
  respun="${TEST_ROOT}/${network}-respun-shelley-genesis.json"
  jq '.systemStart = "2031-02-03T04:05:06.000Z"' "${genesis}" > "${respun}"
  CNTOOLS_SHELLEY_GENESIS="${respun}"
  # 2031-02-03T04:05:06Z is 1927857906.
  assert_eq "$(cntools_health_reference_slot "${network}" "$((1927857906 + 1000))")" "1000" "${network} slot after a respin"
  CNTOOLS_SHELLEY_GENESIS=""
  [[ "$(cntools_health_reference_slot "${network}" "$((start + 1000))")" =~ ^[0-9]+$ ]] ||
    fail "${network} has no slot without a genesis file"
  assert_eq "$(jq -er '.epochLength' "${genesis}")" "${epoch_length}" "${network} epoch length"
  first_slot=""
  CNTOOLS_SHELLEY_GENESIS=""
  cntools_epoch_start_slot_into first_slot 3 || fail "${network} has no epoch mapping"
  assert_eq "${first_slot}" "$((3 * epoch_length))" "${network} epoch start slot"
  # A slot converts back to its time, though these networks started after the conversion's old reference date.
  slot_time=""
  cntools_timestamp_datetime_into() { printf -v "$1" '%s' "$2"; }
  CNTOOLS_SHELLEY_GENESIS="${genesis}"
  cntools_slot_datetime_into slot_time 1000 || fail "${network} has no slot time"
  assert_eq "${slot_time}" "$((start + 1000))" "${network} slot time"
  CNTOOLS_SHELLEY_GENESIS=""
done
for network in mainnet preprod preview; do
  CNTOOLS_NETWORK="${network}"
  arguments=()
  cntools_transaction_network_arguments_into arguments "${network}" || fail "${network} lost its transaction magic"
  # Moving the conversion's reference date must not change slot times on the networks that already worked.
  old_reference="$(cntools_health_reference_slot "${network}" 1700000000)"
  cntools_slot_datetime_into slot_time 90000000 || fail "${network} has no slot time"
  assert_eq "${slot_time}" "$((1700000000 + 90000000 - old_reference))" "${network} slot time unchanged"
done
unset CNTOOLS_NETWORK

# --- CNTools runs without Koios on these networks only ---------------------------
for glv_function in cntools_startup_resolve_koios_api cntools_startup_default_koios_api; do
  definition="$(sed -n "/^${glv_function}() {/,/^}/p" \
    "${ROOT_DIR}/scripts/common-helper-scripts/cntools/core/startup.sh")"
  [[ -n "${definition}" ]] || fail "CNTools no longer defines ${glv_function}"
  eval "${definition}"
done
cntools_startup_error() { STARTUP_ERROR="$*"; }
for network in dijkstra musashi; do
  CNTOOLS_NETWORK="${network}" CNTOOLS_KOIOS_API="" CNTOOLS_KOIOS_ENABLED="Y"
  cntools_startup_resolve_koios_api || fail "CNTools should start on ${network} without Koios"
  assert_eq "${CNTOOLS_KOIOS_ENABLED}" "N" "${network} runs from the local node"
  CNTOOLS_KOIOS_API="https://koios.example/api/v1" CNTOOLS_KOIOS_ENABLED="Y"
  cntools_startup_resolve_koios_api || fail "a configured Koios endpoint should work on ${network}"
  assert_eq "${CNTOOLS_KOIOS_ENABLED}" "Y" "a configured endpoint stays enabled on ${network}"
done
CNTOOLS_NETWORK="preview" CNTOOLS_KOIOS_API="" CNTOOLS_KOIOS_ENABLED="Y"
cntools_startup_resolve_koios_api || fail "preview should have a default Koios endpoint"
assert_eq "${CNTOOLS_KOIOS_ENABLED}" "Y" "preview keeps Koios"
[[ "${CNTOOLS_KOIOS_API}" == https://preview.koios.rest/* ]] || fail "preview default endpoint"
CNTOOLS_NETWORK="unknown" CNTOOLS_KOIOS_API=""
! cntools_startup_resolve_koios_api || fail "an unknown network should still be refused"
unset CNTOOLS_NETWORK

# --- network configuration ------------------------------------------------------
for spec in dijkstra:6 musashi:164; do
  network="${spec%%:*}"
  config_dir="${ROOT_DIR}/files/configs/cnode/${network}"
  assert_eq "$(jq -er '.networkMagic' "${config_dir}/shelley-genesis.json")" "${spec##*:}" "${network} magic"
  jq -e '(.Configuration.HermodTracing // .) |
    .TraceOptionNodeName == "cnode" and
    (.TraceOptions[""].backends | any(. == "PrometheusSimple suffix 127.0.0.1 12798"))' \
    "${config_dir}/config.json" >/dev/null || fail "${network} tracing does not suit gLiveView"
  jq -e '(.Configuration.Protocol // .) | .ShelleyGenesisFile == "/opt/cardano/cnode/files/shelley-genesis.json"' \
    "${config_dir}/config.json" >/dev/null || fail "${network} genesis paths are not deployment paths"
  [[ "$(jq -er '.peerSnapshotFile' "${config_dir}/topology.json")" == "peer-snapshot.json" ]] ||
    fail "${network} topology does not use the peer snapshot"
done

# --- the adapter reads both config formats --------------------------------------
adapter_section="$(sed -n '/read -ra CONFIG_CONTENTS/,/if \[\[ -n "\${PROM_HOST}" && -n "\${PROM_PORT}" \]\]; then/p' \
  "${ROOT_DIR}/scripts/cnode-helper-scripts/cnode.adapter" | sed '$d')"
[[ -n "${adapter_section}" ]] || fail "the adapter's config section was not found"
eval "read_adapter_config() { CCLI=true; PROM_HOST=''; PROM_PORT=''; ${adapter_section}
}"

for spec in dijkstra:nested musashi:flat preview:flat preview:migrated mainnet:flat; do
  network="${spec%%:*}"
  files="${TEST_ROOT}/${network}-files"
  mkdir -p "${files}"
  cp "${ROOT_DIR}/files/configs/cnode/${network}/"*.json "${files}/"
  sed -i.bak "s#/opt/cardano/cnode/files#${files}#g" "${files}/config.json"
  CONFIG="${files}/config.json"
  if [[ "${spec#*:}" == "migrated" ]]; then
    # What cardano-node 12's "config migrate" makes of a flat config: format
    # version 5, with every genesis file under Protocol.
    jq '{Version: 5, Configuration: {
        Protocol: with_entries(select(.key | endswith("GenesisFile"))),
        HermodTracing: {TraceOptions}, Testing: {}}}' "${CONFIG}" > "${CONFIG}.next" && mv "${CONFIG}.next" "${CONFIG}"
  fi
  read_adapter_config || fail "${network} config was not read"
  assert_eq "${GENESIS_JSON}" "${files}/shelley-genesis.json" "${network} Shelley genesis"
  assert_eq "${CONWAY_GENESIS_JSON}" "${files}/conway-genesis.json" "${network} Conway genesis"
  assert_eq "${PROM_PORT}" "12798" "${network} Prometheus port"
  assert_eq "${PROM_HOST}" "127.0.0.1" "${network} Prometheus host"
  if [[ "${network}" == "mainnet" ]]; then
    assert_eq "${DIJKSTRA_GENESIS_JSON}" "null" "mainnet has no Dijkstra genesis"
  else
    assert_eq "${DIJKSTRA_GENESIS_JSON}" "${files}/dijkstra-genesis.json" "${network} Dijkstra genesis"
  fi
done

# --- installing the binaries ----------------------------------------------------
if ! tar --version 2>/dev/null | grep -q GNU; then
  printf 'cnode pre-release network tests passed (binary install skipped: needs GNU tar)\n'
  exit 0
fi

fake_binary() { # $1 = path, $2 = name, $3 = version
  mkdir -p "$(dirname -- "$1")"
  printf '#!/bin/sh\nprintf "%%s\\n" "%s %s - linux-x86_64"\n' "$2" "$3" > "$1"
  chmod 755 "$1"
}

# Archives with each release's real layout, picked by what is being downloaded.
cnode_deploy_download_resolved_artifact() {
  local destination="$1" work
  work="$(mktemp -d "${TEST_ROOT}/archive.XXXXXX")"
  case "${CNODE_RESOLVED_URL}" in
    */ouroboros-leios/*)
      fake_binary "${work}/bin/cardano-node" cardano-node "${LEIOS_NODE}"
      fake_binary "${work}/bin/cardano-cli" cardano-cli "${LEIOS_CLI}"
      tar czf "${destination}" -C "${work}" bin/cardano-node bin/cardano-cli
      LEIOS_DOWNLOADS=$((LEIOS_DOWNLOADS + 1))
      LEIOS_URL="${CNODE_RESOLVED_URL}"
      ;;
    */cardano-node/releases/*)
      fake_binary "${work}/bin/cardano-node" cardano-node "${CNODE_RESOLVED_VERSION}"
      fake_binary "${work}/bin/cardano-submit-api" cardano-submit-api "${CNODE_RESOLVED_VERSION}"
      fake_binary "${work}/bin/bech32" bech32 "${CNODE_RESOLVED_VERSION}"
      tar czf "${destination}" -C "${work}" ./bin/cardano-node ./bin/cardano-submit-api ./bin/bech32
      ;;
    */cardano-cli/releases/*)
      fake_binary "${work}/cardano-cli-x86_64-linux" cardano-cli "${CNODE_RESOLVED_VERSION}"
      tar czf "${destination}" -C "${work}" cardano-cli-x86_64-linux
      ;;
    */cardano-db-sync-*)
      fake_binary "${work}/cardano-db-sync" cardano-db-sync "${CNODE_RESOLVED_VERSION}"
      tar czf "${destination}" -C "${work}" ./cardano-db-sync
      ;;
    */cardano-address-*)
      fake_binary "${work}/cardano-address" cardano-address "${CNODE_RESOLVED_VERSION}"
      tar czf "${destination}" -C "${work}" cardano-address
      ;;
    *) fail "unexpected download ${CNODE_RESOLVED_URL}" ;;
  esac
}

cnode_deploy_architecture() { printf 'linux-x86_64'; }

# GitHub's release list for Leios, newest first: a draft that must be skipped,
# the newest published release, and an older one.
leios_release() { # $1 = tag, $2 = draft
  jq -n --arg tag "$1" --argjson draft "$2" '{
    tag_name: $tag, draft: $draft, prerelease: true,
    assets: [
      "cardano-node-leios-x86_64-linux.tar.gz",
      "cardano-node-leios-x86_64-linux.sha256",
      "cardano-node-leios-aarch64-linux.tar.gz",
      "cardano-node-leios-aarch64-darwin.tar.gz"
    ] | map({
      name: .,
      browser_download_url: "https://github.com/input-output-hk/ouroboros-leios/releases/download/\($tag)/\(.)",
      digest: ("sha256:" + ("a" * 64))
    })
  }'
}
LEIOS_RELEASES="$(jq -s . <(leios_release rc-2026w99a true) <(leios_release rc-2026w99 false) <(leios_release rc-2026w98 false))"

# Only the GitHub release list may be fetched: every download is faked above.
curl() {
  local output="" url=""
  while (( $# )); do
    case "$1" in
      -o|--output) output="$2"; shift 2 ;;
      -m|--max-time|--config|--connect-timeout) shift 2 ;;
      -*) shift ;;
      *) url="$1"; shift ;;
    esac
  done
  cat > /dev/null
  [[ "${url}" == "https://api.github.com/repos/input-output-hk/ouroboros-leios/releases?per_page=20" ]] ||
    fail "unexpected request ${url}"
  printf '%s\n' "${LEIOS_RELEASES}" > "${output}"
}

install_network() { # $1 = network; leaves the result in HOME
  HOME="${TEST_ROOT}/$1-home"
  NODE_HOME="${TEST_ROOT}/$1-node"
  mkdir -p "${HOME}" "${NODE_HOME}/files" "${NODE_HOME}/bin"
  NETWORK="$1"
  TMPDIR="${TEST_ROOT}"
  CNODE_SKIP_DBSYNC_DOWNLOAD="N"
  LEIOS_DOWNLOADS=0
  LEIOS_URL=""
  LEIOS_NODE="11.9.0.164" # what the newest Leios release reports
  LEIOS_CLI="11.3.1.0" # the Leios archive's own CLI, which must not be installed
  CURL_TIMEOUT=60
  render_release "$1"
  cp "${RELEASE}" "${NODE_HOME}/files/cnode-release.json"
  download_cnodebins
  popd -0 >/dev/null 2>&1 || true
}

reports() { # $1 = binary, $2 = version
  "${NODE_HOME}/bin/$1" --version | grep -qF " $2 " || fail "$1 does not report $2"
}

install_network dijkstra
shared_node="$(jq -er '.version' "${BASE_RELEASE}")"
reports cardano-node "${shared_node}"
reports cardano-cli 11.8.0.0
[[ ! -e "${NODE_HOME}/bin/cardano-db-sync" ]] || fail "Dijkstra has no db-sync to install"
reports cardano-submit-api "${shared_node}"
reports bech32 "${shared_node}"

install_network musashi
reports cardano-node 11.9.0.164
assert_eq "${LEIOS_URL}" \
  "https://github.com/input-output-hk/ouroboros-leios/releases/download/rc-2026w99/cardano-node-leios-x86_64-linux.tar.gz" \
  "Musashi installs the newest published Leios release"
reports cardano-cli 11.9.0.0
reports cardano-submit-api "${shared_node}"
reports bech32 "${shared_node}"
[[ ! -e "${NODE_HOME}/bin/cardano-db-sync" ]] || fail "Musashi has no db-sync to install"
assert_eq "${LEIOS_DOWNLOADS}" "1" "the Leios archive is downloaded once, for the node; its own CLI is not installed"

install_network preview
reports cardano-node 12.0.1
reports cardano-submit-api 12.0.1
reports cardano-cli 11.9.0.0
reports cardano-db-sync 13.9.0.1

install_network mainnet
reports cardano-node "${shared_node}"
reports cardano-cli "$(jq -er '.companions["cardano-cli"].version' "${BASE_RELEASE}")"
reports cardano-db-sync "$(jq -er '.companions["cardano-db-sync"].version' "${BASE_RELEASE}")"

# Changing a deployment's branch works on these networks too.
for network in dijkstra musashi; do
  (
    NODE_HOME="${TEST_ROOT}/branch-${network}"
    mkdir -p "${NODE_HOME}"
    jq -n --arg network "${network}" --arg service "$(basename "${NODE_HOME}")" '{
      schemaVersion: 1, deploymentStatus: "deployed", implementation: "cnode",
      network: $network, branch: "master", repository: "cardano-community/guild-operators",
      serviceName: $service, nodeVersion: "", targetNodeVersion: "",
      metricsProvider: "prometheus",
      capabilities: {n2c: true, localCli: true, metrics: true, forging: true}
    }' > "${NODE_HOME}/.deployment.json"
    # shellcheck source=../../scripts/common-helper-scripts/lib/deployment.library
    . "${ROOT_DIR}/scripts/common-helper-scripts/lib/deployment.library"
    deployment_branch_exists() { return 0; }
    deployment_set_branch feature >/dev/null || fail "${network} refused a branch change"
    assert_eq "$(jq -r '.branch' "${NODE_HOME}/.deployment.json")" "feature" "${network} branch was not stored"
  ) || exit 1
done

printf 'cnode pre-release network tests passed\n'
