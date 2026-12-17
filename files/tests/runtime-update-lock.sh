#!/usr/bin/env bash
# Scripts that start together, such as the cncli services after a node restart,
# run their update checks at the same moment, and each check takes the
# deployment lock. The checks must take turns: none may fail because another
# update check holds the lock. A deployment that holds the lock for longer still
# keeps every update out: the check is skipped, and the caller does not update
# its own script either.
# shellcheck disable=SC1091,SC2034
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-update-lock.XXXXXX")"
FAKE_BIN="${TEST_ROOT}/bin"
HOLD_FILE="${TEST_ROOT}/hold"
READY_FILE="${TEST_ROOT}/ready"
HOLDER_PID=""
LOCK_FILES=()

cleanup() {
  local lock_file
  rm -f -- "${HOLD_FILE}"
  if [[ -n "${HOLDER_PID}" ]]; then
    wait "${HOLDER_PID}" 2>/dev/null || true
  fi
  for lock_file in "${LOCK_FILES[@]}"; do
    rm -f -- "${lock_file}"
    rmdir -- "${lock_file}.d" 2>/dev/null || true
  done
  rm -rf -- "${TEST_ROOT}"
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_eq() {
  local actual="$1"
  local expected="$2"
  local context="${3:-values differ}"
  [[ "${actual}" == "${expected}" ]] ||
    fail "${context}: expected '${expected}', got '${actual}'"
}

for required_command in awk cmp find grep sha256sum; do
  command -v "${required_command}" >/dev/null 2>&1 ||
    fail "required command is unavailable: ${required_command}"
done

# The fake curl serves the remote copies and takes its time, so each check stays
# inside the lock long enough for the checks started with it to find it busy.
mkdir -p "${FAKE_BIN}"
cat > "${FAKE_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
output=""
url=""
while (( $# > 0 )); do
  case "$1" in
    -o) output="$2"; shift 2 ;;
    -m) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
[[ -n "${output}" ]]
printf '%s\n' "${url}" >> "${FAKE_CURL_LOG}"
sleep "${FAKE_CURL_DELAY:-0}"
cp -- "${FAKE_CURL_ROOT}/${url#*/scripts/}" "${output}"
EOF
chmod 0755 "${FAKE_BIN}/curl"

PATH="${FAKE_BIN}:${PATH}"
UPDATE_CHECK=Y
OFFLINE_MODE=N
BRANCH=master
URL_RAW="https://invalid.example/guild-operators/master"
CURL_TIMEOUT=5
FAKE_CURL_DELAY=0.1
NODE_IMPLEMENTATION="cnode"
FG_YELLOW=""
NC=""
unset GUILD_DEPLOY_LOCK_HELD_FOR COMMON_RUNTIME_LOCK_WAIT
export PATH FAKE_CURL_DELAY NODE_IMPLEMENTATION
. "${REPO_ROOT}/scripts/common-helper-scripts/lib/deployment.library"
. "${REPO_ROOT}/scripts/common-helper-scripts/lib/env.library"

# Services run without a terminal, so an update is never applied on a question.
commonRuntimeIsInteractive() {
  return 1
}

# Installs the six runtime files and a remote copy of each, one version ahead.
prepare_fixture() {
  local name="$1"
  local library remote_file

  NODE_HOME="${TEST_ROOT}/${name}/node"
  PARENT="${NODE_HOME}/scripts"
  NODE_ADAPTER_FILE="${PARENT}/adapters/cnode.adapter"
  FAKE_CURL_ROOT="${TEST_ROOT}/${name}/remote/scripts"
  FAKE_CURL_LOG="${TEST_ROOT}/${name}/curl.log"
  RESULTS="${TEST_ROOT}/${name}/results"
  mkdir -p "${PARENT}/lib" "${PARENT}/adapters" "${RESULTS}" \
    "${FAKE_CURL_ROOT}/common-helper-scripts/lib" \
    "${FAKE_CURL_ROOT}/cnode-helper-scripts"

  for library in deployment env node-api systemd; do
    cp "${REPO_ROOT}/scripts/common-helper-scripts/lib/${library}.library" \
      "${PARENT}/lib/"
    cp "${REPO_ROOT}/scripts/common-helper-scripts/lib/${library}.library" \
      "${FAKE_CURL_ROOT}/common-helper-scripts/lib/"
  done
  cp "${REPO_ROOT}/scripts/common-helper-scripts/env" "${PARENT}/env"
  cp "${REPO_ROOT}/scripts/common-helper-scripts/env" \
    "${FAKE_CURL_ROOT}/common-helper-scripts/env"
  cp "${REPO_ROOT}/scripts/cnode-helper-scripts/cnode.adapter" "${NODE_ADAPTER_FILE}"
  cp "${REPO_ROOT}/scripts/cnode-helper-scripts/cnode.adapter" \
    "${FAKE_CURL_ROOT}/cnode-helper-scripts/cnode.adapter"
  for remote_file in \
    "${FAKE_CURL_ROOT}/common-helper-scripts/lib/"*.library \
    "${FAKE_CURL_ROOT}/common-helper-scripts/env" \
    "${FAKE_CURL_ROOT}/cnode-helper-scripts/cnode.adapter"; do
    printf '\n# remote-bundle-version=2\n' >> "${remote_file}"
  done
  chmod 0644 "${PARENT}/env" "${PARENT}/lib/"*.library "${NODE_ADAPTER_FILE}"
  : > "${FAKE_CURL_LOG}"

  export NODE_HOME PARENT NODE_ADAPTER_FILE FAKE_CURL_ROOT FAKE_CURL_LOG
  LOCK_FILES+=("/tmp/guild-operators-deployment-locks-$(id -u)/$(deployment_target_lock_key "${NODE_HOME}").lock")
}

bundle_snapshot() {
  local target
  for target in "${PARENT}/lib/deployment.library" "${PARENT}/lib/env.library" \
    "${PARENT}/lib/node-api.library" "${PARENT}/lib/systemd.library" \
    "${NODE_ADAPTER_FILE}" "${PARENT}/env"; do
    printf '%s %s\n' "${target##*/}" "$(sha256sum < "${target}" | awk '{print $1}')"
  done
}

assert_no_staging() {
  if find "${PARENT}" \( -name '.common-runtime-stage.*' -o -name '.*.commit.*' \) \
    -print -quit | grep -q .; then
    fail "$1 left common runtime staging files"
  fi
}

# Starts the given number of update checks at once, as systemd starts the
# cncli services, and records each check's status and output.
run_checks_at_once() {
  local count="$1"
  local apply="$2"
  local i pid
  local -a pids=()

  for (( i = 1; i <= count; i++ )); do
    (
      status=0
      checkCommonRuntimeUpdates "${apply}" \
        > "${RESULTS}/${i}.out" 2> "${RESULTS}/${i}.err" || status=$?
      printf '%s\n' "${status}" > "${RESULTS}/${i}.status"
    ) &
    pids+=("$!")
  done
  for pid in "${pids[@]}"; do
    wait "${pid}"
  done
}

statuses() {
  cat "${RESULTS}"/*.status | sort | tr '\n' ' '
}

# Five checks the way the scripts run them: none may fail or skip because the
# others hold the lock, and every one of them does its whole check.
prepare_fixture "callers"
before="$(bundle_snapshot)"
run_checks_at_once 5 N
assert_eq "$(statuses)" "0 0 0 0 0 " "update checks started together"
if grep -q 'Another deployment' "${RESULTS}"/*.err; then
  fail "an update check gave up on a lock held by another update check"
fi
grep -q 'Waiting up to 30 seconds' "${RESULTS}"/*.err ||
  fail "the update checks did not overlap, so the test proved nothing"
assert_eq "$(wc -l < "${FAKE_CURL_LOG}" | tr -d ' ')" "30" \
  "downloads of five complete update checks"
assert_eq "$(bundle_snapshot)" "${before}" "update checks without a terminal changed files"
assert_no_staging "update checks started together"

# With automatic updates the first check applies the bundle and the ones that
# waited for it find nothing left to do.
prepare_fixture "auto-update"
run_checks_at_once 5 Y
assert_eq "$(statuses)" "0 0 0 0 1 " "automatic update checks started together"
if grep -q 'Another deployment' "${RESULTS}"/*.err; then
  fail "an automatic update check gave up on a lock held by another update check"
fi
for target in "${PARENT}/lib/"*.library "${NODE_ADAPTER_FILE}" "${PARENT}/env"; do
  grep -q '^# remote-bundle-version=2$' "${target}" ||
    fail "the automatic update missed ${target##*/}"
done
assert_no_staging "automatic update checks started together"

# A deployment holds the lock for longer than a check waits: the check is
# skipped without downloading or changing anything.
prepare_fixture "deployment"
before="$(bundle_snapshot)"
: > "${HOLD_FILE}"
(
  deployment_target_lock_acquire "${NODE_HOME}" || exit 1
  : > "${READY_FILE}"
  while [[ -e "${HOLD_FILE}" ]]; do
    sleep 0.1
  done
  deployment_target_lock_release
) &
HOLDER_PID=$!
for (( tries = 0; tries < 100; tries++ )); do
  [[ -e "${READY_FILE}" ]] && break
  sleep 0.1
done
[[ -e "${READY_FILE}" ]] || fail "the stand-in deployment did not take the lock"

status=0
COMMON_RUNTIME_LOCK_WAIT=1 checkCommonRuntimeUpdates Y \
  > "${RESULTS}/held.out" 2> "${RESULTS}/held.err" || status=$?
assert_eq "${status}" "3" "update check while a deployment holds the lock"
grep -q 'Skipping the script update check for this run' "${RESULTS}/held.out" ||
  fail "a skipped update check did not say so"
grep -q 'Another deployment or branch/runtime update is active' "${RESULTS}/held.err" ||
  fail "a skipped update check did not name the busy lock"
assert_eq "$(wc -l < "${FAKE_CURL_LOG}" | tr -d ' ')" "0" \
  "downloads while a deployment holds the lock"
assert_eq "$(bundle_snapshot)" "${before}" "update check changed files during a deployment"
assert_no_staging "update check during a deployment"

rm -f -- "${HOLD_FILE}"
wait "${HOLDER_PID}" || fail "the stand-in deployment failed"
HOLDER_PID=""
status=0
checkCommonRuntimeUpdates Y > /dev/null 2>&1 || status=$?
assert_eq "${status}" "1" "update check after the deployment finished"

status=0
deployment_target_lock_acquire "${NODE_HOME}" "soon" 2>/dev/null || status=$?
assert_eq "${status}" "2" "lock wait that is not a number of seconds"

# Every script that runs the runtime update check must also leave its own
# update alone when the check was skipped (status 3).
callers=0
while IFS= read -r caller; do
  callers=$((callers + 1))
  awk '
    /checkCommonRuntimeUpdates N/ { inside = 1 }
    inside && /(-ne 3|^[[:space:]]*3\))/ { handled = 1 }
    inside && /checkUpdate / { exit }
    END { exit !handled }
  ' "${caller}" ||
    fail "${caller#"${REPO_ROOT}/"} updates its own script after a skipped runtime update check"
done < <(grep -rl --include='*.sh' --include='*.library' \
  'checkCommonRuntimeUpdates N' "${REPO_ROOT}/scripts")
(( callers >= 4 )) || fail "found only ${callers} scripts that run the runtime update check"

printf 'runtime update lock tests passed\n'
