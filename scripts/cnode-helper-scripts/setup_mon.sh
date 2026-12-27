#!/usr/bin/env bash
# shellcheck disable=SC2209,SC2164

######################################################################
#### Environment Variables
######################################################################
CNODE_IP=127.0.0.1
CNODE_PORT=12798
DASHGLASS_HOST=0.0.0.0
DASHGLASS_PORT=5000
PROJ_PATH=/opt/cardano/monitoring
PROM_HOST=127.0.0.1
PROM_PORT=9090

######################################################################
#### Static Variables
######################################################################
ARCHS=("darwin-amd64" "linux-amd64" "linux-armv6" "linux-arm64" "darwin-arm64")
TMP_DIR=$(mktemp -d "/tmp/cnode_monitoring.XXXXXXXX")
PROM_REPO="prometheus/prometheus"
DASHGLASS_REPO="bleemeo/dashglass"
BIN_DIR="/usr/local/bin"
DASHBOARD_NAME="cardano-application-dashboard-v2.yaml"
DASHBOARD_URL="https://raw.githubusercontent.com/cardano-community/guild-operators/master/files/monitoring/$DASHBOARD_NAME"
export CNODE_IP CNODE_PORT PROJ_PATH TMP_DIR
DEBUG="N"

######################################
# Do NOT modify code below           #
######################################

######################################################################
#### Functions
######################################################################
clean_up () {
    echo "Cleaning up..." >&2
    $DBG rm -rf "$TMP_DIR"
    RES=$1
    exit "${RES:=127}"
}

message() {
    echo -e "$*" >&2
    exit 127
}

get_idx () {
    case $OSTYPE in
        "darwin"*)
            if [[ $HOSTTYPE == *"arm64"* || $HOSTTYPE == *"aarch64"* ]]; then
                IDX=4
            else
                IDX=0
            fi
        ;;
        "linux-gnu"*)
            if [[ $HOSTTYPE == *"x86_64"* ]]; then
                IDX=1
            elif [[ $HOSTTYPE == *"arm64"* ]]; then
                IDX=3
            elif [[ $HOSTTYPE == *"armv"* ]]; then
                IDX=2
            elif [[ $HOSTTYPE == *"aarch64"* ]]; then
                IDX=3
            else
                message "The $HOSTTYPE  is not supported"
            fi
        ;;
        *)
            message "The \"$OSTYPE\" OS is not supported"
        ;;
    esac
    echo $IDX
}

latest_tag() {
    local repo="$1" url tag
    url="https://github.com/${repo}/releases/latest"
    if [[ -n "$CURL" ]]; then
        tag=$("$CURL" -fsSLI -o /dev/null -w '%{url_effective}' "$url" | sed 's#.*/tag/##')
    else
        tag=$("$WGET" --no-check-certificate --server-response --spider --max-redirect=0 "$url" 2>&1 | awk '/^[[:space:]]*Location:/{print $2}' | tail -n 1 | sed 's#.*/tag/##')
    fi
    if [[ -z "$tag" || "$tag" == "$url" ]]; then
        return 1
    fi
    printf '%s\n' "$tag"
}

dl() {
    DL_URL="${1}"
    OUTPUT="${TMP_DIR}/$(basename "$DL_URL")"
    shift

    case ${DL} in
        *"wget"*)
            wget --no-check-certificate --output-document="${OUTPUT}" "${DL_URL}";;
        *)
            ( cd "$TMP_DIR" && curl -JOL "$DL_URL" --silent );;
    esac
}

install_bin() {
    local src="$1" name="$2"
    if [[ -w "$BIN_DIR" ]]; then
        install -m 0755 "$src" "$BIN_DIR/$name"
    else
        sudo install -m 0755 "$src" "$BIN_DIR/$name"
    fi
}

usage() {
  cat <<EOF >&2
Usage: $(basename "$0") [-d directory] [-h hostname] [-p port]
Setup monitoring using Prometheus and Dashglass for Cardano Node
-d directory      Directory where you'd like to deploy the configuration and data for prometheus and dashglass
-i IP/hostname    IPv4 address or a FQDN/DNS name where your cardano-node (relay) is running (check for hasPrometheus in config.json; eg: 127.0.0.1 if same machine as cardano-node)
-p port           Port at which your cardano-node is exporting stats (check for hasPrometheus in config.json; eg: 12798)
EOF
  exit 1
}

######################################################################
#### MAIN
######################################################################

if [[ "${DEBUG}" == "Y" ]]; then
  DBG=echo
else
  unset DBG
fi

CURL=$(command -v curl)
WGET=$(command -v wget)

DL=${CURL:-$WGET}

if  [ -z "$DL" ]; then
    message 'You need to have "wget" or "curl" to be installed\nand accessable by PATH environment to continue...\nExiting.'
fi

# if using CNODE_HOME
if [[ -f "$CNODE_HOME/sripts/env" ]]; then
  CNODE_IP=$(jq -r .hasPrometheus[0] "$CONFIG" 2>/dev/null)
  CNODE_PORT=$(jq -r .hasPrometheus[1] "$CONFIG" 2>/dev/null)
  PROJ_PATH="$(cd "$CNODE_HOME/../monitoring 2>/dev/null";pwd)"
fi

while getopts :d:i:p: opt; do
  case ${opt} in
    i)
      CNODE_IP="$OPTARG"
      ;;
    p)
      CNODE_PORT="$OPTARG"
      ;;
    d)
      PROJ_PATH="$OPTARG"
      ;;
    \?)
      usage
      exit
      ;;
  esac
done
shift "$((OPTIND -1))"

if [[ -e "$PROJ_PATH" && ! -d "$PROJ_PATH" ]]; then
    message "The \"$PROJ_PATH\" path exists and is not a directory.\nExiting."
fi

IDX=$(get_idx)

case ${ARCHS[IDX]} in
    linux-amd64|linux-arm64|darwin-arm64)
        DASHGLASS_ASSET="dashglass-${ARCHS[IDX]}"
        ;;
    *)
        message "Dashglass does not provide a binary for ${ARCHS[IDX]}"
        ;;
esac

trap clean_up  SIGHUP SIGINT SIGQUIT SIGTRAP SIGABRT SIGTERM

if [[ ! -f "$PROJ_PATH/auth.yaml" ]]; then
    if [[ -z "${DASHGLASS_PWD:-}" ]]; then
        printf 'Enter a password for the Dashglass admin user: ' >&2
        if ! read -rs DASHGLASS_PWD; then
            echo >&2
            message "DASHGLASS_PWD is not set and no password could be read.\nExiting."
        fi
        echo >&2
    fi
    if [[ ${#DASHGLASS_PWD} -lt 8 ]]; then
        message "DASHGLASS_PWD must be at least 8 characters.\nExiting."
    fi
fi

PROM_TAG=$(latest_tag "$PROM_REPO") || message "Could not determine the latest Prometheus release"
PROM_VER="${PROM_TAG#v}"
DASHGLASS_TAG=$(latest_tag "$DASHGLASS_REPO") || message "Could not determine the latest Dashglass release"

PROM_URL="https://github.com/${PROM_REPO}/releases/download/v$PROM_VER/prometheus-$PROM_VER.${ARCHS[IDX]}.tar.gz"
DASHGLASS_URL="https://github.com/${DASHGLASS_REPO}/releases/download/${DASHGLASS_TAG}/${DASHGLASS_ASSET}"

PROM_DIR="$PROJ_PATH/prometheus"
DASH_DIR="$PROJ_PATH/dashboards"
SYSD_DIR="$PROJ_PATH/systemd"

echo ""
echo -e "Downloading prometheus v$PROM_VER..." >&2
$DBG dl "$PROM_URL"

echo -e "Downloading dashglass $DASHGLASS_TAG..." >&2
$DBG dl "$DASHGLASS_URL"

if [[ ! -f "$DASH_DIR/$DASHBOARD_NAME" ]]; then
    echo -e "Downloading Cardano node dashboard..." >&2
    $DBG dl "$DASHBOARD_URL"
fi

echo ""

mkdir -p "$PROJ_PATH" 2>/dev/null
rc=$?
if [[ "$rc" != 0 ]]; then
  echo "NOTE: Could not create directory as $(whoami), attempting sudo .."
  sudo mkdir -p "$PROJ_PATH" || message "WARN:Could not create folder $PROJ_PATH , please ensure that you have access to create it"
  sudo chown "$(whoami)":"$(id -g)" "$PROJ_PATH"
  chmod 750 "$PROJ_PATH"
  echo "NOTE: No worries, sudo worked !! Moving on .."
fi
mkdir -p "$PROM_DIR" "$PROM_DIR/data" "$DASH_DIR" "$SYSD_DIR"

echo -e "Installing binaries to $BIN_DIR..." >&2
tar zxC "$TMP_DIR" -f "$TMP_DIR"/prometheus-*.tar.gz --strip-components 1
install_bin "$TMP_DIR/prometheus" "prometheus"
install_bin "$TMP_DIR/$DASHGLASS_ASSET" "dashglass"

if [[ ! -f "$PROJ_PATH/auth.yaml" ]]; then
    echo -e "Creating Dashglass admin user..." >&2
    if ! printf '%s\n' "$DASHGLASS_PWD" | "$BIN_DIR/dashglass" user -auth-file "$PROJ_PATH/auth.yaml" add admin admin; then
        message "Failed to create Dashglass admin user."
    fi
else
    echo -e "Keeping existing Dashglass auth config: $PROJ_PATH/auth.yaml" >&2
fi
unset DASHGLASS_PWD

if [[ ! -f "$DASH_DIR/$DASHBOARD_NAME" ]]; then
    mv "$TMP_DIR/$DASHBOARD_NAME" "$DASH_DIR/$DASHBOARD_NAME"
    if [[ ! -f "$DASH_DIR/$DASHBOARD_NAME" ]]; then
        message "Could not install dashboard from $DASHBOARD_URL"
    fi
else
    echo -e "Keeping existing dashboard: $DASH_DIR/$DASHBOARD_NAME" >&2
fi

echo -e "Configuring components" >&2

for dir in consoles console_libraries; do
    if [[ ! -e "$PROM_DIR/$dir" ]]; then
        mv "$TMP_DIR/$dir" "$PROM_DIR/"
    fi
done

if [[ ! -f "$PROM_DIR/prometheus.yml" ]]; then
    mv "$TMP_DIR/prometheus.yml" "$PROM_DIR/prometheus.yml"

    HOSTNAME=$(hostname)

    sed -e "s#\(^scrape_configs:.*\)#\1\n\
  - job_name: '${HOSTNAME}_cardano_node'\n\
    static_configs:\n\
    - targets: ['$CNODE_IP:$CNODE_PORT']#g" -e "s#localhost:9090#$PROM_HOST:$PROM_PORT#g" "$PROM_DIR"/prometheus.yml -i
else
    echo -e "Keeping existing Prometheus config: $PROM_DIR/prometheus.yml" >&2
fi

if [[ ! -f "$SYSD_DIR/prometheus.service" ]]; then
cat > "$SYSD_DIR"/prometheus.service <<EOF
[Unit]
Description=Prometheus Server
Documentation=https://prometheus.io/docs/introduction/overview/
After=network-online.target

[Service]
User=$(whoami)
Group=$(id -gn)
Restart=on-failure
ExecStart=$BIN_DIR/prometheus \
  --config.file=$PROM_DIR/prometheus.yml \
  --storage.tsdb.path=$PROM_DIR/data --web.listen-address=$PROM_HOST:$PROM_PORT
WorkingDirectory=$PROM_DIR
LimitNOFILE=10000

[Install]
WantedBy=multi-user.target
EOF
fi

if [[ ! -f "$SYSD_DIR/dashglass.service" ]]; then
cat > "$SYSD_DIR"/dashglass.service <<EOF
[Unit]
Description=Dashglass Prometheus dashboards
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$(whoami)
Group=$(id -gn)
WorkingDirectory=$PROJ_PATH
ExecStart=$BIN_DIR/dashglass -disable-grafana-com -listen $DASHGLASS_HOST:$DASHGLASS_PORT -prometheus-url http://$PROM_HOST:$PROM_PORT -dashboards-dir $DASH_DIR
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
fi

echo "Creating service files as root.."
sudo cp -n "$SYSD_DIR"/*.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable prometheus dashglass
sudo systemctl restart prometheus dashglass

echo -e "
=====================================================
Installation is completed
=====================================================

- Prometheus (default): http://$PROM_HOST:$PROM_PORT/metrics
    Node metrics:       http://$CNODE_IP:$CNODE_PORT
- Dashglass (default):  http://$DASHGLASS_HOST:$DASHGLASS_PORT
    Admin user:         admin (password set during setup)

Enjoy...
" >&2

clean_up 0
