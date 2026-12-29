#!/usr/bin/env bash
# CNTools Pool → Validate reports each pool file without changing the folder.
# A hot-node layout may omit cold.skey; a present cold.skey is a security
# warning. A stand-in cardano-cli derives public keys and a pool ID.
# shellcheck disable=SC2034 # Library state is set here and read by the libraries.
set -o pipefail

if (( BASH_VERSINFO[0] < 5 )); then
  printf 'cntools pool validate tests skipped: Bash 5+ required\n'
  exit 0
fi
command -v jq >/dev/null 2>&1 || { printf 'cntools pool validate tests skipped: jq is not installed\n'; exit 0; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
LIB="${REPO_ROOT}/scripts/common-helper-scripts/cntools/lib"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-cntools-pool-validate.XXXXXX")"
TEST_ROOT="$(cd "${TEST_ROOT}" && pwd -P)"
trap 'chmod -R u+rwx "${TEST_ROOT}" 2>/dev/null; rm -rf "${TEST_ROOT}"' EXIT
chmod 700 "${TEST_ROOT}"
failures=0
fail() { printf 'FAIL: %s\n' "$*" >&2; failures=$((failures + 1)); }
assert_eq() { [[ "$1" == "$2" ]] || fail "$3: expected '$2', got '$1'"; }
assert_contains() { [[ "$1" == *"$2"* ]] || fail "$3: '$2' not in '$1'"; }

cntools_log() { :; }
cntools_transaction_log() { :; }
cntools_transaction_temp_file() { local file=''; file="$(mktemp "${TEST_ROOT}/temp.XXXXXX")"; printf -v "$1" '%s' "${file}"; }
cntools_transaction_run_cli() { local output="$1" errors="$2"; shift 3; "$@" > "${output}" 2> "${errors}"; }

# shellcheck source=/dev/null
for library in filesystem bech32 wallet wallet-key pool-id pool pool-key pool-validate; do
  . "${LIB}/${library}.sh" || { printf 'FAIL: cannot load %s\n' "${library}" >&2; exit 1; }
done

mkdir -m 700 "${TEST_ROOT}/bin" "${TEST_ROOT}/pools"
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
case "${args}" in
  *" key verification-key "*)
    type="$(jq -r .type "${signing}")"
    case "${type}" in
      KesSigningKey_ed25519_kes_2^6)
        jq -n --arg cbor "${KES_PUB}" '{type:"KesVerificationKey_ed25519_kes_2^6", description:"Verification Key", cborHex:$cbor}' > "${vkey_out}" ;;
      VrfSigningKey_PraosVRF)
        jq -n --arg cbor "${KES_PUB}" '{type:"VrfVerificationKey_PraosVRF", description:"Verification Key", cborHex:$cbor}' > "${vkey_out}" ;;
      *)
        jq '.type |= sub("Signing"; "Verification") | .description = "Verification Key"' "${signing}" > "${vkey_out}" ;;
    esac ;;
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
VRF_SEC="5840$(printf 'dd%.0s' {1..64})"
export KES_PUB

row_for() {
  local want="$1" index=0
  ROW_STATE=''; ROW_DETAIL=''; ROW_ROLE=''
  for index in "${!CNTOOLS_POOL_VALIDATE_FILE[@]}"; do
    [[ "${CNTOOLS_POOL_VALIDATE_FILE[index]}" == "${want}" ]] || continue
    ROW_STATE="${CNTOOLS_POOL_VALIDATE_STATE[index]}"
    ROW_DETAIL="${CNTOOLS_POOL_VALIDATE_DETAIL[index]}"
    ROW_ROLE="${CNTOOLS_POOL_VALIDATE_ROLE[index]}"
    return 0
  done
  fail "no validate row for ${want}"
  return 1
}

make_hot_pool() {
  POOL="${TEST_ROOT}/pools/$1"
  rm -rf "${POOL}"
  mkdir -m 700 "${POOL}"
  write_key "${POOL}/cold.vkey" StakePoolVerificationKey_ed25519 "${COLD_PUB}"
  write_key "${POOL}/hot.skey" 'KesSigningKey_ed25519_kes_2^6' "590260$(printf '11%.0s' {1..608})"
  write_key "${POOL}/hot.vkey" 'KesVerificationKey_ed25519_kes_2^6' "${KES_PUB}"
  write_key "${POOL}/vrf.skey" VrfSigningKey_PraosVRF "${VRF_SEC}"
  write_key "${POOL}/vrf.vkey" VrfVerificationKey_PraosVRF "${KES_PUB}"
  jq -n --arg cbor "82845820${KES_PUB:4}00005840$(printf '00%.0s' {1..64})5820${COLD_PUB:4}" \
    '{type:"NodeOperationalCertificate", description:"Operational Certificate", cborHex:$cbor}' > "${POOL}/op.cert"
  jq -n --arg cbor "82005820${COLD_PUB:4}" \
    '{type:"NodeOperationalCertificateIssueCounter", description:"Next certificate issue number", cborHex:$cbor}' > "${POOL}/cold.counter"
  printf '10\n' > "${POOL}/kes.start"
  chmod 600 "${POOL}/op.cert" "${POOL}/cold.counter" "${POOL}/kes.start"
}

# ── hot-node layout ──────────────────────────────────────────────────────────
make_hot_pool hot
before="$(find "${POOL}" -type f | sort)"
cntools_pool_validate_collect "${POOL}" || fail "hot-node collect failed"
after="$(find "${POOL}" -type f | sort)"
assert_eq "${after}" "${before}" "validate does not add or remove pool files"
assert_eq "${CNTOOLS_POOL_VALIDATE_LAYOUT}" "Public only · expected on a hot node" "hot-node layout"
row_for cold.skey
assert_eq "${ROW_STATE}" Missing "hot node may omit cold.skey"
assert_contains "${ROW_DETAIL}" "air-gapped" "missing cold.skey names the air-gapped system"
assert_eq "${ROW_ROLE}" success "missing cold.skey on a hot node is not an error"
row_for cold.vkey
assert_eq "${ROW_STATE}" Present "hot node has cold.vkey"
assert_eq "${CNTOOLS_POOL_VALIDATE_ERRORS}" 0 "a complete hot-node folder has no errors"
[[ ! -e "${POOL}/cold.skey" ]] || fail "validate wrote cold.skey"

# ── cold.skey on this host ───────────────────────────────────────────────────
make_hot_pool with-cold
write_key "${POOL}/cold.skey" StakePoolSigningKey_ed25519 "${COLD_PUB}"
cntools_pool_validate_collect "${POOL}" || fail "signing-host collect failed"
assert_contains "${CNTOOLS_POOL_VALIDATE_LAYOUT}" "Cold signing material" "layout names cold signing material"
row_for cold.skey
assert_eq "${ROW_STATE}" Present "cold.skey is reported present"
assert_contains "${ROW_DETAIL}" "should never sit on a hot node" "cold.skey is marked security-critical"
assert_eq "${ROW_ROLE}" warning "cold.skey presence is a warning"

# ── missing cold.vkey ────────────────────────────────────────────────────────
make_hot_pool no-vkey
rm -f "${POOL}/cold.vkey"
cntools_pool_validate_collect "${POOL}" || fail "missing vkey collect failed"
row_for cold.vkey
assert_eq "${ROW_STATE}" Missing "missing cold.vkey is reported"
assert_contains "${ROW_DETAIL}" "cold.vkey is missing" "the missing public key is named"
assert_eq "${ROW_ROLE}" danger "missing cold.vkey is an error"
(( CNTOOLS_POOL_VALIDATE_ERRORS > 0 )) || fail "missing cold.vkey counts as an error"

# ── invalid and mismatched files ─────────────────────────────────────────────
make_hot_pool bad-vkey
write_key "${POOL}/cold.vkey" StakePoolVerificationKey_ed25519 "5820abcd"
cntools_pool_validate_collect "${POOL}" || fail "invalid vkey collect failed"
row_for cold.vkey
assert_eq "${ROW_STATE}" Invalid "invalid cold.vkey is reported"
assert_contains "${ROW_DETAIL}" "cold.vkey" "the invalid file is named"

make_hot_pool mismatch
write_key "${POOL}/cold.skey" StakePoolSigningKey_ed25519 "${COLD_PUB}"
write_key "${POOL}/cold.vkey" StakePoolVerificationKey_ed25519 "${COLD_OTHER}"
cntools_pool_validate_collect "${POOL}" || fail "mismatch collect failed"
mismatch_text="${CNTOOLS_POOL_VALIDATE_STATE[*]} ${CNTOOLS_POOL_VALIDATE_DETAIL[*]}"
assert_contains "${mismatch_text}" "cold.vkey does not match cold.skey" "a mismatched cold pair is reported"

make_hot_pool bad-cert
jq -n --arg cbor "82845820${KES_PUB:4}00005840$(printf '00%.0s' {1..64})5820${COLD_OTHER:4}" \
  '{type:"NodeOperationalCertificate", description:"Operational Certificate", cborHex:$cbor}' > "${POOL}/op.cert"
chmod 600 "${POOL}/op.cert"
cntools_pool_validate_collect "${POOL}" || fail "bad cert collect failed"
row_for op.cert
assert_eq "${ROW_STATE}" Invalid "a certificate for another cold key is invalid"
assert_contains "${ROW_DETAIL}" "op.cert does not match" "the certificate mismatch is named"

if (( failures > 0 )); then
  printf 'cntools pool validate tests: %d failure(s)\n' "${failures}" >&2
  exit 1
fi
printf 'cntools pool validate tests passed\n'
