#!/usr/bin/env bash
# The pin tool against a fake book and a fake GitHub: what it updates, what it
# refuses, and that a refusal leaves the checkout untouched.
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
PUBLIC_BOOK="${TEST_ROOT}/public-book"
API="${TEST_ROOT}/api"
TOOL="${REPO}/files/tools/update-network-pins.sh"
export PINS_BOOK_BASE="file://${BOOK}"
export PINS_PUBLIC_BOOK_BASE="file://${PUBLIC_BOOK}"
export PINS_API_BASE="file://${API}"
unset GH_TOKEN

reset_fixtures() {
  rm -rf -- "${REPO}" "${BOOK}" "${PUBLIC_BOOK}" "${API}"
  mkdir -p "${REPO}/files/tools" "${REPO}/files/configs/cnode" \
    "${REPO}/files/node-implementations/cnode/networks" \
    "${BOOK}/leios" "${BOOK}/dijkstra" "${API}"
  cp "${ROOT_DIR}/files/tools/update-network-pins.sh" "${TOOL}"
  cp "${ROOT_DIR}/files/node-implementations/cnode/release.json" "${REPO}/files/node-implementations/cnode/release.json"
  local network folder path name
  for network in dijkstra musashi; do
    cp -R "${ROOT_DIR}/files/configs/cnode/${network}" "${REPO}/files/configs/cnode/${network}"
    cp "${ROOT_DIR}/files/node-implementations/cnode/networks/${network}.json" \
      "${REPO}/files/node-implementations/cnode/networks/${network}.json"
    # The same start whatever the network publishes today: a snapshot that
    # names one relay, and the threshold of 1 that goes with it.
    jq_edit "${REPO}/files/configs/cnode/${network}/peer-snapshot.json" \
      '.bigLedgerPools |= [.[0] | .relays |= .[:1]]'
    jq_edit "${REPO}/files/configs/cnode/${network}/config.json" \
      'if has("Configuration") then .Configuration.Network.MinBigLedgerPeersForTrustedState = 1
       else .MinBigLedgerPeersForTrustedState = 1 end'
    folder="${network/musashi/leios}"
    for path in "${REPO}/files/configs/cnode/${network}"/*; do
      name="${path##*/}"
      case "${name}" in
        submitapi.json|db-sync-config.json) ;;
        config.json)
          # The book's own tracing, relative paths and consensus settings, which
          # the tool replaces. Musashi's says PraosMode and names no trust
          # threshold; Dijkstra's asks for 3 trusted big ledger peers.
          jq --arg network "${network}" 'walk(if type == "object" then with_entries(
                if (.key | endswith("GenesisFile")) then .value = (.value | split("/") | last) else . end
              ) else . end) |
              if has("Configuration")
              then .Configuration.HermodTracing.TraceOptions = {"": {severity: "Debug"}} | del(.Configuration.HermodTracing.TraceOptionNodeName)
              else .TraceOptions = {"": {severity: "Debug"}} | del(.TraceOptionNodeName) end |
              if $network == "musashi" then .ConsensusMode = "PraosMode" | del(.MinBigLedgerPeersForTrustedState)
              else .Configuration.Network.MinBigLedgerPeersForTrustedState = 3 end' \
            "${path}" > "${BOOK}/${folder}/${name}"
          ;;
        topology.json)
          jq '.localRoots = [] | .bootstrapPeers = [{address: "bootstrap.example", port: 3001}]' \
            "${path}" > "${BOOK}/${folder}/${name}"
          ;;
        *) cp "${path}" "${BOOK}/${folder}/${name}" ;;
      esac
    done
  done
  # Mainnet, preprod and preview: the book's config is its own, and only the
  # network data and the genesis files it names matter to the tool.
  for network in mainnet preprod preview; do
    cp -R "${ROOT_DIR}/files/configs/cnode/${network}" "${REPO}/files/configs/cnode/${network}"
    mkdir -p "${PUBLIC_BOOK}/${network}"
    jq 'if has("CheckpointsFile") then .CheckpointsFile = "checkpoints.json" | .CheckpointsFileHash = "0123" else . end |
        .TraceOptions = {"": {severity: "Debug"}} | .MinNodeVersion = "11.1.0"' \
      "${REPO}/files/configs/cnode/${network}/config.json" > "${PUBLIC_BOOK}/${network}/config.json"
    jq '.localRoots = [] | .bootstrapPeers = [{address: "bootstrap.example", port: 3001}]' \
      "${REPO}/files/configs/cnode/${network}/topology.json" > "${PUBLIC_BOOK}/${network}/topology.json"
    for path in "${REPO}/files/configs/cnode/${network}"/{*-genesis,peer-snapshot,checkpoints}.json; do
      [[ ! -f "${path}" ]] || cp "${path}" "${PUBLIC_BOOK}/${network}/"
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
  (cd "${REPO}/files" && find configs node-implementations -type f -exec sha256sum {} + | sort | sha256sum)
}

# Every network ends up in GenesisMode, without bootstrap peers, reading the
# snapshot next to its topology.
genesis_ready() { # $1 = network
  local dir="${REPO}/files/configs/cnode/$1"
  jq -e '(.Configuration.Consensus // .).ConsensusMode == "GenesisMode"' "${dir}/config.json" >/dev/null ||
    fail "$1 is not in GenesisMode"
  jq -e '[.. | objects | has("CheckpointsFileHash")] | any | not' "${dir}/config.json" >/dev/null ||
    fail "$1 ships a checkpoints hash"
  jq -e 'has("bootstrapPeers") | not' "${dir}/topology.json" >/dev/null || fail "$1 still has bootstrap peers"
  jq -e '.peerSnapshotFile == "peer-snapshot.json"' "${dir}/topology.json" >/dev/null || fail "$1 has no peer snapshot"
  [[ "$(jq -r '.Point.blockPointSlot' "${dir}/peer-snapshot.json")" -ge "$(jq -r '.useLedgerAfterSlot' "${dir}/topology.json")" ]] ||
    fail "$1's snapshot is older than its useLedgerAfterSlot, so the node would not start"
}

book_requires() { # $1 = book folder, $2 = MinNodeVersion
  local file="${BOOK}/$1/config.json"
  jq --arg version "$2" '.MinNodeVersion = $version' "${file}" > "${file}.next"
  mv -f "${file}.next" "${file}"
}

fake_release() { # $1 = repository, $2 = tag, $3 = node version, $4 = cli version, $5 and $6 = asset names
  local repository="$1" tag="$2" node="$3" cli="$4" asset_x86="$5" asset_arm="$6"
  local stage="${TEST_ROOT}/stage"
  local archive="${API}/assets/${tag}.tar.gz"
  rm -rf -- "${stage}"
  mkdir -p "${stage}/bin" "${API}/assets" "${API}/repos/${repository}/releases/tags"
  printf '#!/usr/bin/env bash\nprintf "cardano-node %s - linux\\n"\n' "${node}" > "${stage}/bin/cardano-node"
  printf '#!/usr/bin/env bash\nprintf "cardano-cli %s - linux\\n"\n' "${cli}" > "${stage}/bin/cardano-cli"
  chmod 0755 "${stage}/bin/cardano-node" "${stage}/bin/cardano-cli"
  tar -czf "${archive}" -C "${stage}" bin
  local sha
  sha="$(sha256sum "${archive}" | awk '{print $1}')"
  jq -n --arg x86 "${asset_x86}" --arg arm "${asset_arm}" --arg url "file://${archive}" --arg digest "sha256:${sha}" '{
    assets: [
      {name: $x86, browser_download_url: $url, digest: $digest},
      {name: $arm, browser_download_url: $url, digest: $digest}
    ]
  }' > "${API}/repos/${repository}/releases/tags/${tag}"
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

MUSASHI_X86="cardano-node-leios-x86_64-linux.tar.gz"
MUSASHI_ARM="cardano-node-leios-aarch64-linux.tar.gz"
LEIOS="input-output-hk/ouroboros-leios"
MUSASHI_OVERLAY="${REPO}/files/node-implementations/cnode/networks/musashi.json"
DIJKSTRA_OVERLAY="${REPO}/files/node-implementations/cnode/networks/dijkstra.json"

# Musashi follows the newest Leios release. Pinned by hand instead, the tool
# keeps the pin to the release the book names.
pin_musashi() {
  jq_edit "${MUSASHI_OVERLAY}" '
    del(.github, .channel, .assets) |
    .releaseTag = "rc-2026w44" | .version = "11.2.0.164" |
    .artifacts = {
      "linux-x86_64": {
        url: "https://github.com/input-output-hk/ouroboros-leios/releases/download/rc-2026w44/cardano-node-leios-x86_64-linux.tar.gz",
        sha256: ("e" * 64)
      },
      "linux-aarch64": {
        url: "https://github.com/input-output-hk/ouroboros-leios/releases/download/rc-2026w44/cardano-node-leios-aarch64-linux.tar.gz",
        sha256: ("3" * 64)
      }
    }'
}

# Nothing new upstream means nothing changes, even though the book's tracing,
# paths, consensus mode, bootstrap peers and checkpoints hash differ from the
# repository's.
reset_fixtures
before="$(checkout_hash)"
for network in musashi dijkstra mainnet preprod preview; do
  bash "${TOOL}" "${network}" | grep -qF "is up to date" || fail "${network} should be up to date"
  genesis_ready "${network}"
done
[[ "$(checkout_hash)" == "${before}" ]] || fail "no upstream change, but the checkout changed"

jq -e 'has("MinBigLedgerPeersForTrustedState") | not' "${REPO}/files/configs/cnode/mainnet/config.json" >/dev/null ||
  fail "mainnet overrides the node's trust threshold"

# The fixture snapshots name one relay, so a fresh node must not wait for more
# trusted big ledger peers than that, whatever the repository had before.
summary="${TEST_ROOT}/summary.md"
jq_edit "${REPO}/files/configs/cnode/musashi/config.json" 'del(.MinBigLedgerPeersForTrustedState)'
bash "${TOOL}" musashi --summary "${summary}" || fail "musashi threshold update failed"
[[ "$(jq -r '.MinBigLedgerPeersForTrustedState' "${REPO}/files/configs/cnode/musashi/config.json")" == "1" ]] ||
  fail "musashi waits for more big ledger peers than its snapshot has"
grep -qF "only 1 distinct relay" "${summary}" || fail "musashi summary does not explain the lower threshold"
jq_edit "${REPO}/files/configs/cnode/dijkstra/config.json" '.Configuration.Network.MinBigLedgerPeersForTrustedState = 3'
bash "${TOOL}" dijkstra --summary "${summary}" || fail "dijkstra threshold update failed"
[[ "$(jq -r '.Configuration.Network.MinBigLedgerPeersForTrustedState' "${REPO}/files/configs/cnode/dijkstra/config.json")" == "1" ]] ||
  fail "dijkstra waits for more big ledger peers than its snapshot has"
grep -qF "only 1 distinct relay" "${summary}" || fail "dijkstra summary does not explain the lower threshold"

# A snapshot with enough relays brings back what the book asks for, or the
# node's default when the book says nothing.
reset_fixtures
grow_snapshot "${BOOK}/dijkstra/peer-snapshot.json" 4 999999
grow_snapshot "${BOOK}/leios/peer-snapshot.json" 4 999999
summary="${TEST_ROOT}/summary.md"
bash "${TOOL}" dijkstra --summary "${summary}" || fail "dijkstra snapshot update failed"
[[ "$(jq -r '.Configuration.Network.MinBigLedgerPeersForTrustedState' "${REPO}/files/configs/cnode/dijkstra/config.json")" == "3" ]] ||
  fail "dijkstra did not get the book's threshold back"
grep -qF "999999" "${summary}" || fail "summary does not name the new snapshot slot"
bash "${TOOL}" musashi || fail "musashi snapshot update failed"
jq -e 'has("MinBigLedgerPeersForTrustedState") | not' "${REPO}/files/configs/cnode/musashi/config.json" >/dev/null ||
  fail "musashi kept a threshold the node's default now covers"
genesis_ready musashi

# Mainnet: a newer snapshot and useLedgerAfterSlot are copied in, and the rest of
# Guild's config and topology stays as it is.
reset_fixtures
mainnet="${REPO}/files/configs/cnode/mainnet"
config_before="$(jq -S . "${mainnet}/config.json")"
roots_before="$(jq -cS '.localRoots' "${mainnet}/topology.json")"
slot="$(jq -r '.Point.blockPointSlot' "${PUBLIC_BOOK}/mainnet/peer-snapshot.json")"
jq_edit "${PUBLIC_BOOK}/mainnet/peer-snapshot.json" --argjson slot "$((slot + 100))" '.Point.blockPointSlot = $slot'
jq_edit "${PUBLIC_BOOK}/mainnet/topology.json" --argjson slot "$((slot + 50))" '.useLedgerAfterSlot = $slot'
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
jq_edit "${PUBLIC_BOOK}/preprod/peer-snapshot.json" '.Point.blockPointSlot -= 1000'
jq_edit "${PUBLIC_BOOK}/preprod/topology.json" '.useLedgerAfterSlot -= 2000'
before="$(checkout_hash)"
bash "${TOOL}" preprod | grep -qF "is up to date" || fail "an older book snapshot replaced a newer one"
[[ "$(checkout_hash)" == "${before}" ]] || fail "an older book snapshot changed the checkout"

# The book drops its checkpoints: so does the repository.
reset_fixtures
jq_edit "${PUBLIC_BOOK}/preview/config.json" 'del(.CheckpointsFile, .CheckpointsFileHash)'
bash "${TOOL}" preview || fail "preview update failed"
[[ ! -e "${REPO}/files/configs/cnode/preview/checkpoints.json" ]] || fail "preview still ships checkpoints"
jq -e 'has("CheckpointsFile") | not' "${REPO}/files/configs/cnode/preview/config.json" >/dev/null ||
  fail "preview's config still points at checkpoints"

# The book corrects a genesis: the update has its exact bytes and says so. It is
# still the same chain, so an older snapshot is not followed, as ever.
reset_fixtures
preview="${REPO}/files/configs/cnode/preview"
corrected="${PUBLIC_BOOK}/preview/dijkstra-genesis.json"
sed 's/"minPoolMargin": [0-9.]*/"minPoolMargin": 0.99/' "${preview}/dijkstra-genesis.json" > "${corrected}"
cmp -s "${corrected}" "${preview}/dijkstra-genesis.json" && fail "the fixture did not correct the genesis"
jq_edit "${PUBLIC_BOOK}/preview/config.json" --arg hash "$(b2sum -l 256 < "${corrected}" | cut -d' ' -f1)" '.DijkstraGenesisHash = $hash'
jq_edit "${PUBLIC_BOOK}/preview/peer-snapshot.json" '.Point.blockPointSlot -= 1000'
jq_edit "${PUBLIC_BOOK}/preview/topology.json" '.useLedgerAfterSlot -= 2000'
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
cmp -s "${conway}" "${PUBLIC_BOOK}/mainnet/conway-genesis.json" || fail "a reformatted genesis was not replaced"

# A file that isn't the one the book's config gives the hash of.
reset_fixtures
jq_edit "${PUBLIC_BOOK}/preview/dijkstra-genesis.json" '.minPoolMargin = 0.99'
jq_edit "${PUBLIC_BOOK}/preview/config.json" '.DijkstraGenesisHash = ("0" * 64)'
expect_refusal preview "does not match the hash"

# Another Shelley genesis is another chain, on a public network too.
reset_fixtures
jq_edit "${PUBLIC_BOOK}/preprod/shelley-genesis.json" '.systemStart = "2030-01-01T00:00:00Z"'
jq_edit "${PUBLIC_BOOK}/preprod/topology.json" '.useLedgerAfterSlot = 0'
jq_edit "${PUBLIC_BOOK}/preprod/peer-snapshot.json" '.Point.blockPointSlot = 5000'
bash "${TOOL}" preprod --summary "${summary}" || fail "preprod respin failed"
grep -qF "Respin" "${summary}" || fail "preprod's respin was not flagged"
cmp -s "${REPO}/files/configs/cnode/preprod/shelley-genesis.json" "${PUBLIC_BOOK}/preprod/shelley-genesis.json" ||
  fail "preprod's new genesis was not copied as it is"
[[ "$(jq -r '.Point.blockPointSlot' "${REPO}/files/configs/cnode/preprod/peer-snapshot.json")" == "5000" ]] ||
  fail "preprod's respin kept the old chain's snapshot"

# The book's config names a Dijkstra genesis that Guild's doesn't: a person has to
# add it, so nothing changes, and every run says so.
reset_fixtures
preprod="${REPO}/files/configs/cnode/preprod"
rm -f "${preprod}/dijkstra-genesis.json"
jq_edit "${preprod}/config.json" 'del(.DijkstraGenesisFile)'
jq_edit "${PUBLIC_BOOK}/preprod/config.json" '.DijkstraGenesisFile = "dijkstra-genesis.json" | .MinNodeVersion = "99.1.0"'
before="$(checkout_hash)"
for _ in 1 2; do
  rm -f "${notice}"
  bash "${TOOL}" preprod --notice "${notice}" | grep -qF "is up to date" || fail "a new genesis was not left to a person"
  [[ "$(head -n 1 "${notice}")" == "Network pins: the book adds dijkstra-genesis.json to preprod" ]] || fail "the notice has no title"
  grep -qF "cardano-node \`99.1.0\`" "${notice}" || fail "the notice does not name the node the book asks for"
  [[ "$(checkout_hash)" == "${before}" ]] || fail "a new genesis changed the checkout"
done
bash "${TOOL}" preprod | grep -qF "names \`dijkstra-genesis.json\`" || fail "a run by hand does not show the new genesis"
grow_snapshot "${PUBLIC_BOOK}/preprod/peer-snapshot.json" 1 999999999
bash "${TOOL}" preprod --summary "${summary}" || fail "a new genesis stopped the snapshot update"
grep -qF "names \`dijkstra-genesis.json\`" "${summary}" || fail "the summary hides the new genesis"
[[ ! -e "${preprod}/dijkstra-genesis.json" ]] || fail "a genesis was added that the config does not name"

# Snapshots the node would refuse.
reset_fixtures
jq_edit "${PUBLIC_BOOK}/preview/peer-snapshot.json" '.NetworkMagic = 1'
expect_refusal preview "peer snapshot is not usable"
reset_fixtures
jq_edit "${PUBLIC_BOOK}/preview/topology.json" '.useLedgerAfterSlot = 999999999999'
expect_refusal preview "peer snapshot is not usable"
reset_fixtures
jq_edit "${PUBLIC_BOOK}/mainnet/peer-snapshot.json" '.bigLedgerPools = []'
expect_refusal mainnet "peer snapshot is not usable"
reset_fixtures
jq_edit "${PUBLIC_BOOK}/mainnet/topology.json" '.useLedgerAfterSlot = -1'
expect_refusal mainnet "turns ledger peers off"
reset_fixtures
rm -f "${PUBLIC_BOOK}/mainnet/checkpoints.json"
expect_refusal mainnet "could not read checkpoints.json"

# A new Leios build: Musashi follows the newest release, so only the config
# changes, and GitHub is not asked about the release the book names.
reset_fixtures
book_requires leios "11.3.0.200-rc-2026w99"
summary="${TEST_ROOT}/summary.md"
bash "${TOOL}" musashi --summary "${summary}" || fail "musashi update failed"
cmp -s "${MUSASHI_OVERLAY}" "${ROOT_DIR}/files/node-implementations/cnode/networks/musashi.json" ||
  fail "musashi's overlay changed, although it follows the newest release"
config="${REPO}/files/configs/cnode/musashi/config.json"
[[ "$(jq -r '.MinNodeVersion' "${config}")" == "11.3.0.200-rc-2026w99" ]] || fail "config not updated"
[[ "$(jq -r '.TraceOptionNodeName' "${config}")" == "cnode" ]] || fail "Guild's node name was lost"
[[ "$(jq -cS '.TraceOptions' "${config}")" == "$(jq -cS '.TraceOptions' "${ROOT_DIR}/files/configs/cnode/musashi/config.json")" ]] ||
  fail "Guild's tracing was lost"
[[ "$(jq -r '.ShelleyGenesisFile' "${config}")" == "/opt/cardano/cnode/files/shelley-genesis.json" ]] || fail "paths are not absolute"
[[ "$(jq -cS '.localRoots' "${REPO}/files/configs/cnode/musashi/topology.json")" == \
   "$(jq -cS '.localRoots' "${ROOT_DIR}/files/configs/cnode/musashi/topology.json")" ]] || fail "Guild's local roots were lost"
grep -qF "network files" "${summary}" || fail "summary is not about musashi's network files"
grep -qF "11.3.0.200-rc-2026w99" "${summary}" || fail "summary does not name the book's minimum node"
grep -qF "newest" "${summary}" || fail "summary does not say musashi installs the newest release"
grep -qF "| Release |" "${summary}" && fail "summary proposes a release for musashi"
grep -qF "Respin" "${summary}" && fail "a release with the same genesis is not a respin"
before="$(checkout_hash)"
bash "${TOOL}" musashi | grep -qF "follows the newest ${LEIOS} release" || fail "second musashi run should be up to date"
[[ "$(checkout_hash)" == "${before}" ]] || fail "second musashi run changed the checkout"

# The book drops MinNodeVersion: Musashi doesn't need it.
reset_fixtures
jq_edit "${BOOK}/leios/config.json" 'del(.MinNodeVersion)'
bash "${TOOL}" musashi --summary "${summary}" || fail "musashi needed MinNodeVersion"

# Pinned by hand: node and tag come from the release the book names. The
# archive's own CLI is not used, and the overlay's cardano-cli pin stays.
reset_fixtures
pin_musashi
book_requires leios "11.3.0.200-rc-2026w99"
fake_release "${LEIOS}" rc-2026w99 11.3.0.200 11.5.0.0 "${MUSASHI_X86}" "${MUSASHI_ARM}"
bash "${TOOL}" musashi --summary "${summary}" || fail "pinned musashi update failed"
[[ "$(jq -r '.releaseTag' "${MUSASHI_OVERLAY}")" == "rc-2026w99" ]] || fail "tag not recorded"
[[ "$(jq -r '.version' "${MUSASHI_OVERLAY}")" == "11.3.0.200" ]] || fail "node version not recorded"
cli_pin="$(jq -c '.companions["cardano-cli"]' "${ROOT_DIR}/files/node-implementations/cnode/networks/musashi.json")"
[[ "$(jq -c '.companions["cardano-cli"]' "${MUSASHI_OVERLAY}")" == "${cli_pin}" ]] || fail "musashi's cli pin changed"
grep -qF "cardano-cli stays at $(jq -r '.version' <<< "${cli_pin}")." "${summary}" || fail "the summary names another CLI, or none"
[[ "$(jq -r '.artifacts["linux-x86_64"].sha256' "${MUSASHI_OVERLAY}")" =~ ^[0-9a-f]{64}$ ]] || fail "digest not recorded"
[[ "$(jq -c '.companions["cardano-node-support"]' "${MUSASHI_OVERLAY}")" == \
   "$(jq -c '.companions["cardano-node-support"]' "${ROOT_DIR}/files/node-implementations/cnode/networks/musashi.json")" ]] ||
  fail "support archive changed"
jq -e '.companions | has("cardano-db-sync")' "${MUSASHI_OVERLAY}" >/dev/null || fail "db-sync removal was lost"
config="${REPO}/files/configs/cnode/musashi/config.json"
[[ "$(jq -r '.MinNodeVersion' "${config}")" == "11.3.0.200-rc-2026w99" ]] || fail "config not updated"
[[ "$(jq -r '.TraceOptionNodeName' "${config}")" == "cnode" ]] || fail "Guild's node name was lost"
[[ "$(jq -cS '.TraceOptions' "${config}")" == "$(jq -cS '.TraceOptions' "${ROOT_DIR}/files/configs/cnode/musashi/config.json")" ]] ||
  fail "Guild's tracing was lost"
[[ "$(jq -r '.ShelleyGenesisFile' "${config}")" == "/opt/cardano/cnode/files/shelley-genesis.json" ]] || fail "paths are not absolute"
[[ "$(jq -cS '.localRoots' "${REPO}/files/configs/cnode/musashi/topology.json")" == \
   "$(jq -cS '.localRoots' "${ROOT_DIR}/files/configs/cnode/musashi/topology.json")" ]] || fail "Guild's local roots were lost"
grep -qF "rc-2026w99" "${summary}" || fail "summary does not name the release"
grep -qF "Respin" "${summary}" && fail "a release with the same genesis is not a respin"

# Running it again changes nothing.
before="$(checkout_hash)"
bash "${TOOL}" musashi | grep -qF "is up to date" || fail "second run should be up to date"
[[ "$(checkout_hash)" == "${before}" ]] || fail "second run changed the checkout"

# A changed genesis is a respin, and it is said out loud.
reset_fixtures
jq '.systemStart = "2030-01-01T00:00:00Z"' "${BOOK}/leios/shelley-genesis.json" > "${BOOK}/leios/shelley-genesis.next"
mv -f "${BOOK}/leios/shelley-genesis.next" "${BOOK}/leios/shelley-genesis.json"
bash "${TOOL}" musashi --summary "${summary}" || fail "respin update failed"
[[ "$(jq -r '.systemStart' "${REPO}/files/configs/cnode/musashi/shelley-genesis.json")" == "2030-01-01T00:00:00Z" ]] ||
  fail "genesis was not updated"
grep -qF "Respin" "${summary}" || fail "respin was not flagged"
grep -qF "delete its \`db\` folder" "${summary}" || fail "respin has no operator steps"

# After a respin the slots start again, so the new chain's snapshot replaces the
# old chain's although its slot is lower.
reset_fixtures
jq_edit "${BOOK}/leios/shelley-genesis.json" '.systemStart = "2030-01-01T00:00:00Z"'
jq_edit "${BOOK}/leios/peer-snapshot.json" '.Point.blockPointSlot = 5000 | .Point.blockPointHash = ("b" * 64)'
(( $(jq -r '.Point.blockPointSlot' "${REPO}/files/configs/cnode/musashi/peer-snapshot.json") > 5000 )) ||
  fail "the fixture snapshot must be at a higher slot than the respun one"
bash "${TOOL}" musashi --summary "${summary}" || fail "respin with the new chain's snapshot failed"
[[ "$(jq -cS . "${REPO}/files/configs/cnode/musashi/peer-snapshot.json")" == "$(jq -cS . "${BOOK}/leios/peer-snapshot.json")" ]] ||
  fail "a respin kept the old chain's snapshot"
grep -qF "replaces the old chain's" "${summary}" || fail "summary does not explain the lower snapshot slot"
genesis_ready musashi

# Dijkstra runs the shared cardano-node, which is newer than the release the book
# asks for: only the config changes.
reset_fixtures
SHARED_RELEASE="${REPO}/files/node-implementations/cnode/release.json"
jq_edit "${SHARED_RELEASE}" '.version = "99.2.4"'
book_requires dijkstra "99.2.0"
bash "${TOOL}" dijkstra --summary "${summary}" || fail "dijkstra config update failed"
cmp -s "${DIJKSTRA_OVERLAY}" "${ROOT_DIR}/files/node-implementations/cnode/networks/dijkstra.json" ||
  fail "dijkstra pins its own node, although the shared one covers what the book asks for"
[[ "$(jq -r '.MinNodeVersion' "${REPO}/files/configs/cnode/dijkstra/config.json")" == "99.2.0" ]] || fail "config not updated"
grep -qF "| cardano-node | 99.2.4 | 99.2.4 |" "${summary}" || fail "summary does not show the shared node"

# The book asks for a newer release than the shared one: Dijkstra pins it. No CLI
# is pinned, and the nested config keeps Guild's tracing.
book_requires dijkstra "99.10.0"
fake_release IntersectMBO/cardano-node 99.10.0 99.10.0 99.0.0.0 \
  cardano-node-99.10.0-linux-amd64.tar.gz cardano-node-99.10.0-linux-arm64.tar.gz
bash "${TOOL}" dijkstra --summary "${summary}" || fail "dijkstra update failed"
[[ "$(jq -r '.version' "${DIJKSTRA_OVERLAY}")" == "99.10.0" ]] || fail "dijkstra version not recorded"
[[ "$(jq -r '.releaseTag' "${DIJKSTRA_OVERLAY}")" == "99.10.0" ]] || fail "dijkstra tag not recorded"
[[ "$(jq -r '.artifacts["linux-x86_64"].sha256' "${DIJKSTRA_OVERLAY}")" =~ ^[0-9a-f]{64}$ ]] || fail "dijkstra digest not recorded"
grep -qF "| cardano-node | 99.2.4 | 99.10.0 |" "${summary}" || fail "summary does not show dijkstra's move off the shared node"
jq -e '.companions | has("cardano-cli") | not' "${DIJKSTRA_OVERLAY}" >/dev/null || fail "dijkstra pins a cli"
config="${REPO}/files/configs/cnode/dijkstra/config.json"
[[ "$(jq -r '.Configuration.HermodTracing.TraceOptionNodeName' "${config}")" == "cnode" ]] || fail "nested node name was lost"
[[ "$(jq -r '.Configuration.Protocol.ShelleyGenesisFile' "${config}")" == "/opt/cardano/cnode/files/shelley-genesis.json" ]] ||
  fail "nested paths are not absolute"
grep -qF "cardano-cli stays at " "${summary}" || fail "the summary hides the CLI check"
grep -qF "db-sync" "${summary}" || fail "summary hides the manual db-sync step"
before="$(checkout_hash)"
bash "${TOOL}" dijkstra | grep -qF "cardano-node 99.10.0" || fail "second dijkstra run should be up to date"
[[ "$(checkout_hash)" == "${before}" ]] || fail "second dijkstra run changed the checkout"

# The shared pin catches up: Dijkstra's own pin goes away again.
jq_edit "${SHARED_RELEASE}" '.version = "99.10.1"'
bash "${TOOL}" dijkstra --summary "${summary}" || fail "dijkstra return to the shared node failed"
cmp -s "${DIJKSTRA_OVERLAY}" "${ROOT_DIR}/files/node-implementations/cnode/networks/dijkstra.json" ||
  fail "dijkstra kept its own node pin after the shared one caught up"
grep -qF "| cardano-node | 99.10.0 | 99.10.1 |" "${summary}" || fail "summary does not show the return to the shared node"

# The token goes to GitHub's API and nowhere else: not to the book, and not with
# the download of a release. This curl notes each URL that is sent the token.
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
book_requires dijkstra "99.10.0"
fake_release IntersectMBO/cardano-node 99.10.0 99.10.0 99.0.0.0 \
  cardano-node-99.10.0-linux-amd64.tar.gz cardano-node-99.10.0-linux-arm64.tar.gz
for network in mainnet dijkstra; do
  PATH="${TEST_ROOT}/bin:${PATH}" GH_TOKEN="test-token" bash "${TOOL}" "${network}" --summary "${summary}" >/dev/null ||
    fail "${network} update with a token failed"
done
for url in "${PINS_PUBLIC_BOOK_BASE}/mainnet/config.json" "${PINS_BOOK_BASE}/dijkstra/config.json" "${PINS_API_BASE}/assets/99.10.0.tar.gz"; do
  grep -qxF -- "${url}" "${TEST_ROOT}/requests" || fail "${url} was not requested, so the token check proves nothing"
done
[[ "$(cat "${TEST_ROOT}/requests-with-token")" == "${PINS_API_BASE}/repos/IntersectMBO/cardano-node/releases/tags/99.10.0" ]] ||
  fail "the GitHub token was sent to: $(cat "${TEST_ROOT}/requests-with-token")"

# Refusals, each leaving the checkout as it was.
reset_fixtures
pin_musashi
book_requires leios "11.3.0.200-rc-2026w99"
expect_refusal musashi "has no release rc-2026w99"

reset_fixtures
pin_musashi
book_requires leios "11.3.0.200-rc-2026w99"
fake_release "${LEIOS}" rc-2026w99 11.3.0.999 11.5.0.0 "${MUSASHI_X86}" "${MUSASHI_ARM}"
expect_refusal musashi "but release rc-2026w99 reports 11.3.0.999"

reset_fixtures
pin_musashi
book_requires leios "11.3.0.200-rc-2026w99"
fake_release "${LEIOS}" rc-2026w99 11.3.0.200 11.5.0.0 "wrong-name.tar.gz" "${MUSASHI_ARM}"
expect_refusal musashi "has no asset ${MUSASHI_X86}"

reset_fixtures
pin_musashi
book_requires leios "11.3.0.200-rc-2026w99"
fake_release "${LEIOS}" rc-2026w99 11.3.0.200 11.5.0.0 "${MUSASHI_X86}" "${MUSASHI_ARM}"
release="${API}/repos/${LEIOS}/releases/tags/rc-2026w99"
jq 'del(.assets[].digest)' "${release}" > "${release}.next" && mv -f "${release}.next" "${release}"
expect_refusal musashi "no sha256 digest"

reset_fixtures
pin_musashi
book_requires leios "11.3.0.200-rc-2026w99"
fake_release "${LEIOS}" rc-2026w99 11.3.0.200 11.5.0.0 "${MUSASHI_X86}" "${MUSASHI_ARM}"
release="${API}/repos/${LEIOS}/releases/tags/rc-2026w99"
jq '.assets[].digest = ("sha256:" + ("0" * 64))' "${release}" > "${release}.next" && mv -f "${release}.next" "${release}"
expect_refusal musashi "does not match GitHub's published digest"

reset_fixtures
pin_musashi
book_requires leios "11.3.0"
expect_refusal musashi "expected a Leios build"

reset_fixtures
pin_musashi
jq 'del(.MinNodeVersion)' "${BOOK}/leios/config.json" > "${BOOK}/leios/config.next"
mv -f "${BOOK}/leios/config.next" "${BOOK}/leios/config.json"
expect_refusal musashi "has no MinNodeVersion"

reset_fixtures
jq '.LeiosGenesisFile = "leios-genesis.json"' "${BOOK}/leios/config.json" > "${BOOK}/leios/config.next"
mv -f "${BOOK}/leios/config.next" "${BOOK}/leios/config.json"
expect_refusal musashi "now uses leios-genesis.json"

reset_fixtures
rm -f "${BOOK}/leios/peer-snapshot.json"
expect_refusal musashi "could not read peer-snapshot.json"

expect_usage="$(bash "${TOOL}" unknown 2>&1 || true)"
grep -qF "usage:" <<< "${expect_usage}" || fail "an unknown network should show usage"

printf 'update-network-pins: PASS\n'
