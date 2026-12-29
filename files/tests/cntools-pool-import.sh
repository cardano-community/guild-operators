#!/usr/bin/env bash
# CNTools pool import names the missing or invalid file. A hot-node folder
# without cold.vkey is refused with that file name; a folder that has
# cold.skey can derive the public key. A stand-in cardano-cli derives public
# keys and a pool ID from the test envelopes; no node is needed.
# shellcheck disable=SC2034 # Library state is set here and read by the libraries.
set -o pipefail

if (( BASH_VERSINFO[0] < 5 )); then
  printf 'cntools pool import tests skipped: Bash 5+ required\n'
  exit 0
fi
command -v jq >/dev/null 2>&1 || { printf 'cntools pool import tests skipped: jq is not installed\n'; exit 0; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
LIB="${REPO_ROOT}/scripts/common-helper-scripts/cntools/lib"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-cntools-pool-import.XXXXXX")"
TEST_ROOT="$(cd "${TEST_ROOT}" && pwd -P)"
trap 'chmod -R u+rwx "${TEST_ROOT}" 2>/dev/null; rm -rf "${TEST_ROOT}"' EXIT
chmod 700 "${TEST_ROOT}"
failures=0
fail() { printf 'FAIL: %s\n' "$*" >&2; failures=$((failures + 1)); }
assert_eq() { [[ "$1" == "$2" ]] || fail "$3: expected '$2', got '$1'"; }
assert_contains() { [[ "$1" == *"$2"* ]] || fail "$3: '$2' not in '$1'"; }
assert_not_contains() { [[ "$1" != *"$2"* ]] || fail "$3: '$2' found in '$1'"; }

LOG_LINES=()
cntools_log() { LOG_LINES+=("[$1] $2"); }
cntools_transaction_log() { cntools_log "${1:-INFO}" "${2:-}"; }
cntools_transaction_temp_file() { local file=''; file="$(mktemp "${TEST_ROOT}/temp.XXXXXX")"; printf -v "$1" '%s' "${file}"; }
cntools_transaction_run_cli() { local output="$1" errors="$2"; shift 3; "$@" > "${output}" 2> "${errors}"; }
cntools_transaction_log_cli_failure() {
  local context="$1" status="$2" errors="$3" stdout="$4" detail=""
  detail="$(head -n 1 "${errors}" 2>/dev/null || true)"
  CNTOOLS_TRANSACTION_ERROR="${context} (status ${status})${detail:+: ${detail}}"
  cntools_transaction_log ERROR "${CNTOOLS_TRANSACTION_ERROR}"
}
cntools_run_command() { shift 2; "$@"; }

# shellcheck source=/dev/null
for library in filesystem bech32 wallet pool-id pool pool-files pool-key pool-create; do
  . "${LIB}/${library}.sh" || { printf 'FAIL: cannot load %s\n' "${library}" >&2; exit 1; }
done

CNTOOLS_POOL_DIR="${TEST_ROOT}/pools"
CNTOOLS_LOG="${TEST_ROOT}/cntools.log"
mkdir -m 700 "${CNTOOLS_POOL_DIR}" "${TEST_ROOT}/bin" "${TEST_ROOT}/sources"

# A stand-in cardano-cli: the public key keeps the signing key bytes, and the
# pool ID is the first 56 hex digits of the cold public key.
CNTOOLS_CLI="${TEST_ROOT}/bin/cardano-cli"
cat > "${CNTOOLS_CLI}" <<STUB
#!${BASH}
. "${LIB}/bech32.sh"
. "${LIB}/pool-id.sh"
STUB
cat >> "${CNTOOLS_CLI}" <<'STUB'
args=" $* " signing='' vkey_out='' cold=''
while (( $# > 0 )); do
  case "$1" in
    --signing-key-file) signing="$2"; shift ;;
    --verification-key-file) vkey_out="$2"; shift ;;
    --cold-verification-key-file) cold="$2"; shift ;;
  esac
  shift
done
if [[ -n "${STUB_FAIL:-}" && "${args}" == *" ${STUB_FAIL} "* ]]; then
  printf 'Error: boom\n' >&2
  exit 1
fi
case "${args}" in
  *" key verification-key "*)
    jq '.type |= sub("Signing"; "Verification") | .description = "Verification Key"' "${signing}" > "${vkey_out}" ;;
  *" stake-pool id "*)
    hex="$(jq -r '.cborHex[4:60]' "${cold}")"
    cntools_pool_id_encode_into pool_id "${hex}" || exit 1
    printf '%s\n' "${pool_id}" ;;
  *)
    printf 'unsupported stub command: %s\n' "${args}" >&2
    exit 1 ;;
esac
STUB
chmod 700 "${CNTOOLS_CLI}"

# 32-byte keys: fill with one hex digit so each fixture is distinct.
key_cbor() { local fill="$1" n="${2:-32}" i; printf '58%02x' "${n}"; for ((i = 0; i < n; i++)); do printf '%s' "${fill}"; done; }

write_key() {
  local file="$1" type="$2" cbor="$3"
  jq -n --arg type "${type}" --arg cbor "${cbor}" \
    '{type:$type, description:"Key", cborHex:$cbor}' > "${file}"
  chmod 600 "${file}"
}

COLD_PUB="$(key_cbor aa)"
COLD_OTHER="$(key_cbor bb)"
KES_PUB="$(key_cbor cc)"

make_source() {
  local name="$1"
  SOURCE="${TEST_ROOT}/sources/${name}"
  rm -rf "${SOURCE}"
  mkdir -m 700 "${SOURCE}"
}

import_pool() {
  local name="$1"
  CNTOOLS_POOL_WRITE_ERROR=''
  LOG_LINES=()
  status=0
  cntools_pool_import_directory "${name}" "${SOURCE}" || status=$?
}

# A public-only hot-node folder with matching cold, KES and certificate files.
make_hot_source() {
  make_source "$1"
  write_key "${SOURCE}/cold.vkey" StakePoolVerificationKey_ed25519 "${COLD_PUB}"
  write_key "${SOURCE}/hot.vkey" KesVerificationKey_ed25519_kes_2^6 "${KES_PUB}"
  write_key "${SOURCE}/vrf.vkey" VrfVerificationKey_PraosVRF "${KES_PUB}"
  jq -n --arg cbor "82845820${KES_PUB:4}00005840$(printf '00%.0s' {1..64})5820${COLD_PUB:4}" \
    '{type:"NodeOperationalCertificate", description:"Operational Certificate", cborHex:$cbor}' > "${SOURCE}/op.cert"
  jq -n --arg cbor "82005820${COLD_PUB:4}" \
    '{type:"NodeOperationalCertificateIssueCounter", description:"Next certificate issue number", cborHex:$cbor}' > "${SOURCE}/cold.counter"
}

# ── problem helpers ──────────────────────────────────────────────────────────
problem=''
cntools_pool_key_problem_into problem "${TEST_ROOT}/missing.vkey" cold verification
assert_eq "${problem}" "missing.vkey is missing" "a missing key file is named"

make_hot_source helper
cntools_pool_key_problem_into problem "${SOURCE}/cold.vkey" cold verification
assert_eq "${problem}" "" "a valid cold.vkey has no problem"
write_key "${SOURCE}/cold.vkey" PaymentVerificationKeyShelley_ed25519 "${COLD_PUB}"
cntools_pool_key_problem_into problem "${SOURCE}/cold.vkey" cold verification
assert_contains "${problem}" "cold.vkey has key type PaymentVerificationKeyShelley_ed25519" "a wrong key type is named"
printf 'not-json\n' > "${SOURCE}/cold.vkey"
cntools_pool_key_problem_into problem "${SOURCE}/cold.vkey" cold verification
assert_eq "${problem}" "cold.vkey is not valid JSON" "invalid JSON is named"

# ── successful imports ───────────────────────────────────────────────────────
make_hot_source hot
import_pool imported-hot
assert_eq "${status}" 0 "a public-only hot-node folder imports"
assert_eq "${CNTOOLS_POOL_WRITE_ERROR}" "" "a successful import leaves no error"
[[ -f "${CNTOOLS_POOL_DIR}/imported-hot/cold.vkey" ]] || fail "imported-hot kept cold.vkey"
[[ -f "${CNTOOLS_POOL_DIR}/imported-hot/pool.id" ]] || fail "imported-hot wrote pool.id"
[[ -f "${SOURCE}/cold.vkey" ]] || fail "the source folder was changed"

make_source skey-only
write_key "${SOURCE}/cold.skey" StakePoolSigningKey_ed25519 "${COLD_PUB}"
import_pool imported-skey
assert_eq "${status}" 0 "cold.skey alone can derive cold.vkey"
[[ -f "${CNTOOLS_POOL_DIR}/imported-skey/cold.vkey" ]] || fail "derived cold.vkey was not published"

# ── missing files ────────────────────────────────────────────────────────────
make_source no-cold
write_key "${SOURCE}/hot.vkey" KesVerificationKey_ed25519_kes_2^6 "${KES_PUB}"
write_key "${SOURCE}/vrf.vkey" VrfVerificationKey_PraosVRF "${KES_PUB}"
import_pool missing-cold
assert_eq "${status}" 1 "import without cold.vkey fails"
assert_contains "${CNTOOLS_POOL_WRITE_ERROR}" "cold.vkey is missing" "the missing cold.vkey is named"
assert_contains "${CNTOOLS_POOL_WRITE_ERROR}" "Copy cold.vkey from the air-gapped system" "the air-gapped copy hint is shown"
assert_not_contains "${CNTOOLS_POOL_WRITE_ERROR}" "invalid or inconsistent" "the old generic identity error is gone"
assert_contains "${LOG_LINES[*]}" "cold.vkey is missing" "the log names the missing file"
[[ ! -e "${CNTOOLS_POOL_DIR}/missing-cold" ]] || fail "a failed import published a pool folder"

make_source encrypted-cold
printf 'encrypted\n' > "${SOURCE}/cold.skey.gpg"
chmod 600 "${SOURCE}/cold.skey.gpg"
import_pool missing-encrypted
assert_eq "${status}" 1 "encrypted cold.skey without cold.vkey fails"
assert_contains "${CNTOOLS_POOL_WRITE_ERROR}" "cold.vkey is missing and cold.skey is encrypted" "encrypted cold material is named"

make_hot_source cert-no-hot
rm -f "${SOURCE}/hot.vkey"
import_pool missing-hot
assert_eq "${status}" 1 "op.cert without hot.vkey fails"
assert_contains "${CNTOOLS_POOL_WRITE_ERROR}" "hot.vkey is missing, but op.cert is present" "the missing hot.vkey is named"

make_source hw-no-vkey
jq -n --arg pub "5840${COLD_PUB:4}$(printf '00%.0s' {1..32})" \
  '{type:"StakePoolHWSigningFile_ed25519", description:"Hardware", path:"1853H/1815H/0H/0H", cborXPubKeyHex:$pub}' \
  > "${SOURCE}/cold.hwsfile"
chmod 600 "${SOURCE}/cold.hwsfile"
import_pool missing-hw-vkey
assert_eq "${status}" 1 "a hardware reference without cold.vkey fails"
assert_contains "${CNTOOLS_POOL_WRITE_ERROR}" "cold.vkey is missing beside cold.hwsfile" "hardware import names the missing public key"

# ── invalid or mismatched files ──────────────────────────────────────────────
make_hot_source bad-cold
write_key "${SOURCE}/cold.vkey" StakePoolVerificationKey_ed25519 "5820abcd"
import_pool invalid-cold
assert_eq "${status}" 1 "an invalid cold.vkey fails"
assert_contains "${CNTOOLS_POOL_WRITE_ERROR}" "cold.vkey has an invalid stake pool verification key encoding" "the invalid cold.vkey is named"

make_source mismatch-cold
write_key "${SOURCE}/cold.skey" StakePoolSigningKey_ed25519 "${COLD_PUB}"
write_key "${SOURCE}/cold.vkey" StakePoolVerificationKey_ed25519 "${COLD_OTHER}"
import_pool mismatch-cold
assert_eq "${status}" 1 "mismatched cold keys fail"
assert_contains "${CNTOOLS_POOL_WRITE_ERROR}" "cold.vkey does not match cold.skey" "the mismatched cold pair is named"

make_hot_source bad-counter
jq -n --arg cbor "82005820${COLD_OTHER:4}" \
  '{type:"NodeOperationalCertificateIssueCounter", description:"Next certificate issue number", cborHex:$cbor}' > "${SOURCE}/cold.counter"
import_pool bad-counter
assert_eq "${status}" 1 "a counter for another cold key fails"
assert_contains "${CNTOOLS_POOL_WRITE_ERROR}" "cold.counter is not a valid issue counter for cold.vkey" "the counter mismatch is named"

make_hot_source bad-cert
jq -n --arg cbor "82845820${KES_PUB:4}00005840$(printf '00%.0s' {1..64})5820${COLD_OTHER:4}" \
  '{type:"NodeOperationalCertificate", description:"Operational Certificate", cborHex:$cbor}' > "${SOURCE}/op.cert"
import_pool bad-cert
assert_eq "${status}" 1 "an op.cert for another cold key fails"
assert_contains "${CNTOOLS_POOL_WRITE_ERROR}" "op.cert does not match hot.vkey and cold.vkey" "the certificate mismatch is named"

cntools_pool_id_encode_into wrong_id "${COLD_OTHER:4:56}" || fail "could not encode a foreign pool ID"
make_hot_source bad-id
printf '%s\n' "${wrong_id}" > "${SOURCE}/pool.id"
chmod 600 "${SOURCE}/pool.id"
import_pool bad-id
assert_eq "${status}" 1 "a pool.id that does not match cold.vkey fails"
assert_contains "${CNTOOLS_POOL_WRITE_ERROR}" "pool.id does not match the pool ID derived from cold.vkey" "the pool.id mismatch is named"

make_source bad-bls
write_key "${SOURCE}/cold.vkey" StakePoolVerificationKey_ed25519 "${COLD_PUB}"
write_key "${SOURCE}/bls.vkey" PaymentVerificationKeyShelley_ed25519 "${COLD_PUB}"
import_pool bad-bls
assert_eq "${status}" 1 "an invalid bls.vkey fails"
assert_contains "${CNTOOLS_POOL_WRITE_ERROR}" "bls.vkey has key type PaymentVerificationKeyShelley_ed25519" "the invalid BLS key is named"

make_source mixed-cold
write_key "${SOURCE}/cold.skey" StakePoolSigningKey_ed25519 "${COLD_PUB}"
printf 'encrypted\n' > "${SOURCE}/cold.skey.gpg"
chmod 600 "${SOURCE}/cold.skey.gpg"
import_pool mixed-cold
assert_eq "${status}" 1 "mixed cold signing material fails"
assert_contains "${CNTOOLS_POOL_WRITE_ERROR}" "cold.skey, cold.skey.gpg and cold.hwsfile cannot be combined" "mixed cold files are named"

if (( failures > 0 )); then
  printf 'cntools pool import tests: %d failure(s)\n' "${failures}" >&2
  exit 1
fi
printf 'cntools pool import tests passed\n'
