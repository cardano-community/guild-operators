#!/usr/bin/env bash
# Safe missing-only materialization of public wallet artifacts. Loaded after
# lib/wallet.sh and before the focused key, address, and identifier helpers.
# shellcheck disable=SC2034

declare -ag CNTOOLS_WALLET_MATERIAL_TEMP_FILES=()
# Every reason a wallet's public files could not be prepared is logged with
# the wallet's name. The first is kept for the screen, with how many there
# were, until the next wallet is prepared.
declare -g CNTOOLS_WALLET_MATERIAL_ERROR='' CNTOOLS_WALLET_MATERIAL_ERRORS=0
declare -g CNTOOLS_WALLET_MATERIAL_WALLET='' CNTOOLS_WALLET_MATERIAL_SEEN=''

cntools_wallet_material_log() {
  cntools_log "${1:-INFO}" "${2:-}" || true
}

cntools_wallet_material_problems_reset() {
  CNTOOLS_WALLET_MATERIAL_ERROR='' CNTOOLS_WALLET_MATERIAL_ERRORS=0 CNTOOLS_WALLET_MATERIAL_SEEN=''
  CNTOOLS_WALLET_MATERIAL_WALLET="${1:-}"
}

# Record one problem: a phrase without a final full stop, naming the file.
# The same problem found twice in one preparation counts once. The optional
# folder names the wallet in the log when no preparation is running.
cntools_wallet_material_problem() {
  local message="${1:-}" wallet="${CNTOOLS_WALLET_MATERIAL_WALLET:-}"
  [[ -n "${wallet}" || -z "${2:-}" ]] || wallet="${2%/}"; wallet="${wallet##*/}"
  [[ -n "${message}" ]] || return 0
  [[ "${CNTOOLS_WALLET_MATERIAL_SEEN}" != *$'\n'"${message}"$'\n'* ]] || return 0
  CNTOOLS_WALLET_MATERIAL_SEEN+=$'\n'"${message}"$'\n'
  CNTOOLS_WALLET_MATERIAL_ERRORS=$(( ${CNTOOLS_WALLET_MATERIAL_ERRORS:-0} + 1 ))
  [[ -n "${CNTOOLS_WALLET_MATERIAL_ERROR}" ]] || CNTOOLS_WALLET_MATERIAL_ERROR="${message}"
  cntools_wallet_material_log ERROR "${wallet:+Wallet ${wallet}: }${message}"
}

# One line for the screen: who (for example "Funding wallet NAME"), the first
# problem, how many more, and where the log is.
cntools_wallet_material_summary_into() {
  local _cntools_summary_name="${1:-}" _cntools_summary_label="${2:-}" _cntools_summary_more=0
  [[ "${_cntools_summary_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_summary_ref="${_cntools_summary_name}"
  _cntools_summary_more=$(( ${CNTOOLS_WALLET_MATERIAL_ERRORS:-0} - 1 ))
  _cntools_summary_ref="${_cntools_summary_label:+${_cntools_summary_label}: }${CNTOOLS_WALLET_MATERIAL_ERROR:-its public keys, addresses or credentials could not be prepared}."
  if (( _cntools_summary_more > 0 )); then
    _cntools_summary_ref+=" ${_cntools_summary_more} more problem$( (( _cntools_summary_more == 1 )) || printf s) in ${CNTOOLS_LOG:-the CNTools log}."
  else
    _cntools_summary_ref+=" Details: ${CNTOOLS_LOG:-the CNTools log}."
  fi
}

cntools_wallet_material_entry_exists() {
  [[ -e "${1:-}" || -L "${1:-}" ]]
}

# Why a file failed its validator, in words: the validator's own
# cntools_wallet_*_problem_into when it has one.
cntools_wallet_material_problem_into() {
  local _cntools_material_name="${1:-}" _cntools_material_file="${2:-}" _cntools_material_validator="${3:-}"
  local _cntools_material_describer=''
  [[ "${_cntools_material_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_material_ref="${_cntools_material_name}"
  _cntools_material_ref=''
  shift 3 2>/dev/null || return 2
  _cntools_material_describer="${_cntools_material_validator%_validate}_problem_into"
  if [[ "${_cntools_material_validator}" =~ ^cntools_wallet_[A-Za-z0-9_]+_validate$ ]] &&
     declare -F "${_cntools_material_describer}" >/dev/null 2>&1; then
    "${_cntools_material_describer}" _cntools_material_ref "${_cntools_material_file}" "$@" || true
  else
    cntools_wallet_file_problem_into _cntools_material_ref "${_cntools_material_file}" 65536 || true
  fi
  [[ -n "${_cntools_material_ref}" ]] || _cntools_material_ref='is not valid'
}

cntools_wallet_material_existing_valid() {
  cntools_wallet_material_existing_check '' "$@"
}

# As existing_valid; the hint, when given, follows the problem (for example
# that CNTools makes the file again when it is moved away).
cntools_wallet_material_existing_check() {
  local hint="${1:-}"
  local target_file="${2:-}"
  local validator="${3:-}"
  local target_name="${target_file##*/}"
  local problem=""

  shift 3 2>/dev/null || return 2
  cntools_wallet_material_entry_exists "${target_file}" || return 1
  [[ "${validator}" =~ ^cntools_wallet_[A-Za-z0-9_]+_validate$ ]] ||
    return 2
  declare -F "${validator}" >/dev/null 2>&1 || return 2
  if "${validator}" "${target_file}" "$@"; then
    return 0
  fi
  cntools_wallet_material_problem_into problem "${target_file}" "${validator}" "$@"
  cntools_wallet_material_problem "${target_name} ${problem}${hint:+. ${hint}}"
  return 2
}

# The words for what a staged file of this label becomes.
cntools_wallet_material_label_words() {
  local label="${1:-artifact}"
  label="${label%-error}"
  printf '%s' "${label//-/ }"
}

# Why a staging file for this wallet folder cannot be made, in words.
cntools_wallet_material_temp_problem_into() {
  local _cntools_temp_name="${1:-}" _cntools_temp_wallet="${2:-}" _cntools_temp_access=''
  [[ "${_cntools_temp_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_temp_ref="${_cntools_temp_name}"
  _cntools_temp_ref=''
  if ! cntools_wallet_directory_safe "${_cntools_temp_wallet}"; then
    cntools_wallet_directory_problem_into _cntools_temp_ref "${_cntools_temp_wallet}"
  elif [[ ! -O "${_cntools_temp_wallet}" ]]; then
    cntools_wallet_path_access_into _cntools_temp_access "${_cntools_temp_wallet}"
    _cntools_temp_ref="the wallet folder is not owned by $(cntools_wallet_user_name), the account CNTools runs as${_cntools_temp_access:+ (${_cntools_temp_access})}"
  elif [[ ! -w "${_cntools_temp_wallet}" ]]; then
    cntools_wallet_path_access_into _cntools_temp_access "${_cntools_temp_wallet}"
    _cntools_temp_ref="the wallet folder is not writable${_cntools_temp_access:+ (${_cntools_temp_access})}"
  fi
}

cntools_wallet_material_untrack() {
  local tracked_file="${1:-}"
  local candidate=""
  local -a remaining=()

  for candidate in "${CNTOOLS_WALLET_MATERIAL_TEMP_FILES[@]}"; do
    [[ "${candidate}" == "${tracked_file}" ]] || remaining+=("${candidate}")
  done
  CNTOOLS_WALLET_MATERIAL_TEMP_FILES=("${remaining[@]}")
}

cntools_wallet_material_remove_temp() {
  local temporary_file="${1:-}"
  local tracked="N"
  local candidate=""

  for candidate in "${CNTOOLS_WALLET_MATERIAL_TEMP_FILES[@]}"; do
    if [[ "${candidate}" == "${temporary_file}" ]]; then
      tracked="Y"
      break
    fi
  done
  [[ "${tracked}" == "Y" ]] || return 2
  if [[ -f "${temporary_file}" && ! -L "${temporary_file}" &&
        -O "${temporary_file}" ]]; then
    rm -f -- "${temporary_file}" 2>/dev/null || true
  fi
  cntools_wallet_material_untrack "${temporary_file}"
}

cntools_wallet_material_cleanup() {
  local temporary_file=""

  for temporary_file in "${CNTOOLS_WALLET_MATERIAL_TEMP_FILES[@]}"; do
    cntools_wallet_material_remove_temp "${temporary_file}" || true
  done
  CNTOOLS_WALLET_MATERIAL_TEMP_FILES=()
}

cntools_wallet_material_temp_file() {
  local _cntools_output_name="${1:-}"
  local _cntools_wallet_directory="${2:-}"
  local _cntools_label="${3:-artifact}"
  local _cntools_previous_umask=""
  local _cntools_temporary_file=""
  local _cntools_parent=""
  local _cntools_problem=""
  local _cntools_words=""

  [[ "${_cntools_output_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ &&
     "${_cntools_label}" =~ ^[A-Za-z0-9._-]+$ ]] || return 2
  local -n _cntools_output_ref="${_cntools_output_name}"
  _cntools_output_ref=""
  _cntools_words="$(cntools_wallet_material_label_words "${_cntools_label}")"
  if ! cntools_wallet_directory_safe "${_cntools_wallet_directory}" ||
     [[ ! -O "${_cntools_wallet_directory}" || ! -w "${_cntools_wallet_directory}" ]]; then
    cntools_wallet_material_temp_problem_into _cntools_problem "${_cntools_wallet_directory}"
    cntools_wallet_material_problem \
      "CNTools cannot create the ${_cntools_words} file: ${_cntools_problem:-the wallet folder cannot be written}" \
      "${_cntools_wallet_directory}"
    return 1
  fi
  # Same-filesystem work folder keeps later renames into the wallet atomic.
  cntools_state_work_directory_into _cntools_parent "${_cntools_wallet_directory}" || {
    cntools_wallet_material_problem \
      "CNTools cannot create the ${_cntools_words} file: no work folder for ${_cntools_wallet_directory}" \
      "${_cntools_wallet_directory}"
    return 1
  }

  _cntools_previous_umask="$(umask)"
  umask 077
  _cntools_temporary_file="$(
    mktemp "${_cntools_parent%/}/.cntools-${_cntools_label}.XXXXXX" 2>/dev/null
  )" || {
    umask "${_cntools_previous_umask}"
    cntools_wallet_material_problem \
      "CNTools cannot create the ${_cntools_words} file: no temporary file could be made in ${_cntools_parent}" \
      "${_cntools_wallet_directory}"
    return 1
  }
  umask "${_cntools_previous_umask}"
  [[ -f "${_cntools_temporary_file}" &&
     ! -L "${_cntools_temporary_file}" &&
     -O "${_cntools_temporary_file}" ]] && chmod 0600 "${_cntools_temporary_file}" || {
    rm -f -- "${_cntools_temporary_file}" 2>/dev/null || true
    cntools_wallet_material_problem \
      "CNTools cannot create the ${_cntools_words} file: the temporary file in ${_cntools_parent} could not be made private" \
      "${_cntools_wallet_directory}"
    return 1
  }
  CNTOOLS_WALLET_MATERIAL_TEMP_FILES+=("${_cntools_temporary_file}")
  _cntools_output_ref="${_cntools_temporary_file}"
}

cntools_wallet_material_run_cli() {
  local error_file="${1:-}"
  local mask=""

  shift || return 2
  [[ "${1:-}" == "--" ]] || return 2
  shift
  (( $# > 0 )) || return 2
  [[ -n "${CNTOOLS_CLI:-}" && "${CNTOOLS_CLI}" = /* &&
     -x "${CNTOOLS_CLI}" && ! -d "${CNTOOLS_CLI}" &&
     -f "${error_file}" && ! -L "${error_file}" &&
     -O "${error_file}" ]] || return 2
  printf -v mask '%*s' "$#" ''
  mask="${mask// /0}"
  cntools_run_command_timeout "${CNTOOLS_CLI_TIMEOUT:-10}" \
    "${mask}" -- "$@" >/dev/null 2> "${error_file}"
}

cntools_wallet_material_log_cli_failure() {
  local context="${1:-Wallet artifact generation failed}"
  local status="${2:-1}"
  local error_file="${3:-}"
  local detail=""

  if [[ "${status}" == "124" ]]; then
    cntools_wallet_material_problem \
      "${context}: cardano-cli timed out after ${CNTOOLS_CLI_TIMEOUT:-10} seconds"
    return 0
  fi
  if [[ -f "${error_file}" && ! -L "${error_file}" ]]; then
    # The first line with text: cardano-cli may start with an empty one.
    while IFS= read -r detail || [[ -n "${detail}" ]]; do
      [[ -z "${detail//[[:space:]]/}" ]] || break
    done < "${error_file}"
    detail="${detail:0:400}"
    if declare -F cntools_log_sanitize_line >/dev/null 2>&1; then
      detail="$(cntools_log_sanitize_line "${detail}")"
    fi
  fi
  cntools_wallet_material_problem \
    "${context}: cardano-cli failed (status ${status})${detail:+: ${detail}}"
}

cntools_wallet_material_publish() {
  local staged_file="${1:-}"
  local target_file="${2:-}"
  local validator="${3:-}"
  local wallet_directory=""
  local target_name=""

  shift 3 2>/dev/null || return 2
  wallet_directory="${target_file%/*}"
  target_name="${target_file##*/}"
  [[ -n "${target_name}" && "${wallet_directory}" != "${target_file}" &&
     "${validator}" =~ ^cntools_wallet_[A-Za-z0-9_]+_validate$ ]] &&
    cntools_state_staging_path_valid "${staged_file}" "${wallet_directory}" .cntools- || return 2
  declare -F "${validator}" >/dev/null 2>&1 || return 2
  local problem="" link_error=""
  cntools_wallet_directory_safe "${wallet_directory}" || {
    cntools_wallet_directory_problem_into problem "${wallet_directory}"
    cntools_wallet_material_problem "${target_name} was not saved: ${problem}" "${wallet_directory}"
    return 1
  }
  [[ -f "${staged_file}" && ! -L "${staged_file}" &&
     -O "${staged_file}" ]] || {
    cntools_wallet_material_problem "${target_name} was not saved: its temporary file ${staged_file} disappeared or changed owner" "${wallet_directory}"
    return 1
  }

  if cntools_wallet_material_entry_exists "${target_file}"; then
    cntools_wallet_material_remove_temp "${staged_file}" || true
    cntools_wallet_material_existing_valid \
      "${target_file}" "${validator}" "$@"
    return $?
  fi
  chmod 0600 "${staged_file}" || {
    cntools_wallet_material_problem "${target_name} was not saved: its temporary file could not be made private" "${wallet_directory}"
    cntools_wallet_material_remove_temp "${staged_file}" || true
    return 1
  }
  "${validator}" "${staged_file}" "$@" || {
    cntools_wallet_material_problem_into problem "${staged_file}" "${validator}" "$@"
    cntools_wallet_material_problem "${target_name} was not saved: what cardano-cli made ${problem}" "${wallet_directory}"
    cntools_wallet_material_remove_temp "${staged_file}" || true
    return 1
  }

  if link_error="$(ln -- "${staged_file}" "${target_file}" 2>&1)"; then
    cntools_wallet_material_remove_temp "${staged_file}" || true
    cntools_wallet_material_log WALLET \
      "generated cached wallet artifact=${target_name} wallet=${wallet_directory##*/}"
    return 0
  fi
  cntools_wallet_material_remove_temp "${staged_file}" || true
  if cntools_wallet_material_entry_exists "${target_file}"; then
    if cntools_wallet_material_existing_valid \
        "${target_file}" "${validator}" "$@"; then
      cntools_wallet_material_log WALLET \
        "wallet artifact appeared before publish; retained existing ${target_name}"
      return 0
    fi
    return 1
  fi
  if declare -F cntools_log_sanitize_line >/dev/null 2>&1; then
    link_error="$(cntools_log_sanitize_line "${link_error:0:300}")"
  fi
  cntools_wallet_material_problem \
    "${target_name} could not be added to the wallet folder${link_error:+: ${link_error}}" "${wallet_directory}"
  return 1
}

cntools_wallet_materialize_wallet() {
  local wallet_directory="${1:-}"
  local failures=0
  local problem=""

  # Problems are counted per wallet; what was found stays readable after.
  cntools_wallet_material_problems_reset "${wallet_directory##*/}"
  cntools_wallet_directory_safe "${wallet_directory}" || {
    cntools_wallet_directory_problem_into problem "${wallet_directory}"
    cntools_wallet_material_problem "${problem}"
    CNTOOLS_WALLET_MATERIAL_WALLET=''
    return 1
  }
  if [[ -z "${CNTOOLS_CLI:-}" || "${CNTOOLS_CLI}" != /* ||
        ! -x "${CNTOOLS_CLI}" || -d "${CNTOOLS_CLI}" ]]; then
    cntools_wallet_material_log WALLET \
      "wallet artifact generation skipped; Cardano CLI unavailable wallet=${wallet_directory##*/}"
    CNTOOLS_WALLET_MATERIAL_WALLET=''
    return 0
  fi
  cntools_wallet_key_materialize "${wallet_directory}" || failures=$((failures + 1))
  cntools_wallet_address_materialize "${wallet_directory}" || failures=$((failures + 1))
  cntools_wallet_id_materialize_credentials "${wallet_directory}" ||
    failures=$((failures + 1))
  # A step that failed without saying why still leaves a line in the log.
  (( failures == 0 || CNTOOLS_WALLET_MATERIAL_ERRORS > 0 )) ||
    cntools_wallet_material_problem "its public keys, addresses or credentials could not be prepared (no reason was recorded)"
  CNTOOLS_WALLET_MATERIAL_WALLET=''
  (( failures == 0 ))
}

cntools_wallet_materialize_all() {
  local root="${CNTOOLS_WALLET_DIR:-}"
  local candidate=""
  local failures=0
  local problem=""
  local -a candidates=()

  # No wallet folder yet means nothing to prepare, not a failure.
  [[ -e "${root}" || -L "${root}" ]] || return 0
  cntools_wallet_root_safe || return 1
  candidates=(
    "${root}"/*
    "${root}"/.[!.]*
    "${root}"/..?*
  )
  for candidate in "${candidates[@]}"; do
    [[ -e "${candidate}" || -L "${candidate}" ]] || continue
    [[ -d "${candidate}" && ! -L "${candidate}" ]] || continue
    if ! cntools_wallet_directory_safe "${candidate}"; then
      failures=$((failures + 1))
      cntools_wallet_directory_problem_into problem "${candidate}"
      cntools_wallet_material_log ERROR \
        "Skipped unsafe wallet during artifact generation: ${candidate##*/}: ${problem}"
      continue
    fi
    cntools_wallet_materialize_wallet "${candidate}" || failures=$((failures + 1))
  done
  if (( failures > 0 )); then
    cntools_wallet_material_log WARN \
      "wallet artifact generation completed with ${failures} incomplete wallet(s)"
  fi
  # Cached inspection must remain usable when optional artifacts cannot be made.
  return 0
}
