#!/usr/bin/env bash
# Discovery and presentation for existing CNTools wallet folders.
# Loaded only by wallet actions.
# shellcheck disable=SC2034

declare -ag CNTOOLS_WALLET_PATHS=()
declare -ag CNTOOLS_WALLET_NAMES=()
declare -ag CNTOOLS_WALLET_TYPES=()
declare -ag CNTOOLS_WALLET_PROTECTIONS=()

cntools_wallet_log() {
  cntools_log "${1:-INFO}" "${2:-}" || true
}

cntools_wallet_path_components_safe() {
  local path="${1:-}"
  local current="/"
  local component=""
  local -a components=()

  [[ "${path}" = /* &&
     "${path}" != *$'\n'* &&
     "${path}" != *$'\r'* ]] || return 1
  IFS='/' read -r -a components <<< "${path}"
  for component in "${components[@]}"; do
    [[ -n "${component}" ]] || continue
    current="${current%/}/${component}"
    [[ ! -L "${current}" ]] || return 1
  done
}

cntools_wallet_root_safe() {
  local root="${CNTOOLS_WALLET_DIR:-}"
  local physical_root=""

  [[ -n "${root}" && "${root}" = /* &&
     -d "${root}" && ! -L "${root}" &&
     -r "${root}" && -x "${root}" ]] || return 1
  cntools_wallet_path_components_safe "${root}" || return 1
  physical_root="$(cd -- "${root}" 2>/dev/null && pwd -P)" || return 1
  [[ -n "${physical_root}" && "${physical_root}" != "/" ]]
}

cntools_wallet_directory_safe() {
  local wallet_directory="${1:-}"
  local root="${CNTOOLS_WALLET_DIR:-}"
  local physical_root=""
  local physical_wallet=""
  local relative_wallet=""

  cntools_wallet_root_safe || return 1
  [[ -n "${wallet_directory}" && "${wallet_directory}" = /* &&
     -d "${wallet_directory}" && ! -L "${wallet_directory}" &&
     -r "${wallet_directory}" && -x "${wallet_directory}" ]] || return 1
  cntools_wallet_path_components_safe "${wallet_directory}" || return 1
  physical_root="$(cd -- "${root}" 2>/dev/null && pwd -P)" || return 1
  physical_wallet="$(cd -- "${wallet_directory}" 2>/dev/null && pwd -P)" ||
    return 1
  if [[ "${physical_wallet}" != "${physical_root}/"* ]]; then
    # Wallet creation stages in the CNTools state work folder while it is
    # prepared; only a stage this process created and tracks qualifies.
    local work=""
    declare -F cntools_wallet_create_stage_tracked >/dev/null 2>&1 &&
      cntools_wallet_create_stage_tracked "${wallet_directory}" &&
      cntools_state_path_into work work &&
      [[ "${physical_wallet}" == "${wallet_directory%/}" &&
         "${physical_wallet%/*}" == "${work}" &&
         "${physical_wallet##*/}" == .cntools-wallet-new.* ]]
    return
  fi
  relative_wallet="${physical_wallet#"${physical_root}/"}"
  [[ -n "${relative_wallet}" && "${relative_wallet}" != */* ]]
}

cntools_wallet_safe_regular_file() {
  local file="${1:-}"
  local maximum_bytes="${2:-65536}"
  local size=""

  [[ -n "${file}" && "${maximum_bytes}" =~ ^[1-9][0-9]*$ &&
     -f "${file}" && ! -L "${file}" && -r "${file}" ]] || return 1
  size="$(wc -c < "${file}" 2>/dev/null || true)"
  size="${size//[[:space:]]/}"
  [[ "${size}" =~ ^[0-9]+$ && ${size} -le ${maximum_bytes} ]]
}

cntools_wallet_file_present() {
  cntools_wallet_safe_regular_file "${1:-}/${2:-}" 65536
}

# The account CNTools runs as, for messages about file access.
cntools_wallet_user_name() {
  id -un 2>/dev/null || printf 'uid %s' "${EUID}"
}

# "owner NAME, mode NNN" of a path, as far as it can be read.
cntools_wallet_path_access_into() {
  local _cntools_access_name="${1:-}" _cntools_access_path="${2:-}"
  local _cntools_access_uid='' _cntools_access_mode='' _cntools_access_owner=''
  [[ "${_cntools_access_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_access_ref="${_cntools_access_name}"
  _cntools_access_ref=''
  if declare -F cntools_filesystem_uid_into >/dev/null 2>&1 &&
     cntools_filesystem_uid_into _cntools_access_uid "${_cntools_access_path}"; then
    _cntools_access_owner="$(id -nu "${_cntools_access_uid}" 2>/dev/null)" ||
      _cntools_access_owner="uid ${_cntools_access_uid}"
    _cntools_access_ref="owner ${_cntools_access_owner}"
  fi
  if declare -F cntools_filesystem_mode_into >/dev/null 2>&1 &&
     cntools_filesystem_mode_into _cntools_access_mode "${_cntools_access_path}"; then
    _cntools_access_ref+="${_cntools_access_ref:+, }mode ${_cntools_access_mode}"
  fi
}

# Why a wallet file cannot be used, in words for the screen and the log
# ("payment.addr" followed by this). Empty for a readable regular file within
# the size limit; what the file holds is checked by its own validator.
cntools_wallet_file_problem_into() {
  local _cntools_problem_name="${1:-}" _cntools_problem_file="${2:-}"
  local _cntools_problem_maximum="${3:-65536}" _cntools_problem_size='' _cntools_problem_access=''
  [[ "${_cntools_problem_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_problem_ref="${_cntools_problem_name}"
  _cntools_problem_ref=''
  if [[ -L "${_cntools_problem_file}" ]]; then
    _cntools_problem_ref='is a symbolic link; CNTools uses only regular files in a wallet folder'
  elif [[ ! -e "${_cntools_problem_file}" ]]; then
    _cntools_problem_ref='is missing'
  elif [[ ! -f "${_cntools_problem_file}" ]]; then
    _cntools_problem_ref='is not a regular file'
  elif [[ ! -r "${_cntools_problem_file}" ]]; then
    cntools_wallet_path_access_into _cntools_problem_access "${_cntools_problem_file}"
    _cntools_problem_ref="cannot be read by $(cntools_wallet_user_name)${_cntools_problem_access:+ (${_cntools_problem_access})}"
  else
    _cntools_problem_size="$(wc -c < "${_cntools_problem_file}" 2>/dev/null || true)"
    _cntools_problem_size="${_cntools_problem_size//[[:space:]]/}"
    if [[ ! "${_cntools_problem_size}" =~ ^[0-9]+$ ]]; then
      _cntools_problem_ref='could not be read'
    elif (( _cntools_problem_size > _cntools_problem_maximum )); then
      _cntools_problem_ref="is ${_cntools_problem_size} bytes, more than the ${_cntools_problem_maximum} bytes such a file can have"
    fi
  fi
}

# Why cntools_wallet_directory_safe refuses a wallet folder, in words.
cntools_wallet_directory_problem_into() {
  local _cntools_folder_name="${1:-}" _cntools_folder="${2:-}" _cntools_folder_root="${CNTOOLS_WALLET_DIR:-}"
  local _cntools_folder_access='' _cntools_folder_physical='' _cntools_folder_physical_root=''
  [[ "${_cntools_folder_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_folder_ref="${_cntools_folder_name}"
  _cntools_folder_ref=''
  if [[ -z "${_cntools_folder_root}" || "${_cntools_folder_root}" != /* ]]; then
    _cntools_folder_ref="the wallet root folder is not set to an absolute path (${_cntools_folder_root:-unset})"
  elif [[ -L "${_cntools_folder_root}" || ! -d "${_cntools_folder_root}" ]]; then
    _cntools_folder_ref="the wallet root folder ${_cntools_folder_root} is missing or a symbolic link"
  elif [[ ! -r "${_cntools_folder_root}" || ! -x "${_cntools_folder_root}" ]]; then
    cntools_wallet_path_access_into _cntools_folder_access "${_cntools_folder_root}"
    _cntools_folder_ref="the wallet root folder ${_cntools_folder_root} cannot be opened by $(cntools_wallet_user_name)${_cntools_folder_access:+ (${_cntools_folder_access})}"
  elif ! cntools_wallet_path_components_safe "${_cntools_folder_root}"; then
    _cntools_folder_ref="a folder in the path ${_cntools_folder_root} is a symbolic link"
  elif [[ -L "${_cntools_folder}" ]]; then
    _cntools_folder_ref="the wallet folder ${_cntools_folder} is a symbolic link"
  elif [[ ! -d "${_cntools_folder}" ]]; then
    _cntools_folder_ref="the wallet folder ${_cntools_folder} no longer exists"
  elif [[ ! -r "${_cntools_folder}" || ! -x "${_cntools_folder}" ]]; then
    cntools_wallet_path_access_into _cntools_folder_access "${_cntools_folder}"
    _cntools_folder_ref="the wallet folder ${_cntools_folder} cannot be opened by $(cntools_wallet_user_name)${_cntools_folder_access:+ (${_cntools_folder_access})}"
  elif ! cntools_wallet_path_components_safe "${_cntools_folder}"; then
    _cntools_folder_ref="a folder in the path ${_cntools_folder} is a symbolic link"
  else
    _cntools_folder_physical_root="$(cd -- "${_cntools_folder_root}" 2>/dev/null && pwd -P)" || true
    _cntools_folder_physical="$(cd -- "${_cntools_folder}" 2>/dev/null && pwd -P)" || true
    if [[ "${_cntools_folder_physical%/*}" != "${_cntools_folder_physical_root}" ]]; then
      _cntools_folder_ref="the wallet folder ${_cntools_folder} is not directly inside ${_cntools_folder_root}"
    else
      _cntools_folder_ref="the wallet folder ${_cntools_folder} failed the safety check"
    fi
  fi
}

cntools_wallet_derivation_path_valid() {
  local wallet_directory="${1:-}"
  local derivation_file="${wallet_directory}/${CNTOOLS_WALLET_DERIVATION_PATH_FILENAME}"
  local derivation_path=""
  local nul_probe=""
  local -a derivation_lines=()

  cntools_wallet_safe_regular_file "${derivation_file}" 128 || return 1
  if IFS= read -r -d '' nul_probe < "${derivation_file}"; then
    return 1
  fi
  mapfile -t derivation_lines < "${derivation_file}" || return 1
  [[ ${#derivation_lines[@]} -eq 1 ]] || return 1
  derivation_path="${derivation_lines[0]}"
  [[ "${derivation_path}" =~ ^1852H/1815H/[0-9]+H/x/[0-9]+$ ]]
}

cntools_wallet_read_derivation_path() {
  local _cntools_wallet_directory="${1:-}"
  local _cntools_output_name="${2:-}"
  local _cntools_derivation_file=""
  local _cntools_derivation_value=""

  [[ "${_cntools_output_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_output_ref="${_cntools_output_name}"
  _cntools_output_ref=""
  cntools_wallet_derivation_path_valid "${_cntools_wallet_directory}" || return 1
  _cntools_derivation_file="${_cntools_wallet_directory}/${CNTOOLS_WALLET_DERIVATION_PATH_FILENAME}"
  IFS= read -r _cntools_derivation_value < "${_cntools_derivation_file}" ||
    return 1
  _cntools_output_ref="${_cntools_derivation_value}"
}

cntools_wallet_type() {
  local wallet_directory="${1:-}"
  local payment_vkey="${wallet_directory}/${CNTOOLS_WALLET_PAY_VKEY_FILENAME}"
  local stake_vkey="${wallet_directory}/${CNTOOLS_WALLET_STAKE_VKEY_FILENAME}"
  local hardware_description=""
  local ordinary_key_material=0

  cntools_wallet_directory_safe "${wallet_directory}" || return 3

  if cntools_wallet_file_present "${wallet_directory}" \
       "${CNTOOLS_WALLET_PAY_SCRIPT_FILENAME}" ||
     cntools_wallet_file_present "${wallet_directory}" \
       "${CNTOOLS_WALLET_STAKE_SCRIPT_FILENAME}"; then
    printf 'MultiSig\n'
    return 0
  fi
  if cntools_wallet_file_present "${wallet_directory}" \
       "${CNTOOLS_WALLET_HW_PAY_SKEY_FILENAME}" ||
     cntools_wallet_file_present "${wallet_directory}" \
       "${CNTOOLS_WALLET_HW_STAKE_SKEY_FILENAME}"; then
    printf 'Hardware\n'
    return 0
  fi
  if cntools_wallet_safe_regular_file "${payment_vkey}" 65536; then
    hardware_description="$(jq -er '.description | strings' \
      "${payment_vkey}" 2>/dev/null || true)"
  fi
  if [[ "${hardware_description}" == *Hardware* ]]; then
    printf 'Hardware\n'
    return 0
  fi
  if cntools_wallet_safe_regular_file "${payment_vkey}" 65536 ||
     cntools_wallet_safe_regular_file "${stake_vkey}" 65536 ||
     cntools_wallet_file_present "${wallet_directory}" \
       "${CNTOOLS_WALLET_PAY_SKEY_FILENAME}" ||
     cntools_wallet_file_present "${wallet_directory}" \
       "${CNTOOLS_WALLET_STAKE_SKEY_FILENAME}" ||
     cntools_wallet_file_present "${wallet_directory}" \
       "${CNTOOLS_WALLET_PAY_SKEY_FILENAME}.gpg" ||
     cntools_wallet_file_present "${wallet_directory}" \
       "${CNTOOLS_WALLET_STAKE_SKEY_FILENAME}.gpg" ||
     cntools_wallet_file_present "${wallet_directory}" \
       "${CNTOOLS_WALLET_DREP_VKEY_FILENAME:-drep.vkey}" ||
     cntools_wallet_file_present "${wallet_directory}" \
       "${CNTOOLS_WALLET_DREP_SKEY_FILENAME:-drep.skey}" ||
     cntools_wallet_file_present "${wallet_directory}" \
       "${CNTOOLS_WALLET_DREP_SKEY_FILENAME:-drep.skey}.gpg"; then
    ordinary_key_material=1
  fi
  if (( ordinary_key_material == 1 )); then
    if cntools_wallet_derivation_path_valid "${wallet_directory}"; then
      printf 'Mnemonic\n'
    else
      printf 'CLI\n'
    fi
  elif cntools_wallet_file_present "${wallet_directory}" \
         "${CNTOOLS_WALLET_BASE_ADDR_FILENAME}" ||
       cntools_wallet_file_present "${wallet_directory}" \
         "${CNTOOLS_WALLET_STAKE_ADDR_FILENAME}" ||
       cntools_wallet_file_present "${wallet_directory}" \
         "${CNTOOLS_WALLET_PAY_ADDR_FILENAME}"; then
    printf 'Incomplete\n'
  else
    printf 'Unknown\n'
  fi
}

cntools_wallet_protection() {
  local wallet_directory="${1:-}"
  local candidate=""
  local plaintext=""

  cntools_wallet_directory_safe "${wallet_directory}" || return 3

  for candidate in "${wallet_directory}"/*.gpg; do
    [[ -e "${candidate}" || -L "${candidate}" ]] || continue
    if [[ -f "${candidate}" && ! -L "${candidate}" ]]; then
      # Encrypted keys next to a plaintext one are not a protected wallet.
      for plaintext in "${wallet_directory}"/*.skey; do
        [[ -f "${plaintext}" && ! -L "${plaintext}" ]] || continue
        printf 'Partly protected\n'
        return 0
      done
      printf 'Protected\n'
      return 0
    fi
  done
  printf 'Open\n'
}

# Immutable files whose chattr needs a sudo password: CNTools never asks for
# one (v13 did), so name the shell command that unlocks them, for one or
# several folders.
cntools_wallet_immutable_remedy() {
  local names='' globs='' folder=''
  for folder in "$@"; do
    names+="${names:+, }${folder##*/}"
    globs+="${globs:+ }$(printf '%q' "${folder}")/*"
  done
  printf '%s %s immutable files, and unlocking them needs a sudo password, which CNTools never asks for. Run sudo chattr -i %s in a shell, then try again. Nothing was changed.' \
    "${names}" "$( (( $# == 1 )) && printf has || printf have)" "${globs}"
}

# Display role of a Key protection value; a partly protected wallet warns.
cntools_wallet_protection_role() {
  case "${1:-}" in
    'Partly protected') printf 'warning\n' ;;
    *) cntools_text_status_role "${1:-}" ;;
  esac
}

cntools_wallet_address_filename() {
  case "${1:-}" in
    base) printf '%s\n' "${CNTOOLS_WALLET_BASE_ADDR_FILENAME}" ;;
    payment) printf '%s\n' "${CNTOOLS_WALLET_PAY_ADDR_FILENAME}" ;;
    reward) printf '%s\n' "${CNTOOLS_WALLET_STAKE_ADDR_FILENAME}" ;;
    *) return 2 ;;
  esac
}

cntools_wallet_address_hrp() {
  local address_kind="${1:-}"

  case "${CNTOOLS_NETWORK:-}" in
    mainnet)
      case "${address_kind}" in
        base|payment) printf 'addr\n' ;;
        reward) printf 'stake\n' ;;
        *) return 2 ;;
      esac
      ;;
    guild|preprod|preview|dijkstra|musashi)
      case "${address_kind}" in
        base|payment) printf 'addr_test\n' ;;
        reward) printf 'stake_test\n' ;;
        *) return 2 ;;
      esac
      ;;
    *) return 2 ;;
  esac
}

cntools_wallet_bech32_valid() {
  local address="${1:-}" expected_hrp="${2:-}" address_kind="${3:-}" payload=''
  local byte_count=0 header_byte=0 address_type=0 network_id=0
  cntools_bech32_decode_into payload "${address}" "${expected_hrp}" || return 1
  byte_count=$(("${#payload}" / 2)); header_byte=$((16#${payload:0:2}))
  address_type=$((header_byte >> 4)); network_id=$((header_byte & 15))
  case "${expected_hrp}" in
    addr)
      (( network_id == 1 && address_type >= 0 && address_type <= 7 )) ||
        return 1
      ;;
    addr_test)
      (( network_id == 0 && address_type >= 0 && address_type <= 7 )) ||
        return 1
      ;;
    stake)
      (( network_id == 1 &&
         (address_type == 14 || address_type == 15) )) || return 1
      ;;
    stake_test)
      (( network_id == 0 &&
         (address_type == 14 || address_type == 15) )) || return 1
      ;;
    *) return 1 ;;
  esac
  case "${address_type}" in
    0|1|2|3) (( byte_count == 57 )) ;;
    4|5) (( byte_count >= 32 )) ;;
    6|7|14|15) (( byte_count == 29 )) ;;
    *) return 1 ;;
  esac || return 1

  # addr/addr_test is shared by base, pointer and enterprise addresses.  The
  # cached file name declares a narrower role, so also validate the Cardano
  # header type instead of accepting any address with the expected HRP.
  case "${address_kind}" in
    "") ;;
    base) (( address_type >= 0 && address_type <= 3 )) || return 1 ;;
    payment) (( address_type == 6 || address_type == 7 )) || return 1 ;;
    reward) (( address_type == 14 || address_type == 15 )) || return 1 ;;
    *) return 2 ;;
  esac
}

# What an address header type is, in words.
cntools_wallet_address_type_words() {
  case "${1:-}" in
    0|1|2|3) printf 'a base address' ;;
    4|5) printf 'a pointer address' ;;
    6|7) printf 'an enterprise (payment only) address' ;;
    14|15) printf 'a stake address' ;;
    *) printf 'an address of unknown type %s' "${1:-?}" ;;
  esac
}

# Why a cached address file does not hold the address its name says, in words
# ("base.addr" followed by this). Empty when cntools_wallet_address_validate
# would accept it.
cntools_wallet_address_problem_into() {
  local _cntools_addr_name="${1:-}" _cntools_addr_file="${2:-}" _cntools_addr_kind="${3:-}"
  local _cntools_addr_value='' _cntools_addr_nul='' _cntools_addr_format='' _cntools_addr_content=''
  local -a _cntools_addr_lines=()
  [[ "${_cntools_addr_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_addr_ref="${_cntools_addr_name}"
  _cntools_addr_ref=''
  cntools_wallet_file_problem_into _cntools_addr_ref "${_cntools_addr_file}" 256
  [[ -z "${_cntools_addr_ref}" ]] || return 0
  if IFS= read -r -d '' _cntools_addr_nul < "${_cntools_addr_file}"; then
    _cntools_addr_ref='contains binary data, not an address'; return 0
  fi
  mapfile -t _cntools_addr_lines < "${_cntools_addr_file}" || { _cntools_addr_ref='could not be read'; return 0; }
  if (( ${#_cntools_addr_lines[@]} == 0 )) ||
     [[ ${#_cntools_addr_lines[@]} -eq 1 && -z "${_cntools_addr_lines[0]//[[:space:]]/}" ]]; then
    _cntools_addr_ref='is empty'; return 0
  fi
  if (( ${#_cntools_addr_lines[@]} > 1 )); then
    _cntools_addr_ref="has ${#_cntools_addr_lines[@]} lines; it must hold one address on one line"; return 0
  fi
  _cntools_addr_value="${_cntools_addr_lines[0]}"
  # What an editor or a copy adds around an address. cat shows none of the
  # hidden ones, so each is named; what is left is then checked as usual.
  cntools_wallet_address_format_problem_into _cntools_addr_format _cntools_addr_value
  if [[ -n "${_cntools_addr_format}" ]]; then
    _cntools_addr_ref="has ${_cntools_addr_format}"
    [[ -n "${_cntools_addr_value}" ]] || return 0
    cntools_wallet_address_value_problem_into _cntools_addr_content "${_cntools_addr_value}" "${_cntools_addr_kind}"
    [[ -z "${_cntools_addr_content}" ]] || _cntools_addr_ref+=", and it ${_cntools_addr_content}"
    return 0
  fi
  cntools_wallet_address_value_problem_into _cntools_addr_content "${_cntools_addr_value}" "${_cntools_addr_kind}"
  _cntools_addr_ref="${_cntools_addr_content}"
}

# Names what lies around or inside an address line and leaves the address
# itself in the value, or an empty value when hidden characters remain inside.
cntools_wallet_address_format_problem_into() {
  local _cntools_afp_name="${1:-}" _cntools_afp_value_name="${2:-}" _cntools_afp_trimmed=''
  local -a _cntools_afp_found=()
  [[ "${_cntools_afp_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ && "${_cntools_afp_value_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_afp_ref="${_cntools_afp_name}" _cntools_afp_value="${_cntools_afp_value_name}"
  _cntools_afp_ref=''
  if [[ "${_cntools_afp_value}" == $'\xEF\xBB\xBF'* ]]; then
    _cntools_afp_found+=('a hidden byte-order mark before the address')
    _cntools_afp_value="${_cntools_afp_value#$'\xEF\xBB\xBF'}"
  fi
  if [[ "${_cntools_afp_value}" == *$'\r' ]]; then
    _cntools_afp_found+=('a Windows line end (carriage return)')
    _cntools_afp_value="${_cntools_afp_value%$'\r'}"
  fi
  _cntools_afp_trimmed="${_cntools_afp_value#"${_cntools_afp_value%%[![:space:]]*}"}"
  _cntools_afp_trimmed="${_cntools_afp_trimmed%"${_cntools_afp_trimmed##*[![:space:]]}"}"
  if [[ "${_cntools_afp_trimmed}" != "${_cntools_afp_value}" ]]; then
    _cntools_afp_found+=('spaces around the address')
    _cntools_afp_value="${_cntools_afp_trimmed}"
  fi
  if [[ "${_cntools_afp_value}" =~ ^\"(.*)\"$ || "${_cntools_afp_value}" =~ ^\'(.*)\'$ ]]; then
    _cntools_afp_found+=('quotes around the address')
    _cntools_afp_value="${BASH_REMATCH[1]}"
  fi
  if [[ "${_cntools_afp_value}" == *[[:space:]]* ]]; then
    _cntools_afp_found+=('spaces inside the address')
    _cntools_afp_value=''
  elif [[ "${_cntools_afp_value}" == *[![:ascii:]]* || "${_cntools_afp_value}" == *[[:cntrl:]]* ]]; then
    _cntools_afp_found+=('hidden or non-ASCII characters in the address')
    _cntools_afp_value=''
  fi
  case "${#_cntools_afp_found[@]}" in
    0) ;;
    1) _cntools_afp_ref="${_cntools_afp_found[0]}" ;;
    *)
      printf -v _cntools_afp_ref '%s, ' "${_cntools_afp_found[@]:0:${#_cntools_afp_found[@]}-1}"
      _cntools_afp_ref="${_cntools_afp_ref%, } and ${_cntools_afp_found[-1]}"
      ;;
  esac
}

# What is wrong with one address of a wallet's KIND; empty when it is right.
cntools_wallet_address_value_problem_into() {
  local _cntools_avp_name="${1:-}" _cntools_avp_value="${2:-}" _cntools_avp_kind="${3:-}"
  local _cntools_avp_expected='' _cntools_avp_prefix='' _cntools_avp_payload=''
  local _cntools_avp_other='' _cntools_avp_header=0 _cntools_avp_type=0 _cntools_avp_network=0
  local _cntools_avp_wanted=''
  [[ "${_cntools_avp_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_avp_ref="${_cntools_avp_name}"
  _cntools_avp_ref=''
  _cntools_avp_expected="$(cntools_wallet_address_hrp "${_cntools_avp_kind}")" || {
    _cntools_avp_ref="cannot be checked: addresses are not known for network ${CNTOOLS_NETWORK:-unset}"; return 0;
  }
  case "${_cntools_avp_kind}" in
    base) _cntools_avp_wanted='a base address' ;;
    payment) _cntools_avp_wanted='an enterprise (payment only) address' ;;
    reward) _cntools_avp_wanted='a stake address' ;;
  esac
  # A Bech32 prefix runs up to the last "1" of the text.
  _cntools_avp_prefix="${_cntools_avp_value%1*}"
  if [[ "${_cntools_avp_value}" != *1* ]]; then
    _cntools_avp_ref='does not hold a Bech32 address'; return 0
  elif [[ "${_cntools_avp_prefix}" != "${_cntools_avp_expected}" ]]; then
    case "${_cntools_avp_prefix}" in addr|stake) _cntools_avp_other=mainnet ;; addr_test|stake_test) _cntools_avp_other=testnet ;; esac
    if [[ -n "${_cntools_avp_other}" && "${_cntools_avp_prefix%_test}" == "${_cntools_avp_expected%_test}" ]]; then
      _cntools_avp_ref="holds a ${_cntools_avp_other} address (${_cntools_avp_prefix}1…), but this node is on ${CNTOOLS_NETWORK}"
    elif [[ "${_cntools_avp_prefix%_test}" == stake ]]; then
      _cntools_avp_ref="holds a stake address (${_cntools_avp_prefix}1…) where ${_cntools_avp_wanted} belongs"
    elif [[ -n "${_cntools_avp_other}" ]]; then
      _cntools_avp_ref="holds a payment address (${_cntools_avp_prefix}1…) where ${_cntools_avp_wanted} belongs"
    else
      _cntools_avp_ref="does not start with ${_cntools_avp_expected}1, so it is not ${_cntools_avp_wanted} for ${CNTOOLS_NETWORK}"
    fi
    return 0
  fi
  cntools_bech32_decode_into _cntools_avp_payload "${_cntools_avp_value}" "${_cntools_avp_expected}" || {
    _cntools_avp_ref='holds an address with a wrong checksum or invalid characters'; return 0;
  }
  cntools_wallet_bech32_valid "${_cntools_avp_value}" "${_cntools_avp_expected}" "${_cntools_avp_kind}" && return 0
  _cntools_avp_header=$((16#${_cntools_avp_payload:0:2}))
  _cntools_avp_type=$((_cntools_avp_header >> 4)); _cntools_avp_network=$((_cntools_avp_header & 15))
  if ! cntools_wallet_bech32_valid "${_cntools_avp_value}" "${_cntools_avp_expected}"; then
    _cntools_avp_other=1
    [[ "${_cntools_avp_expected}" != *_test ]] || _cntools_avp_other=0
    if (( _cntools_avp_network != _cntools_avp_other )); then
      _cntools_avp_ref="has network id ${_cntools_avp_network}, which does not match its ${_cntools_avp_expected} prefix"
    else
      _cntools_avp_ref="holds $(cntools_wallet_address_type_words "${_cntools_avp_type}") of the wrong length"
    fi
    return 0
  fi
  _cntools_avp_ref="holds $(cntools_wallet_address_type_words "${_cntools_avp_type}") where ${_cntools_avp_wanted} belongs"
}

cntools_wallet_read_address() {
  local _cntools_wallet_directory="${1:-}"
  local _cntools_address_kind="${2:-}"
  local _cntools_output_name="${3:-}"
  local _cntools_address_filename=""
  local _cntools_address_file=""
  local _cntools_address_value=""
  local _cntools_expected_hrp=""
  local _cntools_nul_probe=""
  local -a _cntools_address_lines=()

  [[ "${_cntools_output_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_output_ref="${_cntools_output_name}"
  _cntools_output_ref=""
  if ! cntools_wallet_directory_safe "${_cntools_wallet_directory}"; then
    cntools_wallet_log ERROR \
      "Wallet directory is no longer safe or accessible: ${_cntools_wallet_directory}"
    return 3
  fi
  _cntools_address_filename="$(
    cntools_wallet_address_filename "${_cntools_address_kind}"
  )" || return 2
  _cntools_expected_hrp="$(
    cntools_wallet_address_hrp "${_cntools_address_kind}"
  )" || return 2
  _cntools_address_file="${_cntools_wallet_directory}/${_cntools_address_filename}"
  [[ -e "${_cntools_address_file}" || -L "${_cntools_address_file}" ]] ||
    return 1
  cntools_wallet_safe_regular_file "${_cntools_address_file}" 256 || return 2
  if IFS= read -r -d '' _cntools_nul_probe < "${_cntools_address_file}"; then
    return 2
  fi
  mapfile -t _cntools_address_lines < "${_cntools_address_file}" || return 2
  [[ ${#_cntools_address_lines[@]} -eq 1 ]] || return 2
  _cntools_address_value="${_cntools_address_lines[0]}"
  cntools_wallet_bech32_valid \
    "${_cntools_address_value}" "${_cntools_expected_hrp}" \
    "${_cntools_address_kind}" || return 2
  _cntools_output_ref="${_cntools_address_value}"
}

cntools_wallet_insert_catalog_entry() {
  local path="${1:-}"
  local name="${2:-}"
  local wallet_type="${3:-Unknown}"
  local protection="${4:-Open}"
  local count="${#CNTOOLS_WALLET_NAMES[@]}"
  local insert_at="${count}"
  local index=0

  for (( index = 0; index < count; index++ )); do
    if [[ "${name}" < "${CNTOOLS_WALLET_NAMES[index]}" ]]; then
      insert_at="${index}"
      break
    fi
  done
  for (( index = count; index > insert_at; index-- )); do
    CNTOOLS_WALLET_PATHS[index]="${CNTOOLS_WALLET_PATHS[index-1]}"
    CNTOOLS_WALLET_NAMES[index]="${CNTOOLS_WALLET_NAMES[index-1]}"
    CNTOOLS_WALLET_TYPES[index]="${CNTOOLS_WALLET_TYPES[index-1]}"
    CNTOOLS_WALLET_PROTECTIONS[index]="${CNTOOLS_WALLET_PROTECTIONS[index-1]}"
  done
  CNTOOLS_WALLET_PATHS[insert_at]="${path}"
  CNTOOLS_WALLET_NAMES[insert_at]="${name}"
  CNTOOLS_WALLET_TYPES[insert_at]="${wallet_type}"
  CNTOOLS_WALLET_PROTECTIONS[insert_at]="${protection}"
}

cntools_wallet_catalog_build() {
  local root="${CNTOOLS_WALLET_DIR:-}"
  local candidate=""
  local name=""
  local wallet_type=""
  local protection=""
  local -a candidates=()

  CNTOOLS_WALLET_PATHS=()
  CNTOOLS_WALLET_NAMES=()
  CNTOOLS_WALLET_TYPES=()
  CNTOOLS_WALLET_PROTECTIONS=()

  [[ -n "${root}" && "${root}" = /* ]] || {
    cntools_wallet_log ERROR "Wallet root is unset or unsafe"
    return 1
  }
  # A fresh deployment has no wallet folder until the first wallet is created
  # or imported; that is an empty catalog, as for pools and policies.
  if [[ ! -e "${root}" && ! -L "${root}" ]]; then
    cntools_wallet_log WALLET "Wallet root does not exist yet: ${root}"
    return 0
  fi
  [[ -d "${root}" && ! -L "${root}" ]] || {
    cntools_wallet_log ERROR "Wallet root is not a safe directory: ${root}"
    return 1
  }
  [[ -r "${root}" && -x "${root}" ]] || {
    cntools_wallet_log ERROR "Wallet root is not accessible: ${root}"
    return 1
  }
  if ! cntools_wallet_path_components_safe "${root}"; then
    cntools_wallet_log ERROR "Wallet root contains a symbolic link: ${root}"
    return 1
  fi
  cntools_wallet_root_safe || {
    cntools_wallet_log ERROR "Wallet root is unsafe: ${root}"
    return 1
  }

  candidates=(
    "${root}"/*
    "${root}"/.[!.]*
    "${root}"/..?*
  )
  for candidate in "${candidates[@]}"; do
    [[ -e "${candidate}" || -L "${candidate}" ]] || continue
    name="$(basename "${candidate}")"
    if [[ "${name}" == .cntools-wallet-new.* ]]; then
      if [[ -d "${candidate}" && ! -L "${candidate}" &&
            -O "${candidate}" ]]; then
        cntools_wallet_log WARN \
          "Skipped internal wallet staging directory (active or interrupted; may contain private key material): ${name}"
      else
        cntools_wallet_log ERROR \
          "Skipped unsafe reserved wallet staging entry: ${name}"
      fi
      continue
    fi
    if [[ -L "${candidate}" ]]; then
      cntools_wallet_log ERROR \
        "Skipped symbolic-link wallet entry: $(basename "${candidate}")"
      continue
    fi
    [[ -d "${candidate}" ]] || continue
    if [[ -z "${name}" || "${name}" == "." || "${name}" == ".." ||
          "${name}" == *[[:cntrl:]]* ]]; then
      cntools_wallet_log ERROR "Skipped wallet with an unsafe directory name"
      continue
    fi
    if ! cntools_wallet_directory_safe "${candidate}"; then
      cntools_wallet_log ERROR \
        "Wallet directory is unsafe or inaccessible: ${name}"
      return 1
    fi
    wallet_type="$(cntools_wallet_type "${candidate}")" || {
      cntools_wallet_log ERROR "Wallet became inaccessible while reading: ${name}"
      return 1
    }
    protection="$(cntools_wallet_protection "${candidate}")" || {
      cntools_wallet_log ERROR "Wallet became inaccessible while reading: ${name}"
      return 1
    }
    # Addresses are read where they are shown (List, Show), not per picker.
    cntools_wallet_insert_catalog_entry \
      "${candidate}" "${name}" "${wallet_type}" "${protection}"
  done
  cntools_wallet_log WALLET "discovered ${#CNTOOLS_WALLET_NAMES[@]} wallet(s)"
}

cntools_wallet_truncate() {
  local value="${1:-}"
  local maximum="${2:-20}"

  [[ "${maximum}" =~ ^[1-9][0-9]*$ ]] || return 2
  if (( ${#value} > maximum )); then
    printf '%s…' "${value:0:maximum-1}"
  else
    printf '%s' "${value}"
  fi
}

cntools_wallet_catalog_primary_into() {
  local wallet_directory="${1:-}"
  local index="${2:-}"
  local address_name="${3:-}"
  local label_name="${4:-}"
  local note_name="${5:-}"
  local address=""
  local label=""
  local note=""

  [[ "${index}" =~ ^[0-9]+$ &&
     "${address_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ &&
     "${label_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ &&
     "${note_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n address_ref="${address_name}"
  local -n label_ref="${label_name}"
  local -n note_ref="${note_name}"
  address_ref=""
  label_ref="Primary address"
  note_ref=""

  if declare -F cntools_wallet_address_primary_into >/dev/null 2>&1; then
    if cntools_wallet_address_primary_into \
        "${wallet_directory}" address label note; then
      address_ref="${address}"
      label_ref="${label:-Primary address}"
      note_ref="${note}"
      return 0
    fi
  fi

  # Cached-address fallback keeps List useful when the focused primary-address
  # helper is unavailable or an older module set is loaded.
  address=""
  if cntools_wallet_read_address "${wallet_directory}" base address; then
    address_ref="${address}"
    label_ref="Base address"
  elif cntools_wallet_read_address \
      "${wallet_directory}" payment address; then
    address_ref="${address}"
    if [[ "${CNTOOLS_WALLET_TYPES[index]:-}" == "MultiSig" ]]; then
      label_ref="Script address"
    else
      label_ref="Payment address"
    fi
  elif cntools_wallet_read_address "${wallet_directory}" reward address; then
    address_ref="${address}"
    label_ref="Stake / reward address"
    note_ref="Payment key missing"
  else
    address_ref="Unavailable"
  fi
}

cntools_wallet_catalog_rows() {
  local index=0
  local wallet_name=""
  local primary_address=""
  local primary_label=""
  local primary_note=""
  local primary_value=""
  local base_balance=""
  local payment_balance=""
  local tokens=""
  local display_tokens=""
  local rewards=""
  local total=""
  local lone_component=N
  local nonzero_count=0
  local component=""
  local protection_role=""

  cntools_table_row "Wallet" "Property" "Value" || return 1
  for (( index = 0; index < ${#CNTOOLS_WALLET_NAMES[@]}; index++ )); do
    wallet_name="${CNTOOLS_WALLET_NAMES[index]}"
    # A blank row keeps each wallet's properties visually grouped.
    (( index == 0 )) || cntools_table_row_prepared '' '' '' || return 1
    cntools_wallet_catalog_primary_into \
      "${CNTOOLS_WALLET_PATHS[index]}" "${index}" \
      primary_address primary_label primary_note || return 1
    primary_value="${primary_address}"
    [[ -z "${primary_note}" ]] ||
      primary_value+=" · ${primary_note}"

    cntools_table_wrapped_triple \
      "${wallet_name}" "Type" "${CNTOOLS_WALLET_TYPES[index]}" \
      20 22 "" identifier accent ||
      return 1
    protection_role="$(cntools_wallet_protection_role \
      "${CNTOOLS_WALLET_PROTECTIONS[index]}")" || return 1
    cntools_table_wrapped_triple \
      "" "Key protection" "${CNTOOLS_WALLET_PROTECTIONS[index]}" \
      20 22 "" value "${protection_role}" ||
      return 1
    cntools_table_wrapped_triple \
      "" "${primary_label}" "${primary_value}" \
      20 22 "" value address || return 1
    if declare -F cntools_wallet_link_catalog_rows >/dev/null 2>&1; then
      cntools_wallet_link_catalog_rows "${index}" || return 1
    fi

    base_balance="${CNTOOLS_WALLET_LIST_BASE_UTXO_LOVELACE[index]:-}"
    payment_balance="${CNTOOLS_WALLET_LIST_PAYMENT_UTXO_LOVELACE[index]:-}"
    rewards="${CNTOOLS_WALLET_LIST_REWARD_LOVELACE[index]:-}"
    tokens="${CNTOOLS_WALLET_LIST_TOKEN_COUNTS[index]:-}"
    total="${CNTOOLS_WALLET_LIST_TOTAL_LOVELACE[index]:-}"
    [[ "${CNTOOLS_WALLET_LIST_QUERY_STATUSES[index]:-}" == available ]] || total=""
    # Zero components are hidden; a lone UTxO component would only repeat the
    # Total below it. Lone rewards stay: the Total alone would hide that the
    # balance is unwithdrawn rewards, not spendable UTxOs.
    nonzero_count=0
    for component in "${base_balance}" "${payment_balance}" "${rewards}"; do
      [[ ! "${component}" =~ ^[1-9][0-9]*$ ]] || nonzero_count=$((nonzero_count + 1))
    done
    lone_component=N
    [[ "${total}" =~ ^[0-9]+$ && "${nonzero_count}" == 1 &&
       ! "${rewards}" =~ ^[1-9][0-9]*$ ]] && lone_component=Y
    if [[ "${lone_component}" == N && "${base_balance}" =~ ^[1-9][0-9]*$ ]]; then
      cntools_table_wrapped_triple \
        "" "Base UTxO" \
        "$(cntools_number_format_lovelace "${base_balance}")" \
        20 22 "" value number ||
        return 1
    fi
    if [[ "${lone_component}" == N && "${payment_balance}" =~ ^[1-9][0-9]*$ ]]; then
      cntools_table_wrapped_triple \
        "" "Payment UTxO" \
        "$(cntools_number_format_lovelace "${payment_balance}")" \
        20 22 "" value number ||
        return 1
    fi
    if [[ "${lone_component}" == N && "${rewards}" =~ ^[1-9][0-9]*$ ]]; then
      cntools_table_wrapped_triple \
        "" "Rewards" \
        "$(cntools_number_format_lovelace "${rewards}")" \
        20 22 "" value number || return 1
    fi
    if [[ "${tokens}" =~ ^[1-9][0-9]*$ ]]; then
      cntools_text_format_number_into display_tokens "${tokens}" || return 1
      cntools_table_wrapped_triple \
        "" "Native assets" "${display_tokens}" \
        20 22 "" value number || return 1
    fi
    # Always a Total once balances were queried: 0 is an empty wallet, — a
    # failed or incomplete query.
    if [[ "${total}" =~ ^[0-9]+$ ]]; then
      cntools_table_wrapped_triple \
        "" "Total" "$(cntools_number_format_lovelace "${total}")" \
        20 22 "" value number ||
        return 1
    elif [[ "${CNTOOLS_WALLET_LIST_QUERY_LIVE:-N}" == Y &&
            -n "${CNTOOLS_WALLET_LIST_BASE_ADDRESSES[index]:-}${CNTOOLS_WALLET_LIST_PAYMENT_ADDRESSES[index]:-}${CNTOOLS_WALLET_LIST_REWARD_ADDRESSES[index]:-}" ]]; then
      cntools_table_wrapped_triple \
        "" "Total" "—" 20 22 "" value muted || return 1
    fi
  done
}

cntools_wallet_render_catalog() {
  cntools_wallet_render_rows_table \
    "Wallets" cntools_wallet_catalog_rows
}

# Wallet directories cntools_wallet_choose skips (already-added items).
declare -ag CNTOOLS_WALLET_SELECTION_EXCLUDE_DIRS=()

# Plan-step decision for derived wallets, the same menu in both styles: the
# plan can always go back to the account and key index (Quick took 0 without
# asking; Detailed asked before the plan).
# Returns 0 to proceed, 1 to cancel, 4 to change the derivation and 130.
cntools_wallet_derivation_confirm() {
  local prompt="${1:-Continue?}" proceed="${2:-Continue}" choice="" status=0
  cntools_ui_choose choice "${prompt%\?}" "${proceed}" 'Change account and key index' Cancel || status=$?
  (( status == 0 )) || return "${status}"
  case "${choice}" in
    "${proceed}") return 0 ;;
    'Change account and key index') return 4 ;;
    Cancel) return 1 ;;
    *) return 2 ;;
  esac
}

# cntools_wallet_choose <output> <purpose> [cancel label] [context] [auto]
# <purpose> says what the wallet is for, such as "Wallet that pays the
# transaction fee", and is shown above the list. <context> filters the list
# to wallets that suit the action; auto N always asks, even for one wallet.
cntools_wallet_choose() {
  local _cntools_output_name="${1:-}"
  local _cntools_purpose="${2:-}"
  local _cntools_cancel="${3:-}"
  local _cntools_index=0
  local _cntools_selected=""
  local _cntools_row=""
  local _cntools_status=0
  local _cntools_context="${4:-}" _cntools_annotation=''
  local _cntools_auto_single="${5:-Y}" _cntools_excluded=0 _cntools_excluded_dir=''
  local -a _cntools_rows=()
  local -a _cntools_indices=()
  local -A _cntools_excluded_set=()

  [[ "${_cntools_output_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  [[ -n "${_cntools_purpose}" ]] || return 2
  local -n _cntools_output_ref="${_cntools_output_name}"
  _cntools_output_ref=""
  # 3 = nothing to choose: the reason is shown here, once.
  if (( ${#CNTOOLS_WALLET_NAMES[@]} == 0 )); then
    cntools_ui_render_status info 'No wallets are available. Create or import a wallet first.'
    cntools_ui_wait; return 3
  fi
  if [[ -n "${_cntools_context}" ]]; then
    cntools_ui_spin_function 'Checking suitable wallets…' cntools_wallet_selection_collect "${_cntools_context}" || return 2
  fi
  # Callers list wallets already added (participants, owners) to skip them.
  # Whole paths match exactly: "pool owner" must not hide "pool".
  for _cntools_excluded_dir in "${CNTOOLS_WALLET_SELECTION_EXCLUDE_DIRS[@]}"; do
    [[ -z "${_cntools_excluded_dir}" ]] || _cntools_excluded_set["${_cntools_excluded_dir}"]=1
  done
  for (( _cntools_index = 0;
         _cntools_index < ${#CNTOOLS_WALLET_NAMES[@]};
         _cntools_index++ )); do
    if [[ -n "${_cntools_excluded_set[${CNTOOLS_WALLET_PATHS[_cntools_index]}]+x}" ]]; then
      _cntools_excluded=$((_cntools_excluded + 1)); continue
    fi
    if [[ -n "${_cntools_context}" ]]; then
      cntools_wallet_selection_candidate_into _cntools_annotation "${_cntools_index}" "${_cntools_context}" || continue
    fi
    printf -v _cntools_row '%02d  %-24s  %s · %s' \
      "$((_cntools_index + 1))" \
      "$(cntools_wallet_truncate \
        "${CNTOOLS_WALLET_NAMES[_cntools_index]}" 24)" \
      "${CNTOOLS_WALLET_TYPES[_cntools_index]}" \
      "${CNTOOLS_WALLET_PROTECTIONS[_cntools_index]}"
    [[ -z "${_cntools_annotation}" ]] || _cntools_row+=" · ${_cntools_annotation}"
    _cntools_rows+=("${_cntools_row}")
    _cntools_indices+=("${_cntools_index}")
  done
  if (( ${#_cntools_rows[@]} == 0 )); then
    if (( _cntools_excluded > 0 )); then
      _cntools_annotation='Every suitable wallet is already included.'
    elif declare -F cntools_wallet_selection_empty_reason_into >/dev/null 2>&1; then
      cntools_wallet_selection_empty_reason_into _cntools_annotation "${_cntools_context}"
    else
      _cntools_annotation='No suitable wallets for this action.'
    fi
    cntools_ui_render_status info "${_cntools_annotation}"
    cntools_ui_wait; return 3
  fi
  # A lone candidate needs no picker; later steps still confirm the action.
  if (( ${#_cntools_rows[@]} == 1 )) && [[ "${_cntools_auto_single}" == "Y" ]]; then
    _cntools_output_ref="${_cntools_indices[0]}"
    # No info line: the next screen redraws at once and names the wallet.
    cntools_wallet_log CHOICE \
      "auto-selected only wallet=${CNTOOLS_WALLET_NAMES[_cntools_output_ref]} action=${_cntools_context:-inspect}"
    return 0
  fi
  [[ -z "${_cntools_cancel}" ]] || _cntools_rows+=("${_cntools_cancel}")
  if cntools_ui_choose_for _cntools_selected "${_cntools_purpose}" \
      "Filter wallets…" "${_cntools_rows[@]}"; then
    _cntools_status=0
  else
    _cntools_status=$?
  fi
  if (( _cntools_status != 0 )); then
    return "${_cntools_status}"
  fi
  [[ -z "${_cntools_cancel}" || "${_cntools_selected}" != "${_cntools_cancel}" ]] || return 1
  for (( _cntools_index = 0;
         _cntools_index < ${#_cntools_rows[@]};
         _cntools_index++ )); do
    if [[ "${_cntools_selected}" == "${_cntools_rows[_cntools_index]}" ]]; then
      _cntools_output_ref="${_cntools_indices[_cntools_index]}"
      cntools_wallet_log CHOICE \
        "selected wallet=${CNTOOLS_WALLET_NAMES[_cntools_output_ref]} action=${_cntools_context:-inspect}"
      return 0
    fi
  done
  cntools_wallet_log ERROR "Wallet selector returned an unknown row"
  return 2
}

cntools_wallet_prepare_catalog_material() {
  if declare -F cntools_wallet_materialize_all >/dev/null 2>&1; then
    cntools_wallet_materialize_all
  elif declare -F cntools_wallet_material_prepare >/dev/null 2>&1; then
    cntools_wallet_material_prepare
  else
    cntools_wallet_log WARN \
      "Wallet material helper is unavailable; using cached public files"
    return 0
  fi
}

cntools_wallet_prepare_selected_material() {
  local wallet_directory="${1:-}"

  if declare -F cntools_wallet_materialize_wallet >/dev/null 2>&1; then
    cntools_wallet_materialize_wallet "${wallet_directory}"
  elif declare -F cntools_wallet_material_prepare >/dev/null 2>&1; then
    cntools_wallet_material_prepare "${wallet_directory}"
  else
    cntools_wallet_log WARN \
      "Wallet material helper is unavailable; using cached public files"
    return 0
  fi
}

cntools_wallet_cleanup_material() {
  if declare -F cntools_wallet_material_cleanup >/dev/null 2>&1; then
    cntools_wallet_material_cleanup
  fi
}

cntools_wallet_action_list_impl() {
  local fetch_live="N"
  local ask_live="N"
  local spinner_title="Fetching wallet balances, rewards and delegations…"
  local confirmation_status=0

  cntools_ui_action_begin "List" "/ Wallet / List"
  if ! cntools_wallet_prepare_catalog_material; then
    cntools_wallet_log WARN \
      "Some wallet public material could not be prepared for List"
  fi
  if ! cntools_wallet_catalog_build; then
    cntools_ui_render_status error \
      "The wallet directory could not be read safely. See ${CNTOOLS_LOG}."
    cntools_ui_wait
    return 1
  fi
  if (( ${#CNTOOLS_WALLET_NAMES[@]} == 0 )); then
    cntools_ui_render_status info 'No wallets are available. Create or import a wallet first.'
    cntools_ui_wait
    return 0
  fi

  case "${CNTOOLS_MODE:-offline}" in
    light)
      fetch_live="Y"
      spinner_title="Fetching wallet balances, rewards and delegations from Koios…"
      ;;
    local)
      if [[ "${CNTOOLS_LOCAL_CLI_CAPABLE:-false}" == "true" ]]; then
        fetch_live="Y"
        # Local address queries scan the UTxO set and can take minutes.
        ask_live="Y"
        spinner_title="Fetching wallet balances, rewards and delegations from ${CNTOOLS_IMPLEMENTATION_NAME:-the local node}…"
      fi
      ;;
  esac

  if [[ "${fetch_live}" == "Y" ]]; then
    if [[ "${ask_live}" != "Y" ]] ||
        cntools_ui_confirm "Fetch balances, rewards and delegations for all wallets now? This can take a while on mainnet."; then
      cntools_wallet_log CHOICE "wallet catalog live balances requested"
      if ! cntools_ui_spin_function \
          "${spinner_title}" cntools_wallet_list_query_catalog; then
        cntools_ui_render_status error \
          "Wallet balances could not be prepared safely. See ${CNTOOLS_LOG}."
        cntools_ui_wait
        return 1
      fi
    else
      confirmation_status=$?
      (( confirmation_status != 130 )) || return 130
      if (( confirmation_status == 1 )); then
        cntools_wallet_log CHOICE "wallet catalog live balances skipped"
        # The user just said No: no line repeats it.
        cntools_wallet_list_query_reset
        CNTOOLS_WALLET_LIST_QUERY_SUMMARY=""
      else
        cntools_wallet_log ERROR \
          "wallet catalog confirmation failed status=${confirmation_status}"
        return "${confirmation_status}"
      fi
    fi
  elif ! cntools_wallet_list_query_catalog; then
    cntools_ui_render_status error \
      "Wallet balances could not be prepared safely. See ${CNTOOLS_LOG}."
    cntools_ui_wait
    return 1
  fi
  [[ -z "${CNTOOLS_WALLET_LIST_QUERY_SUMMARY}" ]] ||
    cntools_ui_render_status \
      "${CNTOOLS_WALLET_LIST_QUERY_LEVEL}" \
      "${CNTOOLS_WALLET_LIST_QUERY_SUMMARY}"
  cntools_wallet_render_catalog || return 1
  cntools_ui_wait
}

cntools_wallet_action_list() {
  local status=0

  if cntools_wallet_action_list_impl; then
    status=0
  else
    status=$?
  fi
  cntools_wallet_query_cleanup || true
  cntools_wallet_cleanup_material || true
  return "${status}"
}
