#!/usr/bin/env bash
# CNTools transaction package validation must give the same answer on every jq
# version. jq 1.8 changed the precedence of "... as $x |" bindings (#1950), which
# made every package fail to load and let malformed ones through on creation.
# Run with a different jq first in PATH to check that version.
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
for library in number filesystem transaction; do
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
done

if (( failures > 0 )); then
  printf '%s cntools transaction package check(s) failed with %s\n' "${failures}" "$(jq --version)" >&2
  exit 1
fi
printf 'cntools transaction package tests passed with %s\n' "$(jq --version)"
