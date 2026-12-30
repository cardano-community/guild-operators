#!/usr/bin/env bash
# The pin tool against a fake book: what it updates, what it refuses, and that a
# refusal leaves the checkout untouched.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-network-pins-test.XXXXXX")"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

REPO="${TEST_ROOT}/repo"
BOOK="${TEST_ROOT}/book"
TOOL="${REPO}/files/tools/update-network-pins.sh"
export PINS_BOOK_BASE="file://${BOOK}"
unset GH_TOKEN

reset_fixtures() {
  rm -rf -- "${REPO}" "${BOOK}"
  mkdir -p "${REPO}/files/tools" "${REPO}/files/configs/cnode"
  cp "${ROOT_DIR}/files/tools/update-network-pins.sh" "${TOOL}"
  local network path
  # The book's config is its own, and only the network data and the genesis files
  # it names matter to the tool.
  for network in mainnet preprod preview; do
    cp -R "${ROOT_DIR}/files/configs/cnode/${network}" "${REPO}/files/configs/cnode/${network}"
    mkdir -p "${BOOK}/${network}"
    jq 'if has("CheckpointsFile") then .CheckpointsFile = "checkpoints.json" | .CheckpointsFileHash = "0123" else . end |
        .TraceOptions = {"": {severity: "Debug"}} | .MinNodeVersion = "11.1.0"' \
      "${REPO}/files/configs/cnode/${network}/config.json" > "${BOOK}/${network}/config.json"
    jq '.localRoots = [] | .bootstrapPeers = [{address: "bootstrap.example", port: 3001}]' \
      "${REPO}/files/configs/cnode/${network}/topology.json" > "${BOOK}/${network}/topology.json"
    for path in "${REPO}/files/configs/cnode/${network}"/{*-genesis,peer-snapshot,checkpoints}.json; do
      [[ ! -f "${path}" ]] || cp "${path}" "${BOOK}/${network}/"
    done
  done
}

# Rewrite a JSON file in place with a jq filter: $1 = file, the rest = jq arguments.
jq_edit() {
  local file="$1"
  shift
  jq "$@" "${file}" > "${file}.next"
  mv -f "${file}.next" "${file}"
}

# A snapshot with $2 extra pools, each with its own relay, at slot $3.
grow_snapshot() { # $1 = snapshot file, $2 = pools to add, $3 = slot
  jq_edit "$1" --argjson extra "$2" --argjson slot "$3" '
    .Point.blockPointSlot = $slot |
    .bigLedgerPools += [range($extra) | {accumulatedStake: 0, relativeStake: 0,
      relays: [{address: "relay\(.).example", port: 3001}]}]'
}

checkout_hash() {
  (cd "${REPO}/files" && find configs -type f -exec sha256sum {} + | sort | sha256sum)
}

# Every network ends up in GenesisMode, without bootstrap peers, reading the
# snapshot next to its topology.
genesis_ready() { # $1 = network
  local dir="${REPO}/files/configs/cnode/$1"
  jq -e '.ConsensusMode == "GenesisMode"' "${dir}/config.json" >/dev/null ||
    fail "$1 is not in GenesisMode"
  jq -e '[.. | objects | has("CheckpointsFileHash")] | any | not' "${dir}/config.json" >/dev/null ||
    fail "$1 ships a checkpoints hash"
  jq -e 'has("bootstrapPeers") | not' "${dir}/topology.json" >/dev/null || fail "$1 still has bootstrap peers"
  jq -e '.peerSnapshotFile == "peer-snapshot.json"' "${dir}/topology.json" >/dev/null || fail "$1 has no peer snapshot"
  [[ "$(jq -r '.Point.blockPointSlot' "${dir}/peer-snapshot.json")" -ge "$(jq -r '.useLedgerAfterSlot' "${dir}/topology.json")" ]] ||
    fail "$1's snapshot is older than its useLedgerAfterSlot, so the node would not start"
}

expect_refusal() { # $1 = network, $2 = text the error must contain
  local before output
  before="$(checkout_hash)"
  if output="$(bash "${TOOL}" "$1" 2>&1)"; then
    fail "expected a refusal mentioning '$2', got: ${output}"
  fi
  grep -qF -- "$2" <<< "${output}" || fail "refusal did not mention '$2': ${output}"
  [[ "$(checkout_hash)" == "${before}" ]] || fail "a refusal changed the checkout: $2"
}

# Nothing new upstream means nothing changes, even though the book's tracing,
# paths, bootstrap peers and checkpoints hash differ from the repository's.
reset_fixtures
before="$(checkout_hash)"
for network in mainnet preprod preview; do
  bash "${TOOL}" "${network}" | grep -qF "is up to date" || fail "${network} should be up to date"
  genesis_ready "${network}"
done
[[ "$(checkout_hash)" == "${before}" ]] || fail "no upstream change, but the checkout changed"

jq -e 'has("MinBigLedgerPeersForTrustedState") | not' "${REPO}/files/configs/cnode/mainnet/config.json" >/dev/null ||
  fail "mainnet overrides the node's trust threshold"

# With a snapshot that names one relay, a fresh node must not wait for more trusted
# big ledger peers than that. Enough relays bring the node's default back.
reset_fixtures
summary="${TEST_ROOT}/summary.md"
preview_config="${REPO}/files/configs/cnode/preview/config.json"
slot="$(jq -r '.Point.blockPointSlot' "${BOOK}/preview/peer-snapshot.json")"
jq_edit "${BOOK}/preview/peer-snapshot.json" '.bigLedgerPools |= [.[0] | .relays |= .[:1]]'
bash "${TOOL}" preview --summary "${summary}" || fail "preview threshold update failed"
[[ "$(jq -r '.MinBigLedgerPeersForTrustedState' "${preview_config}")" == "1" ]] ||
  fail "preview waits for more big ledger peers than its snapshot has"
grep -qF "only 1 distinct relay" "${summary}" || fail "the summary does not explain the lower threshold"
grow_snapshot "${BOOK}/preview/peer-snapshot.json" 4 "$((slot + 100))"
bash "${TOOL}" preview --summary "${summary}" || fail "preview snapshot update failed"
jq -e '(.MinBigLedgerPeersForTrustedState // 5) == 5' "${preview_config}" >/dev/null ||
  fail "preview kept a threshold below the node's default"
grep -qF "$((slot + 100))" "${summary}" || fail "summary does not name the new snapshot slot"
genesis_ready preview

# Mainnet: a newer snapshot and useLedgerAfterSlot are copied in, and the rest of
# Guild's config and topology stays as it is.
reset_fixtures
mainnet="${REPO}/files/configs/cnode/mainnet"
config_before="$(jq -S . "${mainnet}/config.json")"
roots_before="$(jq -cS '.localRoots' "${mainnet}/topology.json")"
slot="$(jq -r '.Point.blockPointSlot' "${BOOK}/mainnet/peer-snapshot.json")"
jq_edit "${BOOK}/mainnet/peer-snapshot.json" --argjson slot "$((slot + 100))" '.Point.blockPointSlot = $slot'
jq_edit "${BOOK}/mainnet/topology.json" --argjson slot "$((slot + 50))" '.useLedgerAfterSlot = $slot'
bash "${TOOL}" mainnet --summary "${summary}" || fail "mainnet update failed"
[[ "$(jq -r '.Point.blockPointSlot' "${mainnet}/peer-snapshot.json")" == "$((slot + 100))" ]] || fail "mainnet snapshot not copied"
[[ "$(jq -r '.useLedgerAfterSlot' "${mainnet}/topology.json")" == "$((slot + 50))" ]] || fail "mainnet useLedgerAfterSlot not copied"
[[ "$(jq -cS '.localRoots' "${mainnet}/topology.json")" == "${roots_before}" ]] || fail "mainnet lost Guild's local roots"
[[ "$(jq -S . "${mainnet}/config.json")" == "${config_before}" ]] || fail "mainnet's own config changed"
grep -qF "network data" "${summary}" || fail "mainnet summary is not about network data"
genesis_ready mainnet
before="$(checkout_hash)"
bash "${TOOL}" mainnet | grep -qF "is up to date" || fail "second mainnet run should be up to date"
[[ "$(checkout_hash)" == "${before}" ]] || fail "second mainnet run changed the checkout"

# A book that goes back to an older snapshot is not followed.
reset_fixtures
jq_edit "${BOOK}/preprod/peer-snapshot.json" '.Point.blockPointSlot -= 1000'
jq_edit "${BOOK}/preprod/topology.json" '.useLedgerAfterSlot -= 2000'
before="$(checkout_hash)"
bash "${TOOL}" preprod | grep -qF "is up to date" || fail "an older book snapshot replaced a newer one"
[[ "$(checkout_hash)" == "${before}" ]] || fail "an older book snapshot changed the checkout"

# The book drops its checkpoints: so does the repository.
reset_fixtures
jq_edit "${BOOK}/preview/config.json" 'del(.CheckpointsFile, .CheckpointsFileHash)'
bash "${TOOL}" preview || fail "preview update failed"
[[ ! -e "${REPO}/files/configs/cnode/preview/checkpoints.json" ]] || fail "preview still ships checkpoints"
jq -e 'has("CheckpointsFile") | not' "${REPO}/files/configs/cnode/preview/config.json" >/dev/null ||
  fail "preview's config still points at checkpoints"

# The book corrects a genesis: the update has its exact bytes and says so. It is
# still the same chain, so an older snapshot is not followed, as ever.
reset_fixtures
preview="${REPO}/files/configs/cnode/preview"
corrected="${BOOK}/preview/dijkstra-genesis.json"
sed 's/"minPoolMargin": [0-9.]*/"minPoolMargin": 0.99/' "${preview}/dijkstra-genesis.json" > "${corrected}"
cmp -s "${corrected}" "${preview}/dijkstra-genesis.json" && fail "the fixture did not correct the genesis"
jq_edit "${BOOK}/preview/config.json" --arg hash "$(b2sum -l 256 < "${corrected}" | cut -d' ' -f1)" '.DijkstraGenesisHash = $hash'
jq_edit "${BOOK}/preview/peer-snapshot.json" '.Point.blockPointSlot -= 1000'
jq_edit "${BOOK}/preview/topology.json" '.useLedgerAfterSlot -= 2000'
cp -R "${preview}" "${TEST_ROOT}/expected"
cp "${corrected}" "${TEST_ROOT}/expected/dijkstra-genesis.json"
notice="${TEST_ROOT}/notice.md"
bash "${TOOL}" preview --summary "${summary}" --notice "${notice}" || fail "preview genesis update failed"
diff -r "${TEST_ROOT}/expected" "${preview}" || fail "the corrected genesis was not copied as it is, or something else changed"
grep -qF "The genesis changed (\`dijkstra-genesis.json\`)" "${summary}" || fail "the corrected genesis was not flagged"
grep -qF "Respin" "${summary}" && fail "a corrected genesis is not a respin"
[[ ! -e "${notice}" ]] || fail "a genesis the repository has needs no notice"
before="$(checkout_hash)"
bash "${TOOL}" preview | grep -qF "is up to date" || fail "second preview run should be up to date"
[[ "$(checkout_hash)" == "${before}" ]] || fail "second preview run changed the checkout"

# A missing final newline is another file to the node and to Dingo's database.
reset_fixtures
conway="${REPO}/files/configs/cnode/mainnet/conway-genesis.json"
printf '%s' "$(cat "${conway}")" > "${conway}.next"
cmp -s "${conway}.next" "${conway}" && fail "the fixture did not reformat the genesis"
mv -f "${conway}.next" "${conway}"
bash "${TOOL}" mainnet --summary "${summary}" || fail "mainnet genesis update failed"
cmp -s "${conway}" "${BOOK}/mainnet/conway-genesis.json" || fail "a reformatted genesis was not replaced"

# A file that isn't the one the book's config gives the hash of.
reset_fixtures
jq_edit "${BOOK}/preview/dijkstra-genesis.json" '.minPoolMargin = 0.99'
jq_edit "${BOOK}/preview/config.json" '.DijkstraGenesisHash = ("0" * 64)'
expect_refusal preview "does not match the hash"

# Another Shelley genesis is another chain, and it is said out loud. The slots start
# again, so the new chain's snapshot replaces the old chain's although its slot is
# lower.
reset_fixtures
jq_edit "${BOOK}/preprod/shelley-genesis.json" '.systemStart = "2030-01-01T00:00:00Z"'
jq_edit "${BOOK}/preprod/topology.json" '.useLedgerAfterSlot = 0'
jq_edit "${BOOK}/preprod/peer-snapshot.json" '.Point.blockPointSlot = 5000'
(( $(jq -r '.Point.blockPointSlot' "${REPO}/files/configs/cnode/preprod/peer-snapshot.json") > 5000 )) ||
  fail "the fixture snapshot must be at a higher slot than the respun one"
bash "${TOOL}" preprod --summary "${summary}" || fail "preprod respin failed"
grep -qF "Respin" "${summary}" || fail "preprod's respin was not flagged"
grep -qF "delete its \`db\` folder" "${summary}" || fail "respin has no operator steps"
grep -qF "replaces the old chain's" "${summary}" || fail "summary does not explain the lower snapshot slot"
cmp -s "${REPO}/files/configs/cnode/preprod/shelley-genesis.json" "${BOOK}/preprod/shelley-genesis.json" ||
  fail "preprod's new genesis was not copied as it is"
[[ "$(jq -r '.Point.blockPointSlot' "${REPO}/files/configs/cnode/preprod/peer-snapshot.json")" == "5000" ]] ||
  fail "preprod's respin kept the old chain's snapshot"
genesis_ready preprod

# The book's config names a Dijkstra genesis that Guild's doesn't: a person has to
# add it, so nothing changes, and every run says so.
reset_fixtures
preprod="${REPO}/files/configs/cnode/preprod"
rm -f "${preprod}/dijkstra-genesis.json"
jq_edit "${preprod}/config.json" 'del(.DijkstraGenesisFile)'
jq_edit "${BOOK}/preprod/config.json" '.DijkstraGenesisFile = "dijkstra-genesis.json" | .MinNodeVersion = "99.1.0"'
before="$(checkout_hash)"
for _ in 1 2; do
  rm -f "${notice}"
  bash "${TOOL}" preprod --notice "${notice}" | grep -qF "is up to date" || fail "a new genesis was not left to a person"
  [[ "$(head -n 1 "${notice}")" == "Network pins: the book adds dijkstra-genesis.json to preprod" ]] || fail "the notice has no title"
  grep -qF "cardano-node \`99.1.0\`" "${notice}" || fail "the notice does not name the node the book asks for"
  [[ "$(checkout_hash)" == "${before}" ]] || fail "a new genesis changed the checkout"
done
bash "${TOOL}" preprod | grep -qF "names \`dijkstra-genesis.json\`" || fail "a run by hand does not show the new genesis"
grow_snapshot "${BOOK}/preprod/peer-snapshot.json" 1 999999999
bash "${TOOL}" preprod --summary "${summary}" || fail "a new genesis stopped the snapshot update"
grep -qF "names \`dijkstra-genesis.json\`" "${summary}" || fail "the summary hides the new genesis"
[[ ! -e "${preprod}/dijkstra-genesis.json" ]] || fail "a genesis was added that the config does not name"

# Snapshots the node would refuse.
reset_fixtures
jq_edit "${BOOK}/preview/peer-snapshot.json" '.NetworkMagic = 1'
expect_refusal preview "peer snapshot is not usable"
reset_fixtures
jq_edit "${BOOK}/preview/topology.json" '.useLedgerAfterSlot = 999999999999'
expect_refusal preview "peer snapshot is not usable"
reset_fixtures
jq_edit "${BOOK}/mainnet/peer-snapshot.json" '.bigLedgerPools = []'
expect_refusal mainnet "peer snapshot is not usable"
reset_fixtures
jq_edit "${BOOK}/mainnet/topology.json" '.useLedgerAfterSlot = -1'
expect_refusal mainnet "turns ledger peers off"
reset_fixtures
rm -f "${BOOK}/mainnet/checkpoints.json"
expect_refusal mainnet "could not read checkpoints.json"

# The workflow's GitHub token is not for the book. This curl notes each URL that is
# sent the token.
mkdir "${TEST_ROOT}/bin"
cat > "${TEST_ROOT}/bin/curl" <<CURL
#!/usr/bin/env bash
for url; do :; done
printf '%s\n' "\${url}" >> "${TEST_ROOT}/requests"
[[ "\$*" != *test-token* ]] || printf '%s\n' "\${url}" >> "${TEST_ROOT}/requests-with-token"
exec "$(command -v curl)" "\$@"
CURL
chmod 0755 "${TEST_ROOT}/bin/curl"
reset_fixtures
PATH="${TEST_ROOT}/bin:${PATH}" GH_TOKEN="test-token" bash "${TOOL}" mainnet >/dev/null ||
  fail "mainnet run with a token failed"
grep -qxF -- "${PINS_BOOK_BASE}/mainnet/config.json" "${TEST_ROOT}/requests" ||
  fail "the book was not asked, so the token check proves nothing"
[[ ! -e "${TEST_ROOT}/requests-with-token" ]] ||
  fail "the GitHub token was sent to: $(cat "${TEST_ROOT}/requests-with-token")"

# The rest of the refusals. An unknown network, or one that is no longer
# supported, shows the usage.
reset_fixtures
rm -f "${BOOK}/preview/peer-snapshot.json"
expect_refusal preview "could not read peer-snapshot.json"
for network in unknown dijkstra musashi; do
  expect_refusal "${network}" "usage:"
done

printf 'update-network-pins: PASS\n'
