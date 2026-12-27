# Dingo deployment profile

!!! danger "Experimental support"
    Dingo is under heavy active development and upstream states that it is not
    yet ready for mainnet block production. The Guild Operators profile runs
    relays and block producers on the testnets `preprod`, `preview`, `dijkstra`
    and `musashi`, and relays only on `mainnet`. Try it on a testnet first;
    running it on mainnet is at your own responsibility. Never use it with keys
    controlling real funds.

!!! warning "Coming from an earlier Dingo deployment"
    The profile tracks the newest Dingo release. Dingo v0.95.0 and later convert
    a database made by v0.94.2 in place when they start, and only that one.
    There is no way back: an older Dingo refuses the converted database, so copy
    `db/` first if you may want to return. A database from any other older
    release needs a fresh start: stop the service, delete the contents of `db/`,
    refresh with `/opt/cardano/dingo/scripts/guild-deploy.sh -s df`, and bootstrap
    again. `/opt/cardano/dingo/bin/dingo version` shows which release you run.

## Supported deployment

The common deployment entrypoint selects Dingo with `-i dingo`. For example:

```bash
bash <(curl -sSfL https://raw.githubusercontent.com/cardano-community/guild-operators/master/scripts/cnode-helper-scripts/guild-deploy.sh) \
  -i dingo -n preview -s pd
```

Later refreshes run the deployment's own copy,
`/opt/cardano/dingo/scripts/guild-deploy.sh`.

A mainnet relay is deployed the same way with `-n mainnet`. The deployment
then prints a reminder that Dingo is still under heavy development and that
running it on mainnet is at your own responsibility. A mainnet deployment is
relay-only: `dingo.sh` refuses to start while any operational hot key is
present in the pool folder that `scripts/env` configures.

When `-t` is omitted the target directory and service name default to `dingo`.
The supported selective-install flags are:

| Flag | Dingo action |
| --- | --- |
| `p` | Install runtime packages needed by the deployment and verifier |
| `d` | Resolve and verify the newest Dingo binary, and install Dingo's independently pinned cardano-cli companion |
| `f` | Replace an existing Dingo configuration, retaining a backup |
| `s` | Force helper-script replacement; this replaces common `env` user-variable settings |
| `u` | Update kept configuration in place for this release; Dingo has nothing to update in this release |
| `w` | Install the pinned Cardano Hardware CLI and host device rules |
| `x` | Install the newest Cardano Signer release, 1.24.0 or newer, for the CNTools Catalyst and Calidus actions |

The cnode-specific flags `b`, `l`, `m`, `c`, `o`, and `r` are
rejected instead of silently installing incompatible components. With no
`-s` value, the profile refreshes scripts, common libraries, the release
manifest, and missing configuration while preserving existing Dingo config.

The profile installs the selected node in `${NODE_HOME}/bin/dingo` and its CLI
companion in `${NODE_HOME}/bin/cardano-cli`. Existing copies are retained in
`${NODE_HOME}/bin/archive/` before replacement. Each deployment has its own
binaries, so a Dingo deployment can't affect a cnode deployment of the same user. Both
`linux-x86_64` and `linux-aarch64` release artifacts are supported.

### Following the newest release

Dingo follows its newest release. Each night, `node-release-check.yml` deploys it on
preview, starts it from genesis and again from a Mithril snapshot, and each time
reads a rising slot through the same adapter gLiveView uses. If that
fails, the job opens an issue and a pull request pinning the newest release that
works, and later proposes returning to the newest release once one passes. You can
also pin by hand, which records GitHub's published digests:

```bash
files/tools/pin-node-release.sh dingo v0.90.4
```

```bash
files/tools/pin-node-release.sh dingo latest
```

### Release contract

`files/node-implementations/dingo/release.json` is the single Dingo release
contract. Its node fields contain the schema and implementation identity,
`version: "latest"`, the official GitHub repository, and one
architecture-specific asset-name selector per supported Linux platform. The
node entry contains no release tag, download URL, or checksum that needs
updating for each upstream release. A small `companions.cardano-cli` entry is
deliberately pinned with explicit architecture URLs and checksums. It is owned
by the Dingo profile, independently of the cnode release manifest, so either
profile can change CLI versions without affecting the other.

When `-s d` is selected, deployment queries the official GitHub releases API
and chooses the most recently published non-draft release. Stable and
prerelease entries are both eligible. The configured selector must match
exactly one uploaded artifact for the current architecture, and that artifact
must publish a valid GitHub SHA-256 digest. Its repository, tag, filename,
download URL, size, and digest are validated together before download.

The Dingo CLI pin is 11.8.0.0, and 11.9.0.0 on preview and Musashi, set in
`files/node-implementations/dingo/networks/`. On each network it is the same release
the cnode and Amaru profiles pin, and the only one CNTools accepts there. Dingo's own
container image ships 11.4.0.0, so use the companion `-s d` installs. Current Dingo
releases answer `cardano-cli query tip`, `query pool-state` and the governance queries
from it, except on preview: `query pool-state` in 11.9 uses a newer node query that
Dingo v0.103.0 answers on Musashi only, so on preview CNTools reads pools from Koios.
Dingo does not provide a separate operator CLI: its Unix socket implements Ouroboros
node-to-client and is designed for `cardano-cli` and other standard Cardano clients.

Resolution fails instead of falling back to an older node release if GitHub is
unavailable or the newest release has missing, ambiguous, or malformed asset
metadata. The archive is downloaded to a fixed private staging filename,
verified against the resolved digest, and checked for the expected executable
layout and version before installation succeeds.

## Layout and configuration

The default layout below assumes `/opt/cardano/dingo`:

```text
/opt/cardano/dingo/
├── .deployment.json
├── db/                    # blocks, ledger and its UTxO set with checkpoints
├── files/
│   ├── cardano-config.json     # preview, dijkstra and musashi, with the genesis files
│   ├── dingo-release.json
│   └── dingo.yaml
├── logs/
├── priv/
│   └── pool/
│       └── <POOL_NAME>/
│           ├── hot.skey       # online KES signing key
│           ├── vrf.skey       # online VRF signing key
│           ├── op.cert        # operational certificate
│           └── bls.skey       # optional: Leios voting key
├── sockets/
│   └── dingo.socket       # created while Dingo is running
└── scripts/
    ├── adapters/dingo.adapter
    ├── archive/
    ├── cntools.sh          # public launcher
    ├── cntools/            # modular CNTools tree
    ├── lib/
    ├── dingo.env
    ├── dingo.sh
    ├── gLiveView.sh
    └── env
```

Dingo embeds the Cardano configuration, genesis files, and topology for known
networks in its executable. On mainnet and preprod Guild Operators therefore
self-hosts only the Dingo runtime YAML/environment overlay and rolling release
policy; it does not duplicate the embedded Cardano JSON files.
[Preview](#preview-dijkstra) and [Dijkstra and Musashi](#dijkstra-and-musashi) are
different: there the deployment installs the network's genesis files and node
configuration into `files/`, the same ones cardano-node gets, and `cardanoConfig` in
`dingo.yaml` points Dingo at them.

The supplied YAML uses a conservative relay default:

- `storageMode: core`
- `runMode: serve`
- `blockProducer: false`
- `metricsBindAddr: 127.0.0.1`, so Prometheus is reachable only locally
- `healthPort: 0`, which disables the unauthenticated `/healthz` and `/readyz`
  listener that would otherwise bind the public relay address on TCP 12799
- optional Blockfrost, UTxO RPC, Mesh, Bark, pprof, and tracing endpoints off.
  UTxO RPC has to be turned off by name: since v0.95.0 Dingo opens it on
  `127.0.0.1:9090`, the port Prometheus uses. `dingo.sh` turns it off
  for a `dingo.yaml` from before that release too. To use it, set
  `DINGO_UTXORPC_PORT` in `dingo.env`
- a 30-second graceful shutdown window

`dingo.sh` owns the effective runtime role. It resets inherited Dingo forging
variables, inspects the configured pool folder, and exports Dingo's official
`CARDANO_BLOCK_PRODUCER` and `CARDANO_SHELLEY_*` variables only when the
complete operational credential set is present. It also clears Dingo's KES
agent settings, because Dingo refuses to start with both a KES key file and a
KES agent. Environment variables have higher priority than the YAML relay
default, matching Dingo's upstream configuration precedence.

### Preview and the Dijkstra era {: #preview-dijkstra}

Preview forks to the Dijkstra era on 2026-12-28 at 00:00 UTC. The configuration
inside Dingo, up to v0.103.2, has no Dijkstra genesis. A node without it still
crosses the fork, but works with wrong protocol parameters, and its rewards, treasury
and stake differ from the network's two epochs later.

A new deployment is ready for the fork. On an existing one, update the kept
`dingo.yaml` before the fork and restart Dingo:

```bash
/opt/cardano/dingo/scripts/guild-deploy.sh -s u
```

This adds the `cardanoConfig` line and archives the old file in `scripts/archive`; your
own settings stay. A refresh without `-s u` leaves the file alone and warns, and
gLiveView shows the same on its Notices page. The database stays valid. If the node
crossed the fork without the genesis, adding it afterwards doesn't repair the
database: stop the node, delete the contents of `db/`, and
[bootstrap](#bootstrap-and-service) again.

Dingo up to v0.103.1 also stops at the first block that carries a Leios certificate,
with `leios vote manager is unavailable` in its log. v0.103.2 has the fix: refresh
with `-s d` and restart Dingo. The node continues from the block where it stopped,
with the same database.

Dingo's database keeps the hash of every genesis file and only opens with the same
files. Preview's Dijkstra genesis was corrected on 2026-12-26, two days before the
fork. If a refresh warns that preview has new genesis files, the database was made
with the old one: stop the node, delete the contents of `db/`, refresh with `-s f`
and [bootstrap](#bootstrap-and-service) again. `-s f` also replaces `dingo.yaml` and
archives the old one.

Preprod and mainnet have no fork date yet, so they stay on the configuration
inside Dingo until their Dijkstra genesis is final.

### Dijkstra and Musashi

`-n dijkstra` and `-n musashi` deploy the two
[pre-release testnets](cnode.md#dijkstra-and-musashi-testnets):

```bash
bash <(curl -sSfL https://raw.githubusercontent.com/cardano-community/guild-operators/alpha/scripts/cnode-helper-scripts/guild-deploy.sh) \
  -b alpha -i dingo -n musashi -t dingo_musashi -s pd
```

These networks are restarted now and then with new genesis files, and a Dingo
release still has the old ones inside. After such a restart a refresh warns and keeps
the old files, because the database belongs to the old network. To move to the new
one, stop the node, delete the contents of `db/` and refresh with `-s f`.

There are no Mithril snapshots for these networks. Dingo syncs from genesis when
it starts: about 20 minutes on Dijkstra, and most of a day on Musashi, which also
needs the most room (see [Bootstrap and service](#bootstrap-and-service)).

### Leios voting

In the Dijkstra era a producer can vote in Leios. When the pool folder holds
`bls.skey`, `dingo.sh` hands it to Dingo as the voting key. The file must belong to
the service user, without group or other permissions. The key counts once its
public part is registered with the pool.

## Relay and block-producer modes

Role selection follows the established cnode behavior. Pool settings live in
the common `scripts/env`, the same file CNTools and the other Guild scripts
read, so they all see the same pool folder. The pool folder is
`${POOL_FOLDER}/${POOL_NAME}`. Edit the User Variables section of
`scripts/env` and set `POOL_NAME` to the pool subfolder below
`$NODE_HOME/priv/pool`. To keep the online keys elsewhere, also set
`POOL_FOLDER` to the folder that holds the pool subfolder:

```bash
POOL_NAME="my-pool"
# Keys outside $NODE_HOME/priv/pool, here in /secure/online-keys/my-pool:
# POOL_FOLDER="/secure/online-keys"
```

`dingo.sh` loads these values the same way `cnode.sh` does, so a value
exported by the calling shell or container is honored unless `scripts/env`
sets one.

The expected filenames deliberately match the Guild cnode convention:

| File | Purpose |
| --- | --- |
| `hot.skey` | KES signing key |
| `vrf.skey` | VRF signing key |
| `op.cert` | Operational certificate |

- If none of these files is present, `dingo.sh run` starts a relay.
- If all three are present and readable, it starts a block producer.
- A partial set is treated as an operator error and startup stops with the
  missing paths instead of silently falling back to a relay.
- On mainnet, any of these files stops startup, because the profile runs
  Dingo there only as a relay.

Dingo loads the standard `cardano-cli` text-envelope formats, so an existing
testnet pool's operational hot keys do not need conversion. Copy only the
three online files to the node. Keep the cold signing key and operational
certificate counter offline. The KES and VRF signing files must be owned by
the service user and have no group or other permissions; for example:

```bash
chmod 700 /opt/cardano/dingo/priv/pool/my-pool
chmod 600 /opt/cardano/dingo/priv/pool/my-pool/{hot.skey,vrf.skey}
chmod 644 /opt/cardano/dingo/priv/pool/my-pool/op.cert
```

At startup Dingo itself validates the credential formats, operational
certificate signature and counter, KES period, and the pool registration's
VRF key against ledger state. Guild does not duplicate those protocol checks.
The pool must already be registered and delegated on the selected testnet to
have a chance of being elected as slot leader. Keep cold signing keys and the
operational-certificate counter in a reviewed offline workflow; Dingo support
does not change that security model.

To rotate the KES key or operational certificate of a running producer,
replace `hot.skey` and `op.cert` in place and run:

```bash
/opt/cardano/dingo/scripts/dingo.sh reload
```

Dingo re-reads the credential files and switches to them only if the new set
validates; otherwise it keeps forging with the current set and logs why. The
command refuses to signal a service that was started as a relay, because a
relay exits on that signal. Use `restart` to change between relay and producer
mode. CNTools **Pool → KES Rotate** offers this reload after it installs a new
set.

`dingo.sh bootstrap` always forces relay mode and does not require hot keys.
This permits state import before the operational credentials are copied. The
generated systemd unit remains role-neutral: every service start repeats the
same complete-key-set detection, so adding or removing the set changes the
runtime role without regenerating the unit.

### Mithril signer

Dingo can sign Mithril certificates itself, without the separate Mithril signer
and its relay. On a preprod or preview producer, uncomment this in `dingo.env` and
restart:

```bash
DINGO_MITHRIL_SIGNER_ENABLED="true"
```

`dingo.sh` then passes it the producer's KES key and operational certificate. It
also needs the pool's `cold.vkey`, the public cold key, in the pool folder. Dingo
makes its own signing key at the first start, `mithril-signer.key` and
`mithril-signer.key.snark` in the pool folder. Back both up: without them the pool
signs nothing until a new key is registered, which takes two epochs. Run one signer
per pool only, so turn off `mithril-signer.service` first when the pool has one.

A relay never signs, whatever `dingo.env` says. The System page of gLiveView
shows how many signatures Dingo has sent, and its errors if there are any.

### Hidden producers

For a hidden producer architecture, configure a Dingo topology containing only
the operator's relays and restrict the producer's node-to-node port at the
firewall. Dingo disables peer sharing by default for block producers, but the
Guild profile cannot infer the operator's relay addresses. Set
`CARDANO_TOPOLOGY` in `dingo.env` when supplying a custom topology.

gLiveView shows on the Peers page what every peer in the topology's `localRoots`
does, and raises a notice when one has not been connected for five minutes, or
when no relay fetches the producer's blocks. See
[Dingo in the gLiveView guide](../Scripts/gliveview.md#dingo).

## Bootstrap and service

Dingo contains its own Mithril client. Bootstrap the database before starting
the service:

```bash
/opt/cardano/dingo/scripts/dingo.sh bootstrap
/opt/cardano/dingo/scripts/dingo.sh -d
/opt/cardano/dingo/scripts/dingo.sh start
```

The bootstrap refuses a `db/` folder below any folder that other users can write to,
that belongs to another user, or that is a symbolic link. `guild-deploy.sh` takes
such write access away inside the deployment, and makes missing folders above it
without it. It only warns about a folder above it that was already there.

After `guild-deploy.sh` completes, it suggests bootstrap only while the Dingo
database is empty and suggests `-d` only while the systemd unit is absent. A
binary or script refresh of an existing deployment therefore prints neither
next step.

`-d` installs and enables the systemd unit but intentionally does not start it.
The other lifecycle commands are `start`, `status`, `stop`, `restart`,
`reload` (producers only, see above), `logs`, and `remove`. `remove` deletes
only the unit; it leaves the database and config
intact. The launcher can recover the service identity from `.deployment.json`,
so `status` and `remove` still work if the Dingo binary or configuration files
have already been removed. The manifest and launcher location are authoritative:
if `dingo.env` declares a conflicting implementation, network, service, or
deployment root, run/bootstrap/install commands stop and require a corrected
deployment instead of managing the wrong target.

Bootstrap downloads the snapshot into `db/.mithril-cache` and removes it after
the import, so the snapshot and the database briefly need space on the same
filesystem together. Extraction stops when free space falls below the larger
of 1 GiB or 10% of the filesystem, and the whole download must finish within
24 hours. Upstream measured these on 8 cores with 32 GiB of memory:

| Network | Start | Peak memory | Database | Ready after |
| --- | --- | ---: | ---: | ---: |
| `preview` | Mithril | 4.9 GiB | 21 GiB | 16 minutes |
| `preprod` | Mithril | 6.1 GiB | 27 GiB | 43 minutes |
| `mainnet` | Mithril | 13.4 GiB | 236 GiB | 1 hour 28 minutes |
| `dijkstra` | Genesis | 1.2 GiB | 0.4 GiB | 21 minutes |
| `musashi` | Genesis | 16.4 GiB | 75 GiB | 17 hours |

They are from Dingo v0.95.0, and v0.92.0 for Musashi, whose chain has restarted
since. The databases grow, and the UTxO set is copied to a checkpoint every
epoch, with the last two kept, so plan for well over these sizes. When there is no
room for a checkpoint Dingo skips it, and gLiveView shows `Ckpt skips`.

Dingo sets itself no memory limit. On a small host, `GOMEMLIMIT` in `dingo.env`,
for example `GOMEMLIMIT="6GiB"`, makes it collect garbage earlier instead of
growing.

Dingo v0.99.0 and v0.100.0 had wrong genesis files for `preview` inside, and
v0.100.1 corrected them. A preview node that ran one of the two may have to
bootstrap again with an empty `db/`.

If a bootstrap is interrupted, run `dingo.sh bootstrap` again. It resumes the
same snapshot. Until it completes, the service refuses to start and logs
`incomplete sync detected`. If Mithril no longer serves that snapshot, delete
the contents of `db/` and bootstrap from the start.

## Network exposure

| Endpoint | Default | Binding |
| --- | ---: | --- |
| Ouroboros node-to-node | TCP 3001 | `0.0.0.0` |
| Ouroboros node-to-client | TCP 3002 | `127.0.0.1` |
| Ouroboros node-to-client | Unix socket | `$NODE_HOME/sockets/dingo.socket` |
| Prometheus | TCP 12798 | `127.0.0.1` (`metricsBindAddr`) |
| UTxO RPC | Disabled | Dingo's own default is `127.0.0.1` on TCP 9090 |
| Health probes | Disabled | Would bind `0.0.0.0` on TCP 12799 if enabled |

To scrape metrics from another host, set `metricsBindAddr` (or
`DINGO_METRICS_BIND_ADDR`) and also set `DINGO_METRICS_AUTH_TOKEN` in
`dingo.env`. Dingo then requires the token as a Bearer token, and gLiveView and
the Docker healthcheck send it automatically. The endpoint remains plain HTTP,
so restrict access with a firewall or an encrypted tunnel. `guild-deploy.sh`
warns when the deployed configuration exposes either listener. On a producer the
metrics include the slot of the pool's next block, which is one more reason to
keep them private.

## Monitoring and helper compatibility

The common `env`, libraries, Dingo adapter, `gLiveView.sh`, and CNTools 14
interface skeleton are deployed.
Run the dashboard after the relay starts:

```bash
/opt/cardano/dingo/scripts/gLiveView.sh
```

The adapter reads Dingo's native Prometheus endpoint, using the relay port,
metrics address, and metrics port from the deployed `dingo.yaml`, and accepts
the `network="<network>"` label that Dingo adds to its metric samples. Common
chain, epoch, density, mempool, connection, propagation, process, and runtime
measurements are mapped into the shared gLiveView pages. The full rail shows
Dingo's logo under the title on terminals 110 columns and wider.

Dingo's native tip-gap measurement is normalized into the chain figures
alongside the local block and slot. The Peers panel shows Dingo's outbound
peer sets and connection counts, and the System page lists Go runtime,
database size, cache efficiency, mempool fill, inbound peer budgets and block
adoption in the `Dingo metrics` panel. Internal error counters are shown only
when nonzero. An alert line appears for conditions that need
operator action, such as a halted or stuck ledger, the operator's own pool
equivocating, or invalid forging keys. Metrics absent from the current scrape
are omitted instead of displayed as zero.

gLiveView can also follow `dingo.sh bootstrap`: while it runs, a sync line
shows the Mithril phase, its progress, and the download or copy rate.

Press `n` to open the Node & network page. Dingo's Go runtime version, epoch
length, and Shelley start time appear there with the node, network, service,
deployment-path, and metrics-endpoint metadata rather than on the live pages.
See the [Dingo section of the gLiveView guide](../Scripts/gliveview.md#dingo)
for every figure.

When Dingo reports forging enabled, gLiveView shows the `BLOCK PRODUCER`
badge and the block-production figures Dingo exports: current and remaining
KES periods, calculated KES expiry, credential validity, scheduled and won
leader slots, forged and adopted outcomes, lost leader slots, slot battles won and
lost, and the operational-certificate counters on disk and on chain. Dingo works
out the leader schedule itself and reports the next slot, which gLiveView counts
down to. It keeps no block log, so the Production page lists that slot only. The
Peers page lists Dingo's connections with their round trips, and peer analysis
adds their locations. Dingo logs no per-peer state and its deployment names no static
peers, so the Conn and Score columns and the Static filter are not
available.

CNTools 14 runs on Dingo through the stable `scripts/cntools.sh` launcher. Its
default local mode uses the `${NODE_HOME}/bin/cardano-cli` and
`$NODE_HOME/sockets/dingo.socket` that the Dingo adapter exposes; use
`cntools.sh -l` for Koios-backed online actions or `cntools.sh -o` for offline
key and signing workflows. To use a reviewed custom CLI instead, uncomment
`CCLI` in `scripts/env`; an explicit value is never replaced by the adapter.
cnode-only integrations such as CNCLI block logs, Catalyst's pinned cnode
companion policy, and leader-log tooling are not implied by installing CNTools.
The node-independent tools CNTools uses come from Guild Deploy: `-s w` installs
the hardware-wallet CLI and `-s x` installs Cardano Signer. See the
[CNTools guide](../Scripts/cntools.md) for available actions and requirements.

Ogmios, db-sync, and standalone Mithril helper scripts remain outside this
experimental profile. Dingo contains its own Mithril bootstrap client, used
through `dingo.sh bootstrap`, and its own [Mithril signer](#mithril-signer), rather
than the cnode Mithril wrappers.

If gLiveView cannot connect, verify the process and endpoint independently:

```bash
/opt/cardano/dingo/scripts/dingo.sh status
curl --fail http://127.0.0.1:12798/metrics
```

If you set `DINGO_METRICS_AUTH_TOKEN`, add
`-H "Authorization: Bearer <token>"` to the `curl` check.

## Upstream release contract and sources

- [Release and binary assets](https://github.com/blinklabs-io/dingo/releases)
- [Upstream README and testnet warning](https://github.com/blinklabs-io/dingo/blob/main/README.md)
- [Upstream Dockerfile and cardano-cli pin](https://github.com/blinklabs-io/dingo/blob/main/Dockerfile)
- [Complete upstream YAML example](https://github.com/blinklabs-io/dingo/blob/main/dingo.yaml.example)
- [Block-producer startup validation](https://github.com/blinklabs-io/dingo/blob/main/node_forging.go)
- [Forging and KES metrics](https://github.com/blinklabs-io/dingo/blob/main/ledger/forging/metrics.go)
- [Embedded Cardano configuration](https://github.com/blinklabs-io/dingo/tree/main/config/cardano)
- [Runtime configuration implementation](https://github.com/blinklabs-io/dingo/blob/main/config.go)
- [Release packaging workflow](https://github.com/blinklabs-io/dingo/blob/main/.github/workflows/publish.yml)

The rolling manifest matches Dingo's Linux `amd64` or `arm64` tar archive.
GitHub's digest for that exact release asset is enforced before extraction.
The release workflow packages one executable named `dingo` at the archive
root; the installer rejects an archive with a different layout. The separate
Intersect cardano-cli archive is verified against the explicit checksum in the
Dingo manifest, then its architecture-specific executable is installed as
`cardano-cli` in the deployment's `bin` folder.
