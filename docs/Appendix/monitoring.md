# cnode monitoring bootstrap

> Ensure the [prerequisites](../basics.md#pre-requisites) are in place before
> proceeding.

`setup_mon.sh` is a cnode-only convenience script that installs and configures:

- the latest Prometheus release
- the latest Dashglass release with the Prometheus data source preconfigured
  and a bootstrapped admin user
- a Cardano node dashboard for the local Prometheus scrape target
- systemd units for both services

The `prometheus` and `dashglass` binaries are installed to `/usr/local/bin`.

!!! warning "Legacy bootstrap helper"
    This helper fetches the latest Prometheus and Dashglass releases. It does
    not configure TLS, authentication hardening, or lifecycle management.
    Review the installed versions and secure the services before exposing them
    outside a trusted network. It is not part of the Dingo or Amaru deployment
    profiles.

The default endpoints are:

| Service | Address |
| --- | --- |
| Prometheus | `http://127.0.0.1:9090` |
| Cardano node metrics | `http://127.0.0.1:12798` |
| Dashglass | `http://0.0.0.0:5000` |

Open only the ports that are required for your deployment. In particular,
Dashglass listens on all interfaces by default.

## Download

The cnode deployment profile installs `setup_mon.sh` in the selected node's
`scripts` directory. If you need to download it manually:

```bash
cd "${CNODE_HOME}/scripts"
wget https://raw.githubusercontent.com/cardano-community/guild-operators/master/scripts/cnode-helper-scripts/setup_mon.sh
chmod 750 setup_mon.sh
```

## Configuration

The editable defaults are at the top of `setup_mon.sh`:

```bash
CNODE_IP=127.0.0.1
CNODE_PORT=12798
DASHGLASS_HOST=0.0.0.0
DASHGLASS_PORT=5000
PROJ_PATH=/opt/cardano/monitoring
PROM_HOST=127.0.0.1
PROM_PORT=9090
```

The command-line interface can override the deployment directory and Cardano
node metrics endpoint:

```text
Usage: setup_mon.sh [-d directory] [-i IP/hostname] [-p port]

-d directory      Monitoring installation directory
-i IP/hostname    Address exporting cardano-node Prometheus metrics
-p port           Port exporting cardano-node Prometheus metrics
```

Confirm the node metrics address and port in the cnode `config.json`. Current
Guild configs declare it in the root `TraceOptions` backend, for example
`PrometheusSimple suffix 127.0.0.1 12798`. The user running the script needs
`sudo` access because the script installs units in `/etc/systemd/system`.

On a new deployment, the script prompts for a password for the Dashglass
`admin` user. The password must be at least 8 characters and is stored hashed
in `$PROJ_PATH/auth.yaml`; an existing `auth.yaml` is left unchanged on re-runs.
To supply the password non-interactively, set `DASHGLASS_PWD` before running the
script:

```bash
DASHGLASS_PWD='choose-a-strong-password' ./setup_mon.sh \
  -d /opt/cardano/monitoring \
  -i 127.0.0.1 \
  -p 12798
```

Run it from the deployed scripts directory:

```bash
cd "${CNODE_HOME}/scripts"
./setup_mon.sh
```

For a custom location or metrics endpoint:

```bash
./setup_mon.sh \
  -d /opt/cardano/monitoring \
  -i 127.0.0.1 \
  -p 12798
```

On success, the script installs, starts, and enables `prometheus.service` and
`dashglass.service`. The script can be re-run safely to update the binaries:
existing configuration (`prometheus.yml`, `auth.yaml`, service units) and data
folders (`prometheus/data`, `dashboards`) are preserved, and only missing files
are created.

## View dashboards

Open Dashglass using the server address and configured port, which is `5000` by
default. Sign in as `admin` with the password entered during setup (or supplied
via `DASHGLASS_PWD`). The script provisions Prometheus as the data source and
installs `cardano-application-dashboard-v2.yaml` into `$PROJ_PATH/dashboards`.
The dashboard queries the local Prometheus instance scraping the configured
Cardano node metrics endpoint; existing dashboard files are preserved on
re-runs.

Thanks to [Pal Dorogi](https://github.com/ilap) for the original setup
instructions.
