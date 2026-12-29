# cnode deployment profile

The `cnode` profile deploys Intersect's `cardano-node` implementation and
remains the default when `guild-deploy.sh -i` is omitted:

```bash
GUILD_DEPLOY=https://raw.githubusercontent.com/cardano-community/guild-operators/master/scripts/cnode-helper-scripts/guild-deploy.sh
bash <(curl -sSfL "${GUILD_DEPLOY}") -n mainnet -s pd
bash <(curl -sSfL "${GUILD_DEPLOY}") -i cnode -n preview -s pd
```

Later refreshes run the deployment's own copy, for example
`/opt/cardano/cnode/scripts/guild-deploy.sh -s d`.

It supports `mainnet`, `preprod`, `preview`, and the
[`dijkstra` and `musashi` testnets](#dijkstra-and-musashi-testnets).
When `-t` is omitted, the deployment root and service name default to `cnode`.

## Profile contract

`guild-deploy.sh` owns all common deployment inputs, including repository,
branch, implementation, network, target path, service name, node port, download
timeouts, and selective flags. `deploy-cnode.sh` is an internal source-only
profile; it has no editable user-variable section and must not be run directly.

The common flags `p`, `d`, `f`, `s`, `u`, `w`, and `x` have the same meaning for
every implementation:

| Flag | Common action |
| --- | --- |
| `p` | Install runtime packages |
| `d` | Download and verify the selected implementation binaries |
| `f` | Force replacement of cnode network files; topology, node, and db-sync configs are backed up |
| `s` | Force helper-script replacement, including every script and common `env` user-variable section |
| `u` | Update the kept topology and node config in place for this release, keeping your own settings; both are backed up |
| `w` | Install the pinned Cardano Hardware CLI and host device rules |
| `x` | Install the newest Cardano Signer release, 1.24.0 or newer |

cnode additionally supports:

| Flag | cnode action |
| --- | --- |
| `b` | Install the Haskell build toolchain |
| `l` | Build the required libsodium fork |
| `m` | Install Mithril signer and client |
| `c` | Install CNCLI |
| `o` | Install Ogmios |
| `r` | Install openBlockPerf |

The openBlockPerf installer mode follows the state of
`/opt/cardano/openblockperf`. An installation with its virtualenv, config and
`openblockperf.service` gets a package update. An interrupted installation is
reinstalled. A host without either gets a fresh install. The installer gets
the instance's `files/config.json` as the node config. If the node runs with
a config elsewhere, set `NODE_CONFIG_PATH=/path/to/config.json` when running
`guild-deploy.sh`.

The profile refreshes `submitapi.json` on every deployment run. Without `f`,
it preserves existing node, topology, db-sync, and genesis files when the
required base configuration is already present.

The cnode-only `CNODE_SKIP_DBSYNC_DOWNLOAD=Y` dispatcher setting lets controlled
container builds omit the optional db-sync binary from `-s d`. The historical
`SKIP_DBSYNC_DOWNLOAD` name is accepted temporarily during migration.

The common `GUILD_SKIP_HARDWARE_WALLET_RULES=Y` setting lets controlled
container builds install Cardano Hardware CLI with `-s w` without attempting
to install or reload udev rules inside the container. Hardware-device
permissions must instead be configured on the container host. The former
`CNODE_SKIP_HARDWARE_WALLET_RULES` name is accepted temporarily during the
move to the common installer.

## Release metadata

All versioned software components and their primary download or installation
artifacts selected by the cnode deployment profile are recorded in one compact
manifest:

```text
files/node-implementations/cnode/release.json
```

The manifest intentionally contains only fields consumed by deployment or
source builds. The primary `cardano-node` entry uses a concrete
`version`/`artifacts` structure. Dingo and Amaru use separate rolling GitHub
release contracts described in their own deployment guides. Independently
released cnode software is grouped by how the deployment consumes it:

| Section | Components | Manifest shape |
| --- | --- | --- |
| Primary entry | cardano-node, cardano-submit-api, bech32 archive | Concrete `version` and architecture-keyed `artifacts` |
| `companions` | cardano-cli, cardano-address, cardano-db-sync | Concrete `version` and architecture-keyed `artifacts` |
| `tools` | CNCLI, Ogmios, Mithril, Catalyst Toolbox, GHCup | Concrete artifacts or a `latest` GitHub selector |
| `managedInstallers` | openBlockPerf package and installer | Latest or concrete package version; concrete installer |
| `build` | GHC, Cabal, libsodium, secp256k1, BLST | Toolchain version strings and immutable source commits |

Cardano Hardware CLI, the Ledger/Trezor rules and Cardano Signer are
node-independent CNTools dependencies, so their versions live in the common
`files/node-implementations/common/release.json` manifest. Each executable is
still installed per deployment.

### Concrete and latest versions

The primary entry, every companion, and every pinned tool declares a concrete
`version` plus an `artifacts` map. Each architecture entry contains only its
download `url` and `sha256`.
Artifact filenames are derived from the URL or the GitHub API response.
Release-page links, timestamps, checksum provenance, and other upstream
metadata are not duplicated because deployment does not consume them.

A rolling direct-binary tool instead declares `version: "latest"`, its
`github` owner/repository, and architecture-specific `assets` regular
expressions. Its optional `channel` defaults to `stable`; `channel: "any"`
takes the first release GitHub lists, prereleases included; `channel: "numbered"`
takes the highest version number, prereleases included, and skips rolling builds
whose tag isn't a version. An optional `minimumVersion` prevents resolution
below the audited floor. When requested, deployment must select exactly one
matching release asset and verify the SHA-256 digest published by GitHub.
Failure at any step stops installation.

Latest entries do not retain concrete fallback artifacts. To pin one later,
replace `version: "latest"` with the exact version, remove `github`, `assets`
and `channel`, and add an architecture-keyed `artifacts` map:

```json
{
  "tools": {
    "cncli": {
      "version": "6.7.0",
      "minimumVersion": "6.5.1",
      "artifacts": {
        "linux-x86_64": {
          "url": "https://example.invalid/cncli-6.7.0.tar.gz",
          "sha256": "<reviewed-sha256>"
        }
      }
    }
  }
}
```

The example URL and digest are placeholders and intentionally fail manifest
validation until replaced with the reviewed artifact values.

The `minimumVersion` field may remain on a pinned tool. Pinned tools replace
`github`, `assets`, and `channel` with their reviewed artifact map.

The currently tracked tools are:

| Tool | Channel | Architectures | Audited version/floor |
| --- | --- | --- | --- |
| CNCLI | Stable | x86_64 | 6.5.1 |
| Cardano Hardware CLI | Pinned | x86_64, aarch64 | 1.21.0-beta.1 (exact) |
| Ogmios | Any | x86_64, aarch64 | — |
| Cardano Signer | Stable | x86_64, aarch64 | 1.24.0 |
| Mithril | Stable | x86_64, aarch64 | — |
| openBlockPerf | Stable PyPI package | Python/Linux | — |

Cardano Hardware CLI and Cardano Signer come from the common manifest, so
Dingo and Amaru deployments install the same releases with `-s w` and `-s x`.
Cardano Signer follows its newest stable release, never older than the floor
CNTools needs for its Catalyst (CIP-36) and Calidus (CIP-88) actions.

Catalyst Toolbox remains a pinned x86_64 artifact for a future CNTools action.
The CNTools 14 interface skeleton does not currently consume it. Its previous
unversioned Koios download is represented by a concrete version, URL, and
verified SHA-256 digest in the same manifest.

GHCup is also pinned, architecture-selected, and checksum-verified. The source
build no longer executes the mutable `get-ghcup` bootstrap or upgrades GHCup
outside the manifest. GHC and Cabal retain their own pinned versions, while all
three C-library source dependencies use immutable 40-character commits.
Hardware CLI deployment likewise verifies the pinned Ledger installer and
Trezor rules before writing either file under `/etc/udev/rules.d`.

openBlockPerf remains responsible for constructing its virtual environment and
installing Python dependencies. Guild Operators downloads only the concrete,
checksum-verified installer recorded in `managedInstallers`. With package
`version: "latest"`, deployment lets that installer request the latest stable
`openblockperf` package from PyPI. Replacing it with a concrete package version
passes that version to the same verified installer. Its immutable URL and
SHA-256 pin the installer in both cases; the verified script reports its own
version, so that value is not duplicated in the manifest.

`schemaVersion: 1` is the current compact, exact contract. Legacy metadata and
unrecognized fields are rejected rather than treated as an additive schema.

The profile installs a validated copy as:

```text
${NODE_HOME}/files/cnode-release.json
```

The installed file is an atomically replaced, validated copy of the repository
manifest. It is not an inventory or history of dynamically installed
versions. Concrete artifacts are read directly from it.
For a selected latest direct-binary tool, the profile reads its resolver and
architecture selector, queries GitHub once, and keeps the resolved tag, URL,
and digest only for that installation run. A later invocation resolves latest
again. The openBlockPerf package is the explicit exception: its verified
installer delegates the latest stable package lookup and package transport to
PyPI/pip.

`-s d` selects node, CLI, address, and optional db-sync artifacts from this
file. The other cnode-specific selective flags consume their corresponding
`tools` entries, and `-s r` consumes `managedInstallers.openblockperf`. A
future functional CNTools Catalyst action may consume the pinned Catalyst
Toolbox entry.
Direct downloads performed by Guild Operators are SHA-256 verified before
installation. The manifest therefore replaces scattered constants and
separate version text files as the cnode deployment source of truth.

The `build.toolchain` values for GHC and Cabal are plain version strings.
`build.sourceDependencies` records repository URLs, display versions, and
immutable commit refs. A cardano-node checkout's own cardano-cli is older than
the companion pin, so a source build installs cardano-cli from its own
repository at `companions["cardano-cli"]` (see
[Build Cardano CLI](node-cli.md#build-cardano-cli)).
These build fields are consumed only by source-build flags and do not change a
binary-only deployment. Node and CLI compatibility
thresholds are not part of this compact manifest.

Version constants owned by a helper script itself, common monitoring or gREST
packages, operating-system packages, and transitive dependencies selected
inside an upstream package manager remain outside this cnode manifest. They
should move into an appropriate manifest section if centralized later rather
than being mislabeled as node companions.

## Configuration layout

The canonical repository configuration is implementation-scoped:

```text
files/configs/cnode/
├── mainnet/
├── preprod/
└── preview/
```

Installed filenames remain unchanged under `${NODE_HOME}/files`, so existing
cnode launchers and helper scripts continue to work. Repository branches and
tags created before this restructuring retain their former
`files/configs/<network>` paths; the current code uses only the
implementation-scoped path.

To deploy one of those historical layouts, download `guild-deploy.sh` from the
same tag and pass that tag with `-b`, for example:

```bash
curl -sfS -o guild-deploy.sh \
  https://raw.githubusercontent.com/cardano-community/guild-operators/node-10.1.4/scripts/cnode-helper-scripts/guild-deploy.sh
chmod 700 guild-deploy.sh
./guild-deploy.sh -b node-10.1.4 -n mainnet -t cnode -p /opt/cardano
```

The tag is the complete compatibility boundary; current releases do not retain
duplicate copies of historical repository paths.

## Installed layout

The default target remains `/opt/cardano/cnode`:

```text
/opt/cardano/cnode/
├── .deployment.json
├── db/
├── files/
│   ├── cnode-release.json
│   ├── config.json
│   ├── topology.json
│   ├── peer-snapshot.json   # replaced on every refresh
│   ├── checkpoints.json     # mainnet and preview; replaced on every refresh
│   ├── dbsync.json
│   ├── submitapi.json
│   └── *-genesis.json
├── guild-db/
├── logs/
├── mithril/
├── priv/
├── scripts/
│   ├── adapters/cnode.adapter
│   ├── lib/
│   ├── cnode.sh
│   ├── env
│   └── compatible helper scripts
└── sockets/
    └── node.socket
```

The initial `NODE_PORT` value is written to the newly installed common `env`.
Later deployments preserve the operator's existing `CNODE_PORT` setting unless
the common environment is explicitly replaced with `-s s`.

The current manifest was verified against the official
[cardano-node 11.2.4 release](https://github.com/IntersectMBO/cardano-node/releases/tag/11.2.4)
and
[cardano-cli 11.8.0.0 release](https://github.com/IntersectMBO/cardano-cli/releases/tag/cardano-cli-11.8.0.0),
using their published GitHub release-asset digests. So were the
[cardano-cli 11.9.0.0 release](https://github.com/IntersectMBO/cardano-cli/releases/tag/cardano-cli-11.9.0.0)
and preview's cardano-node 12 pre-release, which only some networks install.
The companion Koios bundles, pinned Catalyst Toolbox and GHCup binaries,
openBlockPerf installer, and hardware-wallet support files were fully
downloaded and hashed. Every latest direct-tool installation requires the
digest published with its selected GitHub release asset.

### Networks with their own versions {: #network-versions}

A network that needs other versions than `release.json` pins has a file of its own,
`files/node-implementations/cnode/networks/<network>.json`, which only overrides
entries in `release.json`. Dingo and Amaru have the same for their cardano-cli.

| Network | Magic | cardano-node | cardano-cli | cardano-db-sync |
| --- | --- | --- | --- | --- |
| [preview](https://book.world.dev.cardano.org/env-preview.html) | 2 | A node 12 pre-release | 11.9.0.0 | A pre-release for the Dijkstra era |
| [dijkstra](https://book.world.dev.cardano.org/adv-dijkstra.html) | 6 | 11.2.4, the shared pin | 11.8.0.0, the shared pin | None published |
| [musashi](https://book.world.dev.cardano.org/adv-musashi.html) | 164 | The newest [Leios release](https://github.com/input-output-hk/ouroboros-leios/releases) | 11.9.0.0 | None published |

Mainnet and preprod install what `release.json` pins.

### Preview and the Dijkstra hard fork {: #preview-dijkstra}

Preview is the first public network that is ready to fork to the Dijkstra era
(protocol 12): the Cardano book publishes a Dijkstra genesis for it and asks for
cardano-node 12. That node does not start unless `config.json` names a Dijkstra
genesis. A new deployment has one. An existing preview deployment gets it with
`-s u`, together with the new binaries:

```bash
./guild-deploy.sh -s du -n preview
```

Without `-s u` or `-s f`, `guild-deploy.sh` stops before it installs the new
node. After the upgrade the node builds its ledger state from the start of the
chain once, which takes a while, before it follows the chain again.

Ogmios 7.0.0 can't read Dijkstra-era blocks. It works on preview until the hard
fork.

### Network files from the Cardano book {: #network-files}

A scheduled job, `pins.yml`, compares Guild's files for mainnet, preprod and preview
with the [Cardano book](https://book.world.dev.cardano.org/environments.html) every
six hours, and proposes a pull request for a person to merge when they differ:

- The peer snapshot, `useLedgerAfterSlot` and the checkpoints. A deployment gets the
  snapshot and checkpoints with its next refresh.
- The genesis files, compared and copied byte for byte, because nodes and Dingo's
  database check their hash. The title of the pull request then says that the genesis
  changed. Nodes with different genesis files can end up on different chains, and a
  plain refresh keeps the genesis files a deployment has, so operators have to be told.

When the book's config names a genesis file that Guild's doesn't have yet, such as the
first Dijkstra genesis for preprod or mainnet, the job opens an issue instead: it also
needs an entry in `config.json` and a cardano-node that reads it.

### Dijkstra and Musashi testnets

`-n dijkstra` and `-n musashi` are for testing the upcoming Dijkstra hard fork and
the Ouroboros Leios prototype.

Dijkstra stays on cardano-node 11.2.4, because node 12 can't read that network's
genesis files, and on cardano-cli 11.8, because node 11.2 doesn't answer the pool
query of 11.9.

Musashi's Leios builds roll about weekly, so its node is not pinned: `-s d`
installs the newest Leios release each time, checked against the SHA-256 digest
GitHub publishes for it. The release tag, such as `rc-2026w49a`, shows in the
deployment output, and the binary reports its version, such as 11.3.0.164. A
release that needs a respin only works once the network has respun and your
deployment has the new config files, so read the release notes before you
update.

The Leios archive holds only the node and an older
CLI, which isn't installed, so on Musashi `bech32` and
`cardano-submit-api` come from cardano-node 11.2.4. No Koios endpoint is configured
for either network, so CNTools works from the local node unless you set
`KOIOS_API`. The Mithril helpers don't support these networks.

Both networks are in the Dijkstra era (protocol 12). A block producer there can
register a BLS key with its pool, which places it in the pool set the Leios
voting committee is drawn from. **Pool → Register / Modify** in CNTools creates and
registers it on Musashi, but not on Dijkstra, whose cardano-cli 11.8 writes an older key
format (see [Dijkstra era](../Scripts/cntools-common.md#dijkstra-era)). When
`bls.skey` is in the folder of `POOL_NAME`, `cnode.sh` starts the node with
`--shelley-bls-key`, if the node release has that option.

These networks deploy from `alpha` unless you pass `-b`. Their config files
change often, so a scheduled job, `pins.yml`, watches what each network requires and
proposes a pull request for a person to merge: it updates the config, genesis files and
peer snapshot with `files/tools/update-network-pins.sh`. If `MinNodeVersion` in the book's
Dijkstra config asks for a newer node than the shared pin, it also gives Dijkstra a node
pin of its own until the shared pin has caught up. It then checks the result on a
real node. A changed genesis is flagged as a respin. You
get an update by redeploying, and nothing changes on its own. A db-sync build for
either network has to be pinned by hand once upstream publishes one. You can also run the tool
by hand:

```bash
files/tools/update-network-pins.sh musashi
```

Each deployment has its own binaries in `${NODE_HOME}/bin`, so one OS user can
run these networks next to an existing deployment. Give each one its own `-t`
name and ports. To use a network's binaries at a prompt, run
`source ${NODE_HOME}/scripts/activate`, as
[Several deployments under one user](../basics.md#several-deployments) describes.

For building node binaries from source and operating the launcher, see
[cardano-node and cardano-cli](node-cli.md).
