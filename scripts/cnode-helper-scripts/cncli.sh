#!/usr/bin/env bash
#shellcheck disable=SC2086,SC2153,SC2154
#shellcheck source=/dev/null

PARENT="$(dirname "$0")"

######################################
# User Variables - Change as desired #
# Common variables set in env file   #
######################################

#POOL_ID=""                               # Automatically detected if POOL_NAME is set in env. Required for leaderlog calculation & pooltool sendtip, lower-case hex pool id
#POOL_ID_BECH32=""                        # Automatically detected if POOL_NAME is set in env. Required for leaderlog calculation with Koios API, lower-case pool id in bech32 format
#POOL_VRF_SKEY=""                         # Automatically detected if POOL_NAME is set in env. Required for leaderlog calculation, path to pool's vrf.skey file
#POOL_VRF_VKEY=""                         # Automatically detected if POOL_NAME is set in env. Required for block validation, path to pool's vrf.vkey file
#PT_API_KEY=""                            # POOLTOOL: set API key, e.g "a47811d3-0008-4ecd-9f3e-9c22bdb7c82d"
#POOL_TICKER=""                           # POOLTOOL: set the pools ticker, e.g "TCKR"
#PT_HOST="127.0.0.1"                      # POOLTOOL: connect to a remote node, preferably block producer (default localhost)
#PT_PORT="${CNODE_PORT}"                  # POOLTOOL: port of node to connect to (default CNODE_PORT from env file)
#PT_SENDSLOTS_START=30                    # POOLTOOL sendslots: delay after epoch boundary before sending slots (in minutes)
#PT_SENDSLOTS_STOP=60                     # POOLTOOL sendslots: prohibit sending of slots to pooltool after X number of minutes (in minutes, blocked on pooltool end as well)
#CNCLI_DIR="${CNODE_HOME}/guild-db/cncli" # path to folder for cncli sqlite db
#CNODE_HOST="127.0.0.1"                   # IP Address to connect to Cardano Node (using remote host can have severe impact on performance, do not modify unless you're absolutely certain)
#SLEEP_RATE=60                            # CNCLI leaderlog/validate: time to wait until next check (in seconds)
#CONFIRM_SLOT_CNT=600                     # CNCLI validate: require at least these many slots to have passed before validating
#CONFIRM_BLOCK_CNT=15                     # CNCLI validate: require at least these many blocks on top of minted before validating
#BATCH_AUTO_UPDATE=N                      # Set to Y to automatically update the script if a new version is available without user interaction
#CNCLI_PROM_PORT=12799                    # Set Prometheus port for cncli block metrics available through metrics operation (default: 12799)

######################################
# Do NOT modify code below           #
######################################

# >>> legacy-layout-guard
# Deployments made before CNTools 14 still fetch this file from
# scripts/cnode-helper-scripts/ when their update check runs. When it lands in
# such a deployment, put back the copies that update check archived, so the
# caller can run them again. Every copy of this block is the same; keep it so
# (files/tests/legacy-update-bridge.sh checks it).
legacy_layout_notice() {
  printf '%s\n' "" \
    "NOTICE: Guild Operators moved to a new deployment layout (CNTools 14, gLiveView 2.0)." \
    "This deployment still uses the earlier layout. Its scripts keep working, but no longer get updates." \
    "Upgrade guide: https://cardano-community.github.io/guild-operators/upgrade/#from-master" "" >&2
  if [[ -t 0 && -t 1 ]]; then
    read -rsn1 -p "Press any key to continue .." </dev/tty
    echo >&2
  fi
  return 0
}

# Returns 0 after putting the archived copies back (LEGACY_LAYOUT_SCRIPT is then
# the script to run again), and 1 on the current layout.
legacy_layout_guard() {
  local dir file candidate suffix backup restored=N
  dir="$(cd "$(dirname "$0")" 2>/dev/null && pwd)" || return 1
  [[ -f "${dir}/lib/env.library" || -f "${dir}/../common-helper-scripts/lib/env.library" ]] && return 1
  # The env of the earlier layout defines checkUpdate itself; the current one loads it from lib/.
  grep -q '^checkUpdate()' "${dir}/env" 2>/dev/null || return 1
  for file in "$@"; do
    grep -q '^# >>> legacy-layout-guard' "${dir}/${file}" 2>/dev/null || continue
    backup=""
    for candidate in "${dir}/archive/${file}_bkp"*; do
      suffix="${candidate##*_bkp}"
      [[ -f ${candidate} && ${suffix} =~ ^[0-9]+$ ]] || continue
      grep -q '^# >>> legacy-layout-guard' "${candidate}" && continue
      [[ -z ${backup} || ${suffix} -gt ${backup##*_bkp} ]] && backup="${candidate}"
    done
    if [[ -z ${backup} ]] || ! cp -f "${backup}" "${dir}/${file}"; then
      printf '\nERROR: %s needs the new deployment layout, and %s has no earlier copy of it to put back.\n' "${file}" "${dir}/archive" >&2
      legacy_layout_notice
      exit 1
    fi
    [[ ${file} = *.sh ]] && chmod +x "${dir}/${file}"
    printf '\nPut back the earlier %s from %s.\n' "${file}" "${backup}" >&2
    restored=Y
  done
  [[ ${restored} = Y ]] || return 1
  LEGACY_LAYOUT_SCRIPT="${dir}/$(basename "$0")"
  legacy_layout_notice
}
# <<< legacy-layout-guard

if legacy_layout_guard cncli.sh; then
  [[ $1 = "-u" ]] && shift
  exec "${LEGACY_LAYOUT_SCRIPT}" -u "$@"
fi

usage() {
  cat <<-EOF >&2
		
		Usage: $(basename "$0") [operation <sub arg>]
		       $(basename "$0") -d [core|all|ptsendtip|ptsendslots]
		       $(basename "$0") systemd <install|remove|status> [all|core|ptsendtip|ptsendslots]
		Script to run CNCLI. Operational systemd units are owned by this script.
		
		-u          Skip script update check overriding UPDATE_CHECK value in env (must be first argument to script)
		-d          Install CNCLI systemd units (scope defaults to core).
		systemd     Install, remove, or show operational CNCLI unit status (scope defaults to core).
		            The separately managed cncli-exporter unit remains under 'metrics deploy'.

		sync        Start CNCLI chainsync process that connects to cardano-node to sync blocks stored in SQLite DB (deployed as service)
		leaderlog   One-time leader schedule calculation for current epoch, then continously monitors and calculates schedule for coming epochs, 1.5 days before epoch boundary on MainNet (deployed as service)
		  force     Manually force leaderlog calculation and overwrite even if already done, exits after leaderlog is calculated
		validate    Continously monitor and confirm that the blocks made actually was accepted and adopted by chain, and name the battle
		            a lost block was in: slot battle (stolen), height battle or fork (ghosted) (deployed as service)
		  all       One-time re-validation of all blocks in blocklog db
		  epoch     One-time re-validation of blocks in blocklog db for the specified epoch
		epochdata   Manually re-calculate leaderlog to load stakepool history into epochdata table of blocklog db. Needs completion of cncli.sh sync and cncli.sh validate processes.
		  all       One-time re-calculation of all epochs (avg execution duration: 1hr / 50 epochs)
		  epoch     One-time re-calculation for the specified epoch
		ptsendtip   Send node tip to PoolTool for network analysis and to show that your node is alive and well with a green badge (deployed as service)
		ptsendslots Securely sends PoolTool the number of slots you have assigned for an epoch and validates the correctness of your past epochs (deployed as service)
		  force     Manually force pooltool sendslots submission ignoring configured time window
		init        One-time initialization adding all minted and confirmed blocks to blocklog
		metrics     Print cncli block metrics in Prometheus format
		  deploy    Install dependencies and deploy cncli monitoring agent service (available through port specified by CNCLI_PROM_PORT)
		  serve     Run Prometheus service (mainly for use by deployed systemd service though deploy argument)
		EOF
  exit 1
}

SKIP_UPDATE=N
[[ $1 = "-u" ]] && SKIP_UPDATE=Y && shift

if [[ ${1:-} == "-d" ]]; then
  [[ $# -le 2 ]] || usage
  subcommand="systemd"
  SYSTEMD_ACTION="install"
  SYSTEMD_SCOPE="${2:-core}"
elif [[ ${1:-} == "systemd" ]]; then
  [[ $# -ge 2 && $# -le 3 ]] || usage
  subcommand="systemd"
  SYSTEMD_ACTION="${2}"
  SYSTEMD_SCOPE="${3:-core}"
elif [[ $# -eq 1 ]]; then
  subcommand=$1
  subarg=""
elif [[ $# -eq 2 ]]; then
  subcommand=$1
  subarg=$2
else usage; fi

######################################

if [[ ! -f "${PARENT}/env" ]]; then
  echo "ERROR: Common env file is missing: ${PARENT}/env" >&2
  exit 1
fi
if [[ "${subcommand}" == "systemd" ]]; then
  . "${PARENT}/env" definitions || exit 1
else
  . "${PARENT}/env" offline || exit 1
fi

load_systemd_library() {
  local systemd_library="${PARENT}/lib/systemd.library"
  [[ -f "${systemd_library}" ]] || systemd_library="${PARENT}/systemd.library"
  [[ -f "${systemd_library}" ]] || systemd_library="${PARENT}/../common-helper-scripts/lib/systemd.library"
  if [[ ! -f "${systemd_library}" ]]; then
    echo "ERROR: systemd.library is missing. Re-run the deployment script to install shared helpers."
    return 1
  fi
  # shellcheck disable=SC1091
  . "${systemd_library}"
}

cncli_systemd_components() {
  case "${1:-core}" in
    all) printf '%s\n' sync leaderlog validate ptsendslots ptsendtip ;;
    core) printf '%s\n' sync leaderlog validate ;;
    ptsendtip) printf '%s\n' ptsendtip ;;
    ptsendslots) printf '%s\n' ptsendslots ;;
    *)
      echo "ERROR: Invalid CNCLI systemd scope '${1:-}'." >&2
      return 1
      ;;
  esac
}

cncli_systemd_unit_name() {
  printf '%s-cncli-%s.service\n' "${CNODE_VNAME}" "$1"
}

cncli_install_systemd_unit() {
  local component="$1"
  local unit_name unit_content

  unit_name="$(cncli_systemd_unit_name "${component}")"
  case "${component}" in
    sync)
      read -r -d '' unit_content <<-EOF || true
			[Unit]
			Description=Cardano Node - CNCLI Sync
			BindsTo=${CNODE_VNAME}.service
			After=${CNODE_VNAME}.service

			[Service]
			Type=simple
			Restart=on-failure
			RestartSec=120
			User=${USER}
			WorkingDirectory=${CNODE_HOME}/scripts
			ExecStart=/bin/bash -l -c "exec ${CNODE_HOME}/scripts/cncli.sh sync"
			KillSignal=SIGINT
			SuccessExitStatus=143
			SyslogIdentifier=${CNODE_VNAME}-cncli-sync
			TimeoutStopSec=30
			KillMode=control-group

			[Install]
			WantedBy=${CNODE_VNAME}.service
		EOF
      ;;
    leaderlog)
      read -r -d '' unit_content <<-EOF || true
			[Unit]
			Description=Cardano Node - CNCLI Leaderlog
			BindsTo=${CNODE_VNAME}-cncli-sync.service
			After=${CNODE_VNAME}-cncli-sync.service

			[Service]
			Type=simple
			Restart=on-failure
			RestartSec=120
			User=${USER}
			WorkingDirectory=${CNODE_HOME}/scripts
			ExecStart=/bin/bash -l -c "exec ${CNODE_HOME}/scripts/cncli.sh leaderlog"
			KillSignal=SIGINT
			SuccessExitStatus=143
			SyslogIdentifier=${CNODE_VNAME}-cncli-leaderlog
			TimeoutStopSec=30
			KillMode=control-group

			[Install]
			WantedBy=${CNODE_VNAME}-cncli-sync.service
		EOF
      ;;
    validate)
      read -r -d '' unit_content <<-EOF || true
			[Unit]
			Description=Cardano Node - CNCLI Validate
			BindsTo=${CNODE_VNAME}-cncli-sync.service
			After=${CNODE_VNAME}-cncli-sync.service

			[Service]
			Type=simple
			Restart=on-failure
			RestartSec=120
			User=${USER}
			WorkingDirectory=${CNODE_HOME}/scripts
			SupplementaryGroups=systemd-journal
			ExecStartPre=/bin/sleep 5
			ExecStart=/bin/bash -l -c "exec ${CNODE_HOME}/scripts/cncli.sh validate"
			KillSignal=SIGINT
			SuccessExitStatus=143
			SyslogIdentifier=${CNODE_VNAME}-cncli-validate
			TimeoutStopSec=30
			KillMode=control-group

			[Install]
			WantedBy=${CNODE_VNAME}-cncli-sync.service
		EOF
      ;;
    ptsendslots)
      read -r -d '' unit_content <<-EOF || true
			[Unit]
			Description=Cardano Node - CNCLI PoolTool SendSlots
			BindsTo=${CNODE_VNAME}-cncli-sync.service
			After=${CNODE_VNAME}-cncli-sync.service

			[Service]
			Type=simple
			Restart=on-failure
			RestartSec=120
			User=${USER}
			WorkingDirectory=${CNODE_HOME}/scripts
			ExecStart=/bin/bash -l -c "exec ${CNODE_HOME}/scripts/cncli.sh ptsendslots"
			KillSignal=SIGINT
			SuccessExitStatus=143
			SyslogIdentifier=${CNODE_VNAME}-cncli-ptsendslots
			TimeoutStopSec=30
			KillMode=control-group

			[Install]
			WantedBy=${CNODE_VNAME}-cncli-sync.service
		EOF
      ;;
    ptsendtip)
      read -r -d '' unit_content <<-EOF || true
			[Unit]
			Description=Cardano Node - CNCLI PoolTool SendTip
			BindsTo=${CNODE_VNAME}.service
			After=${CNODE_VNAME}.service

			[Service]
			Type=simple
			Restart=on-failure
			RestartSec=120
			User=${USER}
			WorkingDirectory=${CNODE_HOME}/scripts
			ExecStart=/bin/bash -l -c "exec ${CNODE_HOME}/scripts/cncli.sh ptsendtip"
			KillSignal=SIGINT
			SuccessExitStatus=143
			SyslogIdentifier=${CNODE_VNAME}-cncli-ptsendtip
			TimeoutStopSec=30
			KillMode=control-group

			[Install]
			WantedBy=${CNODE_VNAME}.service
		EOF
      ;;
    *) return 1 ;;
  esac

  systemd_install_unit "${unit_name}" "${unit_content}" "${CNODE_HOME}/scripts/cncli.sh"
}

cncli_manage_systemd() {
  local action="${1:-}"
  local scope="${2:-core}"
  local component
  local -a components units

  mapfile -t components < <(cncli_systemd_components "${scope}") || return 1
  [[ ${#components[@]} -gt 0 ]] || return 1
  for component in "${components[@]}"; do
    units+=("$(cncli_systemd_unit_name "${component}")")
  done

  load_systemd_library || return 1
  case "${action}" in
    install)
      for component in "${components[@]}"; do
        cncli_install_systemd_unit "${component}" || return 1
      done
      systemd_daemon_reload &&
        systemd_enable_units "${units[@]}" &&
        echo "CNCLI ${scope} systemd units deployed successfully."
      ;;
    remove)
      systemd_remove_units --owner-token "${CNODE_HOME}/scripts/cncli.sh" "${units[@]}" &&
        echo "CNCLI ${scope} systemd units removed successfully."
      ;;
    status)
      systemd_status_units "${units[@]}"
      ;;
    *) usage ;;
  esac
}

######################################

# The schema is shared with amaru-leaderlog.sh and lives in the common env library.
createBlocklogDB() {
  if ! declare -F blocklogCreateDB >/dev/null; then
    echo "ERROR: the common env library is older than this cncli.sh, re-run guild-deploy.sh to update the scripts"
    return 1
  fi
  blocklogCreateDB
}

cncliDBinSync() { # getNodeMetrics expected to have been already run
  cncli_tip=$(sqlite3 "${CNCLI_DB}" "SELECT slot_number FROM chain ORDER BY slot_number DESC LIMIT 1;")
  cncli_sync_prog=$(echo "( ${cncli_tip} / ${slotnum} ) * 100" | bc -l)
  (( $(echo "${cncli_sync_prog} > 99.999" |bc -l) ))
}

getPoolVrfVkeyCborHex() {
  pool_vrf_vkey_cbox_hex=''
  if [[ -f ${POOL_VRF_VKEY} ]] && pool_vrf_vkey_cbox_hex=$(jq -er .cborHex "${POOL_VRF_VKEY}"); then
    pool_vrf_vkey_cbox_hex=${pool_vrf_vkey_cbox_hex:4} # strip 5820 from beginning
  else
    echo "ERROR: unable to locate the pools VRF vkey file or extract cbox hex string from: ${POOL_VRF_VKEY}"
    return 1
  fi
}

getLedgerData() { # getNodeMetrics expected to have been already run
  if ! stake_snapshot=$(${CCLI} query stake-snapshot --stake-pool-id ${POOL_ID} ${NETWORK_IDENTIFIER} 2>&1); then
    echo "ERROR: stake-snapshot query failed: ${stake_snapshot}"
    return 1
  fi
  pool_stake_mark=$(jq -r ".pools[\"${POOL_ID}\"].stakeMark" <<< ${stake_snapshot})
  active_stake_mark=$(jq -r .total.stakeMark <<< ${stake_snapshot})
  pool_stake_set=$(jq -r ".pools[\"${POOL_ID}\"].stakeSet" <<< ${stake_snapshot})
  active_stake_set=$(jq -r .total.stakeSet <<< ${stake_snapshot})
  return 0
}

getConsensus() {
  if isNumber "$1"; then
     getProtocolParamsHist "$(( $1 - 1 ))" || return 1
  else
     getProtocolParams || return 1
  fi
  if versionCheck "9.0" "${PROT_VERSION}"; then
    consensus="cpraos"
    stability_window_factor=3
  elif versionCheck "7.0" "${PROT_VERSION}"; then
    consensus="praos"
    stability_window_factor=2
  else
    consensus="tpraos"
    stability_window_factor=2
  fi
}

getKoiosData() {
  if ! stake_snapshot=$(curl -sSL -f "${KOIOS_API_HEADERS[@]}" -d _pool_bech32=${POOL_ID_BECH32} "${KOIOS_API}/pool_stake_snapshot" 2>&1); then
    echo "ERROR: Koios pool_stake_snapshot query failed: curl -sSL -f ${KOIOS_API_HEADERS[*]} -d _pool_bech32=${POOL_ID_BECH32} ${KOIOS_API}/pool_stake_snapshot"
    return 1
  fi
  read -ra stake_mark <<<"$(jq -r '.[] | select(.snapshot=="Mark") | [.pool_stake, .active_stake, .nonce] | @tsv' <<< ${stake_snapshot})"
  read -ra stake_set <<<"$(jq -r '.[] | select(.snapshot=="Set") | [.pool_stake, .active_stake, .nonce] | @tsv' <<< ${stake_snapshot})"
  pool_stake_mark=${stake_mark[0]}
  active_stake_mark=${stake_mark[1]}
  nonce_mark=${stake_mark[2]}
  pool_stake_set=${stake_set[0]}
  active_stake_set=${stake_set[1]}
  nonce_set=${stake_set[2]}
  return 0
}

#################################

# shellcheck disable=SC2120
cncliInit() {
  if renice_cmd="$(command -v renice)"; then ${renice_cmd} -n 19 $$ >/dev/null; fi
  [[ -z "${BATCH_AUTO_UPDATE}" ]] && BATCH_AUTO_UPDATE=N
  if ! command -v sqlite3 >/dev/null; then echo "ERROR: sqlite3 not found, please install before activating blocklog function" && exit 1; fi
  PARENT="$(dirname $0)"
  
  #######################################################
  # Version Check                                       #
  #######################################################
  clear
  
  if [[ ! -f "${PARENT}"/env ]]; then
    echo -e "\nCommon env file missing: ${PARENT}/env"
    echo -e "This is a mandatory prerequisite, please install with guild-deploy.sh or manually download from GitHub\n"
    exit 1
  fi
  
  . "${PARENT}"/env offline &>/dev/null # ignore any errors, re-sourced later
  
  if [[ ${UPDATE_CHECK} = Y && ${SKIP_UPDATE} != Y ]]; then

    echo "Checking for script updates..."

    if ! declare -F checkCommonRuntimeUpdates >/dev/null 2>&1; then
      echo -e "\nWARNING: Common runtime bundle updater is unavailable; skipping updates."
      echo "Re-run guild-deploy.sh before updating cncli.sh."
    else
      ENV_UPDATED=${BATCH_AUTO_UPDATE}
      if checkCommonRuntimeUpdates N; then
        common_update_status=0
      else
        common_update_status=$?
      fi
      case "${common_update_status}" in
        0) ;;
        1) ENV_UPDATED=Y ;;
        2) exit 1 ;;
      esac

      # check for cncli.sh update, unless a deployment holds the lock (3)
      if [[ ${common_update_status} -ne 3 ]]; then
        checkUpdate "${PARENT}"/cncli.sh "${ENV_UPDATED}"
        case $? in
          1) $0 "-u" "$@"; exit 0 ;; # re-launch script with same args skipping update check
          2) exit 1 ;;
        esac
      fi
    fi
  fi

  # source common env variables in case it was updated
  until . "${PARENT}"/env; do
    echo "sleeping for 10s and testing again..."
    sleep 10
  done

  test_koios

  TMP_DIR="${TMP_DIR}/cncli"
  if ! mkdir -p "${TMP_DIR}" 2>/dev/null; then echo "ERROR: Failed to create directory for temporary files: ${TMP_DIR}"; exit 1; fi
  
  [[ ! -f "${CNCLI}" ]] && echo -e "\nERROR: failed to locate cncli executable, please install with 'guild-deploy.sh'\n" && exit 1
  CNCLI_VERSION="$(${CNCLI} -V | cut -d' ' -f2)"
  CNODE_RELEASE_MANIFEST="${NODE_HOME:-${CNODE_HOME}}/files/cnode-release.json"
  if [[ ! -f "${CNODE_RELEASE_MANIFEST}" ||
        -L "${CNODE_RELEASE_MANIFEST}" ||
        ! -s "${CNODE_RELEASE_MANIFEST}" ]]; then
    echo "ERROR: cnode release metadata is missing or unsafe: ${CNODE_RELEASE_MANIFEST}"
    exit 1
  fi
  CNCLI_MINIMUM_VERSION="$(
    jq -er '
      select(
        .schemaVersion == 1 and
        .implementation == "cnode" and
        (.tools.cncli.minimumVersion | type == "string" and length > 0)
      ) |
      .tools.cncli.minimumVersion
    ' "${CNODE_RELEASE_MANIFEST}"
  )" || {
    echo "ERROR: invalid CNCLI compatibility metadata in ${CNODE_RELEASE_MANIFEST}"
    exit 1
  }
  if ! versionCheck "${CNCLI_MINIMUM_VERSION}" "${CNCLI_VERSION}"; then
    echo "ERROR: cncli ${CNCLI_VERSION} installed, minimum required version is ${CNCLI_MINIMUM_VERSION}, please upgrade!"
    exit 1
  fi
  
  [[ -z "${CNCLI_DIR}" ]] && CNCLI_DIR="${CNODE_HOME}/guild-db/cncli"
  if ! mkdir -p "${CNCLI_DIR}" 2>/dev/null; then echo "ERROR: Failed to create CNCLI DB directory: ${CNCLI_DIR}"; exit 1; fi
  CNCLI_DB="${CNCLI_DIR}/cncli.db"
  [[ -z "${CNODE_HOST}" ]] && CNODE_HOST="127.0.0.1"
  [[ -z "${SLEEP_RATE}" ]] && SLEEP_RATE=60
  [[ -z "${CONFIRM_SLOT_CNT}" ]] && CONFIRM_SLOT_CNT=600
  [[ -z "${CONFIRM_BLOCK_CNT}" ]] && CONFIRM_BLOCK_CNT=15
  [[ -z "${PT_HOST}" ]] && PT_HOST="127.0.0.1"
  [[ -z "${PT_PORT}" ]] && PT_PORT="${CNODE_PORT}"
  [[ -z "${PT_SENDSLOTS_START}" ]] && PT_SENDSLOTS_START=30
  PT_SENDSLOTS_START=$((PT_SENDSLOTS_START*60))
  [[ -z "${PT_SENDSLOTS_STOP}" ]] && PT_SENDSLOTS_STOP=60
  PT_SENDSLOTS_STOP=$((PT_SENDSLOTS_STOP*60))
  if [[ -d "${POOL_FOLDER}/${POOL_NAME}" ]]; then
    [[ -z "${POOL_ID}" && -f "${POOL_FOLDER}/${POOL_NAME}/${POOL_ID_FILENAME}" ]] && POOL_ID=$(cat "${POOL_FOLDER}/${POOL_NAME}/${POOL_ID_FILENAME}")
    [[ -z "${POOL_ID_BECH32}" && -f "${POOL_FOLDER}/${POOL_NAME}/${POOL_ID_FILENAME}-bech32" ]] && POOL_ID_BECH32=$(cat "${POOL_FOLDER}/${POOL_NAME}/${POOL_ID_FILENAME}-bech32")
    [[ -z "${POOL_VRF_SKEY}" ]] && POOL_VRF_SKEY="${POOL_FOLDER}/${POOL_NAME}/${POOL_VRF_SK_FILENAME}"
    [[ -z "${POOL_VRF_VKEY}" ]] && POOL_VRF_VKEY="${POOL_FOLDER}/${POOL_NAME}/${POOL_VRF_VK_FILENAME}"
  fi

  # export SHELLEY_TRANS_EPOCH to be seen by cncli
  export SHELLEY_TRANS_EPOCH

  return 0
}

#################################

cncliSync() {
  ${CNCLI} sync --host "${CNODE_HOST}" --network-magic "${NWMAGIC}" --port "${CNODE_PORT}" --db "${CNCLI_DB}" --shelley-genesis-hash "${GENESIS_HASH}"
}

#################################

cncliWriteSchedule() {
  local epoch=$1 sql result delay
  sql=$(cat) || return 1
  for delay in 0 2 5 10; do
    if (( delay > 0 )); then
      echo "WARN: SQLite lock saving epoch ${epoch}, retrying in ${delay}s" >&2
      sleep "${delay}" || return 1
    fi
    if result=$(sqlite3 -noheader -list -bail -cmd ".timeout 10000" "${BLOCKLOG_DB}" 2>&1 <<< "${sql}"); then
      if [[ ${result} =~ ^[1-9][0-9]*$ ]]; then
        echo "Pruning ${result} entries from blocklog db for epoch ${epoch}"
      fi
      return 0
    fi
    echo "${result}" >&2
    case ${result} in
      *"database is locked"*|*"database table is locked"*|*"database schema is locked"*|*"database is busy"*) ;;
      *) return 1 ;;
    esac
  done
  return 1
}

cncliLeaderlog() {
  echo "~ CNCLI Leaderlog started ~"
  createBlocklogDB || exit 1 # create db if needed
  [[ -z ${POOL_ID} || -z ${POOL_ID_BECH32} || -z ${POOL_VRF_SKEY} ]] && echo "'POOL_ID'/'POOL_ID_BECH32' and/or 'POOL_VRF_SKEY' not set in $(basename "$0"), exiting!" && exit 1
  
  while true; do
    if [[ ${SHELLEY_TRANS_EPOCH} -eq -1 ]]; then
      getNodeMetrics
      if ! getShelleyTransitionEpoch; then 
        echo "Failed to calculate shelley transition epoch, checking again in ${SLEEP_RATE}s"
        sleep ${SLEEP_RATE}
      else
        echo "Shelley transition epoch found: ${SHELLEY_TRANS_EPOCH}"
      fi
    else
      getNodeMetrics
      tip_diff=$(( $(getSlotTipRef) - slotnum ))
      if [[ ${tip_diff} -gt 300 ]]; then # Node considered in sync if less than 300 slots from theoretical tip
        echo "Node still syncing, ${tip_diff} slots from theoretical tip, checking again in ${SLEEP_RATE}s"
      elif ! cncliDBinSync; then
        echo "CNCLI still syncing [$(printf "%2.4f %%" ${cncli_sync_prog})], checking again in ${SLEEP_RATE}s"
      else
        break
      fi
      sleep ${SLEEP_RATE}
    fi
  done
  
  [[ ${subarg} != "force" ]] && echo "Node in sync, sleeping for ${SLEEP_RATE}s before running leaderlogs for current epoch" && sleep ${SLEEP_RATE}
  getNodeMetrics
  getConsensus
  curr_epoch=${epochnum}
  if [[ $(sqlite3 "${BLOCKLOG_DB}" "SELECT COUNT(*) FROM epochdata WHERE epoch=${curr_epoch};" 2>/dev/null) -eq 1 && ${subarg} != "force" ]]; then
    echo "Leaderlogs already calculated for epoch ${curr_epoch}, skipping!"
  else
    echo "Running leaderlogs for epoch ${curr_epoch}"
    if [[ -n ${KOIOS_API} ]]; then 
      getKoiosData || exit 1
    else
      getLedgerData || exit 1
    fi
    stake_param_current="--active-stake ${active_stake_set} --pool-stake ${pool_stake_set}"
    [[ -n "${nonce_set}" ]] && stake_param_current="${stake_param_current} --nonce ${nonce_set}"
    cncli_leaderlog=$(${CNCLI} leaderlog --consensus "${consensus}" --db "${CNCLI_DB}" --byron-genesis "${BYRON_GENESIS_JSON}" --shelley-genesis "${GENESIS_JSON}" --ledger-set current ${stake_param_current} --pool-id "${POOL_ID}" --pool-vrf-skey "${POOL_VRF_SKEY}" --tz UTC)
    if [[ $(jq -r .status <<< "${cncli_leaderlog}") != ok ]]; then
      error_msg=$(jq -r .errorMessage <<< "${cncli_leaderlog}")
      if [[ "${error_msg}" = "Query returned no rows" ]]; then
        echo "No leader slots found for epoch ${curr_epoch} :("
      else
        echo "ERROR: failure in leaderlog while running:"
        echo "${CNCLI} leaderlog --consensus ${consensus} --db ${CNCLI_DB} --byron-genesis ${BYRON_GENESIS_JSON} --shelley-genesis ${GENESIS_JSON} --ledger-set current ${stake_param_current} --pool-id ${POOL_ID} --pool-vrf-skey ${POOL_VRF_SKEY} --tz UTC"
        echo "Error message: ${error_msg}"
        exit 1
      fi
    else
      epoch_nonce=$(jq -r '.epochNonce' <<< "${cncli_leaderlog}")
      pool_id=$(jq -r '.poolId' <<< "${cncli_leaderlog}")
      sigma=$(jq -r '.sigma' <<< "${cncli_leaderlog}")
      d=$(jq -r '.d' <<< "${cncli_leaderlog}")
      epoch_slots_ideal=$(jq -r '.epochSlotsIdeal //0' <<< "${cncli_leaderlog}")
      max_performance=$(jq -r '.maxPerformance //0' <<< "${cncli_leaderlog}")
      active_stake=$(jq -r '.activeStake //0' <<< "${cncli_leaderlog}")
      total_active_stake=$(jq -r '.totalActiveStake //0' <<< "${cncli_leaderlog}")
      if ! assigned_slots=$(jq -ce '.assignedSlots | arrays' <<< "${cncli_leaderlog}"); then
        echo "ERROR: expected an assignedSlots array in leaderlog output for epoch ${curr_epoch}" >&2
        return 1
      fi
      if ! cncliWriteSchedule "${curr_epoch}" <<-EOF
				BEGIN IMMEDIATE;
				UPDATE OR IGNORE epochdata SET epoch_nonce = '${epoch_nonce}', sigma = '${sigma}', d = ${d}, epoch_slots_ideal = ${epoch_slots_ideal}, max_performance = ${max_performance}, active_stake = '${active_stake}', total_active_stake = '${total_active_stake}'
				WHERE epoch = ${curr_epoch} AND pool_id = '${pool_id}';
				INSERT OR IGNORE INTO epochdata (epoch, epoch_nonce, pool_id, sigma, d, epoch_slots_ideal, max_performance, active_stake, total_active_stake)
				VALUES (${curr_epoch}, '${epoch_nonce}', '${pool_id}', '${sigma}', ${d}, ${epoch_slots_ideal}, ${max_performance}, '${active_stake}', '${total_active_stake}');
				DELETE FROM blocklog WHERE epoch=${curr_epoch};
				SELECT changes();
				INSERT INTO blocklog (slot,at,slot_in_epoch,epoch,status)
				SELECT json_extract(value,'$.slot'), json_extract(value,'$.at'), json_extract(value,'$.slotInEpoch'), ${curr_epoch}, 'leader'
				FROM json_each('${assigned_slots//\'/\'\'}');
				COMMIT;
				EOF
      then
        echo "ERROR: could not save leader schedule for epoch ${curr_epoch}" >&2
        return 1
      fi
      block_cnt=0
      while read -r assigned_slot; do
        block_slot=$(jq -r '.slot' <<< "${assigned_slot}")
        block_at=$(jq -r '.at' <<< "${assigned_slot}")
        block_slot_in_epoch=$(jq -r '.slotInEpoch' <<< "${assigned_slot}")
        echo "LEADER: slot[${block_slot}] slotInEpoch[${block_slot_in_epoch}] at[${block_at}]"
        ((block_cnt++))
      done < <(jq -c '.assignedSlots[]' <<< "${cncli_leaderlog}" 2>/dev/null)
      echo "Leaderlog calculation for epoch[${curr_epoch}] completed and saved to blocklog DB"
      echo "Leaderslots: ${block_cnt} - Ideal slots for epoch based on active stake: ${epoch_slots_ideal} - Luck factor ${max_performance}%"
    fi
  fi
  
  while true; do
    [[ ${subarg} != "force" ]] && sleep ${SLEEP_RATE}
    getNodeMetrics
    getConsensus
    if ! cncliDBinSync; then # verify that cncli DB is still in sync
      echo "CNCLI DB out of sync :( [$(printf "%2.4f %%" ${cncli_sync_prog})] ... checking again in ${SLEEP_RATE}s"
      [[ ${subarg} = force ]] && sleep ${SLEEP_RATE}
      continue
    fi
    # firstSlotOfNextEpoch - stabilityWindow((3|4) * k / f)
    # due to issues with timing, calculation is moved one tick to 8/10 of epoch for pre conway, and 7/10 post conway.
    slot_for_next_nonce=$(echo "(${slotnum} - ${slot_in_epoch} + ${EPOCH_LENGTH}) - (${stability_window_factor} * ${BYRON_K} / ${ACTIVE_SLOTS_COEFF})" | bc)
    curr_epoch=${epochnum}
    next_epoch=$((curr_epoch+1))
    if [[ ${slotnum} -gt ${slot_for_next_nonce} ]]; then # Time to run leaderlogs for next epoch?
      if [[ $(sqlite3 "${BLOCKLOG_DB}" "SELECT COUNT(*) FROM epochdata WHERE epoch=${next_epoch};" 2>/dev/null) -eq 1 ]]; then # Leaderlogs already calculated for next epoch, skipping!
        if [[ -t 1 ]]; then # manual execution
          [[ ${subarg} != "force" ]] && echo "Leaderlogs already calculated for epoch ${next_epoch}, skipping!" && break
        else continue; fi
      fi
      echo "Running leaderlogs for next epoch[${next_epoch}]"
      if [[ -n ${KOIOS_API} ]]; then
        if ! getKoiosData; then sleep 60; continue; fi # Sleep for 1 min before retrying to query koios again in case of error
      else
        if ! getLedgerData; then sleep 300; continue; fi # Sleep for 5 min before retrying to query stake snapshot in case of error
      fi
      stake_param_next="--active-stake ${active_stake_mark} --pool-stake ${pool_stake_mark}"
      [[ -n "${nonce_mark}" ]] && stake_param_next="${stake_param_next} --nonce ${nonce_mark}"
      cncli_leaderlog=$(${CNCLI} leaderlog --consensus "${consensus}" --db "${CNCLI_DB}" --byron-genesis "${BYRON_GENESIS_JSON}" --shelley-genesis "${GENESIS_JSON}" --ledger-set next ${stake_param_next} --pool-id "${POOL_ID}" --pool-vrf-skey "${POOL_VRF_SKEY}" --tz UTC)
      if [[ $(jq -r .status <<< "${cncli_leaderlog}") != ok ]]; then
        error_msg=$(jq -r .errorMessage <<< "${cncli_leaderlog}")
        if [[ "${error_msg}" = "Query returned no rows" ]]; then
          echo "No leader slots found for epoch ${curr_epoch} :("
        else
          echo "ERROR: failure in leaderlog while running:"
          echo "${CNCLI} leaderlog --consensus ${consensus} --db ${CNCLI_DB} --byron-genesis ${BYRON_GENESIS_JSON} --shelley-genesis ${GENESIS_JSON} --ledger-set next ${stake_param_next} --pool-id ${POOL_ID} --pool-vrf-skey ${POOL_VRF_SKEY} --tz UTC"
          echo "Error message: ${error_msg}"
        fi
      else
        epoch_nonce=$(jq -r '.epochNonce' <<< "${cncli_leaderlog}")
        pool_id=$(jq -r '.poolId' <<< "${cncli_leaderlog}")
        sigma=$(jq -r '.sigma' <<< "${cncli_leaderlog}")
        d=$(jq -r '.d' <<< "${cncli_leaderlog}")
        epoch_slots_ideal=$(jq -r '.epochSlotsIdeal //0' <<< "${cncli_leaderlog}")
        max_performance=$(jq -r '.maxPerformance //0' <<< "${cncli_leaderlog}")
        active_stake=$(jq -r '.activeStake //0' <<< "${cncli_leaderlog}")
        total_active_stake=$(jq -r '.totalActiveStake //0' <<< "${cncli_leaderlog}")
        if ! assigned_slots=$(jq -ce '.assignedSlots | arrays' <<< "${cncli_leaderlog}"); then
          echo "ERROR: expected an assignedSlots array in leaderlog output for epoch ${next_epoch}" >&2
          [[ -t 1 || ${subarg} = force ]] && return 1
          continue
        fi
        if ! cncliWriteSchedule "${next_epoch}" <<-EOF
					BEGIN IMMEDIATE;
					UPDATE OR IGNORE epochdata SET epoch_nonce = '${epoch_nonce}', sigma = '${sigma}', d = ${d}, epoch_slots_ideal = ${epoch_slots_ideal}, max_performance = ${max_performance}, active_stake = '${active_stake}', total_active_stake = '${total_active_stake}'
					WHERE epoch = ${next_epoch} AND pool_id = '${pool_id}';
					INSERT OR IGNORE INTO epochdata (epoch, epoch_nonce, pool_id, sigma, d, epoch_slots_ideal, max_performance, active_stake, total_active_stake)
					VALUES (${next_epoch}, '${epoch_nonce}', '${pool_id}', '${sigma}', ${d}, ${epoch_slots_ideal}, ${max_performance}, '${active_stake}', '${total_active_stake}');
					DELETE FROM blocklog WHERE epoch=${next_epoch};
					SELECT changes();
					INSERT INTO blocklog (slot,at,slot_in_epoch,epoch,status)
					SELECT json_extract(value,'$.slot'), json_extract(value,'$.at'), json_extract(value,'$.slotInEpoch'), ${next_epoch}, 'leader'
					FROM json_each('${assigned_slots//\'/\'\'}');
					COMMIT;
					EOF
        then
          echo "ERROR: could not save leader schedule for epoch ${next_epoch}" >&2
          [[ -t 1 || ${subarg} = force ]] && return 1
          continue
        fi
        block_cnt=0
        while read -r assigned_slot; do
          block_slot=$(jq -r '.slot' <<< "${assigned_slot}")
          block_at=$(jq -r '.at' <<< "${assigned_slot}")
          block_slot_in_epoch=$(jq -r '.slotInEpoch' <<< "${assigned_slot}")
          echo "LEADER: slot[${block_slot}] slotInEpoch[${block_slot_in_epoch}] at[${block_at}]"
          ((block_cnt++))
        done < <(jq -c '.assignedSlots[]' <<< "${cncli_leaderlog}" 2>/dev/null)
        echo "Leaderlog calculation for next epoch[${next_epoch}] completed and saved to blocklog DB"
        echo "Leaderslots: ${block_cnt} - Ideal slots for epoch based on active stake: ${epoch_slots_ideal} - Luck factor ${max_performance}%"
      fi
    fi
    [[ -t 1 ]] && break # manual execution of script in tty mode, exit after first run
  done
}

#################################

cncliValidate() {
  echo "~ CNCLI Block Validation started ~"
  if ! getPoolVrfVkeyCborHex; then exit 1; fi # We need this to properly validate block
  createBlocklogDB || exit 1 # create db if needed
  cncliRefreshDetailVrf
  getNodeMetrics
  if ! getShelleyTransitionEpoch; then echo "ERROR: failed to calculate shelley transition epoch" && exit 1; fi
  # The node's journal adds what CNCLI can't see: blocks the node forged that
  # never reached CNCLI, why a slot was not forged, how long forging took and
  # when competing blocks arrived. Validation works without it.
  CNCLI_NODE_UNIT="${NODE_SERVICE:-${CNODE_VNAME}}"
  if blocklogJournalReadable "${CNCLI_NODE_UNIT}"; then
    CNCLI_JOURNAL=Y
  else
    CNCLI_JOURNAL=N
    echo "WARN: the journal of ${CNCLI_NODE_UNIT} is not readable by ${USER}: forge and arrival times, and blocks forged but never seen by CNCLI, are not recorded."
    echo "      Add ${USER} to the systemd-journal group, or re-install the CNCLI units with 'cncli.sh -d', which run validate with that group."
  fi
  if [[ -n ${subarg} ]]; then
    if ! cncliDBinSync; then # verify that cncli DB is still in sync
      echo "CNCLI DB out of sync :( [$(printf "%2.4f %%" ${cncli_sync_prog})] ... check cncli sync service!"
      exit 1
    fi
    tip_diff=$(( $(getSlotTipRef) - slotnum ))
    [[ ${tip_diff} -gt 300 ]] && echo "ERROR: node still syncing, ${tip_diff} slots from theoretical tip" && exit 1
    epoch=0
    epoch_selection=""
    if [[ ${subarg} =~ ^[0-9]+$ ]]; then
      epoch_selection="WHERE epoch = ${subarg}"
    elif [[ ${subarg} != "all" ]]; then
      echo "ERROR: unknown argument passed to validate command, valid options incl the string 'all' or the epoch number to validate"
      exit 1
    fi
    epoch_blocks=$(sqlite3 "${BLOCKLOG_DB}" "SELECT epoch, slot, status, hash FROM blocklog ${epoch_selection} ORDER BY slot;")
    if [[ -n ${epoch_blocks} ]]; then
      while IFS='|' read -r block_epoch block_slot block_status block_hash; do
        [[ ${epoch} -ne ${block_epoch} ]] && echo -e "> Validating epoch ${FG_GREEN}${block_epoch}${NC}" && epoch=${block_epoch}
        [[ ${block_status} != invalid ]] && block_status="leader" # reset status to leader to re-validate all non invalid blocks
        validateBlock
      done < <(printf '%s\n' "${epoch_blocks}")
    fi
  elif [[ -n ${subarg} ]]; then
    echo "ERROR: unknown argument passed to validate subcommand" && usage
  else
    while true; do
      sleep ${SLEEP_RATE}
      getNodeMetrics
      if ! cncliDBinSync; then # verify that cncli DB is still in sync
        echo "CNCLI DB out of sync :( [$(printf "%2.4f %%" ${cncli_sync_prog})] ... checking again in ${SLEEP_RATE}s"
        continue
      fi
      curr_epoch=${epochnum}
      # Check previous epoch as well at start of current epoch
      [[ ${slot_in_epoch} -lt $(( CONFIRM_SLOT_CNT * 6 )) ]] && prev_epoch=$((curr_epoch-1)) || prev_epoch=${curr_epoch}
      epoch_blocks=$(sqlite3 "${BLOCKLOG_DB}" "SELECT epoch, slot, status, hash FROM blocklog WHERE epoch BETWEEN ${prev_epoch} and ${curr_epoch} ORDER BY slot;")
      if [[ -n ${epoch_blocks} ]]; then
        while IFS='|' read -r block_epoch block_slot block_status block_hash; do
          validateBlock
        done < <(printf '%s\n' "${epoch_blocks}")
      fi
    done
  fi
}

# Rows of the CNCLI chain table, as
# 0 block_number | 1 slot | 2 hash | 3 prev_hash | 4 node_vkey | 5 tie-break VRF | 6 orphaned | 7 node_vrf_vkey | 8 block_size
# $1 = the rest of the query after FROM chain
# The tie-break VRF decides a slot battle: cardano-node keeps the block with the
# lower VRF output of its header, before the range extension that gives the
# leader value (pTieBreakVRFValue in ouroboros-consensus). From Babbage on that
# is block_vrf_0 (64 bytes); CNCLI's leader_vrf_0 is then the 32-byte leader
# value, which says nothing about the tie. Before Babbage, leader_vrf_0 was the
# 64-byte output the node compared.
cncliChainRows() {
  sqlite3 -cmd ".timeout 5000" "${CNCLI_DB}" "SELECT block_number, slot_number, hash, prev_hash, node_vkey, CASE WHEN block_vrf_0 <> '' THEN block_vrf_0 ELSE leader_vrf_0 END, orphaned, node_vrf_vkey, block_size FROM chain $1;" 2>/dev/null
}

# Block details written before cncli.sh read the tie-break VRF hold CNCLI's
# 32-byte leader values. Replace them with the blocks' tie-break VRF from the
# CNCLI chain table, or clear them when it no longer has the block. A no-op
# once no such value is left.
cncliRefreshDetailVrf() {
  local quote="'" cncli_db
  cncli_db="${CNCLI_DB//${quote}/${quote}${quote}}"
  sqlite3 -bail -cmd ".timeout 10000" "${BLOCKLOG_DB}" "
    ATTACH DATABASE '${cncli_db}' AS c;
    BEGIN IMMEDIATE;
    UPDATE main.blockdetail SET vrf = IFNULL((SELECT CASE WHEN block_vrf_0 <> '' THEN block_vrf_0 ELSE leader_vrf_0 END FROM c.chain WHERE c.chain.hash = main.blockdetail.hash LIMIT 1), '')
      WHERE length(vrf) = 64;
    UPDATE main.blockdetail SET winner_vrf = IFNULL((SELECT CASE WHEN block_vrf_0 <> '' THEN block_vrf_0 ELSE leader_vrf_0 END FROM c.chain WHERE c.chain.hash = main.blockdetail.winner_hash LIMIT 1), '')
      WHERE length(winner_vrf) = 64;
    COMMIT;" >/dev/null || echo "WARN: could not replace the leader VRF values of older block details in ${BLOCKLOG_DB}"
}

# $1 = name of an array for the first row, $2 = the rest of the query after FROM chain
cncliChainRow() {
  local -n _chain_row="$1"
  _chain_row=()
  IFS='|' read -ra _chain_row < <(cncliChainRows "$2 LIMIT 1") || true
}

# Pool id of a block issuer: bech32 when the bech32 tool is installed, else hex.
# $1 = node_vkey (cold verification key in hex)
cncliPoolOf() {
  local hex bech
  [[ ${CNCLI_POOLS@a} == *A* ]] || declare -gA CNCLI_POOLS=()
  if [[ -z ${CNCLI_POOLS[$1]+set} ]]; then
    CNCLI_POOLS[$1]=''
    if hex=$(blocklogPoolIdFromVkey "$1"); then
      bech=$(blocklogPoolBech32 "${hex}") || bech=''
      CNCLI_POOLS[$1]="${bech:-${hex}}"
    fi
  fi
  printf '%s' "${CNCLI_POOLS[$1]}"
}

# What the node logged for one led slot (cardano-node Forge.Loop traces).
# Sets forge_kind (the last trace that tells why a block was or wasn't made,
# empty when the node only forged), forge_hash, forge_parent, forge_block and
# forge_ms (milliseconds after the slot started).
cncliForgeRecord() {
  local slot="$1" start
  forge_kind=''; forge_hash=''; forge_parent=''; forge_block=''; forge_ms=''
  [[ ${CNCLI_JOURNAL} = Y ]] || return 0
  start=$(blocklogSlotStartMs "${slot}") || return 0
  IFS='|' read -r forge_kind forge_hash forge_parent forge_block forge_ms < <(
    blocklogJournalWindow "${CNCLI_NODE_UNIT}" $(( start / 1000 - 5 )) $(( start / 1000 + 60 )) |
      grep -F '"ns":"Forge.Loop.' | grep -F "\"slot\":${slot}" | sed 's/^[^{]*//' |
      jq -rs --argjson slot "${slot}" --argjson start "${start}" '
        def ms: (.at | capture("^(?<s>[^.Z]+)(\\.(?<f>[0-9]+))?Z$")) as $t
          | (($t.s + "Z") | fromdateiso8601) * 1000 + ((($t.f // "") + "000")[0:3] | tonumber);
        map(select(.data.slot? == $slot)) as $events
        | ($events | map(select(.ns == "Forge.Loop.ForgedBlock")) | first) as $forged
        | [ ($events | map(.ns | sub("^Forge\\.Loop\\."; ""))
              | map(select(IN("NodeIsLeader","ForgedBlock","AdoptedBlock","StartLeadershipCheck","NodeNotLeader",
                  "BlockContext","LedgerState","LedgerView","ForgeTickedLedgerState","ForgingMempoolSnapshot") | not))
              | last // ""),
            ($forged.data.block // ""), ($forged.data.blockPrev // ""), ($forged.data.blockNo // ""),
            (if $forged then (($forged | ms) - $start) else "" end) ]
        | map(tostring) | join("|")' 2>/dev/null)
}

# When each block's header first reached the node, in milliseconds after the
# block's own slot started (ChainSync.Client.DownloadedHeader), or else when
# its body was fetched (BlockFetch.Client.CompletedBlockFetch). The header is
# what propagates: a node fetches the body of a fork only once it wants that
# chain, which can be many seconds later. A block our node forged is neither.
# $1 = from (unix seconds), $2 = until (unix seconds), $3.. = block hashes
# Sets BLOCK_ARRIVAL[hash]
cncliArrivals() {
  local from="$1" to="$2" hash ms byron_slots
  local -a patterns=()
  shift 2
  declare -gA BLOCK_ARRIVAL=()
  [[ ${CNCLI_JOURNAL} = Y ]] || return 0
  for hash in "$@"; do [[ ${hash} =~ ^[0-9a-f]{64}$ ]] && patterns+=(-e "${hash}"); done
  (( ${#patterns[@]} > 0 )) || return 0
  byron_slots=$(( SHELLEY_TRANS_EPOCH * BYRON_EPOCH_LENGTH ))
  while IFS='|' read -r hash ms; do
    [[ ${hash} =~ ^[0-9a-f]{64}$ && ${ms} =~ ^-?[0-9]+$ ]] && BLOCK_ARRIVAL[${hash}]="${ms}"
  done < <(
    blocklogJournalWindow "${CNCLI_NODE_UNIT}" "${from}" "${to}" |
      grep -F "${patterns[@]}" | grep -E 'DownloadedHeader|CompletedBlockFetch' | sed 's/^[^{]*//' |
      jq -rs --argjson base $(( byron_slots * BYRON_SLOT_LENGTH + SHELLEY_GENESIS_START_SEC * 1000 )) \
        --argjson byron "${byron_slots}" --argjson slot_ms $(( SLOT_LENGTH * 1000 )) '
        def ms: (.at | capture("^(?<s>[^.Z]+)(\\.(?<f>[0-9]+))?Z$")) as $t
          | (($t.s + "Z") | fromdateiso8601) * 1000 + ((($t.f // "") + "000")[0:3] | tonumber);
        (map(select(.ns == "ChainSync.Client.DownloadedHeader" and (.data.slot | type) == "number")
           | {block: .data.block, ms: (ms - ($base + (.data.slot - $byron) * $slot_ms)), header: true}) +
         map(select(.ns == "BlockFetch.Client.CompletedBlockFetch" and (.data.delay | type) == "number")
           | {block: .data.block, ms: (.data.delay * 1000 | round), header: false}))
        | group_by(.block)[]
        | (map(select(.header)) | if length > 0 then . else null end) as $headers
        | "\(.[0].block)|\(($headers // .) | map(.ms) | min | round)"' 2>/dev/null)
}

# Record the blockdetail row of block_slot: our block, the block that won the
# slot or height, the blocks before and after it on the final chain, and when
# our node saw them. Uses our_* and winner from validateBlock.
# $1 = reason
cncliSaveDetail() {
  local reason="$1" role from to first last slot_ms slot pool
  local -a prev=() next=() pools=()
  local -A stored=() rows=()
  local -A detail=([slot]="${block_slot}" [reason]="${reason}" [source]=cncli)
  declare -gA BLOCK_ARRIVAL=()
  blocklogLoadDetail stored "${block_slot}"
  if [[ -n ${our_hash} ]]; then
    detail[hash]="${our_hash}"
    detail[parent]="${our_parent}"
    detail[block]="${our_height}"
    [[ -z ${our_vrf} ]] || detail[vrf]="${our_vrf}"
  fi
  [[ -z ${forge_ms} ]] || detail[forge_ms]="${forge_ms}"
  # The blocks around ours on the final chain: by height when we forged, else by slot.
  if [[ ${our_height} =~ ^[0-9]+$ ]]; then
    cncliChainRow prev "WHERE block_number = $(( our_height - 1 )) AND orphaned = 0"
    cncliChainRow next "WHERE block_number = $(( our_height + 1 )) AND orphaned = 0"
  else
    cncliChainRow prev "WHERE slot_number < ${block_slot} AND orphaned = 0 ORDER BY slot_number DESC"
    cncliChainRow next "WHERE slot_number > ${block_slot} AND orphaned = 0 ORDER BY slot_number"
  fi
  rows[winner]="${winner[*]:+${winner[0]}|${winner[1]}|${winner[2]}|$(cncliPoolOf "${winner[4]}")|${winner[5]}}"
  rows[prev]="${prev[*]:+${prev[0]}|${prev[1]}|${prev[2]}|$(cncliPoolOf "${prev[4]}")|}"
  rows[next]="${next[*]:+${next[0]}|${next[1]}|${next[2]}|$(cncliPoolOf "${next[4]}")|}"
  first="${block_slot}"; last="${block_slot}"
  for role in winner prev next; do
    IFS='|' read -r _ slot _ pool _ <<< "${rows[${role}]}"
    [[ ${slot} =~ ^[0-9]+$ ]] || continue
    (( slot < first )) && first="${slot}"
    (( slot > last )) && last="${slot}"
    pools+=("${pool}")
  done
  if slot_ms=$(blocklogSlotStartMs "${first}"); then
    from=$(( slot_ms / 1000 - 5 ))
    slot_ms=$(blocklogSlotStartMs "${last}")
    to=$(( slot_ms / 1000 + 120 ))
    (( to - from <= 3600 )) || to=$(( from + 3600 ))
    cncliArrivals "${from}" "${to}" "${winner[2]:-}" "${prev[2]:-}" "${next[2]:-}"
  fi
  blocklogPoolTickers "${pools[@]}"
  for role in winner prev next; do
    blocklogFillRole detail stored "${role}" "${rows[${role}]}"
  done
  blocklogSaveDetail detail || echo "WARN: failed to save the block details of slot ${block_slot}"
}

validateBlock() {
  local -a row=() block_data=() stolen_data=() winner=() canon=()
  local our_hash='' our_parent='' our_height='' our_vrf='' parent_on_chain='' new_status reason
  local -A stored=()
  [[ ${block_status} = invalid ]] && return
  [[ ${block_status} = leader || ${block_status} = adopted ]] || return
  [[ ${block_slot} -gt ${slotnum} ]] && return # block in the future, skip
  slot_cnt=0; slot_ok_cnt=0; slot_stolen_cnt=0
  while IFS='|' read -ra row; do
    (( ${#row[@]} >= 9 )) || continue
    if [[ ${row[7]} = "${pool_vrf_vkey_cbox_hex}" ]]; then
      ((slot_cnt++))
      if [[ ${row[6]} -eq 0 ]]; then
        ((slot_ok_cnt++)); block_data=( "${row[@]}" ) # non orphaned block found for our pool, set as block_data
      elif [[ ${#block_data[@]} -eq 0 ]]; then
        block_data=( "${row[@]}" ) # block found but orphaned and block_data empty, set block_data to this block for now
      fi
    elif [[ ${row[6]} -eq 0 ]]; then
      ((slot_stolen_cnt++)); stolen_data=( "${row[@]}" )
    fi
  done < <(cncliChainRows "WHERE slot_number = ${block_slot}")

  # What the node logged when it led the slot, read once and kept in blockdetail.
  blocklogLoadDetail stored "${block_slot}"
  if [[ ${stored[hash]:-} =~ ^[0-9a-f]{64}$ ]]; then
    forge_kind="${stored[reason]:-}"; forge_hash="${stored[hash]}"; forge_parent="${stored[parent]:-}"
    forge_block="${stored[block]:-}"; forge_ms="${stored[forge_ms]:-}"
    [[ ${forge_kind} = ForgedInvalidBlock ]] || forge_kind=''
  else
    cncliForgeRecord "${block_slot}"
    # An older run read why the slot was missed, before the journal rotated.
    [[ -n ${forge_kind} || ${stored[reason]:-} == slot_battle ]] || forge_kind="${stored[reason]:-}"
  fi
  if [[ ${#block_data[@]} -gt 0 ]]; then
    our_height="${block_data[0]}"; our_hash="${block_data[2]}"; our_parent="${block_data[3]}"; our_vrf="${block_data[5]}"
  elif [[ ${forge_hash} =~ ^[0-9a-f]{64}$ ]]; then # forged, but CNCLI never saw the block
    our_height="${forge_block}"; our_hash="${forge_hash}"; our_parent="${forge_parent}"
  fi

  if [[ $((block_slot + CONFIRM_SLOT_CNT)) -ge ${slotnum} ]]; then # Not old enough to confirm but slot time has passed
    if [[ ${block_status} = leader && ${slot_cnt} -gt 0 ]]; then # Leader status and block found in cncli db, update block data and set status adopted
      echo "ADOPTED: Leader for slot '${block_slot}' and adopted by chain, waiting for confirmation"
      sqlite3 "${BLOCKLOG_DB}" "UPDATE blocklog SET status = 'adopted', slot_in_epoch = $(getSlotInEpochFromSlot ${block_slot} ${block_epoch}), block = ${block_data[0]}, at = '$(getDateFromSlot ${block_slot})', hash = '${block_data[2]}', size = ${block_data[8]} WHERE slot = ${block_slot};"
    fi
    if [[ -n ${our_hash} && -z ${stored[hash]:-} ]]; then # keep what the journal said while it still has it
      local -A early=([slot]="${block_slot}" [source]=cncli [reason]="${forge_kind}" [hash]="${our_hash}" [parent]="${our_parent}" [block]="${our_height}" [forge_ms]="${forge_ms}")
      [[ -z ${our_vrf} ]] || early[vrf]="${our_vrf}"
      blocklogSaveDetail early || true
    fi
    return
  fi

  if [[ ${slot_cnt} -eq 0 && ${forge_kind} = ForgedInvalidBlock ]]; then
    echo "INVALID: Leader for slot '${block_slot}' but the node forged an invalid block, see its journal around $(getDateFromSlot ${block_slot})"
    sqlite3 "${BLOCKLOG_DB}" "UPDATE blocklog SET status = 'invalid' WHERE slot = ${block_slot};"
    cncliSaveDetail ForgedInvalidBlock
    return
  fi

  if [[ -z ${our_hash} ]]; then # we didn't forge a block for this slot, or the node's journal can't tell
    if [[ ${slot_stolen_cnt} -eq 0 ]]; then # no other pool has a valid block for this slot either
      echo "MISSED: Leader for slot '${block_slot}' but not found in cncli db and no other pool has made a valid block for this slot${forge_kind:+ (node: ${forge_kind})}"
      new_status="missed"; reason="${forge_kind}"
    else # another pool has a valid block for this slot in cncli db
      echo "STOLEN: Leader for slot '${block_slot}' but \"stolen\" by another pool due to bad luck (lower VRF output) :("
      new_status="stolen"; reason="slot_battle"; winner=( "${stolen_data[@]}" )
    fi
    sqlite3 "${BLOCKLOG_DB}" "UPDATE blocklog SET status = '${new_status}' WHERE slot = ${block_slot};"
    cncliSaveDetail "${reason}"
    return
  fi

  # We forged a block: wait until enough blocks are built on top before deciding.
  [[ ${our_height} =~ ^[0-9]+$ && $((blocknum - our_height)) -lt ${CONFIRM_BLOCK_CNT} ]] && return
  if [[ ${slot_ok_cnt} -gt 0 ]]; then # our block not marked as orphaned :)
    echo "CONFIRMED: Leader for slot '${block_slot}' and match found in CNCLI DB for this slot with pool's VRF public key"
    [[ ${slot_cnt} -gt 1 ]] && echo "           WARNING!! Adversarial fork created, multiple blocks created for the same slot by the same pool :("
    new_status="confirmed"; reason=''
  else # our block is not on the final chain :(
    if [[ ${our_height} =~ ^[0-9]+$ ]]; then
      cncliChainRow canon "WHERE block_number = ${our_height} AND orphaned = 0"
    fi
    if [[ ${our_parent} =~ ^[0-9a-f]{64}$ ]]; then
      parent_on_chain=$(sqlite3 "${CNCLI_DB}" "SELECT CASE WHEN SUM(orphaned = 0) > 0 THEN 'Y' WHEN COUNT(*) > 0 THEN 'N' ELSE '' END FROM chain WHERE hash = '${our_parent}';" 2>/dev/null)
    fi
    blocklogClassifyLost "$( [[ ${slot_stolen_cnt} -gt 0 ]] && echo Y || echo N )" "${our_parent}" "${canon[3]:-}" "${parent_on_chain}"
    new_status="${BLOCKLOG_STATUS}"; reason="${BLOCKLOG_REASON}"
    case ${new_status} in
      stolen)
        echo "STOLEN: Leader for slot '${block_slot}' but \"stolen\" by another pool due to bad luck (lower VRF output) :("
        winner=( "${stolen_data[@]}" ) ;;
      heightbattle)
        echo "HEIGHT BATTLE: Leader for slot '${block_slot}' but another pool's block in slot ${canon[1]} on the same parent won height ${our_height} :("
        winner=( "${canon[@]}" ) ;;
      *)
        if [[ ${slot_cnt} -eq 0 ]]; then
          echo "GHOSTED: Leader for slot '${block_slot}' and block forged but never seen by CNCLI, and no other pool has a confirmed block for this slot"
        else
          echo "GHOSTED: Leader for slot '${block_slot}' and block adopted but later orphaned. No other pool with a confirmed block for this slot${reason:+, it was built on a block that lost a fork}"
        fi
        winner=( "${canon[@]}" ) ;;
    esac
  fi
  sqlite3 "${BLOCKLOG_DB}" "UPDATE blocklog SET status = '${new_status}', slot_in_epoch = $(getSlotInEpochFromSlot ${block_slot} ${block_epoch}), block = ${our_height:-0}, at = '$(getDateFromSlot ${block_slot})', hash = '${our_hash}', size = ${block_data[8]:-0} WHERE slot = ${block_slot};"
  cncliSaveDetail "${reason}"
}

#################################

cncliInitBlocklogDB() {
  [[ "${PROTOCOL}" != "Cardano" ]] && echo "ERROR: protocol not Cardano mode, not a valid network" && exit 1
  if ! getPoolVrfVkeyCborHex; then exit 1; fi
  getNodeMetrics
  if ! getShelleyTransitionEpoch; then echo "ERROR: failed to calculate shelley transition epoch" && exit 1; fi
  if ! cncliDBinSync; then # verify that cncli DB is still in sync
    echo "CNCLI DB out of sync :( [$(printf "%2.4f %%" ${cncli_sync_prog})] ... check cncli sync service!"
    exit 1
  fi
  tip_diff=$(( $(getSlotTipRef) - slotnum ))
  [[ ${tip_diff} -gt 300 ]] && echo "ERROR: node still syncing, ${tip_diff} slots from theoretical tip" && exit 1
  createBlocklogDB || exit 1 # create db if needed
  echo "Looking for blocks made by pool..."
  block_cnt=0
  cncli_blocks=$(sqlite3 "${CNCLI_DB}" "SELECT block_number, slot_number, hash, block_size FROM chain WHERE node_vrf_vkey = '${pool_vrf_vkey_cbox_hex}' ORDER BY slot_number;")
  if [[ -n ${cncli_blocks} ]]; then
    while IFS='|' read -r block_number slot_number block_hash block_size; do
      # Calculate epoch, at and slot_in_epoch
      epoch=$(getEpochFromSlot ${slot_number})
      at=$(getDateFromSlot ${slot_number})
      slot_in_epoch=$(getSlotInEpochFromSlot ${slot_number} ${epoch})
      sqlite3 ${BLOCKLOG_DB} <<-EOF
				UPDATE OR IGNORE blocklog SET at = '${at}', epoch = ${epoch}, block = ${block_number}, slot_in_epoch = ${slot_in_epoch}, hash = '${block_hash}', size = ${block_size}, status = 'adopted'
				WHERE slot = ${slot_number};
				INSERT OR IGNORE INTO blocklog (slot, at, epoch, block, slot_in_epoch, hash, size, status)
				VALUES (${slot_number}, '${at}', ${epoch}, ${block_number}, ${slot_in_epoch}, '${block_hash}', ${block_size}, 'adopted');
				EOF
      ((block_cnt++))
    done < <(printf '%s\n' "${cncli_blocks}")
  fi
  if [[ ${block_cnt} -eq 0 ]]; then
    echo "No blocks found :("
  else
    echo "Successfully added/updated ${block_cnt} blocks in blocklog DB!"
    echo "Validating all blocks..."
    subarg="all"
    cncliValidate
  fi
}

#################################

cncliMetrics() {
  if [[ ${subarg} = "deploy" ]]; then
    deployMonitoringAgent
    return
  elif [[ ${subarg} = "serve" ]]; then
    if ! command -v socat >/dev/null; then
      echo "ERROR: socat not installed, please first run cncli.sh metrics deploy to install socat and deploy service, or manually install socat."
      return
    fi
    socat TCP-LISTEN:${CNCLI_PROM_PORT:-12799},reuseaddr,fork SYSTEM:"echo HTTP/1.1 200 OK;SERVED=true bash ${CNODE_HOME}/scripts/cncli.sh metrics;"
    return
  fi
  getNodeMetrics
  getBlocklogMetrics ${epochnum}
}

deployMonitoringAgent() {
  # Install socat if needed to allow metrics operation to listen on port
  if ! command -v socat >/dev/null; then
    echo -e "Installing socat .."
    if command -v apt-get >/dev/null; then
      sudo apt-get -y install socat >/dev/null || err_exit "'sudo apt-get -y install socat' failed!"
    elif command -v dnf >/dev/null; then
      sudo dnf -y install socat >/dev/null || err_exit "'sudo dnf -y install socat' failed!"
    else
      err_exit "'socat' not found in \$PATH, needed to for node exporter monitoring!"
    fi
  fi
  echo -e "[Re]Installing CNCLI Monitoring Agent service.."
  sudo bash -c "cat <<-EOF > /etc/systemd/system/${CNODE_VNAME}-cncli-exporter.service
[Unit]
Description=CNCLI Metrics Exporter
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
Restart=always
RestartSec=5
User=${USER}
WorkingDirectory=${CNODE_HOME}/scripts
ExecStart=/bin/bash -l -c \"exec ${CNODE_HOME}/scripts/cncli.sh metrics serve\"
KillSignal=SIGINT
SuccessExitStatus=143
SyslogIdentifier=${CNODE_VNAME}_cncli_exporter
TimeoutStopSec=5
KillMode=mixed

[Install]
WantedBy=multi-user.target
EOF"
  sudo systemctl daemon-reload && sudo systemctl enable ${CNODE_VNAME}-cncli-exporter.service &>/dev/null && sudo systemctl restart ${CNODE_VNAME}-cncli-exporter.service &>/dev/null
  echo -e "Done!!"
}

getBlocklogMetrics() {
  shopt -s expand_aliases
  if [[ ${SERVED} = true ]]; then
    echo "Content-type: text/plain" # Tells the browser what kind of content to expect
    echo "" # request body starts from this empty line
  fi

  cncli_error_code=0
  next_leader_time_utc=0
  next_next_leader_time_utc=0
  leader=0
  ideal=0
  luck=0
  adopted_total=0
  confirmed_total=0
  missed_total=0
  ghosted_total=0
  stolen_total=0
  heightbattle_total=0
  invalid_total=0
  adopted_max_consec=0
  confirmed_max_consec=0
  missed_max_consec=0
  ghosted_max_consec=0
  stolen_max_consec=0
  heightbattle_max_consec=0
  invalid_max_consec=0

  [[ -z "${CNCLI_DIR}" ]] && CNCLI_DIR="${CNODE_HOME}/guild-db/cncli"
  CNCLI_DB="${CNCLI_DIR}/cncli.db"
  
  unset cncli_error
  if [[ ! -f "${BLOCKLOG_DB}" ]]; then
    cncli_error="ERROR: blocklog database not found: ${BLOCKLOG_DB}" && cncli_error_code=1
  elif ! cncliDBinSync; then
    cncli_error="CNCLI DB out of sync :( [$(printf "%2.4f %%" ${cncli_sync_prog})]" && cncli_error_code=1
  else
    for status_type in $(sqlite3 "${BLOCKLOG_DB}" "SELECT status, COUNT(status) FROM blocklog WHERE epoch=${epochnum} GROUP BY status;" 2>/dev/null); do
      IFS='|' read -ra status <<< ${status_type}; unset IFS
      case ${status[0]} in
        invalid) invalid_total=${status[1]} ;;
        missed) missed_total=${status[1]} ;;
        ghosted) ghosted_total=${status[1]} ;;
        stolen) stolen_total=${status[1]} ;;
        heightbattle) heightbattle_total=${status[1]} ;;
        confirmed) confirmed_total=${status[1]} ;;
        adopted) adopted_total=${status[1]} ;;
        leader) leader=${status[1]} ;;
      esac
    done
    adopted_total=$(( adopted_total + confirmed_total ))
    leader=$(( leader + adopted_total + invalid_total + missed_total + ghosted_total + stolen_total + heightbattle_total ))
    next_leader_time_utc=$(sqlite3 "${BLOCKLOG_DB}" "SELECT STRFTIME('%s', at) FROM blocklog WHERE datetime(at) > datetime('now') ORDER BY slot ASC LIMIT 1;" 2>/dev/null)
    if [[ -z ${next_leader_time_utc} ]]; then
      next_leader_time_utc=0
    else
      next_next_leader_time_utc=$(sqlite3 "${BLOCKLOG_DB}" "SELECT STRFTIME('%s', at) FROM blocklog WHERE CAST(STRFTIME('%s', at) AS INTEGER) > ${next_leader_time_utc} ORDER BY slot ASC LIMIT 1;" 2>/dev/null)
      [[ -z ${next_next_leader_time_utc} ]] && next_next_leader_time_utc=0
    fi
    IFS='|' read -ra epoch_stats <<< "$(sqlite3 "${BLOCKLOG_DB}" "SELECT epoch_slots_ideal, max_performance FROM epochdata WHERE epoch=${epochnum};" 2>/dev/null)"; unset IFS
    if [[ ${#epoch_stats[@]} -eq 2 ]]; then
      ideal=${epoch_stats[0]}
      luck=${epoch_stats[1]}
    fi
    for max_consecutive in $(sqlite3 "${BLOCKLOG_DB}" "SELECT status, MAX(seqnum) FROM (SELECT status, COUNT(*) AS seqnum FROM (SELECT blocklog.*, (ROW_NUMBER() OVER (ORDER BY id) - ROW_NUMBER() OVER (PARTITION BY status ORDER BY id)) AS seqnum FROM blocklog WHERE epoch=${epochnum}) tmp GROUP BY seqnum, status) GROUP BY status;"); do
      IFS='|' read -ra consecutive <<< ${max_consecutive}; unset IFS
      case ${consecutive[0]} in
        invalid) invalid_max_consec=${consecutive[1]} ;;
        missed) missed_max_consec=${consecutive[1]} ;;
        ghosted) ghosted_max_consec=${consecutive[1]} ;;
        stolen) stolen_max_consec=${consecutive[1]} ;;
        heightbattle) heightbattle_max_consec=${consecutive[1]} ;;
        confirmed) confirmed_max_consec=${consecutive[1]} ;;
        adopted) adopted_max_consec=${consecutive[1]} ;;
      esac
    done
    adopted_max_consec=$(( adopted_max_consec + confirmed_max_consec ))
  fi

  if [[ ${SERVED} != true && -n ${cncli_error} ]]; then
    echo ${cncli_error} && return
  fi

  # Metrics
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_next_leader_time_utc=${next_leader_time_utc}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_next_next_leader_time_utc=${next_next_leader_time_utc}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_leader=${leader}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_ideal=${ideal}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_luck=${luck}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_adopted_total=${adopted_total}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_confirmed_total=${confirmed_total}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_missed_total=${missed_total}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_ghosted_total=${ghosted_total}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_stolen_total=${stolen_total}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_heightbattle_total=${heightbattle_total}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_invalid_total=${invalid_total}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_adopted_max_consec=${adopted_max_consec}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_confirmed_max_consec=${confirmed_max_consec}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_missed_max_consec=${missed_max_consec}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_ghosted_max_consec=${ghosted_max_consec}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_stolen_max_consec=${stolen_max_consec}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_heightbattle_max_consec=${heightbattle_max_consec}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_invalid_max_consec=${invalid_max_consec}
  export CNCLI_METRIC_cntools_cncli_blocks_metrics_error=${cncli_error_code}

  for metric_var_name in $(env | grep ^CNCLI_METRIC_ | sort | awk -F= '{print $1}'); do
    METRIC_NAME=${metric_var_name//CNCLI_METRIC_/}
    # default NULL values to empty string
    if [[ -z "${!metric_var_name}" ]]; then
      METRIC_VALUE="\"\""
    else
      METRIC_VALUE="${!metric_var_name}"
    fi
    echo "${METRIC_NAME} ${METRIC_VALUE}"
  done
}

#################################

cncliPTsendtip() {
  [[ ${NWMAGIC} -ne 764824073 ]] && echo "PoolTool sendtip only available on MainNet, exiting!" && exit 1
  [[ -z ${POOL_ID} || -z ${POOL_TICKER} || -z ${PT_API_KEY} ]] && echo "'POOL_ID' and/or 'POOL_TICKER' and/or 'PT_API_KEY' not set in $(basename "$0"), exiting!" && exit 1
  pt_config="${TMP_DIR}/$(basename ${CNODE_HOME})-pooltool.json"
  bash -c "cat <<-'EOF' > ${pt_config}
		{
		  \"api_key\": \"${PT_API_KEY}\",
		  \"pools\": [
		    {
		      \"name\": \"${POOL_TICKER}\",
		      \"pool_id\": \"${POOL_ID}\",
		      \"host\" : \"${PT_HOST}\",
		      \"port\": ${PT_PORT}
		    }
		  ]
		}
		EOF"
  ${CNCLI} sendtip --config "${pt_config}" --cardano-node "${CNODEBIN}"
}

#################################

cncliPTsendslots() {
  [[ ${NWMAGIC} -ne 764824073 ]] && echo "PoolTool sendslots only available on MainNet, exiting!" && exit 1
  [[ -z ${POOL_ID} || -z ${POOL_TICKER} || -z ${PT_API_KEY} ]] && echo "'POOL_ID' and/or 'POOL_TICKER' and/or 'PT_API_KEY' not set in $(basename "$0"), exiting!" && exit 1
  
  # Generate a temporary pooltool config
  pt_config="${TMP_DIR}/$(basename ${CNODE_HOME})-pooltool.json"
  bash -c "cat <<-'EOF' > ${pt_config}
		{
		  \"api_key\": \"${PT_API_KEY}\",
		  \"pools\": [
		    {
		      \"name\": \"${POOL_TICKER}\",
		      \"pool_id\": \"${POOL_ID}\",
		      \"host\" : \"${PT_HOST}\",
		      \"port\": ${PT_PORT}
		    }
		  ]
		}
		EOF"
  sendslots_epoch=-1
  while true; do
    [[ ${subarg} != "force" ]] && sleep ${SLEEP_RATE}
    getNodeMetrics
    [[ ${slotnum} -eq 0 ]] && continue # failed to grab node metrics
    [[ ${sendslots_epoch} -eq ${epochnum} ]] && continue # this epoch is already sent
    if [[ ( ${slot_in_epoch} -lt ${PT_SENDSLOTS_START} || ${slot_in_epoch} -gt ${PT_SENDSLOTS_STOP} ) && ${subarg} != "force" ]]; then # only allow slots to be sent in the interval defined (default 30-60 min after epoch boundary)
      [[ -t 1 ]] && echo "${FG_YELLOW}WARN${NC}: Configured window to send slots is ${FG_LBLUE}${PT_SENDSLOTS_START} - ${PT_SENDSLOTS_STOP}${NC} min after epoch boundary" && break
      continue 
    fi
    leaderlog_cnt=$(sqlite3 "${CNCLI_DB}" "SELECT COUNT(*) FROM slots WHERE epoch=${epochnum} and pool_id='${POOL_ID}';")
    [[ ${leaderlog_cnt} -eq 0 ]] && echo "ERROR: no leaderlogs for epoch ${epochnum} and pool id '${POOL_ID}' found in cncli DB" && continue
    cncli_ptsendslots=$(${CNCLI} sendslots --config "${pt_config}" --db "${CNCLI_DB}" --byron-genesis "${BYRON_GENESIS_JSON}" --shelley-genesis "${GENESIS_JSON}")
    echo -e "${cncli_ptsendslots}"
    if [[ $(jq -r '.status //empty' <<< "${cncli_ptsendslots}" 2>/dev/null) = "error" ]]; then continue; fi
    echo "Slots for epoch ${epochnum} successfully sent to PoolTool for pool id '${POOL_ID}' !"
    sendslots_epoch=${epochnum}
    [[ -t 1 ]] && break # manual execution of script in tty mode, exit after first run
  done
}

#################################
# epochdata table load process  #
#################################

getCurrNextEpoch() {
  getNodeMetrics
  curr_epoch=${epochnum}
  next_epoch=$((curr_epoch+1))
}

runCurrentEpoch() {
  getKoiosData
  echo "Processing current epoch: ${1}"
  stake_param_curr="--active-stake ${active_stake_set} --pool-stake ${pool_stake_set}"

  ${CNCLI} leaderlog ${cncliParams} --consensus "${consensus}" --epoch="${1}" ${stake_param_curr} |
  jq -r '[.epoch, .epochNonce, .poolId, .sigma, .d, .epochSlotsIdeal, .maxPerformance, .activeStake, .totalActiveStake] | @csv' |
  tr -d '"' >> "$tmpcsv"
}

runNextEpoch() {
  getKoiosData
  getNodeMetrics
  getConsensus
  slot_for_next_nonce=$(echo "(${slotnum} - ${slot_in_epoch} + ${EPOCH_LENGTH}) - (${stability_window_factor} * ${BYRON_K} / ${ACTIVE_SLOTS_COEFF})" | bc)
  curr_epoch=${epochnum}
  next_epoch=$((curr_epoch+1))

  if [[ ${slotnum} -gt ${slot_for_next_nonce} ]]; then
      if [[ $(sqlite3 "${BLOCKLOG_DB}" "SELECT COUNT(*) FROM epochdata WHERE epoch=${next_epoch};" 2>/dev/null) -eq 1 ]]; then
        echo "Leaderlogs already calculated for epoch ${next_epoch}, skipping!" && return 1
      else
        echo "Processing next epoch: ${1}"
        stake_param_next="--active-stake ${active_stake_mark} --pool-stake ${pool_stake_mark}"
        ${CNCLI} leaderlog ${cncliParams} --consensus "${consensus}" --epoch="${1}" ${stake_param_next} |
        jq -r '[.epoch, .epochNonce, .poolId, .sigma, .d, .epochSlotsIdeal, .maxPerformance, .activeStake, .totalActiveStake] | @csv' |
        tr -d '"' >> "$tmpcsv"
      fi
  fi
}

runPreviousEpochs() {
  [[ -z ${KOIOS_API} ]] && return 1
  if ! pool_hist=$(curl -sSL -f "${KOIOS_API}/pool_history?_pool_bech32=${POOL_ID_BECH32}&_epoch_no=${1}" 2>&1); then
    echo "ERROR: Koios pool_stake_snapshot history query failed."
    return 1
  fi

  if ! epoch_hist=$(curl -sSL -f "${KOIOS_API}/epoch_info?_epoch_no=${1}" 2>&1); then
    echo "ERROR: Koios epoch_stake_snapshot history query failed."
    return 1
  fi

  pool_stake_hist=$(jq -r '.[].active_stake' <<< "${pool_hist}")
  active_stake_hist=$(jq -r '.[].active_stake' <<< "${epoch_hist}")

  echo "Processing previous epoch: ${1}"
  stake_param_prev="--active-stake ${active_stake_hist} --pool-stake ${pool_stake_hist}"

  ${CNCLI} leaderlog ${cncliParams} --consensus "${consensus}" --epoch="${1}" ${stake_param_prev} |
  jq -r '[.epoch, .epochNonce, .poolId, .sigma, .d, .epochSlotsIdeal, .maxPerformance, .activeStake, .totalActiveStake] | @csv' |
  tr -d '"' >> "$tmpcsv"

  return 0
}

processAllEpochs() {
  getCurrNextEpoch
  IFS=' ' read -r -a epochs_array <<< "$EPOCHS"

  for epoch in "${epochs_array[@]}"; do
    if ! getConsensus "${epoch}"; then echo "ERROR: Failed to fetch protocol parameters for epoch ${epoch}."; return 1; fi
    if [[ "$epoch" == "$curr_epoch" ]]; then
      runCurrentEpoch ${epoch}
    elif [[ "$epoch" == "$next_epoch" ]]; then
      runNextEpoch ${epoch}
    else
      runPreviousEpochs ${epoch}
    fi
  done

  id=1
  while IFS= read -r row; do
    echo "$id,$row" >> "$csvfile"
    ((id++))
  done < "$tmpcsv"

  sqlite3 "$BLOCKLOG_DB" <<EOF
DELETE FROM epochdata;
VACUUM;
.mode csv
.import '$csvfile' epochdata
REINDEX epochdata;
EOF

  row_count=$(sqlite3 "$BLOCKLOG_DB" "SELECT COUNT(*) FROM epochdata;")
  echo "$row_count rows have been loaded into epochdata table in blocklog db"
  echo "~ CNCLI epochdata table load completed ~"

  rm $csvfile $tmpcsv
}

processSingleEpoch() {
  getCurrNextEpoch
  IFS=' ' read -r -a epochs_array <<< "$EPOCHS"

  unset matched
  for epoch in "${epochs_array[@]}"; do
    [[ ${epoch} = "$1" ]] && matched=true && break
  done
  if [[ -z ${matched} ]]; then
    echo -e "No slots found in blocklog table for epoch ${1}.\n"
    echo -e "choose from epochs in list:\n $EPOCHS"; return 1
  fi
  if ! getConsensus "${1}"; then echo "ERROR: Failed to fetch protocol parameters for epoch ${1}."; return 1; fi
  if [[ "$1" == "$curr_epoch" ]]; then
     runCurrentEpoch ${1}
  elif [[ "$1" == "$next_epoch" ]]; then
     runNextEpoch ${1}
  else
     runPreviousEpochs ${1}
  fi

  ID=$(sqlite3 "$BLOCKLOG_DB" "SELECT max(id) + 1 FROM epochdata;")
  csv_row=$(cat "$tmpcsv")
  modified_csv_row="${ID},${csv_row}"
  echo "$modified_csv_row" > "$onerow_csv"

  sqlite3 "$BLOCKLOG_DB" "DELETE FROM epochdata WHERE epoch = ${1};"
  sqlite3 "$BLOCKLOG_DB" <<EOF
.mode csv
.import "$onerow_csv" epochdata
REINDEX epochdata;
EOF
   row_count=$(sqlite3 "$BLOCKLOG_DB" "SELECT COUNT(*) FROM epochdata WHERE epoch = ${1};")
   echo "$row_count row has been loaded into epochdata table in blocklog db for epoch ${1}"
   echo "~ CNCLI epochdata table load completed ~"
   echo

   rm $onerow_csv $tmpcsv
}

cncliEpochData() {
  getNodeMetrics
  cncliParams="--db ${CNCLI_DB} --byron-genesis ${BYRON_GENESIS_JSON} --shelley-genesis ${GENESIS_JSON} --pool-id ${POOL_ID} --pool-vrf-skey ${POOL_VRF_SKEY} --tz UTC"
  EPOCHS=$(sqlite3 "$BLOCKLOG_DB" "SELECT group_concat(epoch,' ') FROM (SELECT DISTINCT epoch FROM blocklog ORDER BY epoch);")
  csvdir=/tmp ; tmpcsv="${csvdir}/epochdata_tmp.csv" ; csvfile="${csvdir}/epochdata.csv" ; onerow_csv="${csvdir}/one_epochdata.csv"
  true > "$tmpcsv" ; true > "$csvfile" ; true > "$onerow_csv"

  proc_msg="~ CNCLI epochdata table load started ~"

  if ! cncliDBinSync; then
    echo ${proc_msg}
    echo "CNCLI DB out of sync :( [$(printf "%2.4f %%" ${cncli_sync_prog})] ... check cncli sync service!"
    exit 1
  else
    echo ${proc_msg}
    getLedgerData

    if [[ "${subcommand}" == "epochdata" ]]; then
        if [[ ${subarg} == "all" ]]; then
           processAllEpochs
      elif isNumber "${subarg}"; then
           processSingleEpoch "${subarg}"
    else
        echo
        echo "ERROR: unknown argument passed to validate command, valid options incl the string 'all' or the epoch number to recalculate"
        echo
        exit 1
      fi
    fi
  fi
}

#################################

case ${subcommand} in
  systemd )
    cncli_manage_systemd "${SYSTEMD_ACTION}" "${SYSTEMD_SCOPE}" ;;
  sync )
    cncliInit && cncliSync ;;
  leaderlog )
    cncliInit && cncliLeaderlog ;;
  validate )
    cncliInit && cncliValidate ;;
  ptsendtip )
    cncliInit && cncliPTsendtip ;;
  ptsendslots )
    cncliInit && cncliPTsendslots ;;
  init )
    cncliInit && cncliInitBlocklogDB ;;
  metrics )
    cncliMetrics ;; # no cncliInit needed
  epochdata )
    cncliInit && cncliEpochData ;;
  * )
    usage ;;
esac
