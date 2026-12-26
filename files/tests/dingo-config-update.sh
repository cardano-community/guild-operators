#!/usr/bin/env bash
# What guild-deploy.sh does with a kept dingo.yaml that names no node
# configuration: a plain refresh warns and records it, -s u adds the line that
# points Dingo at the installed genesis files. Also that those genesis files are
# the published ones, because Dingo's database only opens with the same bytes.
# shellcheck disable=SC2034,SC2154
set -euo pipefail

if (( BASH_VERSINFO[0] < 5 )); then
  printf 'dingo config update tests skipped: Bash 5+ required\n'
  exit 0
fi

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-dingo-config.XXXXXX")"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
command -v b2sum >/dev/null 2>&1 || fail "b2sum is required"

NODE_HOME="${TEST_ROOT}/dingo"
CONFIG="${NODE_HOME}/files/dingo.yaml"
WARNINGS="${TEST_ROOT}/warnings"
mkdir -p "${NODE_HOME}/files" "${NODE_HOME}/scripts/archive"
# shellcheck source=../../scripts/dingo-helper-scripts/deploy-dingo.sh
. "${REPO_ROOT}/scripts/dingo-helper-scripts/deploy-dingo.sh"
SOURCE_ROOT="${REPO_ROOT}"
dispatcher_source_path() { [[ -f "${SOURCE_ROOT}/$1" ]] && printf '%s\n' "${SOURCE_ROOT}/$1"; }
dingo_deploy_info() { :; }
dingo_deploy_warn() { printf '%s\n' "$1" >> "${WARNINGS}"; }
LINE="cardanoConfig: \"${NODE_HOME}/files/cardano-config.json\""

# keep <network> <line>...: a kept dingo.yaml with these lines.
keep() {
  NETWORK="$1"
  shift
  rm -f -- "${WARNINGS}" "${NODE_HOME}"/scripts/archive/*
  printf '%s\n' "$@" > "${CONFIG}"
  chmod 0640 "${CONFIG}"
  cp "${CONFIG}" "${TEST_ROOT}/before.yaml"
}
# update <line>...: a plain refresh leaves the file and records it, -s u writes
# these lines, and nothing is pending afterwards.
update() {
  DINGO_DEPLOY_UPDATE_CONFIG=N
  dingo_deploy_update_config
  cmp -s "${CONFIG}" "${TEST_ROOT}/before.yaml" || fail "a plain refresh changed dingo.yaml"
  [[ "${PROFILE_PENDING_CONFIG_FILES}" == "files/dingo.yaml" ]] || fail "the pending file is not recorded"
  [[ "${PROFILE_PENDING_CONFIG_REASON}" == *"Dijkstra genesis"* ]] || fail "the reason is not recorded: '${PROFILE_PENDING_CONFIG_REASON}'"
  grep -Fq -- "-s u" "${WARNINGS}" || fail "a plain refresh did not say how to update"
  DINGO_DEPLOY_UPDATE_CONFIG=Y
  dingo_deploy_update_config
  [[ -z "${PROFILE_PENDING_CONFIG_FILES}${PROFILE_PENDING_CONFIG_REASON}" ]] || fail "-s u left dingo.yaml pending"
  diff <(printf '%s\n' "$@") "${CONFIG}" >&2 || fail "-s u wrote something else"
  [[ "$(stat -c '%a' "${CONFIG}" 2>/dev/null || stat -f '%Lp' "${CONFIG}")" == 640 ]] || fail "-s u changed the mode of dingo.yaml"
  cmp -s "${NODE_HOME}"/scripts/archive/dingo.yaml.* "${TEST_ROOT}/before.yaml" || fail "-s u did not archive the old file"
  [[ "$(ls "${NODE_HOME}/files")" == dingo.yaml ]] || fail "-s u left a temporary file"
  DINGO_DEPLOY_UPDATE_CONFIG=N
  dingo_deploy_update_config
  [[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "an updated dingo.yaml is still pending"
}
# unchanged <what>: nothing to do, with or without -s u.
unchanged() {
  for DINGO_DEPLOY_UPDATE_CONFIG in N Y; do
    dingo_deploy_update_config
    [[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "$1 is pending"
    cmp -s "${CONFIG}" "${TEST_ROOT}/before.yaml" || fail "$1 was changed"
  done
  [[ -z "$(ls -A "${NODE_HOME}/scripts/archive")" ]] || fail "$1 was archived"
  [[ ! -e "${WARNINGS}" ]] || fail "$1 caused a warning"
}

# The operator's own settings and comments stay where they are.
keep preview '# mine' 'network: "preview"' 'relayPort: 6000' 'plugins:' '  api:' '    network: "x"'
update '# mine' 'network: "preview"' "${LINE}" 'relayPort: 6000' 'plugins:' '  api:' '    network: "x"'
# Without a network line, which dingo.env may set, the line still gets in.
keep preview 'relayPort: 6000'
update 'relayPort: 6000' "${LINE}"
keep preview 'network: "preview"' 'cardanoConfig: "/operator/config.json"'
unchanged "a node configuration the operator chose"
for network in preprod mainnet; do
  keep "${network}" "network: \"${network}\""
  unchanged "${network}, which runs on Dingo's built-in configuration,"
done

# The network's config decides: once it names a Dijkstra genesis, a kept dingo.yaml
# on that network needs the line too.
mkdir -p "${TEST_ROOT}/source/files/configs/cnode/preprod"
jq '.DijkstraGenesisFile = "/opt/cardano/cnode/files/dijkstra-genesis.json"' \
  "${REPO_ROOT}/files/configs/cnode/preprod/config.json" > "${TEST_ROOT}/source/files/configs/cnode/preprod/config.json"
SOURCE_ROOT="${TEST_ROOT}/source"
keep preprod 'network: "preprod"'
update 'network: "preprod"' "${LINE}"
SOURCE_ROOT="${REPO_ROOT}"

# What the repository has for each network fits together: a dingo.yaml that names
# the node configuration where that is installed, and the files beside it.
for config in "${REPO_ROOT}"/files/configs/dingo/*/dingo.yaml; do
  NETWORK="$(basename -- "$(dirname -- "${config}")")"
  if ! dingo_deploy_uses_network_files; then
    ! grep -q '^cardanoConfig:' "${config}" ||
      fail "${NETWORK}: dingo.yaml names a node configuration that is not installed"
    continue
  fi
  grep -Fxq 'cardanoConfig: "@NODE_HOME@/files/cardano-config.json"' "${config}" ||
    fail "${NETWORK} has a Dijkstra genesis, but its dingo.yaml does not name the node configuration"
  while IFS= read -r file; do
    [[ -s "${REPO_ROOT}/${file}" ]] || fail "${NETWORK} has a Dijkstra genesis, but Dingo also needs ${file}"
  done < <(printf '%s\n' "${DINGO_DEPLOY_GENESIS_FILES[@]/#/files/configs/cnode/${NETWORK}/}"; dingo_deploy_network_extras)
done

# Dingo stores the hash of each genesis file in its database: Blake2b-256 of the
# file as it is, so even a missing final newline counts. These are the hashes in
# the configuration inside Dingo, which existing databases were made with.
while read -r network era hash; do
  [[ "$(b2sum -l 256 < "${REPO_ROOT}/files/configs/cnode/${network}/${era}-genesis.json" | cut -d' ' -f1)" == "${hash}" ]] ||
    fail "${network} ${era}-genesis.json is not the published file"
done <<'HASHES'
mainnet shelley 1a3be38bcbb7911969283716ad7aa550250226b76a61fc51cc9a9a35d9276d81
mainnet alonzo 7e94a15f55d1e82d10f09203fa1d40f8eede58fd8066542cf6566008068ed874
mainnet conway 15a199f895e461ec0ffc6dd4e4028af28a492ab4e806d39cb674c88f7643ef62
preprod shelley 162d29c4e1cf6b8a84f2d692e67a3ac6bc7851bc3e6e4afe64d15778bed8bd86
preprod alonzo 7e94a15f55d1e82d10f09203fa1d40f8eede58fd8066542cf6566008068ed874
preprod conway 0eb6adaec3fcb1fe286c1b4ae0da2a117eafc3add51e17577d36dd39eddfc3db
preview shelley 363498d1024f84bb39d3fa9593ce391483cb40d479b87233f868d6e57c3a400d
preview alonzo 7e94a15f55d1e82d10f09203fa1d40f8eede58fd8066542cf6566008068ed874
preview conway 9cc5084f02e27210eacba47af0872e3dba8946ad9460b6072d793e1d2f3987ef
HASHES

printf 'dingo config update tests passed\n'
