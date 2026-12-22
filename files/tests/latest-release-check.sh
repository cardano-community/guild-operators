#!/usr/bin/env bash
# Does a node implementation's current release work with Guild's scripts? Deploy
# it the way an operator would, start it, and read a rising slot through the same
# adapter gLiveView uses. Amaru bootstraps first; Dingo first syncs from genesis
# and then again from a Mithril snapshot, the two ways an operator can start it.
#
#   files/tests/latest-release-check.sh <dingo|amaru> <branch>
#
# Dingo's snapshot needs about 30 GB on disk and up to half an hour. With
# GUILD_SMOKE_BOOTSTRAP=N it is left out.
#
# Exit status: 0 the release works, 1 it doesn't (the last line says why), and 2
# the deploy or the bootstrap couldn't reach a download, or this host lacks the
# disk space, so the release wasn't tested.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
IMPLEMENTATION="${1:?implementation}"
BRANCH="${2:?branch}"
ACCOUNT="${GUILD_SMOKE_ACCOUNT:-${GITHUB_REPOSITORY_OWNER:-cardano-community}}"
TARGET="${GUILD_SMOKE_TARGET:-releasecheck}"
PARENT="${GUILD_SMOKE_PARENT:-/opt/cardano}"
DEADLINE="${GUILD_SMOKE_SECONDS:-420}"
BOOTSTRAP="${GUILD_SMOKE_BOOTSTRAP:-Y}"
BOOTSTRAP_SECONDS="${GUILD_SMOKE_BOOTSTRAP_SECONDS:-2700}"
BOOTSTRAP_GB="${GUILD_SMOKE_BOOTSTRAP_GB:-30}"
NODE_ROOT="${PARENT}/${TARGET}"
LAUNCHER="${NODE_ROOT}/scripts/${IMPLEMENTATION}.sh"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

could_not_test() {
  printf 'COULD NOT TEST: %s\n' "$*"
  exit 2
}

case "${IMPLEMENTATION}" in
  dingo|amaru) ;;
  *) fail "usage: latest-release-check.sh <dingo|amaru> <branch>" ;;
esac

deploy_log="$(mktemp "${TMPDIR:-/tmp}/guild-release-deploy.XXXXXX")"
deploy_status=0
bash "${ROOT_DIR}/scripts/cnode-helper-scripts/guild-deploy.sh" \
  -g "${ACCOUNT}" -i "${IMPLEMENTATION}" -n preview -t "${TARGET}" -p "${PARENT}" \
  -b "${BRANCH}" -s pd </dev/null 2>&1 | tee "${deploy_log}" || deploy_status=$?
if (( deploy_status != 0 )); then
  cause="$(grep -m1 -o 'Deployment failed: .*' "${deploy_log}" || true)"
  cause="${cause#Deployment failed: }"
  # A GitHub API refusal (such as its rate limit) or a failed download says
  # nothing about the release. The release lookup's own message, or curl's.
  unreachable="$(grep -m1 -E '^curl: \([0-9]+\)|Could not resolve the newest published' "${deploy_log}" || true)"
  rm -f -- "${deploy_log}"
  if [[ -n "${unreachable}" ]]; then
    if [[ -n "${cause}" && "${cause}" != "${unreachable#Deployment failed: }" ]]; then
      could_not_test "${cause} (${unreachable})"
    fi
    could_not_test "${unreachable#Deployment failed: }"
  fi
  fail "the deploy failed: ${cause:-no reason given, see the log above}"
fi
rm -f -- "${deploy_log}"
[[ -x "${NODE_ROOT}/bin/${IMPLEMENTATION}" ]] ||
  fail "the deploy did not install ${IMPLEMENTATION} in ${NODE_ROOT}/bin"
[[ -x "${NODE_ROOT}/bin/cardano-cli" ]] ||
  fail "the deploy did not install cardano-cli in ${NODE_ROOT}/bin"

log="$(mktemp "${TMPDIR:-/tmp}/guild-release-check.XXXXXX")"
pids=()
stop_all() {
  local pid
  for pid in "${pids[@]}"; do
    kill "${pid}" 2>/dev/null || true
  done
  rm -f -- "${log}"
}
trap stop_all EXIT

# A snapshot that can't be downloaded, a disk that is full, or a folder of this
# host that Dingo doesn't trust says nothing about the release.
bootstrap_node() {
  local status=0 reason
  timeout "${BOOTSTRAP_SECONDS}" "${LAUNCHER}" bootstrap >"${log}" 2>&1 || status=$?
  (( status != 0 )) || return 0
  tail -n 20 "${log}" >&2
  (( status != 124 )) ||
    could_not_test "the bootstrap took longer than $(( BOOTSTRAP_SECONDS / 60 )) minutes"
  reason="$(grep -aoiE 'bootstrap parent ancestor .* (is|without) .*|no space left on device|no such host|i/o timeout|connection (reset by peer|refused|timed out)|TLS handshake timeout|dns error|error sending request|(status|status code|HTTP)[: ]+(429|5[0-9][0-9])[^0-9]' "${log}" | tail -n 1 || true)"
  [[ -z "${reason}" ]] || could_not_test "the bootstrap failed: ${reason}"
  fail "the bootstrap failed"
}

start_node() {
  "${LAUNCHER}" run >>"${log}" 2>&1 &
  node_pid=$!
  pids+=("${node_pid}")
}

stop_node() {
  kill "${node_pid}" 2>/dev/null || true
  wait "${node_pid}" 2>/dev/null || true
}

read_slot() {
  (
    cd "${NODE_ROOT}/scripts" || exit 1
    set +eu
    # shellcheck source=/dev/null
    . ./env monitor >/dev/null 2>&1 || exit 1
    node_adapter_collect_metrics >/dev/null 2>&1 || exit 1
    node_metric_has slotnum || exit 1
    # shellcheck disable=SC2154  # set by the adapter
    printf '%s' "${slotnum}"
  )
}

# $1 = how the node was started, for the result.
follow_chain() {
  local first="" slot="" end
  end=$(( SECONDS + DEADLINE ))
  while (( SECONDS < end )); do
    kill -0 "${node_pid}" 2>/dev/null || { tail -n 20 "${log}" >&2; fail "${IMPLEMENTATION} stopped, started $1"; }
    slot="$(read_slot 2>/dev/null || true)"
    if [[ "${slot}" =~ ^[0-9]+$ ]] && (( slot > 0 )); then
      [[ -n "${first}" ]] || first="${slot}"
      if (( slot > first )); then
        printf 'latest-release-check: %s, started %s, followed the chain from slot %s to %s\n' \
          "${IMPLEMENTATION}" "$1" "${first}" "${slot}"
        return 0
      fi
    fi
    sleep "${GUILD_SMOKE_POLL:-15}"
  done
  tail -n 20 "${log}" >&2
  fail "${IMPLEMENTATION}, started $1, showed no progress in ${DEADLINE} seconds (first slot ${first:-none}, last ${slot:-none})"
}

case "${IMPLEMENTATION}" in
  amaru)
    bootstrap_node
    "${LAUNCHER}" metrics >>"${log}" 2>&1 &
    pids+=("$!")
    start_node
    follow_chain "from a bootstrap"
    ;;
  dingo)
    start_node
    follow_chain "from genesis"
    if [[ "${BOOTSTRAP}" == [Yy]* ]]; then
      stop_node
      # The folder itself stays as the deploy made it: Dingo checks who can write
      # to it.
      find "${NODE_ROOT:?}/db" -mindepth 1 -delete
      free="$(df -Pk "${NODE_ROOT}" | awk 'NR == 2 { print int($4 / 1048576) }')"
      (( free >= BOOTSTRAP_GB )) ||
        could_not_test "the Mithril snapshot needs ${BOOTSTRAP_GB} GB of free disk, this host has ${free} GB"
      bootstrap_node
      start_node
      follow_chain "from a Mithril snapshot"
    fi
    ;;
esac
printf 'latest-release-check: PASS\n'
