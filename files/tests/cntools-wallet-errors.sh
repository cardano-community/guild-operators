#!/usr/bin/env bash
# CNTools wallet preparation names what is wrong: the file and the reason, on
# the screen (the funding wallet error) and in the log, for every check of a
# wallet's public files. A small stand-in for cardano-cli derives addresses
# and hashes from the test keys; no node or real CLI is needed.
set -o pipefail

if (( BASH_VERSINFO[0] < 5 )); then
  printf 'cntools wallet error tests skipped: Bash 5+ required\n'
  exit 0
fi
command -v jq >/dev/null 2>&1 || { printf 'cntools wallet error tests skipped: jq is not installed\n'; exit 0; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
LIB="${REPO_ROOT}/scripts/common-helper-scripts/cntools/lib"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-cntools-wallet-errors.XXXXXX")"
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
# shellcheck source=/dev/null
for library in number filesystem bech32 wallet wallet-material wallet-key wallet-address wallet-id transaction recipient wallet-payment; do
  . "${LIB}/${library}.sh" || { printf 'FAIL: cannot load %s\n' "${library}" >&2; exit 1; }
done
# The real runner adds a timeout and a CMD log line; the command is the same.
cntools_run_command_timeout() { shift 3; "$@"; }
cntools_transaction_temp_file() { local file=''; file="$(mktemp "${TEST_ROOT}/temp.XXXXXX")"; printf -v "$1" '%s' "${file}"; }
cntools_transaction_run_cli() { local output="$1" errors="$2"; shift 3; "$@" > "${output}" 2> "${errors}"; }

CNTOOLS_NETWORK=mainnet CNTOOLS_LOG=/opt/cardano/cnode/logs/cntools.log
CNTOOLS_WALLET_DIR="${TEST_ROOT}/wallets"
CNTOOLS_WALLET_PAY_VKEY_FILENAME=payment.vkey CNTOOLS_WALLET_PAY_SKEY_FILENAME=payment.skey CNTOOLS_WALLET_HW_PAY_SKEY_FILENAME=payment.hwsfile
CNTOOLS_WALLET_STAKE_VKEY_FILENAME=stake.vkey CNTOOLS_WALLET_STAKE_SKEY_FILENAME=stake.skey CNTOOLS_WALLET_HW_STAKE_SKEY_FILENAME=stake.hwsfile
CNTOOLS_WALLET_PAY_SCRIPT_FILENAME=payment.script CNTOOLS_WALLET_STAKE_SCRIPT_FILENAME=stake.script
CNTOOLS_WALLET_PAY_ADDR_FILENAME=payment.addr CNTOOLS_WALLET_BASE_ADDR_FILENAME=base.addr CNTOOLS_WALLET_STAKE_ADDR_FILENAME=reward.addr
CNTOOLS_WALLET_PAY_CRED_FILENAME=payment.cred CNTOOLS_WALLET_STAKE_CRED_FILENAME=stake.cred
CNTOOLS_WALLET_PAY_SCRIPT_CRED_FILENAME=payment.script.cred CNTOOLS_WALLET_STAKE_SCRIPT_CRED_FILENAME=stake.script.cred
CNTOOLS_WALLET_DERIVATION_PATH_FILENAME=derivation.path
mkdir -m 700 "${CNTOOLS_WALLET_DIR}" "${TEST_ROOT}/bin"

# ── a stand-in cardano-cli ───────────────────────────────────────────────────
# A key's hash is the first 56 hex digits of its key bytes, so the test knows
# every address and credential. STUB_FAIL names a command that fails.
CNTOOLS_CLI="${TEST_ROOT}/bin/cardano-cli"
cat > "${CNTOOLS_CLI}" <<STUB
#!${BASH}
. "${LIB}/bech32.sh"
STUB
cat >> "${CNTOOLS_CLI}" <<'STUB'
args=" $* " out='' payment='' stake='' signing='' vkey_out='' network=1 hrp=addr
while (( $# > 0 )); do
  case "$1" in
    --out-file) out="$2"; shift ;;
    --payment-verification-key-file) payment="$2"; shift ;;
    --stake-verification-key-file) stake="$2"; shift ;;
    --signing-key-file) signing="$2"; shift ;;
    --verification-key-file) vkey_out="$2"; shift ;;
    --testnet-magic) network=0; shift ;;
  esac
  shift
done
if [[ -n "${STUB_FAIL:-}" && "${args}" == *" ${STUB_FAIL} "* ]]; then
  printf '\nCommand failed: %s\nError: boom\n' "${STUB_FAIL}" >&2; exit 1
fi
hash_of() { jq -r '.cborHex[4:60]' "$1"; }
emit() { if [[ -n "${out}" ]]; then printf '%s' "$1" > "${out}"; else printf '%s\n' "$1"; fi; }
(( network == 1 )) || hrp=addr_test
case "${args}" in
  *" key verification-key "*)
    jq '.type |= sub("Signing"; "Verification")' "${signing}" > "${vkey_out}" ;;
  *" key-hash "*) emit "$(hash_of "${payment:-${stake}}")" ;;
  *" stake-address build "*)
    cntools_bech32_encode_into a "e${network}$(hash_of "${stake}")" "${hrp/addr/stake}"; emit "${a}" ;;
  *" address build "*)
    if [[ -n "${stake}" ]]; then cntools_bech32_encode_into a "0${network}$(hash_of "${payment}")$(hash_of "${stake}")" "${hrp}"
    else cntools_bech32_encode_into a "6${network}$(hash_of "${payment}")" "${hrp}"; fi
    emit "${a}" ;;
  *) printf 'stand-in cardano-cli: unknown command:%s\n' "${args}" >&2; exit 1 ;;
esac
STUB
chmod 700 "${CNTOOLS_CLI}"

# ── test wallets ─────────────────────────────────────────────────────────────
key_number=0
key_file() { # FILE TYPE: a key with a new 32-byte key, unique in every part
  local id=''
  key_number=$((key_number + 1))
  printf -v id '%08x' "$((key_number * 7919))"
  printf '{"type":"%s","description":"","cborHex":"5820%s"}\n' "$2" "${id}${id}${id}${id}${id}${id}${id}${id}" > "$1"
}
cli() { "${CNTOOLS_CLI}" "$@"; }
# A complete CLI wallet: keys and every public file, as CNTools makes them.
make_wallet() {
  local directory="${CNTOOLS_WALLET_DIR}/$1"
  mkdir -m 700 "${directory}"
  key_file "${directory}/payment.skey" PaymentSigningKeyShelley_ed25519
  key_file "${directory}/stake.skey" StakeSigningKeyShelley_ed25519
  jq '.type="PaymentVerificationKeyShelley_ed25519"' "${directory}/payment.skey" > "${directory}/payment.vkey"
  jq '.type="StakeVerificationKeyShelley_ed25519"' "${directory}/stake.skey" > "${directory}/stake.vkey"
  chmod 600 "${directory}/payment.skey" "${directory}/stake.skey"
  cli address build --payment-verification-key-file "${directory}/payment.vkey" --mainnet --out-file "${directory}/payment.addr"
  cli address build --payment-verification-key-file "${directory}/payment.vkey" --stake-verification-key-file "${directory}/stake.vkey" --mainnet --out-file "${directory}/base.addr"
  cli latest stake-address build --stake-verification-key-file "${directory}/stake.vkey" --mainnet --out-file "${directory}/reward.addr"
  cli address key-hash --payment-verification-key-file "${directory}/payment.vkey" --out-file "${directory}/payment.cred"
  cli latest stake-address key-hash --stake-verification-key-file "${directory}/stake.vkey" --out-file "${directory}/stake.cred"
}
# Prepare a funding wallet: status, the screen message and the log lines.
# summary is written by the function under test through its output argument.
status=0 message='' log='' summary=''
prepare() {
  LOG_LINES=(); CNTOOLS_TRANSACTION_ERROR=''; status=0
  cntools_payment_prepare_wallet "${CNTOOLS_WALLET_DIR}/$1" || status=$?
  message="${CNTOOLS_TRANSACTION_ERROR}"
  log="$(printf '%s\n' "${LOG_LINES[@]}")"
  assert_not_contains "${message}" "no reason was recorded" "$1: every failure has its reason"
}
LOG_PATH="${CNTOOLS_LOG}"
remake='Move it out of the wallet folder and CNTools makes it again from the keys or scripts'

# A complete wallet, and one whose public files CNTools still has to make.
make_wallet good
prepare good
assert_eq "${status}|${message}" "0|" "a complete wallet is prepared"
assert_not_contains "${log}" "[ERROR]" "a complete wallet logs no error"
make_wallet fresh
rm -f "${CNTOOLS_WALLET_DIR}"/fresh/{payment.vkey,payment.addr,base.addr,reward.addr,payment.cred,stake.cred}
prepare fresh
assert_eq "${status}|${message}" "0|" "missing public files are made from the keys"
assert_eq "$(cat "${CNTOOLS_WALLET_DIR}/good/base.addr" | wc -c | tr -d ' ')" "$(cat "${CNTOOLS_WALLET_DIR}/fresh/base.addr" | wc -c | tr -d ' ')" "the made base address has the usual length"

# An address for the other network.
make_wallet testnet
cli address build --payment-verification-key-file "${CNTOOLS_WALLET_DIR}/testnet/payment.vkey" --testnet-magic 1 --out-file "${TEST_ROOT}/t.addr"
cp "${TEST_ROOT}/t.addr" "${CNTOOLS_WALLET_DIR}/testnet/payment.addr"
prepare testnet
assert_eq "${status}" 1 "a testnet address on mainnet is refused"
assert_eq "${message}" "The funding wallet testnet: payment.addr holds a testnet address (addr_test1…), but this node is on mainnet. ${remake}. Details: ${LOG_PATH}." "the funding wallet error names the file and the reason"
assert_contains "${log}" "[ERROR] Wallet testnet: payment.addr holds a testnet address (addr_test1…), but this node is on mainnet" "the log names the wallet, the file and the reason"

# What a cached address file can hold instead of its address.
make_wallet twolines
{ cat "${CNTOOLS_WALLET_DIR}/twolines/base.addr"; printf '\n\n'; cat "${CNTOOLS_WALLET_DIR}/twolines/base.addr"; } > "${TEST_ROOT}/b"
mv "${TEST_ROOT}/b" "${CNTOOLS_WALLET_DIR}/twolines/base.addr"
prepare twolines
assert_contains "${message}" "base.addr has 3 lines; it must hold one address on one line" "an address file with more lines"
make_wallet enterprise
cp "${CNTOOLS_WALLET_DIR}/enterprise/payment.addr" "${CNTOOLS_WALLET_DIR}/enterprise/base.addr"
prepare enterprise
assert_contains "${message}" "base.addr holds an enterprise (payment only) address where a base address belongs" "the wrong kind of address"
make_wallet stakeswap
cp "${CNTOOLS_WALLET_DIR}/stakeswap/payment.addr" "${CNTOOLS_WALLET_DIR}/stakeswap/reward.addr"
prepare stakeswap
assert_contains "${message}" "reward.addr holds a payment address (addr1…) where a stake address belongs" "a payment address as the reward address"
make_wallet checksum
a="$(cat "${CNTOOLS_WALLET_DIR}/checksum/payment.addr")"; printf '%sq' "${a:0:${#a}-1}" > "${CNTOOLS_WALLET_DIR}/checksum/payment.addr"
[[ "${a: -1}" != q ]] || printf '%sp' "${a:0:${#a}-1}" > "${CNTOOLS_WALLET_DIR}/checksum/payment.addr"
prepare checksum
assert_contains "${message}" "payment.addr holds an address with a wrong checksum or invalid characters" "a damaged address"
make_wallet emptyaddr
: > "${CNTOOLS_WALLET_DIR}/emptyaddr/reward.addr"
prepare emptyaddr
assert_contains "${message}" "reward.addr is empty. ${remake}" "an empty address file"
# A base address copied into payment.addr: CNTools 13 never read it back.
make_wallet baseinpay
cp "${CNTOOLS_WALLET_DIR}/baseinpay/base.addr" "${CNTOOLS_WALLET_DIR}/baseinpay/payment.addr"
prepare baseinpay
assert_eq "${message}" "The funding wallet baseinpay: payment.addr holds a base address where an enterprise (payment only) address belongs. ${remake}. Details: ${LOG_PATH}." "a base address in payment.addr"
# What an editor or a copy adds, which cat does not show.
pay_of() { cat "${CNTOOLS_WALLET_DIR}/$1/payment.addr"; }
make_wallet bom
printf '\xEF\xBB\xBF%s\n' "$(pay_of bom)" > "${TEST_ROOT}/p"; mv "${TEST_ROOT}/p" "${CNTOOLS_WALLET_DIR}/bom/payment.addr"
prepare bom
assert_contains "${message}" "payment.addr has a hidden byte-order mark before the address. ${remake}" "a byte-order mark"
make_wallet bomcrlf
printf '\xEF\xBB\xBF%s\r\n' "$(pay_of bomcrlf)" > "${TEST_ROOT}/p"; mv "${TEST_ROOT}/p" "${CNTOOLS_WALLET_DIR}/bomcrlf/payment.addr"
prepare bomcrlf
assert_contains "${message}" "payment.addr has a hidden byte-order mark before the address and a Windows line end (carriage return). ${remake}" "a byte-order mark and a Windows line end"
make_wallet crlf
printf '%s\r\n' "$(pay_of crlf)" > "${TEST_ROOT}/p"; mv "${TEST_ROOT}/p" "${CNTOOLS_WALLET_DIR}/crlf/payment.addr"
prepare crlf
assert_contains "${message}" "payment.addr has a Windows line end (carriage return). ${remake}" "a Windows line end"
make_wallet quoted
printf ' "%s" \n' "$(pay_of quoted)" > "${TEST_ROOT}/p"; mv "${TEST_ROOT}/p" "${CNTOOLS_WALLET_DIR}/quoted/payment.addr"
prepare quoted
assert_contains "${message}" "payment.addr has spaces around the address and quotes around the address. ${remake}" "quotes and spaces"
make_wallet bombase
printf '\xEF\xBB\xBF%s\n' "$(cat "${CNTOOLS_WALLET_DIR}/bombase/base.addr")" > "${TEST_ROOT}/p"; mv "${TEST_ROOT}/p" "${CNTOOLS_WALLET_DIR}/bombase/payment.addr"
prepare bombase
assert_contains "${message}" "payment.addr has a hidden byte-order mark before the address, and it holds a base address where an enterprise (payment only) address belongs" "a byte-order mark and the wrong kind"
make_wallet zerowidth
a="$(pay_of zerowidth)"; printf '%s\xE2\x80\x8B%s\n' "${a:0:10}" "${a:10}" > "${TEST_ROOT}/p"; mv "${TEST_ROOT}/p" "${CNTOOLS_WALLET_DIR}/zerowidth/payment.addr"
prepare zerowidth
assert_contains "${message}" "payment.addr has hidden or non-ASCII characters in the address. ${remake}" "a hidden character inside"
make_wallet innerspace
a="$(pay_of innerspace)"; printf '%s %s\n' "${a:0:10}" "${a:10}" > "${TEST_ROOT}/p"; mv "${TEST_ROOT}/p" "${CNTOOLS_WALLET_DIR}/innerspace/payment.addr"
prepare innerspace
assert_contains "${message}" "payment.addr has spaces inside the address. ${remake}" "a space inside"

# Credentials.
make_wallet emptycred
: > "${CNTOOLS_WALLET_DIR}/emptycred/payment.cred"
prepare emptycred
assert_contains "${message}" "payment.cred is empty. ${remake}" "an empty credential"
make_wallet hexcred
printf '%056d' 0 | tr 0 z > "${CNTOOLS_WALLET_DIR}/hexcred/stake.cred"
prepare hexcred
assert_contains "${message}" "stake.cred holds characters that are not hexadecimal" "a credential that is not hex"
make_wallet shortcred
printf 'abc123' > "${CNTOOLS_WALLET_DIR}/shortcred/stake.cred"
prepare shortcred
assert_contains "${message}" "stake.cred holds 6 characters; a key or script hash is 56 hex characters" "a short credential"

# Keys.
make_wallet stakekey
jq '.type="PaymentVerificationKeyShelley_ed25519"' "${CNTOOLS_WALLET_DIR}/stakekey/stake.vkey" > "${TEST_ROOT}/k" && mv "${TEST_ROOT}/k" "${CNTOOLS_WALLET_DIR}/stakekey/stake.vkey"
prepare stakekey
assert_contains "${message}" "stake.vkey has key type PaymentVerificationKeyShelley_ed25519, but a stake verification key belongs here" "a key of the wrong role"
make_wallet notjson
printf 'not a key\n' > "${CNTOOLS_WALLET_DIR}/notjson/payment.vkey"
prepare notjson
assert_contains "${message}" "payment.vkey is not a Cardano key file (one JSON object with a type and a hex cborHex)" "a key file that is not JSON"
make_wallet badskey
rm "${CNTOOLS_WALLET_DIR}/badskey/payment.vkey"
key_file "${CNTOOLS_WALLET_DIR}/badskey/payment.skey" StakeSigningKeyShelley_ed25519
prepare badskey
assert_contains "${message}" "payment.vkey is missing and cannot be made from payment.skey: payment.skey has key type StakeSigningKeyShelley_ed25519, but a payment signing key belongs here" "a signing key of the wrong role"

# Files CNTools cannot use.
make_wallet symlink
mv "${CNTOOLS_WALLET_DIR}/symlink/payment.addr" "${TEST_ROOT}/elsewhere.addr"
ln -s "${TEST_ROOT}/elsewhere.addr" "${CNTOOLS_WALLET_DIR}/symlink/payment.addr"
prepare symlink
assert_contains "${message}" "payment.addr is a symbolic link; CNTools uses only regular files in a wallet folder" "a symbolic link"
make_wallet linkedkey
mv "${CNTOOLS_WALLET_DIR}/linkedkey/payment.vkey" "${TEST_ROOT}/elsewhere.vkey"
ln -s "${TEST_ROOT}/elsewhere.vkey" "${CNTOOLS_WALLET_DIR}/linkedkey/payment.vkey"
prepare linkedkey
assert_contains "${message}" "payment.vkey is a symbolic link; CNTools uses only regular files in a wallet folder. Details:" "one problem found by two checks counts once"

# A failing cardano-cli: its first line with text is quoted.
make_wallet clifail
rm "${CNTOOLS_WALLET_DIR}/clifail/stake.cred"
STUB_FAIL=key-hash prepare clifail
assert_contains "${message}" "Could not generate stake.cred: cardano-cli failed (status 1): Command failed: key-hash" "a cardano-cli failure"

# More than one problem: the first is shown, the rest are counted and logged.
make_wallet several
: > "${CNTOOLS_WALLET_DIR}/several/payment.cred"
cp "${CNTOOLS_WALLET_DIR}/several/payment.addr" "${CNTOOLS_WALLET_DIR}/several/base.addr"
prepare several
assert_eq "${message}" "The funding wallet several: base.addr holds an enterprise (payment only) address where a base address belongs. ${remake}. 1 more problem in ${LOG_PATH}." "the first problem and the count"
assert_contains "${log}" "[ERROR] Wallet several: payment.cred is empty" "the other problem is logged"

# Why there is no payment address.
make_wallet encrypted
mv "${CNTOOLS_WALLET_DIR}/encrypted/payment.skey" "${CNTOOLS_WALLET_DIR}/encrypted/payment.skey.gpg"
rm "${CNTOOLS_WALLET_DIR}"/encrypted/{payment.vkey,payment.addr,base.addr,payment.cred}
prepare encrypted
assert_eq "${message}" "The funding wallet encrypted cannot pay: payment.vkey is missing and payment.skey is encrypted. Decrypt the wallet (Wallet → Decrypt) once so CNTools can make payment.vkey and payment.addr." "an encrypted wallet without its public payment key"
make_wallet stakeonly
rm "${CNTOOLS_WALLET_DIR}"/stakeonly/{payment.skey,payment.vkey,payment.addr,base.addr,payment.cred}
prepare stakeonly
assert_eq "${message}" "The funding wallet stakeonly cannot pay: it has no payment key (payment.vkey) and no payment script." "a stake-only wallet"

# A cached address that is valid but not this wallet's.
make_wallet other
make_wallet mismatch
cp "${CNTOOLS_WALLET_DIR}/other/base.addr" "${CNTOOLS_WALLET_DIR}/mismatch/base.addr"
prepare mismatch
assert_contains "${message}" "The funding wallet mismatch cannot pay: base.addr holds addr1q" "a base address of other keys"
assert_contains "${message}" "but its keys give addr1q" "the address the keys give"
assert_contains "${message}" "Move base.addr out of the wallet folder and CNTools makes it again from the keys." "how to fix it"
assert_contains "${log}" "Funding wallet mismatch: base.addr holds $(cat "${CNTOOLS_WALLET_DIR}/other/base.addr"), its keys give $(cli address build --payment-verification-key-file "${CNTOOLS_WALLET_DIR}/mismatch/payment.vkey" --stake-verification-key-file "${CNTOOLS_WALLET_DIR}/mismatch/stake.vkey" --mainnet)" "both full addresses are logged"

# The wallet folder itself.
mkdir -m 700 "${TEST_ROOT}/outside"
ln -s "${TEST_ROOT}/outside" "${CNTOOLS_WALLET_DIR}/linked"
prepare linked
assert_eq "${message}" "The funding wallet linked cannot be used: the wallet folder ${CNTOOLS_WALLET_DIR}/linked is a symbolic link." "a symbolically linked wallet folder"

# Access rights; root reads and writes everything, so these need another user.
if (( EUID != 0 )); then
  make_wallet unreadable
  chmod 000 "${CNTOOLS_WALLET_DIR}/unreadable/stake.cred"
  prepare unreadable
  assert_contains "${message}" "stake.cred cannot be read by $(id -un) (owner $(id -un), mode 000)" "an unreadable file"
  chmod 600 "${CNTOOLS_WALLET_DIR}/unreadable/stake.cred"
  make_wallet readonly
  rm "${CNTOOLS_WALLET_DIR}/readonly/payment.cred"
  chmod 500 "${CNTOOLS_WALLET_DIR}/readonly"
  prepare readonly
  assert_contains "${message}" "CNTools cannot create the payment credential file: the wallet folder is not writable (owner $(id -un), mode 500)" "a wallet folder CNTools cannot write"
  assert_contains "${log}" "[ERROR] Wallet readonly: CNTools cannot create the payment credential file" "the log says it too"
  chmod 700 "${CNTOOLS_WALLET_DIR}/readonly"
fi

# A screen summary for other callers, and the counters reset per wallet.
cntools_wallet_materialize_wallet "${CNTOOLS_WALLET_DIR}/several" || true
cntools_wallet_material_summary_into summary "Wallet several"
assert_contains "${summary}" "Wallet several: base.addr holds an enterprise" "the summary for other screens"
cntools_wallet_materialize_wallet "${CNTOOLS_WALLET_DIR}/good" || fail "a complete wallet prepares again"
assert_eq "${CNTOOLS_WALLET_MATERIAL_ERRORS}|${CNTOOLS_WALLET_MATERIAL_ERROR}" "0|" "problems are counted per wallet"

if (( failures > 0 )); then
  printf 'cntools wallet error tests: %d failure(s)\n' "${failures}" >&2
  exit 1
fi
printf 'cntools wallet error tests passed\n'
