#!/usr/bin/env bash
# What guild-deploy.sh does with a kept amaru.env that has settings of an
# earlier release: a plain refresh warns and records it, -s u updates only what
# an earlier template or migrate-from-cnode.sh wrote.
# shellcheck disable=SC2034,SC2154
set -euo pipefail

if (( BASH_VERSINFO[0] < 5 )); then
  printf 'amaru config update tests skipped: Bash 5+ required\n'
  exit 0
fi

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-amaru-config.XXXXXX")"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

NODE_HOME="${TEST_ROOT}/amaru"
ENV_FILE="${NODE_HOME}/scripts/amaru.env"
WARNINGS="${TEST_ROOT}/warnings"
mkdir -p "${NODE_HOME}/scripts/archive"
# shellcheck source=../../scripts/amaru-helper-scripts/deploy-amaru.sh
. "${REPO_ROOT}/scripts/amaru-helper-scripts/deploy-amaru.sh"
amaru_deploy_info() { :; }
amaru_deploy_warn() { printf '%s\n' "$1" >> "${WARNINGS}"; }

SNAPSHOT="AMARU_PEERS_SNAPSHOT=\"${NODE_HOME}/files/peer-snapshot.json\""
OLD_LOG='AMARU_LOG="error,amaru=info,amaru_pure_stage=warn"'
NEW_LOG='AMARU_LOG="error,amaru=info,amaru_pure_stage=warn,amaru::blockperf=debug"'

# case_env <network> <line>...: a kept amaru.env with these lines.
case_env() {
  NETWORK="$1"
  shift
  rm -f -- "${WARNINGS}" "${NODE_HOME}"/scripts/archive/*
  printf '%s\n' "$@" > "${ENV_FILE}"
  cp "${ENV_FILE}" "${TEST_ROOT}/before.env"
}
# update <reason> <line>...: a plain refresh leaves the file and records the
# reason, -s u writes these lines, and nothing is pending afterwards.
update() {
  local reason="$1"
  shift
  AMARU_DEPLOY_UPDATE_CONFIG=N
  amaru_deploy_migrate_environment "${ENV_FILE}"
  cmp -s "${ENV_FILE}" "${TEST_ROOT}/before.env" || fail "${reason}: a plain refresh changed amaru.env"
  [[ "${PROFILE_PENDING_CONFIG_FILES}" == "scripts/amaru.env" ]] || fail "${reason}: the pending file is not recorded"
  [[ "${PROFILE_PENDING_CONFIG_REASON}" == "${reason}" ]] || fail "expected the reason '${reason}', got '${PROFILE_PENDING_CONFIG_REASON}'"
  [[ -s "${WARNINGS}" ]] || fail "${reason}: a plain refresh did not warn"
  AMARU_DEPLOY_UPDATE_CONFIG=Y
  amaru_deploy_migrate_environment "${ENV_FILE}"
  [[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "${reason}: -s u left amaru.env pending"
  diff <(printf '%s\n' "$@") "${ENV_FILE}" >&2 || fail "${reason}: -s u wrote something else"
  cmp -s "${NODE_HOME}"/scripts/archive/amaru.env.* "${TEST_ROOT}/before.env" || fail "${reason}: -s u did not archive the old file"
  AMARU_DEPLOY_UPDATE_CONFIG=N
  amaru_deploy_migrate_environment "${ENV_FILE}"
  [[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "${reason}: an updated amaru.env is still pending"
}
# unchanged <what>: nothing to do, with or without -s u.
unchanged() {
  for AMARU_DEPLOY_UPDATE_CONFIG in N Y; do
    amaru_deploy_migrate_environment "${ENV_FILE}"
    [[ -z "${PROFILE_PENDING_CONFIG_FILES}" ]] || fail "$1 is pending"
    cmp -s "${ENV_FILE}" "${TEST_ROOT}/before.env" || fail "$1 was changed"
  done
  [[ -z "$(ls -A "${NODE_HOME}/scripts/archive")" ]] || fail "$1 was archived"
}

# Only the retired template peer leaves AMARU_PEER; the operator's stays.
case_env preprod 'AMARU_PEER="preprod-node.play.dev.cardano.org:3001,relay.operator.example:3001"' "${OLD_LOG}" "${SNAPSHOT}"
update "Peers: the public bootstrap peers are being shut down" \
  'AMARU_PEER="relay.operator.example:3001"' "${NEW_LOG}" "${SNAPSHOT}"
case_env mainnet 'AMARU_PEER="backbone.cardano.iog.io:3001"' "${NEW_LOG}" "${SNAPSHOT}"
update "Peers: the public bootstrap peers are being shut down" \
  '#AMARU_PEER="backbone.cardano.iog.io:3001"' "${NEW_LOG}" "${SNAPSHOT}"

# A file from before the shipped peer snapshot.
case_env preview "${NEW_LOG}"
update "Peers: start from the shipped peer snapshot" \
  "${NEW_LOG}" '# Big ledger peers to start from. guild-deploy.sh refreshes this file.' "${SNAPSHOT}"

# The previous template's values, and the comment lines stay as they are.
case_env mainnet 'AMARU_DB_LEDGER_MAX_EXTRA_SNAPSHOTS="0"' '# a comment' "${SNAPSHOT}" \
  '#AMARU_PEERS_MIX="static!2@15m, inbound~6"' 'AMARU_PEERS_MAX_UPSTREAM="3"' 'AMARU_PEERS_MAX_DOWNSTREAM="50"' "${OLD_LOG}"
update "Log: Amaru no longer logs block arrivals at info level" \
  'AMARU_DB_LEDGER_MAX_EXTRA_SNAPSHOTS="2"' '# a comment' "${SNAPSHOT}" \
  '#AMARU_PEERS_MIX="static!2@15m, inbound~6"' '#AMARU_PEERS_MAX_UPSTREAM="3"' '#AMARU_PEERS_MAX_DOWNSTREAM="50"' "${NEW_LOG}"

# A producer set up as the guide used to say: only its own relays.
case_env preprod "${SNAPSHOT}" "${NEW_LOG}" 'AMARU_PEER="a:1,b:2"' 'AMARU_PEERS_MIX="static!2"' 'AMARU_PEERS_MAX_UPSTREAM="2"'
update "Peers: Amaru counts and limits its peers in a new way" \
  "${SNAPSHOT}" "${NEW_LOG}" 'AMARU_PEER="a:1,b:2"' '#AMARU_PEERS_MIX="static!2"' 'AMARU_PEERS_MAX_UPSTREAM="0"'
# The same without a limit of its own, which must not turn into 50 peers.
case_env preprod "${SNAPSHOT}" "${NEW_LOG}" 'AMARU_PEERS_MIX="static"'
update "Peers: Amaru counts and limits its peers in a new way" \
  "${SNAPSHOT}" "${NEW_LOG}" '#AMARU_PEERS_MIX="static"' 'AMARU_PEERS_MAX_UPSTREAM="0"'

# What migrate-from-cnode.sh wrote for three relays.
case_env preview "${SNAPSHOT}" "${NEW_LOG}" 'AMARU_PEERS_MAX_UPSTREAM="4"' 'AMARU_PEERS_MAX_DOWNSTREAM="50"' \
  'AMARU_PEERS_MIX="static!3@15m, inbound~6, shared~6, snapshot~3@1h, ledger~3@24h"'
update "Peers: Amaru counts and limits its peers in a new way" \
  "${SNAPSHOT}" "${NEW_LOG}" '#AMARU_PEERS_MAX_UPSTREAM="4"' 'AMARU_PEERS_MAX_DOWNSTREAM="50"' \
  '#AMARU_PEERS_MIX="static!3@15m, inbound~6, shared~6, snapshot~3@1h, ledger~3@24h"'

# The operator's own mix and limits stay; only the static term goes.
case_env mainnet "${SNAPSHOT}" 'AMARU_PEERS_MAX_UPSTREAM="7"' 'AMARU_PEERS_MAX_DOWNSTREAM="80"' \
  'AMARU_LOG="amaru=debug"' 'AMARU_PEERS_MIX="static!1, ledger~3@24h, shared~2"' 'AMARU_DB_LEDGER_MAX_EXTRA_SNAPSHOTS="all"'
update "Peers: Amaru counts and limits its peers in a new way" \
  "${SNAPSHOT}" 'AMARU_PEERS_MAX_UPSTREAM="7"' 'AMARU_PEERS_MAX_DOWNSTREAM="80"' \
  'AMARU_LOG="amaru=debug"' 'AMARU_PEERS_MIX="ledger~3@24h, shared~2"' 'AMARU_DB_LEDGER_MAX_EXTRA_SNAPSHOTS="all"'

# A file as this release ships it has nothing to update.
for network in mainnet preprod preview; do
  case_env "${network}" "$(sed "s|@NODE_HOME@|${NODE_HOME}|g" "${REPO_ROOT}/files/configs/amaru/${network}/amaru.env")"
  unchanged "the ${network} template"
done

printf 'amaru config update tests passed\n'
