#!/usr/bin/env bash
# Source-only Dingo deployment profile for the common guild-deploy dispatcher.
# shellcheck disable=SC2034,SC2154

DINGO_DEPLOY_OPENSSL_ERROR=""
DINGO_DEPLOY_OPENSSL_BIN=""
# The genesis files of a network where dingo_deploy_uses_network_files is true.
DINGO_DEPLOY_GENESIS_FILES=(
  byron-genesis.json shelley-genesis.json alonzo-genesis.json
  conway-genesis.json dijkstra-genesis.json
)

dingo_deploy_info() {
  if declare -F log_info >/dev/null 2>&1; then log_info "$1"; else printf 'INFO: %s\n' "$1"; fi
}

dingo_deploy_warn() {
  if declare -F log_warn >/dev/null 2>&1; then log_warn "$1"; else printf 'WARN: %s\n' "$1" >&2; fi
}

dingo_deploy_progress() {
  if declare -F log_progress >/dev/null 2>&1; then log_progress "$1" "${2:-}"; else printf '  .. %s%s\n' "$1" "$([[ -n "${2:-}" ]] && printf ' (%s)' "$2")"; fi
}

dingo_deploy_ok() {
  if declare -F log_ok >/dev/null 2>&1; then log_ok "$1" "${2:-}"; else printf '  OK %s%s\n' "$1" "$([[ -n "${2:-}" ]] && printf ' (%s)' "$2")"; fi
}

dingo_deploy_fail() {
  if declare -F err_exit >/dev/null 2>&1; then
    err_exit "$1"
  else
    printf 'ERROR: %s\n' "$1" >&2
  fi
  return 1
}

dingo_deploy_privileged() {
  if [[ -n "${sudo:-}" ]]; then
    ${sudo} "$@"
  elif [[ "${SUDO:-Y}" == "Y" ]]; then
    sudo "$@"
  else
    "$@"
  fi
}

dingo_deploy_is_prerelease_network() {
  [[ "${NETWORK:-}" =~ ^(dijkstra|musashi)$ ]]
}

# True when Dingo runs on Guild's genesis files instead of on the copy inside its
# binary: on the networks whose config names a Dijkstra genesis, which that copy
# lacks and the node needs from the hard fork on. A Dingo database only opens with
# the Dijkstra genesis it first saw, so a network gets one here once it is final.
dingo_deploy_uses_network_files() {
  local config
  config="$(dispatcher_source_path "files/configs/cnode/${NETWORK}/config.json")" || return 1
  jq -e '[.. | objects | .DijkstraGenesisFile? | strings] | length > 0' "${config}" >/dev/null 2>&1
}

# What such a network needs besides its genesis files: the checkpoints its config
# names, and the keys Dingo's Mithril bootstrap verifies with. Dingo looks for both
# beside the node configuration. Dijkstra and Musashi have neither.
dingo_deploy_network_extras() {
  local config
  config="$(dispatcher_source_path "files/configs/cnode/${NETWORK}/config.json")" || return 1
  ! jq -e '[.. | objects | .CheckpointsFile? | strings] | length > 0' "${config}" >/dev/null 2>&1 ||
    printf '%s\n' "files/configs/cnode/${NETWORK}/checkpoints.json"
  dingo_deploy_is_prerelease_network || printf '%s\n' \
    "files/configs/dingo/${NETWORK}/genesis.vkey" \
    "files/configs/dingo/${NETWORK}/ancillary.vkey"
}

dingo_deploy_validate_context() {
  [[ "${NODE_IMPLEMENTATION:-}" == "dingo" ]] || {
    dingo_deploy_fail "Dingo profile was selected with NODE_IMPLEMENTATION='${NODE_IMPLEMENTATION:-unset}'"
    return 1
  }
  case "${NETWORK:-}" in
    mainnet|preprod|preview|dijkstra|musashi) ;;
    *)
      dingo_deploy_fail "Experimental Dingo deployment supports only mainnet, preprod, preview, dijkstra or musashi (got '${NETWORK:-unset}')"
      return 1
      ;;
  esac
  [[ "${NODE_HOME:-}" =~ ^/[A-Za-z0-9._/+@:-]+$ ]] || {
    dingo_deploy_fail "NODE_HOME must be an absolute path containing only deployment-safe characters"
    return 1
  }
  [[ "${NODE_SERVICE:-}" =~ ^[A-Za-z0-9_.@-]+$ ]] || {
    dingo_deploy_fail "Invalid NODE_SERVICE '${NODE_SERVICE:-unset}'"
    return 1
  }
  [[ "${HOME:-}" =~ ^/[A-Za-z0-9._/+@:-]+$ ]] || {
    dingo_deploy_fail "HOME must be an absolute path containing only deployment-safe characters"
    return 1
  }
  local configured_port="${NODE_PORT:-3001}"
  if [[ ! "${configured_port}" =~ ^[0-9]+$ ]] ||
     (( 10#${configured_port} < 1 || 10#${configured_port} > 65535 )); then
    dingo_deploy_fail "NODE_PORT must be an integer from 1 to 65535"
    return 1
  fi
  NODE_PORT="$((10#${configured_port}))"
  [[ "$(uname -s)" == "Linux" ]] || {
    dingo_deploy_fail "The Dingo deployment profile currently supports Linux only"
    return 1
  }
}

dingo_deploy_parse_flags() {
  DINGO_DEPLOY_INSTALL_DEPS="N"
  DINGO_DEPLOY_INSTALL_BINARY="N"
  DINGO_DEPLOY_INSTALL_HWCLI="N"
  DINGO_DEPLOY_INSTALL_SIGNER="N"
  DINGO_DEPLOY_FORCE_CONFIG="N"
  DINGO_DEPLOY_UPDATE_CONFIG="N"
  DINGO_DEPLOY_FORCE_SCRIPTS="N"

  local unsupported="${S_ARGS:-}"
  unsupported="${unsupported//[pdfsuwx]/}"
  [[ -z "${unsupported}" ]] || {
    dingo_deploy_fail "Unsupported Dingo -s flag(s): '${unsupported}'. Allowed: p,d,f,s,u,w,x; cnode-only b,l,m,c,o,r are rejected."
    return 1
  }

  [[ "${S_ARGS:-}" == *p* ]] && DINGO_DEPLOY_INSTALL_DEPS="Y"
  [[ "${S_ARGS:-}" == *d* ]] && DINGO_DEPLOY_INSTALL_BINARY="Y"
  if [[ "${S_ARGS:-}" == *w* ]]; then
    DINGO_DEPLOY_INSTALL_DEPS="Y"
    DINGO_DEPLOY_INSTALL_HWCLI="Y"
  fi
  [[ "${S_ARGS:-}" == *x* ]] && DINGO_DEPLOY_INSTALL_SIGNER="Y"
  [[ "${S_ARGS:-}" == *f* ]] && DINGO_DEPLOY_FORCE_CONFIG="Y"
  [[ "${S_ARGS:-}" == *u* ]] && DINGO_DEPLOY_UPDATE_CONFIG="Y"
  [[ "${S_ARGS:-}" == *s* ]] && DINGO_DEPLOY_FORCE_SCRIPTS="Y"
  return 0
}

dingo_deploy_validate_openssl3() {
  local candidate=""
  local openssl_path=""
  local openssl_version=""
  local openssl_major=""
  local observed=""

  DINGO_DEPLOY_OPENSSL_ERROR=""
  DINGO_DEPLOY_OPENSSL_BIN=""
  for candidate in openssl openssl3; do
    openssl_path="$(type -P "${candidate}" 2>/dev/null || true)"
    [[ "${openssl_path}" = /* && -x "${openssl_path}" &&
       ! -d "${openssl_path}" ]] || continue
    if ! openssl_version="$(LC_ALL=C "${openssl_path}" version 2>/dev/null)"; then
      [[ -z "${observed}" ]] || observed+="; "
      observed+="'${openssl_path}' could not report its version"
      continue
    fi
    if [[ "${openssl_version}" =~ ^OpenSSL[[:space:]]+([0-9]+)\. ]]; then
      openssl_major="${BASH_REMATCH[1]}"
      if (( openssl_major >= 3 )); then
        DINGO_DEPLOY_OPENSSL_BIN="${openssl_path}"
        return 0
      fi
    fi
    [[ -z "${observed}" ]] || observed+="; "
    observed+="'${openssl_path}' reported '${openssl_version:-no version}'"
  done

  if [[ -n "${observed}" ]]; then
    DINGO_DEPLOY_OPENSSL_ERROR="OpenSSL 3 or newer is required for CNTools transaction witness validation. Checked ${observed}. Install OpenSSL 3 so either 'openssl' or 'openssl3' resolves to it, then rerun guild-deploy.sh. On Rocky/RHEL 8, enable EPEL and install its 'openssl3' package."
  else
    DINGO_DEPLOY_OPENSSL_ERROR="OpenSSL 3 or newer is required for CNTools transaction witness validation. Neither 'openssl' nor 'openssl3' was found on PATH. Install OpenSSL 3 under either name, then rerun guild-deploy.sh. On Rocky/RHEL 8, enable EPEL and install its 'openssl3' package."
  fi
  return 1
}

dingo_deploy_install_dependencies() {
  local -a hardware_packages

  dingo_deploy_progress "Installing Dingo runtime prerequisites"
  if command -v apt-get >/dev/null 2>&1; then
    hardware_packages=()
    [[ "${DINGO_DEPLOY_INSTALL_HWCLI:-N}" == "Y" ]] &&
      hardware_packages=(libusb-1.0-0-dev libudev-dev udev)
    dispatcher_run_package_command "Dingo package metadata update" \
      dingo_deploy_privileged apt-get \
      -o Dpkg::Use-Pty=0 -o APT::Color=0 update || return 1
    dispatcher_run_package_command "Dingo prerequisite package installation" \
      dingo_deploy_privileged env DEBIAN_FRONTEND=noninteractive apt-get \
      -o Dpkg::Use-Pty=0 -o APT::Color=0 install -y \
      bc bsdmainutils ca-certificates coreutils curl diffutils e2fsprogs findutils \
      gawk git gnupg grep gzip iproute2 jq less ncurses-bin openssl procps sed sqlite3 tar \
      unzip xxd "${hardware_packages[@]}" || return 1
  elif command -v dnf >/dev/null 2>&1; then
    hardware_packages=()
    [[ "${DINGO_DEPLOY_INSTALL_HWCLI:-N}" == "Y" ]] &&
      hardware_packages=(libusbx udev)
    dispatcher_run_package_command "Dingo prerequisite package installation" \
      dingo_deploy_privileged dnf install -y \
      bc ca-certificates coreutils curl diffutils e2fsprogs findutils gawk git gnupg2 \
      grep gzip iproute jq less ncurses openssl procps-ng sed sqlite tar unzip util-linux \
      vim-common "${hardware_packages[@]}" || return 1
  elif command -v yum >/dev/null 2>&1; then
    hardware_packages=()
    [[ "${DINGO_DEPLOY_INSTALL_HWCLI:-N}" == "Y" ]] &&
      hardware_packages=(libusbx udev)
    dispatcher_run_package_command "Dingo prerequisite package installation" \
      dingo_deploy_privileged yum install -y \
      bc ca-certificates coreutils curl diffutils e2fsprogs findutils gawk git gnupg2 \
      grep gzip iproute jq less ncurses openssl procps-ng sed sqlite tar unzip util-linux \
      vim-common "${hardware_packages[@]}" || return 1
  else
    dingo_deploy_fail "Unsupported package manager; install bc, chattr, column, coreutils, curl, findutils, gawk, git, gpg, grep, gzip, iproute, jq, less, ncurses, OpenSSL 3 or newer, procps, sed, sqlite3, tar, unzip, and xxd"
    return 1
  fi
  dingo_deploy_ok "Dingo runtime prerequisites"
}

dingo_deploy_require_commands() {
  local command_name
  for command_name in awk cmp cp curl find git grep head install jq mktemp mv sed sha256sum tar xxd; do
    command -v "${command_name}" >/dev/null 2>&1 || {
      dingo_deploy_fail "Required command '${command_name}' is missing; re-run with -s p"
      return 1
    }
  done
  dingo_deploy_validate_openssl3 || {
    dingo_deploy_fail "${DINGO_DEPLOY_OPENSSL_ERROR}"
    return 1
  }
  [[ "${DINGO_DEPLOY_OPENSSL_BIN##*/}" != "openssl3" ]] ||
    dingo_deploy_info \
      "Using OpenSSL 3 compatibility executable: ${DINGO_DEPLOY_OPENSSL_BIN}"
}

dingo_deploy_fetch() {
  declare -F dispatcher_source_copy >/dev/null 2>&1 || {
    dingo_deploy_fail "Guild source snapshot helper is unavailable"
    return 1
  }
  dispatcher_source_copy "$1" "$2"
}

dingo_deploy_preflight_snapshot() {
  local release_path=""
  local dingo_config=""
  local dingo_environment=""
  local -a shell_payloads source_payloads

  shell_payloads=(
    scripts/dingo-helper-scripts/dingo.sh
    scripts/common-helper-scripts/lib/deployment.library
    scripts/common-helper-scripts/lib/env.library
    scripts/common-helper-scripts/lib/node-api.library
    scripts/common-helper-scripts/lib/systemd.library
    scripts/dingo-helper-scripts/dingo.adapter
    scripts/common-helper-scripts/env
    scripts/common-helper-scripts/gLiveView.sh
    "files/configs/dingo/${NETWORK}/dingo.env"
  )
  source_payloads=(
    "files/configs/dingo/${NETWORK}/dingo.yaml"
  )

  GUILD_DEPLOY_PREFLIGHT_BASH_BIN="${DINGO_DEPLOY_BASH_BIN:-bash}" \
    dispatcher_preflight_shell_payloads "${shell_payloads[@]}" || return 1
  dispatcher_preflight_json_payloads \
    files/node-implementations/dingo/release.json \
    "files/configs/cnode/${NETWORK}/config.json" || return 1
  if dingo_deploy_uses_network_files; then
    mapfile -t -O "${#source_payloads[@]}" source_payloads < <(dingo_deploy_network_extras)
    dispatcher_preflight_json_payloads \
      "${DINGO_DEPLOY_GENESIS_FILES[@]/#/files/configs/cnode/${NETWORK}/}" || return 1
  fi
  dispatcher_preflight_source_payloads "${source_payloads[@]}" || return 1
  if ! declare -F dispatcher_preflight_cntools_tree >/dev/null 2>&1 ||
     ! GUILD_DEPLOY_PREFLIGHT_BASH_BIN="${DINGO_DEPLOY_BASH_BIN:-bash}" \
       dispatcher_preflight_cntools_tree; then
    dingo_deploy_fail "CNTools tree preflight failed"
    return 1
  fi
  if ! declare -F dispatcher_preflight_cntools_launcher >/dev/null 2>&1 ||
     ! GUILD_DEPLOY_PREFLIGHT_BASH_BIN="${DINGO_DEPLOY_BASH_BIN:-bash}" \
       dispatcher_preflight_cntools_launcher; then
    dingo_deploy_fail "CNTools launcher preflight failed"
    return 1
  fi
  dingo_config="$(dispatcher_source_path "${source_payloads[0]}")" || return 1
  grep -Fq "network: \"${NETWORK}\"" "${dingo_config}" || {
    dingo_deploy_fail "Dingo configuration failed network validation during preflight"
    return 1
  }
  dingo_environment="$(
    dispatcher_source_path "files/configs/dingo/${NETWORK}/dingo.env"
  )" || return 1
  grep -Fq "CARDANO_NETWORK=\"${NETWORK}\"" "${dingo_environment}" || {
    dingo_deploy_fail "Dingo environment failed network validation during preflight"
    return 1
  }
  release_path="$(mktemp "${TMPDIR:-/tmp}/dingo-release.XXXXXX")" || return 1
  if ! dispatcher_render_release_metadata dingo "${release_path}" ||
     ! dingo_deploy_validate_release_metadata "${release_path}"; then
    rm -f -- "${release_path}"
    dingo_deploy_fail "Dingo release metadata failed preflight validation"
    return 1
  fi
  rm -f -- "${release_path}"
}

dingo_deploy_prepare_layout() {
  dingo_deploy_progress "Creating Dingo node layout" "${NODE_HOME}"
  # A parent folder made here is as safe as Dingo wants it, see
  # dingo_deploy_protect_folders.
  ( umask 0022; dingo_deploy_privileged mkdir -p \
    "${NODE_HOME}" \
    "${NODE_HOME}/bin" \
    "${NODE_HOME}/db" \
    "${NODE_HOME}/files" \
    "${NODE_HOME}/logs" \
    "${NODE_HOME}/priv/pool" \
    "${NODE_HOME}/sockets" \
    "${NODE_HOME}/scripts" \
    "${NODE_HOME}/scripts/adapters" \
    "${NODE_HOME}/scripts/archive" \
    "${NODE_HOME}/scripts/lib" ) || return 1

  local owner
  owner="$(id -u):$(id -g)"
  dingo_deploy_privileged chown "${owner}" \
    "${NODE_HOME}" \
    "${NODE_HOME}/bin" \
    "${NODE_HOME}/db" \
    "${NODE_HOME}/files" \
    "${NODE_HOME}/logs" \
    "${NODE_HOME}/priv" \
    "${NODE_HOME}/priv/pool" \
    "${NODE_HOME}/sockets" \
    "${NODE_HOME}/scripts" \
    "${NODE_HOME}/scripts/adapters" \
    "${NODE_HOME}/scripts/archive" \
    "${NODE_HOME}/scripts/lib" || return 1
  dingo_deploy_privileged chmod 0700 \
    "${NODE_HOME}/priv" "${NODE_HOME}/priv/pool" || return 1
  dingo_deploy_protect_folders || return 1
  dingo_deploy_ok "Dingo node layout" "${NODE_HOME}"
}

# Dingo refuses folders that group or other users can write to, unless they have
# the sticky bit: since 0.94 the one its socket is in, and for a bootstrap the
# database folder and every folder above it. mkdir leaves a folder as the umask
# makes it: group-writable under 0002, the default for Ubuntu users, when sudo
# keeps that umask or there is no sudo, as on GitHub's runners. Take that write
# access away, which also repairs a folder an earlier deployment made. A sticky
# folder stays as it is: someone set it on purpose.
dingo_deploy_protect_folders() {
  local folder

  for folder in "${NODE_HOME}" "${NODE_HOME}/db" "${NODE_HOME}/sockets"; do
    [[ ! -k "${folder}" ]] || continue
    dingo_deploy_folder_is_open "${folder}" || continue
    dingo_deploy_privileged chmod go-w "${folder}" || {
      dingo_deploy_fail "Could not remove group and other write access from ${folder}"
      return 1
    }
    dingo_deploy_info "Removed group and other write access from ${folder}, which Dingo requires"
  done
}

dingo_deploy_folder_is_open() {
  [[ -n "$(find -H "$1" -prune \( -perm -0020 -o -perm -0002 \) -print 2>/dev/null)" ]]
}

# What else would stop a bootstrap: Dingo checks the folders above the
# deployment as well, which other users may share, so they are only named.
dingo_deploy_warn_bootstrap_folders() {
  local folder="${NODE_HOME}/db"

  while :; do
    if [[ -L "${folder}" ]]; then
      dingo_deploy_warn "${folder} is a symbolic link, and Dingo's bootstrap accepts none in the path of its database. Set databasePath in files/dingo.yaml and CARDANO_DATABASE_PATH in scripts/dingo.env to the folder it points to."
    elif [[ -n "$(find "${folder}" -prune ! -user "$(id -u)" ! -user 0 -print 2>/dev/null)" ]]; then
      dingo_deploy_warn "${folder} belongs to another user, and Dingo's bootstrap accepts only folders of this user or root."
    elif [[ ! -k "${folder}" ]] && dingo_deploy_folder_is_open "${folder}"; then
      dingo_deploy_warn "Group or other users can write to ${folder}, so Dingo's bootstrap refuses to run. Take that away with: sudo chmod go-w ${folder}"
    fi
    [[ "${folder}" == /* && "${folder}" != / ]] || return 0
    folder="$(dirname -- "${folder}")"
  done
}

dingo_deploy_install_code_payload() {
  local relative_path="$1"
  local destination="$2"
  local mode="$3"
  local preserve_user_header="${4:-N}"
  local temporary backup merged
  temporary="$(mktemp "${destination}.tmp.XXXXXX")" || return 1
  if ! dingo_deploy_fetch "${relative_path}" "${temporary}"; then
    rm -f -- "${temporary}"
    return 1
  fi
  "${DINGO_DEPLOY_BASH_BIN:-bash}" -n "${temporary}" || {
    rm -f -- "${temporary}"
    dingo_deploy_fail "Shell validation failed for ${relative_path}"
    return 1
  }
  if [[ "${preserve_user_header}" == "Y" &&
        "${DINGO_DEPLOY_FORCE_SCRIPTS}" != "Y" &&
        -f "${destination}" ]]; then
    if grep -q '^# Do NOT modify code below' "${destination}" &&
       grep -q '^# Do NOT modify code below' "${temporary}"; then
      merged="$(mktemp "${destination}.merged.XXXXXX")" || {
        rm -f -- "${temporary}"
        return 1
      }
      awk '/^# Do NOT modify code below/{exit} {print}' "${destination}" > "${merged}"
      awk 'copy || /^# Do NOT modify code below/{copy=1; print}' "${temporary}" >> "${merged}"
      if ! "${DINGO_DEPLOY_BASH_BIN:-bash}" -n "${merged}"; then
        rm -f -- "${temporary}" "${merged}"
        dingo_deploy_fail "Preserved user-variable block makes ${relative_path} invalid"
        return 1
      fi
      mv -f -- "${merged}" "${temporary}"
    fi
  fi
  if [[ -f "${destination}" ]] && cmp -s "${destination}" "${temporary}"; then
    rm -f -- "${temporary}"
    return 0
  fi
  if [[ -f "${destination}" ]]; then
    backup="${NODE_HOME}/scripts/archive/$(basename "${destination}").$(date -u +%Y%m%dT%H%M%SZ)"
    cp -p -- "${destination}" "${backup}" || {
      rm -f -- "${temporary}"
      return 1
    }
  fi
  install -m "${mode}" "${temporary}" "${destination}" || {
    rm -f -- "${temporary}"
    return 1
  }
  rm -f -- "${temporary}"
}

dingo_deploy_render_file() {
  local template_file="$1"
  local rendered_file="$2"
  local escaped_home escaped_service escaped_binary
  escaped_home="$(printf '%s' "${NODE_HOME}" | sed 's/[&|\\]/\\&/g')"
  escaped_service="$(printf '%s' "${NODE_SERVICE}" | sed 's/[&|\\]/\\&/g')"
  escaped_binary="$(printf '%s' "${NODE_HOME}/bin/dingo" | sed 's/[&|\\]/\\&/g')"
  sed \
    -e "s|@NODE_HOME@|${escaped_home}|g" \
    -e "s|@NODE_SERVICE@|${escaped_service}|g" \
    -e "s|@BINARY_PATH@|${escaped_binary}|g" \
    -e "s|\"@NODE_PORT@\"|${NODE_PORT:-3001}|g" \
    "${template_file}" > "${rendered_file}"
}

dingo_deploy_install_config_file() {
  local payload_name="$1"
  local destination="$2"
  local mode="$3"
  local template rendered
  template="$(mktemp "${NODE_HOME}/files/dingo-template.XXXXXX")" || return 1
  rendered="$(mktemp "${NODE_HOME}/files/dingo-rendered.XXXXXX")" || {
    rm -f -- "${template}"
    return 1
  }
  if ! dingo_deploy_fetch "files/configs/dingo/${NETWORK}/${payload_name}" "${template}"; then
    rm -f -- "${template}" "${rendered}"
    return 1
  fi
  dingo_deploy_render_file "${template}" "${rendered}" || {
    rm -f -- "${template}" "${rendered}"
    return 1
  }
  rm -f -- "${template}"

  if [[ -f "${destination}" && "${DINGO_DEPLOY_FORCE_CONFIG}" != "Y" ]]; then
    rm -f -- "${rendered}"
    dingo_deploy_info "Preserved existing ${destination}; use -s f to replace implementation config"
    return 0
  fi
  if [[ -f "${destination}" ]]; then
    cp -p -- "${destination}" \
      "${NODE_HOME}/scripts/archive/$(basename "${destination}").$(date -u +%Y%m%dT%H%M%SZ)" || {
      rm -f -- "${rendered}"
      return 1
    }
  fi
  install -m "${mode}" "${rendered}" "${destination}" || {
    rm -f -- "${rendered}"
    return 1
  }
  rm -f -- "${rendered}"
}

# Install the repository's genesis files, the ones cnode uses too, and a node
# configuration that names them, for dingo.yaml to point Dingo at. On Dijkstra
# and Musashi the helper scripts read the slot and epoch timing from them.
# Dingo's database keeps the hash of every genesis file and does not open with
# another one, so files that changed wait until the database is gone.
dingo_deploy_install_network_files() (
  dingo_deploy_uses_network_files || exit 0
  local files="${NODE_HOME}/files"
  local source_dir="files/configs/cnode/${NETWORK}"
  local staging name source changed="N"
  local -a names=("${DINGO_DEPLOY_GENESIS_FILES[@]}" cardano-config.json)

  staging="$(mktemp -d "${files}/.network-files.XXXXXX")" || exit 1
  trap 'rm -rf -- "${staging}"' EXIT
  for name in "${DINGO_DEPLOY_GENESIS_FILES[@]}"; do
    dingo_deploy_fetch "${source_dir}/${name}" "${staging}/${name}" || exit 1
    [[ ! -f "${files}/${name}" ]] || cmp -s "${files}/${name}" "${staging}/${name}" ||
      changed="Y"
  done
  while IFS= read -r source; do
    dingo_deploy_fetch "${source}" "${staging}/${source##*/}" || exit 1
    names+=("${source##*/}")
  done < <(dingo_deploy_network_extras)
  dingo_deploy_fetch "${source_dir}/config.json" "${staging}/config.json" || exit 1
  # Dingo looks for genesis files without a folder beside the config itself.
  sed 's|/opt/cardano/cnode/files/||g' "${staging}/config.json" \
    > "${staging}/cardano-config.json" || exit 1
  jq -e 'type == "object"' "${staging}/cardano-config.json" >/dev/null 2>&1 || {
    dingo_deploy_fail "The ${NETWORK} node configuration is not valid JSON"
    exit 1
  }

  if [[ "${changed}" == "Y" ]] && dispatcher_directory_has_entries "${NODE_HOME}/db"; then
    if [[ "${DINGO_DEPLOY_FORCE_CONFIG}" != "Y" ]]; then
      dingo_deploy_warn "${NETWORK} has new genesis files. This deployment keeps the old ones, because its database only opens with those. To change over, stop the node, delete the contents of ${NODE_HOME}/db, and refresh with -s f."
      exit 0
    fi
    dingo_deploy_warn "${NETWORK} has new genesis files, now installed. Delete the contents of ${NODE_HOME}/db before you start the node: that database only opens with the old ones."
  fi
  for name in "${names[@]}"; do
    install -m 0644 "${staging}/${name}" "${files}/${name}" || exit 1
  done
)

# Point a kept dingo.yaml at the installed network files. The file changes only
# with -s u; otherwise the refresh records what would change. A node
# configuration the operator chose stays.
dingo_deploy_update_config() {
  local file="${NODE_HOME}/files/dingo.yaml"
  local staged
  PROFILE_PENDING_CONFIG_FILES=''
  PROFILE_PENDING_CONFIG_REASON=''

  if ! dingo_deploy_uses_network_files || grep -q '^cardanoConfig:' "${file}"; then
    [[ "${DINGO_DEPLOY_UPDATE_CONFIG}" != "Y" ]] ||
      dingo_deploy_info "dingo.yaml already matches this release; -s u had nothing to update"
    return 0
  fi
  if [[ "${DINGO_DEPLOY_UPDATE_CONFIG}" != "Y" ]]; then
    PROFILE_PENDING_CONFIG_FILES="files/dingo.yaml"
    PROFILE_PENDING_CONFIG_REASON="Dingo needs a Dijkstra genesis before the hard fork to that era"
    dingo_deploy_warn "dingo.yaml names no node configuration, so Dingo uses the one inside its binary, which has no Dijkstra genesis. Without it the node's ledger goes wrong after the hard fork to the Dijkstra era, and then needs a new bootstrap. Refresh with -s u to update dingo.yaml, or with -s f to replace it; the old copy is archived either way."
    return 0
  fi
  staged="$(mktemp "${NODE_HOME}/files/dingo-updated.XXXXXX")" || return 1
  if ! cp -p -- "${file}" "${staged}" ||
     ! awk -v line="cardanoConfig: \"${NODE_HOME}/files/cardano-config.json\"" '
         { print }
         /^network:/ && !named { print line; named = 1 }
         END { if (!named) print line }
       ' "${file}" > "${staged}" ||
     ! cp -p -- "${file}" "${NODE_HOME}/scripts/archive/dingo.yaml.$(date -u +%Y%m%dT%H%M%SZ)" ||
     ! mv -f -- "${staged}" "${file}"; then
    rm -f -- "${staged}"
    return 1
  fi
  dingo_deploy_info "Updated dingo.yaml: cardanoConfig names the installed ${NETWORK} genesis files. Restart Dingo to use them."
}

dingo_deploy_check_network_change() {
  local current_network=""
  if [[ -f "${NODE_HOME}/scripts/dingo.env" ]]; then
    current_network="$(sed -n 's/^CARDANO_NETWORK="\([^"]*\)".*/\1/p' "${NODE_HOME}/scripts/dingo.env" | head -n 1)"
  elif [[ -f "${NODE_HOME}/files/dingo.yaml" ]]; then
    current_network="$(sed -n 's/^[[:space:]]*network:[[:space:]]*"\([^"]*\)".*/\1/p' "${NODE_HOME}/files/dingo.yaml" | head -n 1)"
  fi
  [[ -z "${current_network}" || "${current_network}" == "${NETWORK}" ]] && return 0

  if find "${NODE_HOME}/db" -mindepth 1 -print -quit 2>/dev/null | grep -q .; then
    dingo_deploy_fail "Refusing network change from ${current_network} to ${NETWORK} while Dingo state exists; use a new NODE_HOME"
    return 1
  fi
  if [[ "${DINGO_DEPLOY_FORCE_CONFIG}" != "Y" ]]; then
    dingo_deploy_fail "Existing Dingo config targets ${current_network}; use -s f to replace it before bootstrap"
    return 1
  fi
}

dingo_deploy_validate_release_metadata() {
  local manifest="$1"

  [[ -f "${manifest}" && ! -L "${manifest}" && -s "${manifest}" ]] ||
    return 1
  jq -e \
    --arg implementation "dingo" '
      def repository:
        type == "string" and
        . == "blinklabs-io/dingo";
      def selector:
        type == "string" and
        length > 0 and
        test("[[:space:]]") == false;
      def artifact:
        type == "object" and
        keys == ["sha256", "url"] and
        (.url | type == "string" and startswith("https://")) and
        (.sha256 | type == "string" and test("^[0-9a-f]{64}$"));
      type == "object" and
      ((keys - ["artifacts"]) == ["assets", "companions", "github", "implementation", "schemaVersion", "version"]) and
      .schemaVersion == 1 and
      .implementation == $implementation and
      # Rolling by default. A pinned version also carries its artifacts, for when
      # the newest release fails the nightly check.
      (
        (.version == "latest" and (has("artifacts") | not)) or
        (.version != "latest" and
          (.version | type == "string" and test("\\A[0-9][0-9A-Za-z.+-]*\\z")) and
          (.artifacts | type == "object" and
            keys == ["linux-aarch64", "linux-x86_64"]) and
          all(.artifacts[]; artifact))
      ) and
      (.github | repository) and
      (.assets | type == "object" and
        keys == ["linux-aarch64", "linux-x86_64"]) and
      all(.assets[]; selector) and
      (.companions | type == "object" and keys == ["cardano-cli"]) and
      (.companions["cardano-cli"] | type == "object" and
        keys == ["artifacts", "version"] and
        (.version | type == "string" and test("^[0-9]+([.][0-9]+){2,3}$")) and
        (.artifacts | type == "object" and
          keys == ["linux-aarch64", "linux-x86_64"]) and
        all(.artifacts[]; artifact))
    ' "${manifest}" >/dev/null
}

dingo_deploy_install_payloads() {
  dingo_deploy_progress "Refreshing Dingo scripts and configuration" "${BRANCH:-master}"
  dingo_deploy_install_code_payload \
    "scripts/dingo-helper-scripts/dingo.sh" \
    "${NODE_HOME}/scripts/dingo.sh" 0755 || return 1
  if ! declare -F dispatcher_install_common_runtime_bundle >/dev/null 2>&1; then
    dingo_deploy_fail "Common runtime transaction helper is unavailable; run this profile through guild-deploy.sh"
    return 1
  fi
  dispatcher_install_common_runtime_bundle \
    "dingo" "dingo_deploy_fetch" "${DINGO_DEPLOY_FORCE_SCRIPTS}" || return 1
  if ! declare -F dispatcher_install_cntools_tree >/dev/null 2>&1; then
    dingo_deploy_fail "CNTools tree transaction helper is unavailable; run this profile through guild-deploy.sh"
    return 1
  fi
  GUILD_DEPLOY_PREFLIGHT_BASH_BIN="${DINGO_DEPLOY_BASH_BIN:-bash}" \
    dispatcher_install_cntools_tree || return 1
  if ! declare -F dispatcher_install_cntools_launcher >/dev/null 2>&1; then
    dingo_deploy_fail "CNTools launcher transaction helper is unavailable; run this profile through guild-deploy.sh"
    return 1
  fi
  GUILD_DEPLOY_PREFLIGHT_BASH_BIN="${DINGO_DEPLOY_BASH_BIN:-bash}" \
    dispatcher_install_cntools_launcher || return 1
  dingo_deploy_install_code_payload \
    "scripts/common-helper-scripts/gLiveView.sh" \
    "${NODE_HOME}/scripts/gLiveView.sh" 0755 Y || return 1
  dingo_deploy_check_network_change || return 1
  dingo_deploy_install_network_files || return 1
  dingo_deploy_install_config_file "dingo.yaml" "${NODE_HOME}/files/dingo.yaml" 0640 || return 1
  dingo_deploy_update_config || return 1
  dingo_deploy_install_config_file "dingo.env" "${NODE_HOME}/scripts/dingo.env" 0640 || return 1

  local manifest_tmp
  manifest_tmp="$(mktemp "${NODE_HOME}/files/.dingo-release.json.tmp.XXXXXX")" ||
    return 1
  if ! dispatcher_render_release_metadata dingo "${manifest_tmp}"; then
    rm -f -- "${manifest_tmp}"
    return 1
  fi
  if ! dingo_deploy_validate_release_metadata "${manifest_tmp}"; then
    rm -f -- "${manifest_tmp}"
    dingo_deploy_fail "Invalid Dingo release manifest"
    return 1
  fi
  if ! chmod 0644 "${manifest_tmp}" ||
     ! mv -f -- "${manifest_tmp}" "${NODE_HOME}/files/dingo-release.json"; then
    rm -f -- "${manifest_tmp}"
    dingo_deploy_fail "Could not atomically replace Dingo release metadata"
    return 1
  fi
  PROFILE_TARGET_NODE_VERSION="$(jq -er '.version' "${NODE_HOME}/files/dingo-release.json")" || return 1
  PROFILE_METRICS_PROVIDER="prometheus"
  PROFILE_CAP_N2C="true"
  PROFILE_CAP_LOCAL_CLI="true"
  PROFILE_CAP_METRICS="true"
  PROFILE_CAP_FORGING="true"
  dingo_deploy_ok "Dingo scripts and configuration"
}

dingo_deploy_architecture() {
  case "$(uname -m)" in
    x86_64|amd64) printf 'linux-x86_64\n' ;;
    aarch64|arm64) printf 'linux-aarch64\n' ;;
    *) return 1 ;;
  esac
}

dingo_deploy_resolve_binary() {
  local manifest="$1"
  local architecture="$2"
  local repository selector pinned_version

  pinned_version="$(jq -er '.version' "${manifest}")" || return 1
  if [[ "${pinned_version}" != "latest" ]]; then
    DINGO_RESOLVED_VERSION="${pinned_version}"
    DINGO_RESOLVED_URL="$(jq -er --arg arch "${architecture}" '.artifacts[$arch].url' "${manifest}")" || return 1
    DINGO_RESOLVED_SHA256="$(jq -er --arg arch "${architecture}" '.artifacts[$arch].sha256' "${manifest}")" || return 1
    DINGO_RESOLVED_PRERELEASE="false"
    dingo_deploy_progress "Using pinned Dingo release" "${pinned_version}"
    return 0
  fi

  declare -F dispatcher_resolve_github_release >/dev/null 2>&1 || {
    dingo_deploy_fail "The common GitHub release resolver is unavailable; refresh guild-deploy.sh"
    return 1
  }
  repository="$(jq -er '.github' "${manifest}")" || return 1
  selector="$(
    jq -er --arg arch "${architecture}" '.assets[$arch]' "${manifest}"
  )" || {
    dingo_deploy_fail "No Dingo release-asset selector is defined for ${architecture}"
    return 1
  }
  dingo_deploy_progress "Resolving newest published Dingo release" "${architecture}"
  dispatcher_resolve_github_release "dingo" "${repository}" "${selector}" ||
    return 1
  DINGO_RESOLVED_VERSION="${DISPATCHER_RELEASE_VERSION}"
  DINGO_RESOLVED_URL="${DISPATCHER_RELEASE_URL}"
  DINGO_RESOLVED_SHA256="${DISPATCHER_RELEASE_SHA256}"
  DINGO_RESOLVED_PRERELEASE="${DISPATCHER_RELEASE_PRERELEASE}"
}

dingo_deploy_resolve_cardano_cli() {
  local manifest="$1"
  local architecture="$2"

  jq -er --arg arch "${architecture}" '
    .companions["cardano-cli"] as $cli |
    [
      $cli.version,
      $cli.artifacts[$arch].url,
      $cli.artifacts[$arch].sha256
    ] | @tsv
  ' "${manifest}"
}

dingo_deploy_verify_binary_version() {
  local binary="$1"
  local expected_version="$2"
  local version_output

  version_output="$("${binary}" version 2>/dev/null)" || return 1
  grep -F "${expected_version}" <<< "${version_output}" >/dev/null
}

dingo_deploy_install_binary() (
  set -e
  dingo_deploy_require_commands

  local manifest="${NODE_HOME}/files/dingo-release.json"
  local architecture version url expected_sha
  local cli_version cli_url cli_expected_sha
  if ! dingo_deploy_validate_release_metadata "${manifest}"; then
    dingo_deploy_fail "Invalid installed Dingo release manifest"
    exit 1
  fi
  architecture="$(dingo_deploy_architecture)" || {
    dingo_deploy_fail "Unsupported Dingo architecture: $(uname -m)"
    exit 1
  }
  dingo_deploy_resolve_binary "${manifest}" "${architecture}" || exit 1
  version="${DINGO_RESOLVED_VERSION}"
  url="${DINGO_RESOLVED_URL}"
  expected_sha="${DINGO_RESOLVED_SHA256}"
  IFS=$'\t' read -r cli_version cli_url cli_expected_sha <<< "$(
    dingo_deploy_resolve_cardano_cli "${manifest}" "${architecture}"
  )"

  local temporary_dir archive binary cli_archive cli_binary cli_member archive_stamp
  temporary_dir="$(mktemp -d "${TMPDIR:-/tmp}/dingo-install.XXXXXX")"
  trap '[[ -z "${temporary_dir:-}" ]] || rm -rf -- "${temporary_dir}"' EXIT
  archive="${temporary_dir}/release.tar.gz"
  cli_archive="${temporary_dir}/cardano-cli.tar.gz"

  dingo_deploy_progress "Downloading Dingo ${version}" "${architecture}"
  curl --fail --silent --show-error --location \
    --connect-timeout "${CURL_TIMEOUT:-20}" \
    --max-time "${DOWNLOAD_TIMEOUT:-600}" \
    "${url}" --output "${archive}"
  if ! printf '%s  %s\n' "${expected_sha}" "${archive}" |
    sha256sum --check --status; then
    dingo_deploy_fail "Dingo ${version} archive failed SHA-256 verification"
    exit 1
  fi

  dingo_deploy_progress "Downloading cardano-cli for Dingo" "${cli_version}"
  curl --fail --silent --show-error --location \
    --connect-timeout "${CURL_TIMEOUT:-20}" \
    --max-time "${DOWNLOAD_TIMEOUT:-600}" \
    "${cli_url}" --output "${cli_archive}"
  if ! printf '%s  %s\n' "${cli_expected_sha}" "${cli_archive}" |
    sha256sum --check --status; then
    dingo_deploy_fail "cardano-cli ${cli_version} archive failed SHA-256 verification"
    exit 1
  fi

  mkdir "${temporary_dir}/extract"
  tar -xzf "${archive}" -C "${temporary_dir}/extract"
  binary="${temporary_dir}/extract/dingo"
  [[ -f "${binary}" && ! -L "${binary}" ]] || {
    dingo_deploy_fail "Verified Dingo archive does not contain the dingo executable"
    exit 1
  }
  cli_member="cardano-cli-${architecture#linux-}-linux"
  tar -xzf "${cli_archive}" -C "${temporary_dir}/extract" "${cli_member}"
  cli_binary="${temporary_dir}/extract/${cli_member}"
  [[ -f "${cli_binary}" && ! -L "${cli_binary}" ]] || {
    dingo_deploy_fail "Verified cardano-cli archive does not contain ${cli_member}"
    exit 1
  }
  chmod 0755 "${binary}" "${cli_binary}"
  dingo_deploy_verify_binary_version "${binary}" "${version}" || {
    dingo_deploy_fail "Staged Dingo binary does not report resolved version ${version}"
    exit 1
  }
  dingo_deploy_verify_binary_version "${cli_binary}" "${cli_version}" || {
    dingo_deploy_fail "Staged cardano-cli does not report manifest version ${cli_version}"
    exit 1
  }

  mkdir -p "${NODE_HOME}/bin" "${NODE_HOME}/bin/archive"
  archive_stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  if [[ -f "${NODE_HOME}/bin/dingo" ]]; then
    cp -p -- "${NODE_HOME}/bin/dingo" \
      "${NODE_HOME}/bin/archive/dingo.${archive_stamp}"
  fi
  if [[ -f "${NODE_HOME}/bin/cardano-cli" ]]; then
    cp -p -- "${NODE_HOME}/bin/cardano-cli" \
      "${NODE_HOME}/bin/archive/cardano-cli.${archive_stamp}"
  fi
  install -m 0755 "${binary}" "${NODE_HOME}/bin/dingo"
  install -m 0755 "${cli_binary}" "${NODE_HOME}/bin/cardano-cli"
  dingo_deploy_use_deployment_binary
  dingo_deploy_ok "Installed verified Dingo" "${version}"
  dingo_deploy_ok "Installed Dingo cardano-cli companion" "${cli_version}"
)

# A deployment made before per-deployment binaries has the old path in its env
# file, which redeploys preserve. A path the operator chose stays as it is.
dingo_deploy_use_deployment_binary() {
  local env_file="${NODE_HOME}/scripts/dingo.env"
  local escaped_binary

  [[ -f "${env_file}" ]] || return 0
  grep -Fxq -- "DINGO_BIN=\"${HOME}/.local/bin/dingo\"" "${env_file}" || return 0
  escaped_binary="$(printf '%s' "${NODE_HOME}/bin/dingo" | sed 's/[&|\\]/\\&/g')"
  sed -i "s|^DINGO_BIN=.*|DINGO_BIN=\"${escaped_binary}\"|" "${env_file}"
}

dingo_deploy_show_next_steps() {
  if ! dispatcher_directory_has_entries "${NODE_HOME}/db"; then
    if dingo_deploy_is_prerelease_network; then
      dingo_deploy_info \
        "Nothing to bootstrap: Dingo syncs ${NETWORK} from genesis when it starts"
    else
      dingo_deploy_info \
        "Bootstrap node state: ${NODE_HOME}/scripts/dingo.sh bootstrap"
      dingo_deploy_warn_bootstrap_folders
    fi
  fi
  if ! dispatcher_systemd_unit_installed "${NODE_SERVICE}.service"; then
    dingo_deploy_info \
      "Deploy the systemd service: ${NODE_HOME}/scripts/dingo.sh -d"
  fi
}

dingo_deploy_config_scalar() {
  local key="$1"
  sed -n "s/^${key}:[[:space:]]*\"\{0,1\}\([^\"#[:space:]]*\).*/\1/p" \
    "${NODE_HOME}/files/dingo.yaml" 2>/dev/null | head -n 1
}

dingo_deploy_warn_exposed_listeners() {
  local metrics_bind health_port
  [[ -f "${NODE_HOME}/files/dingo.yaml" ]] || return 0
  metrics_bind="$(dingo_deploy_config_scalar metricsBindAddr)"
  # An absent key means Dingo's own default listener on TCP 12799.
  health_port="$(dingo_deploy_config_scalar healthPort)"
  health_port="${health_port:-12799}"
  case "${metrics_bind:-127.0.0.1}" in
    127.0.0.1|::1|localhost) ;;
    *)
      dingo_deploy_warn "Dingo metrics bind ${metrics_bind}; set DINGO_METRICS_AUTH_TOKEN and firewall the metrics port."
      ;;
  esac
  if [[ "${health_port}" != "0" ]]; then
    dingo_deploy_warn "Dingo health probes listen on the public bind address, TCP ${health_port}; firewall it unless an orchestrator needs it."
  fi
}

deploy_dingo_profile() {
  dingo_deploy_validate_context || return 1
  dingo_deploy_parse_flags || return 1

  if [[ "${NETWORK}" == "mainnet" ]]; then
    dingo_deploy_warn "Dingo deployment on mainnet is experimental and relay-only."
    dispatcher_mainnet_notice "Dingo"
  else
    dingo_deploy_warn "Dingo deployment and block production on ${NETWORK} are experimental."
  fi
  if [[ "${DINGO_DEPLOY_INSTALL_DEPS}" == "Y" ]]; then
    dingo_deploy_install_dependencies || return 1
  fi
  dingo_deploy_require_commands || return 1
  dingo_deploy_preflight_snapshot || return 1
  dingo_deploy_prepare_layout || return 1
  if declare -F dispatcher_mark_in_progress >/dev/null 2>&1; then
    dispatcher_mark_in_progress || return 1
  fi
  dingo_deploy_install_payloads || return 1
  if declare -F dispatcher_mark_payload_ready >/dev/null 2>&1; then
    dispatcher_mark_payload_ready || return 1
  fi
  if [[ "${DINGO_DEPLOY_INSTALL_BINARY}" == "Y" ]]; then
    dingo_deploy_install_binary || return 1
  fi
  if [[ "${DINGO_DEPLOY_INSTALL_HWCLI}" == "Y" ]]; then
    declare -F dispatcher_install_cardano_hw_cli >/dev/null 2>&1 || {
      dingo_deploy_fail "Common cardano-hw-cli installer is unavailable; refresh guild-deploy.sh"
      return 1
    }
    dispatcher_install_cardano_hw_cli || return 1
  fi
  if [[ "${DINGO_DEPLOY_INSTALL_SIGNER}" == "Y" ]]; then
    declare -F dispatcher_install_cardano_signer >/dev/null 2>&1 || {
      dingo_deploy_fail "Common Cardano Signer installer is unavailable; refresh guild-deploy.sh"
      return 1
    }
    dispatcher_install_cardano_signer || return 1
  fi

  if [[ ! -x "${NODE_HOME}/bin/dingo" ]]; then
    dingo_deploy_warn "Dingo binary is not installed; re-run with -s d."
  fi
  if [[ ! -x "${NODE_HOME}/bin/cardano-cli" ]]; then
    dingo_deploy_warn "Dingo cardano-cli companion is not installed; re-run with -s d."
  fi
  dingo_deploy_show_next_steps
  dingo_deploy_warn_exposed_listeners
}
