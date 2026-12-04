#!/usr/bin/env bash
# CNTools transaction package validation must give the same answer on every jq
# version. jq 1.8 changed the precedence of "... as $x |" bindings (#1950), which
# made every package fail to load and let malformed ones through on creation.
# Run with a different jq first in PATH to check that version. Packages of every
# network CNTools builds for are accepted (Dijkstra and Musashi were refused in
# 14.0 to 14.2.0), and a refused package names the parts that were rejected.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
LIB="${REPO_ROOT}/scripts/common-helper-scripts/cntools/lib"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-cntools-package.XXXXXX")"
TEST_ROOT="$(cd "${TEST_ROOT}" && pwd -P)"
trap 'rm -rf "${TEST_ROOT}"' EXIT
chmod 700 "${TEST_ROOT}"

failures=0
fail() { printf 'FAIL: %s\n' "$*" >&2; failures=$((failures + 1)); }

cntools_log() { :; }
# shellcheck source=/dev/null
for library in number filesystem transaction transaction-picker; do
  . "${LIB}/${library}.sh" || { printf 'FAIL: cannot load %s\n' "${library}" >&2; exit 1; }
done
cntools_transaction_log() { :; }

KEY_A="$(printf 'a%.0s' {1..64})"
KEY_B="$(printf 'b%.0s' {1..64})"
CREDENTIAL="$(printf 'c%.0s' {1..56})"
TX_ID="$(printf 'd%.0s' {1..64})"

# An unsigned package as CNTools writes it: two keys to sign, no witnesses yet.
jq -n --arg schema "${CNTOOLS_TRANSACTION_SCHEMA}" \
  --argjson version "${CNTOOLS_TRANSACTION_SCHEMA_VERSION}" \
  --arg a "${KEY_A}" --arg b "${KEY_B}" --arg credential "${CREDENTIAL}" --arg id "${TX_ID}" '{
  createdAt: "2026-11-30T12:00:00Z",
  intent: {description: "Withdraw rewards", kind: "withdraw-rewards", summary: {wallet: "pool"}},
  network: {magic: 1, name: "preprod"},
  schema: $schema,
  schemaVersion: $version,
  signedTransaction: null,
  signing: {
    assurance: "exact",
    changeKeys: [],
    nativeScripts: [],
    required: [
      {credential: $credential, hardwareGroup: null, keyId: $a, labels: ["pool payment"], preferredKind: "cli", roles: ["payment"]},
      {credential: $credential, hardwareGroup: null, keyId: $b, labels: ["pool stake"], preferredKind: "either", roles: ["stake"]}
    ],
    witnesses: []
  },
  transaction: {body: {type: "Tx ConwayEra", description: "", cborHex: "84a400"}, hardwarePrepared: false, id: $id},
  validity: {invalidBefore: null, invalidHereafter: 1234}
}' > "${TEST_ROOT}/unsigned.json"

witness() { # $1 = key id
  jq -n --arg key "$1" \
    '{createdAt: "2026-11-30T12:05:00Z", keyId: $key, kind: "cli", witness: {type: "TxWitness ConwayEra", cborHex: "8200"}}'
}
variant() { # $1 = name, $2 = jq filter applied to the unsigned package
  jq --argjson wa "$(witness "${KEY_A}")" --argjson wb "$(witness "${KEY_B}")" "$2" \
    "${TEST_ROOT}/unsigned.json" > "${TEST_ROOT}/$1.json"
}
variant one-witness '.signing.witnesses = [$wa]'
variant all-witnesses '.signing.witnesses = [$wa, $wb]'
variant signed '.signing.witnesses = [$wa, $wb] | .signedTransaction = {type: "Tx ConwayEra", description: "", cborHex: "84a40000"}'
variant signed-missing-witness '.signing.witnesses = [$wa] | .signedTransaction = {type: "Tx ConwayEra", description: "", cborHex: "84a40000"}'
variant wrong-schema '.schema = "org.example.other"'
variant extra-key '.unexpected = true'
variant bad-network '.network = {magic: 7, name: "preprod"}'
variant dijkstra '.network = {magic: 6, name: "dijkstra"}'
variant musashi '.network = {magic: 164, name: "musashi"}'
variant mainnet '.network = {magic: null, name: "mainnet"}'
variant unknown-network '.network = {magic: 42, name: "testnet"}'
variant bad-signing '.signing.required[0].keyId = "xyz"'
variant two-problems '.network = {magic: 2, name: "preprod"} | .validity.invalidHereafter = -1'
printf '%s\n%s\n' "$(cat "${TEST_ROOT}/unsigned.json")" "$(cat "${TEST_ROOT}/unsigned.json")" > "${TEST_ROOT}/two-documents.json"
printf 'not json' > "${TEST_ROOT}/not-json.json"
printf '[1]' > "${TEST_ROOT}/array.json"

expect() { # $1 = package, $2 = Y or N (allow pending assembly), $3 = valid or invalid
  local status=0
  cntools_transaction_package_structure_valid "${TEST_ROOT}/$1.json" "$2" || status=$?
  case "$3" in
    valid) (( status == 0 )) || fail "$1 with $2 was rejected (status ${status})" ;;
    invalid) (( status != 0 )) || fail "$1 with $2 was accepted" ;;
  esac
}

# What the sign and load paths (N) and the create and append paths (Y) accept.
expect unsigned N valid
expect unsigned Y valid
expect one-witness N valid
expect all-witnesses N invalid   # every key signed, but not assembled yet
expect all-witnesses Y valid
expect signed N valid
expect signed Y valid
expect signed-missing-witness N invalid
expect signed-missing-witness Y invalid
for allow in N Y; do
  expect wrong-schema "${allow}" invalid
  expect extra-key "${allow}" invalid
  expect bad-network "${allow}" invalid
  # Every network CNTools builds for, Dijkstra and Musashi included.
  expect dijkstra "${allow}" valid
  expect musashi "${allow}" valid
  expect mainnet "${allow}" valid
  expect unknown-network "${allow}" invalid
  expect two-documents "${allow}" invalid
  expect not-json "${allow}" invalid
  expect array "${allow}" invalid
done

# A refused package names the parts that were rejected.
problems() { # $1 = package, $2 = Y or N, $3 = expected parts
  CNTOOLS_TRANSACTION_PACKAGE_PROBLEMS='unset'
  cntools_transaction_package_structure_valid "${TEST_ROOT}/$1.json" "$2" || true
  [[ "${CNTOOLS_TRANSACTION_PACKAGE_PROBLEMS}" == "$3" ]] ||
    fail "$1 with $2: rejected parts '${CNTOOLS_TRANSACTION_PACKAGE_PROBLEMS}', expected '$3'"
}
problems unsigned N ''
problems dijkstra N ''
problems bad-network N 'network preprod'
problems unknown-network Y 'network testnet'
problems wrong-schema N 'schema'
problems extra-key N 'fields'
problems bad-signing Y 'signing'
problems all-witnesses N 'signed transaction'
problems two-problems N 'network preprod, validity'
problems two-documents N 'not a single JSON document'
problems not-json N 'not valid JSON'
problems array N 'not a JSON object'
problems missing-file N 'file missing, unreadable, oversized or unsafe'

# One network table gives the magic and the CLI arguments.
for case in "mainnet|null|--mainnet" "guild|141|--testnet-magic 141" "preprod|1|--testnet-magic 1" \
            "preview|2|--testnet-magic 2" "dijkstra|6|--testnet-magic 6" "musashi|164|--testnet-magic 164"; do
  IFS='|' read -r name magic arguments <<< "${case}"
  [[ "$(cntools_transaction_network_magic "${name}")" == "${magic}" ]] || fail "magic of ${name}"
  cli_network=(); cntools_transaction_network_arguments_into cli_network "${name}" || fail "arguments of ${name}"
  [[ "${cli_network[*]}" == "${arguments}" ]] || fail "arguments of ${name}: ${cli_network[*]}"
done
cntools_transaction_network_magic testnet >/dev/null && fail "an unknown network has a magic"
cntools_transaction_network_arguments_into cli_network testnet && fail "an unknown network has CLI arguments"
CNTOOLS_NETWORK='' cntools_transaction_network_magic >/dev/null && fail "no network has a magic"

# The Sign list shows packages of every network, Dijkstra included.
CNTOOLS_ROOT="${TEST_ROOT}/root"; mkdir -p "${CNTOOLS_ROOT}/.transactions/pool-modify"
chmod 700 "${CNTOOLS_ROOT}" "${CNTOOLS_ROOT}/.transactions" "${CNTOOLS_ROOT}/.transactions/pool-modify"
cp "${TEST_ROOT}/dijkstra.json" "${CNTOOLS_ROOT}/.transactions/pool-modify/package.json"
CNTOOLS_NETWORK=dijkstra cntools_transaction_picker_catalog sign || fail "the Sign list could not be built"
[[ "${#CNTOOLS_TRANSACTION_PICKER_FILES[@]}" == 1 ]] || fail "a Dijkstra package is not in the Sign list"
CNTOOLS_NETWORK=preprod cntools_transaction_picker_catalog sign || fail "the Sign list could not be built"
[[ "${#CNTOOLS_TRANSACTION_PICKER_FILES[@]}" == 0 ]] || fail "a Dijkstra package is listed on preprod"

if (( failures > 0 )); then
  printf '%s cntools transaction package check(s) failed with %s\n' "${failures}" "$(jq --version)" >&2
  exit 1
fi
printf 'cntools transaction package tests passed with %s\n' "$(jq --version)"
