#!/usr/bin/env bash
# Pool-specific artifact validation and missing-only public derivation in staging.
# shellcheck disable=SC2034
# BLS keys in the final format of cardano-cli 11.9: the public key is written
# uncompressed. Keys made by 11.8 and earlier are refused, as the node does.

# Keep a specific pool write error when those helpers are loaded.
cntools_pool_key_fail() {
  declare -F cntools_pool_write_error >/dev/null 2>&1 || return 1
  cntools_pool_write_error "$1"
}

cntools_pool_key_label() {
  case "$1:$2" in
    cold:signing) printf 'stake pool signing key' ;;
    cold:verification) printf 'stake pool verification key' ;;
    kes:signing) printf 'KES signing key' ;;
    kes:verification) printf 'KES verification key' ;;
    vrf:signing) printf 'VRF signing key' ;;
    vrf:verification) printf 'VRF verification key' ;;
    bls:signing) printf 'BLS signing key' ;;
    bls:verification) printf 'BLS verification key' ;;
    *) return 2 ;;
  esac
}

# Why FILE cannot be used as a readable pool artifact. Empty when it is safe.
cntools_pool_artifact_problem_into() {
  local _cntools_pap_output="$1" file="$2" maximum="${3:-65536}" name="${2##*/}" size=""
  [[ "${_cntools_pap_output}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ && "${maximum}" =~ ^[1-9][0-9]*$ ]] || return 2
  printf -v "${_cntools_pap_output}" '%s' ''
  if [[ ! -e "${file}" && ! -L "${file}" ]]; then
    printf -v "${_cntools_pap_output}" '%s' "${name} is missing"
  elif [[ -L "${file}" ]]; then
    printf -v "${_cntools_pap_output}" '%s' "${name} is a symbolic link"
  elif [[ ! -f "${file}" ]]; then
    printf -v "${_cntools_pap_output}" '%s' "${name} is not a regular file"
  elif [[ ! -r "${file}" ]]; then
    printf -v "${_cntools_pap_output}" '%s' "${name} cannot be read"
  elif ! cntools_filesystem_path_components_safe "${file}"; then
    printf -v "${_cntools_pap_output}" '%s' "${name} is on an unsafe path"
  else
    size="$(wc -c < "${file}" 2>/dev/null || true)"
    size="${size//[[:space:]]/}"
    if [[ ! "${size}" =~ ^[0-9]+$ ]]; then
      printf -v "${_cntools_pap_output}" '%s' "${name} cannot be read"
    elif (( size > maximum )); then
      printf -v "${_cntools_pap_output}" '%s' "${name} is larger than ${maximum} bytes"
    fi
  fi
}

# Why FILE is not a usable pool key of ROLE/KIND. Empty when it is valid.
cntools_pool_key_problem_into() {
  local _cntools_pkp_output="$1" file="$2" role="$3" kind="$4" expected="" pattern="" label=""
  local name="${2##*/}" artifact="" type="" cbor=""
  [[ "${_cntools_pkp_output}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  case "${role}:${kind}" in
    cold:signing) expected=StakePoolSigningKey_ed25519; pattern='^5820[0-9a-fA-F]{64}$' ;;
    cold:verification) expected=StakePoolVerificationKey_ed25519; pattern='^5820[0-9a-fA-F]{64}$' ;;
    kes:signing) expected='KesSigningKey_ed25519_kes_2^6'; pattern='^590260[0-9a-fA-F]{1216}$' ;;
    kes:verification) expected='KesVerificationKey_ed25519_kes_2^6'; pattern='^5820[0-9a-fA-F]{64}$' ;;
    vrf:signing) expected=VrfSigningKey_PraosVRF; pattern='^5840[0-9a-fA-F]{128}$' ;;
    vrf:verification) expected=VrfVerificationKey_PraosVRF; pattern='^5820[0-9a-fA-F]{64}$' ;;
    bls:signing) expected=BlsSigningKey_bls12-381-BLS-Signature-Minimal-Signature-Size; pattern='^5820[0-9a-fA-F]{64}$' ;;
    bls:verification) expected=BlsVerificationKey_bls12-381-BLS-Signature-Minimal-Signature-Size; pattern='^58c0[0-9a-fA-F]{384}$' ;;
    *) return 2 ;;
  esac
  label="$(cntools_pool_key_label "${role}" "${kind}")" || return 2
  printf -v "${_cntools_pkp_output}" '%s' ''
  cntools_pool_artifact_problem_into artifact "${file}" || return 1
  if [[ -n "${artifact}" ]]; then
    printf -v "${_cntools_pkp_output}" '%s' "${artifact}"
    return 0
  fi
  jq -e . "${file}" >/dev/null 2>&1 || { printf -v "${_cntools_pkp_output}" '%s' "${name} is not valid JSON"; return 0; }
  type="$(jq -r 'if type == "object" and (.type | type == "string") then .type else empty end' "${file}" 2>/dev/null)" || type=""
  if [[ -z "${type}" ]]; then
    printf -v "${_cntools_pkp_output}" '%s' "${name} is not a Cardano key envelope"
  elif [[ "${type}" != "${expected}" ]]; then
    printf -v "${_cntools_pkp_output}" '%s' "${name} has key type ${type}, but a ${label} belongs here"
  else
    cbor="$(jq -r 'if (.cborHex | type == "string") then .cborHex else empty end' "${file}" 2>/dev/null)" || cbor=""
    if [[ -z "${cbor}" || ! "${cbor}" =~ ${pattern} ]]; then
      printf -v "${_cntools_pkp_output}" '%s' "${name} has an invalid ${label} encoding"
    fi
  fi
}

cntools_pool_key_validate() {
  local key_problem=""
  cntools_pool_key_problem_into key_problem "$1" "$2" "$3" || return $?
  [[ -z "${key_problem}" ]]
}

cntools_pool_key_pair_prepare() {
  local directory="$1" role="$2" signing="" verification="" derived="" problem=""
  cntools_pool_file_name_into signing "${role}-skey" || return 1
  cntools_pool_file_name_into verification "${role}-vkey" || return 1
  if [[ -e "${directory}/${signing}" || -L "${directory}/${signing}" ]]; then
    cntools_pool_key_problem_into problem "${directory}/${signing}" "${role}" signing || return 1
    [[ -z "${problem}" ]] || { cntools_pool_key_fail "${problem}"; return 1; }
    cntools_pool_temp_into derived "${directory}" || { cntools_pool_key_fail "A temporary file for ${verification} could not be created."; return 1; }
    cntools_pool_cli key verification-key --signing-key-file "${directory}/${signing}" --verification-key-file "${derived}" || return 1
    cntools_pool_key_problem_into problem "${derived}" "${role}" verification || return 1
    [[ -z "${problem}" ]] || { cntools_pool_key_fail "cardano-cli wrote an unusable ${verification} from ${signing}: ${problem}"; return 1; }
    if [[ -e "${directory}/${verification}" || -L "${directory}/${verification}" ]]; then
      cntools_pool_key_problem_into problem "${directory}/${verification}" "${role}" verification || return 1
      [[ -z "${problem}" ]] || { cntools_pool_key_fail "${problem}"; return 1; }
      jq -es 'length == 2 and (.[0].cborHex|ascii_downcase) == (.[1].cborHex|ascii_downcase)' \
        "${directory}/${verification}" "${derived}" >/dev/null || {
        cntools_pool_key_fail "${verification} does not match ${signing}"
        return 1
      }
    else
      ln -- "${derived}" "${directory}/${verification}" || { cntools_pool_key_fail "Could not write ${verification} from ${signing}"; return 1; }
    fi
  elif [[ -e "${directory}/${verification}" || -L "${directory}/${verification}" ]]; then
    cntools_pool_key_problem_into problem "${directory}/${verification}" "${role}" verification || return 1
    [[ -z "${problem}" ]] || { cntools_pool_key_fail "${problem}"; return 1; }
  fi
}

cntools_pool_hardware_pair_validate() {
  local directory="$1" hws="" vkey="" hw_public="" public="" path="" problem=""
  cntools_pool_file_name_into hws cold-hardware || return 1
  cntools_pool_file_name_into vkey cold-vkey || return 1
  cntools_pool_artifact_problem_into problem "${directory}/${hws}" || return 1
  [[ -z "${problem}" ]] || { cntools_pool_key_fail "${problem}"; return 1; }
  cntools_pool_key_problem_into problem "${directory}/${vkey}" cold verification || return 1
  if [[ "${problem}" == "${vkey} is missing" ]]; then
    cntools_pool_key_fail "${vkey} is missing beside ${hws}"
    return 1
  fi
  [[ -z "${problem}" ]] || { cntools_pool_key_fail "${problem}"; return 1; }
  jq -es 'length == 1 and .[0].type == "StakePoolHWSigningFile_ed25519" and
    (.[0].path | type == "string" and test("^1853H/1815H/0H/[0-9]{1,10}H$")) and
    (.[0].cborXPubKeyHex | type == "string" and test("^5840[0-9a-fA-F]{128}$"))' "${directory}/${hws}" >/dev/null || {
    cntools_pool_key_fail "${hws} is not a supported hardware cold reference"
    return 1
  }
  path="$(jq -r '.path' "${directory}/${hws}")"; path="${path##*/}"; path="${path%H}"
  ((10#${path} <= 2147483647)) || { cntools_pool_key_fail "${hws} uses an unsupported CIP-1853 path"; return 1; }
  hw_public="$(jq -r '.cborXPubKeyHex[4:68]|ascii_downcase' "${directory}/${hws}")"
  public="$(jq -r '.cborHex[4:]|ascii_downcase' "${directory}/${vkey}")"
  [[ "${hw_public}" == "${public}" ]] || { cntools_pool_key_fail "${hws} does not match ${vkey}"; return 1; }
}

cntools_pool_public_records_prepare() {
  local directory="$1" cold="" kes="" counter="" cert="" idfile="" stdout="" errors=""
  local public="" hot="" pool_id="" pool_hex="" cached="" cached_hex="" file="" cbor="" problem=""
  local cold_skey="" hws="" uint='(0[0-9a-f]|1[0-7]|18[0-9a-f]{2}|19[0-9a-f]{4}|1a[0-9a-f]{8}|1b[0-9a-f]{16})'
  cntools_pool_file_name_into cold cold-vkey; cntools_pool_file_name_into kes kes-vkey
  cntools_pool_file_name_into counter counter; cntools_pool_file_name_into cert opcert
  cntools_pool_file_name_into idfile id
  cntools_pool_file_name_into cold_skey cold-skey; cntools_pool_file_name_into hws cold-hardware
  cntools_pool_key_problem_into problem "${directory}/${cold}" cold verification || return 1
  if [[ "${problem}" == "${cold} is missing" ]]; then
    if [[ -e "${directory}/${cold_skey}.gpg" || -L "${directory}/${cold_skey}.gpg" ]]; then
      cntools_pool_key_fail "${cold} is missing and ${cold_skey} is encrypted, so the public key cannot be derived. Copy ${cold}, or decrypt the pool on the system that holds ${cold_skey}."
    elif [[ -e "${directory}/${hws}" || -L "${directory}/${hws}" ]]; then
      cntools_pool_key_fail "${cold} is missing beside ${hws}"
    else
      cntools_pool_key_fail "${cold} is missing. The cold public key is needed to derive the pool ID and check ${counter} and ${cert}. Copy ${cold} from the air-gapped system; ${cold_skey} can stay offline."
    fi
    return 1
  fi
  [[ -z "${problem}" ]] || { cntools_pool_key_fail "${problem}"; return 1; }
  public="$(jq -r '.cborHex[4:]|ascii_downcase' "${directory}/${cold}")" || { cntools_pool_key_fail "${cold} has an invalid stake pool verification key encoding"; return 1; }
  if [[ -e "${directory}/${counter}" || -L "${directory}/${counter}" ]]; then
    cntools_pool_artifact_problem_into problem "${directory}/${counter}" || return 1
    [[ -z "${problem}" ]] || { cntools_pool_key_fail "${problem}"; return 1; }
    jq -es --arg pattern "^82${uint}5820${public}$" 'length == 1 and .[0].type == "NodeOperationalCertificateIssueCounter" and
      (.[0].cborHex | type == "string" and (ascii_downcase|test($pattern)))' "${directory}/${counter}" >/dev/null || {
      cntools_pool_key_fail "${counter} is not a valid issue counter for ${cold}"
      return 1
    }
  fi
  if [[ -e "${directory}/${cert}" || -L "${directory}/${cert}" ]]; then
    cntools_pool_key_problem_into problem "${directory}/${kes}" kes verification || return 1
    if [[ "${problem}" == "${kes} is missing" ]]; then
      cntools_pool_key_fail "${kes} is missing, but ${cert} is present"
      return 1
    fi
    [[ -z "${problem}" ]] || { cntools_pool_key_fail "${problem}"; return 1; }
    cntools_pool_artifact_problem_into problem "${directory}/${cert}" || return 1
    [[ -z "${problem}" ]] || { cntools_pool_key_fail "${problem}"; return 1; }
    hot="$(jq -r '.cborHex[4:]|ascii_downcase' "${directory}/${kes}")" || { cntools_pool_key_fail "${kes} has an invalid KES verification key encoding"; return 1; }
    jq -es 'length == 1 and .[0].type == "NodeOperationalCertificate" and (.[0].cborHex | type == "string")' \
      "${directory}/${cert}" >/dev/null || {
      cntools_pool_key_fail "${cert} is not a readable operational certificate"
      return 1
    }
    cbor="$(jq -esr --arg pattern "^82845820${hot}${uint}${uint}5840[0-9a-f]{128}5820${public}$" '
      select(length == 1 and .[0].type == "NodeOperationalCertificate") | .[0].cborHex |
      select(type == "string") | ascii_downcase | select(test($pattern))' "${directory}/${cert}")" || cbor=""
    # This is structural/key binding, not cryptographic signature verification.
    [[ -n "${cbor}" ]] || { cntools_pool_key_fail "${cert} does not match ${kes} and ${cold}"; return 1; }
  fi
  cntools_transaction_temp_file stdout pool-id-output || return 1
  cntools_transaction_temp_file errors pool-id-errors || return 1
  if ! cntools_transaction_run_cli "${stdout}" "${errors}" -- "${CNTOOLS_CLI}" latest stake-pool id \
      --cold-verification-key-file "${directory}/${cold}" --output-bech32; then
    cntools_transaction_log_cli_failure 'Could not derive pool ID' 1 "${errors}" "${stdout}"
    cntools_pool_key_fail "${CNTOOLS_TRANSACTION_ERROR:-Could not derive the pool ID from ${cold}}"
    return 1
  fi
  cntools_pool_id_into pool_id pool_hex "$(< "${stdout}")" || { cntools_pool_key_fail "cardano-cli returned an invalid pool ID for ${cold}"; return 1; }
  for file in "${directory}/${idfile}" "${directory}/${idfile}-bech32"; do
    if [[ -e "${file}" || -L "${file}" ]]; then
      cntools_pool_artifact_problem_into problem "${file}" 1024 || return 1
      [[ -z "${problem}" ]] || { cntools_pool_key_fail "${problem}"; return 1; }
      cntools_pool_id_into cached cached_hex "$(< "${file}")" || { cntools_pool_key_fail "${file##*/} is not a pool ID"; return 1; }
      [[ "${cached}" == "${pool_id}" ]] || { cntools_pool_key_fail "${file##*/} does not match the pool ID derived from ${cold}"; return 1; }
    else
      if [[ "${file}" == "${directory}/${idfile}" ]]; then printf '%s\n' "${pool_hex}" > "${file}"; else printf '%s\n' "${pool_id}" > "${file}"; fi
      chmod 0600 "${file}" || { cntools_pool_key_fail "Could not write ${file##*/}"; return 1; }
    fi
  done
  CNTOOLS_POOL_WRITTEN_ID="${pool_id}"
}
