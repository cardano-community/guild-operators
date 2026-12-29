#!/usr/bin/env bash
# Read-only pool folder check: what is here, what is missing, and whether the
# present files are usable. Never derives, rewrites or decrypts pool files.
# shellcheck disable=SC2034
declare -a CNTOOLS_POOL_VALIDATE_FILE=() CNTOOLS_POOL_VALIDATE_STATE=()
declare -a CNTOOLS_POOL_VALIDATE_DETAIL=() CNTOOLS_POOL_VALIDATE_ROLE=()
CNTOOLS_POOL_VALIDATE_LAYOUT=''
CNTOOLS_POOL_VALIDATE_ERRORS=0
CNTOOLS_POOL_VALIDATE_WARNINGS=0

cntools_pool_validate_reset() {
  CNTOOLS_POOL_VALIDATE_FILE=(); CNTOOLS_POOL_VALIDATE_STATE=()
  CNTOOLS_POOL_VALIDATE_DETAIL=(); CNTOOLS_POOL_VALIDATE_ROLE=()
  CNTOOLS_POOL_VALIDATE_LAYOUT=''; CNTOOLS_POOL_VALIDATE_ERRORS=0; CNTOOLS_POOL_VALIDATE_WARNINGS=0
}

cntools_pool_validate_add() {
  local file="$1" state="$2" detail="$3" role="$4"
  CNTOOLS_POOL_VALIDATE_FILE+=("${file}")
  CNTOOLS_POOL_VALIDATE_STATE+=("${state}")
  CNTOOLS_POOL_VALIDATE_DETAIL+=("${detail}")
  CNTOOLS_POOL_VALIDATE_ROLE+=("${role}")
  case "${role}" in
    danger) CNTOOLS_POOL_VALIDATE_ERRORS=$((CNTOOLS_POOL_VALIDATE_ERRORS + 1)) ;;
    warning) CNTOOLS_POOL_VALIDATE_WARNINGS=$((CNTOOLS_POOL_VALIDATE_WARNINGS + 1)) ;;
  esac
}

cntools_pool_validate_present() {
  [[ -e "$1" || -L "$1" ]]
}

cntools_pool_validate_cli_ready() {
  [[ -n "${CNTOOLS_CLI:-}" && -x "${CNTOOLS_CLI}" && "${CNTOOLS_CLI}" == /* ]]
}

# Derive a verification key into a temporary file. The pool folder is not changed.
cntools_pool_validate_derive_into() {
  local _cntools_pvd_output="$1" signing="$2" vkey_file="" stdout="" errors=""
  [[ "${_cntools_pvd_output}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  cntools_pool_validate_cli_ready || return 1
  cntools_transaction_temp_file vkey_file pool-validate-vkey || return 1
  cntools_transaction_temp_file stdout pool-validate-vkey-out || return 1
  cntools_transaction_temp_file errors pool-validate-vkey-err || return 1
  cntools_transaction_run_cli "${stdout}" "${errors}" -- "${CNTOOLS_CLI}" key verification-key \
    --signing-key-file "${signing}" --verification-key-file "${vkey_file}" || return 1
  printf -v "${_cntools_pvd_output}" '%s' "${vkey_file}"
}

cntools_pool_validate_keys_match() {
  jq -es 'length == 2 and (.[0].cborHex|ascii_downcase) == (.[1].cborHex|ascii_downcase)' "$1" "$2" >/dev/null
}

cntools_pool_validate_mode_open() {
  local mode=""
  cntools_filesystem_mode_into mode "$1" || return 1
  (( (8#${mode} & 0077) != 0 ))
}

cntools_pool_validate_key_row() {
  local directory="$1" kind="$2" role="$3" key_kind="$4" missing_state="$5" missing_detail="$6" missing_role="$7"
  local name="" problem="" path=""
  cntools_pool_file_name_into name "${kind}" || return 1
  path="${directory}/${name}"
  if ! cntools_pool_validate_present "${path}"; then
    cntools_pool_validate_add "${name}" "${missing_state}" "${missing_detail}" "${missing_role}"
    return 0
  fi
  cntools_pool_key_problem_into problem "${path}" "${role}" "${key_kind}" || return 1
  if [[ -n "${problem}" ]]; then
    cntools_pool_validate_add "${name}" Invalid "${problem}" danger
    return 0
  fi
  if [[ "${key_kind}" == signing ]] && cntools_pool_validate_mode_open "${path}"; then
    cntools_pool_validate_add "${name}" Present "Valid ${role} signing key, but the file is readable by group or others" warning
  else
    cntools_pool_validate_add "${name}" Present "Valid ${role} ${key_kind} key" success
  fi
}

cntools_pool_validate_pair() {
  local directory="$1" role="$2" signing="" verification="" derived="" problem=""
  cntools_pool_file_name_into signing "${role}-skey" || return 1
  cntools_pool_file_name_into verification "${role}-vkey" || return 1
  cntools_pool_validate_present "${directory}/${signing}" || return 0
  cntools_pool_key_problem_into problem "${directory}/${signing}" "${role}" signing || return 1
  [[ -z "${problem}" ]] || return 0
  if ! cntools_pool_validate_cli_ready; then
    cntools_pool_validate_add "${verification}" Unchecked "cardano-cli is not available to check ${verification} against ${signing}" warning
    return 0
  fi
  cntools_pool_validate_derive_into derived "${directory}/${signing}" || {
    cntools_pool_validate_add "${signing}" Invalid "cardano-cli could not derive ${verification} from ${signing}" danger
    return 0
  }
  if cntools_pool_validate_present "${directory}/${verification}"; then
    cntools_pool_key_problem_into problem "${directory}/${verification}" "${role}" verification || return 1
    [[ -n "${problem}" ]] || cntools_pool_validate_keys_match "${directory}/${verification}" "${derived}" ||
      cntools_pool_validate_add "${verification}" Mismatch "${verification} does not match ${signing}" danger
  fi
}

cntools_pool_validate_json_object() {
  local file="$1" name="${1##*/}" problem=""
  cntools_pool_artifact_problem_into problem "${file}" 1048576 || return 1
  if [[ -n "${problem}" ]]; then
    cntools_pool_validate_add "${name}" Invalid "${problem}" danger
    return 0
  fi
  jq -e 'type == "object"' "${file}" >/dev/null 2>&1 || {
    cntools_pool_validate_add "${name}" Invalid "${name} is not a JSON object" danger
    return 0
  }
  cntools_pool_validate_add "${name}" Present "Readable JSON object" success
}

cntools_pool_validate_collect() {
  local directory="$1" name="" path="" problem="" cold="" cold_skey="" hws="" kes="" kes_skey=""
  local vrf="" vrf_skey="" counter="" cert="" start="" idfile="" public="" hot="" cbor=""
  local derived="" pool_id="" pool_hex="" cached="" cached_hex="" stdout="" errors=""
  local hw_public="" cold_public=""
  local cold_skey_here=N cold_vkey_ok=N producer=N entry="" base=""
  local uint='(0[0-9a-f]|1[0-7]|18[0-9a-f]{2}|19[0-9a-f]{4}|1a[0-9a-f]{8}|1b[0-9a-f]{16})'
  local LC_ALL=C
  cntools_pool_validate_reset
  [[ -d "${directory}" && ! -L "${directory}" ]] && cntools_filesystem_path_components_safe "${directory}" || {
    cntools_pool_validate_add "${directory##*/}" Invalid 'The pool folder is missing, linked or on an unsafe path' danger
    return 0
  }

  cntools_pool_file_name_into cold cold-vkey; cntools_pool_file_name_into cold_skey cold-skey
  cntools_pool_file_name_into hws cold-hardware; cntools_pool_file_name_into kes kes-vkey
  cntools_pool_file_name_into kes_skey kes-skey; cntools_pool_file_name_into vrf vrf-vkey
  cntools_pool_file_name_into vrf_skey vrf-skey; cntools_pool_file_name_into counter counter
  cntools_pool_file_name_into cert opcert; cntools_pool_file_name_into start kes-start
  cntools_pool_file_name_into idfile id

  if cntools_pool_validate_present "${directory}/${cold_skey}" ||
     cntools_pool_validate_present "${directory}/${cold_skey}.gpg" ||
     cntools_pool_validate_present "${directory}/${hws}"; then
    cold_skey_here=Y
    CNTOOLS_POOL_VALIDATE_LAYOUT='Cold signing material is on this host'
  elif cntools_pool_validate_present "${directory}/${cold}"; then
    CNTOOLS_POOL_VALIDATE_LAYOUT='Public only · expected on a hot node'
  else
    CNTOOLS_POOL_VALIDATE_LAYOUT='No cold identity'
  fi
  if cntools_pool_validate_present "${directory}/${kes_skey}" ||
     cntools_pool_validate_present "${directory}/${vrf_skey}" ||
     cntools_pool_validate_present "${directory}/${cert}"; then
    producer=Y
  fi

  # Cold identity
  if cntools_pool_validate_present "${directory}/${cold}"; then
    cntools_pool_key_problem_into problem "${directory}/${cold}" cold verification || return 1
    if [[ -n "${problem}" ]]; then
      cntools_pool_validate_add "${cold}" Invalid "${problem}" danger
    else
      cold_vkey_ok=Y
      cntools_pool_validate_add "${cold}" Present 'Valid stake pool verification key' success
    fi
  elif [[ "${cold_skey_here}" == Y && -e "${directory}/${cold_skey}" ]]; then
    cntools_pool_validate_add "${cold}" Missing "${cold} is missing. It can be derived from ${cold_skey}, but CNTools expects the public key in the pool folder." warning
  else
    cntools_pool_validate_add "${cold}" Missing "${cold} is missing. Copy it from the air-gapped system; ${cold_skey} can stay offline." danger
  fi

  if [[ -e "${directory}/${cold_skey}" || -L "${directory}/${cold_skey}" ]]; then
    cntools_pool_key_problem_into problem "${directory}/${cold_skey}" cold signing || return 1
    if [[ -n "${problem}" ]]; then
      cntools_pool_validate_add "${cold_skey}" Invalid "${problem}" danger
    else
      cntools_pool_validate_add "${cold_skey}" Present "SECURITY: ${cold_skey} is a signing key and should never sit on a hot node" warning
      cntools_pool_validate_mode_open "${directory}/${cold_skey}" &&
        cntools_pool_validate_add "${cold_skey}" Present "${cold_skey} is readable by group or others" warning
    fi
  elif [[ -e "${directory}/${cold_skey}.gpg" || -L "${directory}/${cold_skey}.gpg" ]]; then
    cntools_pool_artifact_problem_into problem "${directory}/${cold_skey}.gpg" 1048576 || return 1
    if [[ -n "${problem}" ]]; then
      cntools_pool_validate_add "${cold_skey}.gpg" Invalid "${problem}" danger
    else
      cntools_pool_validate_add "${cold_skey}.gpg" Encrypted "SECURITY: encrypted ${cold_skey} is still cold signing material and should never sit on a hot node" warning
    fi
  elif [[ -e "${directory}/${hws}" || -L "${directory}/${hws}" ]]; then
    cntools_pool_validate_add "${cold_skey}" Missing "OK when the cold key stays on the hardware device" success
  else
    cntools_pool_validate_add "${cold_skey}" Missing "OK on a hot node. Keep ${cold_skey} on the air-gapped system." success
  fi

  if [[ ( -e "${directory}/${cold_skey}" && ( -e "${directory}/${cold_skey}.gpg" || -e "${directory}/${hws}" ) ) ||
        ( -e "${directory}/${cold_skey}.gpg" && -e "${directory}/${hws}" ) ]]; then
    cntools_pool_validate_add "${cold_skey}" Mixed "${cold_skey}, ${cold_skey}.gpg and ${hws} cannot be combined" danger
  fi

  if [[ -e "${directory}/${hws}" || -L "${directory}/${hws}" ]]; then
    cntools_pool_artifact_problem_into problem "${directory}/${hws}" || return 1
    if [[ -n "${problem}" ]]; then
      cntools_pool_validate_add "${hws}" Invalid "${problem}" danger
    elif [[ "${cold_vkey_ok}" != Y ]]; then
      cntools_pool_validate_add "${hws}" Present "${hws} is present, but ${cold} is missing or invalid" danger
    else
      # Read-only copy of the import hardware check, without rewriting files.
      hw_public="$(jq -r '.cborXPubKeyHex[4:68]|ascii_downcase' "${directory}/${hws}")"
      cold_public="$(jq -r '.cborHex[4:]|ascii_downcase' "${directory}/${cold}")"
      if jq -es 'length == 1 and .[0].type == "StakePoolHWSigningFile_ed25519" and
          (.[0].path | type == "string" and test("^1853H/1815H/0H/[0-9]{1,10}H$")) and
          (.[0].cborXPubKeyHex | type == "string" and test("^5840[0-9a-fA-F]{128}$"))' "${directory}/${hws}" >/dev/null &&
         [[ "${hw_public}" == "${cold_public}" ]]; then
        cntools_pool_validate_add "${hws}" Present "Hardware cold reference matches ${cold}" success
      else
        cntools_pool_validate_add "${hws}" Invalid "${hws} does not match ${cold} or a supported CIP-1853 path" danger
      fi
    fi
  fi

  [[ "${cold_skey_here}" != Y ]] || cntools_pool_validate_pair "${directory}" cold

  # Operational keys: a producer needs them; a signing-only folder may omit them.
  if [[ "${producer}" == Y || "${cold_skey_here}" != Y ]]; then
    cntools_pool_validate_key_row "${directory}" kes-vkey kes verification Missing \
      "${kes} is missing. A block producer needs the current KES public key." warning
    cntools_pool_validate_key_row "${directory}" kes-skey kes signing Missing \
      "${kes_skey} is missing. A block producer needs the current KES signing key." warning
    cntools_pool_validate_key_row "${directory}" vrf-vkey vrf verification Missing \
      "${vrf} is missing. A block producer needs the VRF public key." warning
    cntools_pool_validate_key_row "${directory}" vrf-skey vrf signing Missing \
      "${vrf_skey} is missing. A block producer needs the VRF signing key." warning
  else
    cntools_pool_validate_key_row "${directory}" kes-vkey kes verification Missing \
      "OK on a signing host. Copy ${kes} with the operational files when the producer needs them." success
    cntools_pool_validate_key_row "${directory}" kes-skey kes signing Missing \
      "OK on a signing host. The producer needs ${kes_skey}." success
    cntools_pool_validate_key_row "${directory}" vrf-vkey vrf verification Missing \
      "OK on a signing host." success
    cntools_pool_validate_key_row "${directory}" vrf-skey vrf signing Missing \
      "OK on a signing host. The producer needs ${vrf_skey}." success
  fi
  cntools_pool_validate_pair "${directory}" kes
  cntools_pool_validate_pair "${directory}" vrf

  if [[ "${cold_skey_here}" == Y && "${producer}" == Y ]]; then
    cntools_pool_validate_add "${cold_skey}" Present "SECURITY: cold signing material and operational keys are on the same host" warning
  fi

  # Counter, certificate, KES start and pool ID
  if cntools_pool_validate_present "${directory}/${counter}"; then
    cntools_pool_artifact_problem_into problem "${directory}/${counter}" || return 1
    if [[ -n "${problem}" ]]; then
      cntools_pool_validate_add "${counter}" Invalid "${problem}" danger
    elif [[ "${cold_vkey_ok}" != Y ]]; then
      cntools_pool_validate_add "${counter}" Unchecked "${counter} cannot be checked without a valid ${cold}" danger
    else
      public="$(jq -r '.cborHex[4:]|ascii_downcase' "${directory}/${cold}")"
      if jq -es --arg pattern "^82${uint}5820${public}$" 'length == 1 and .[0].type == "NodeOperationalCertificateIssueCounter" and
          (.[0].cborHex | type == "string" and (ascii_downcase|test($pattern)))' "${directory}/${counter}" >/dev/null; then
        cntools_pool_validate_add "${counter}" Present "Issue counter matches ${cold}" success
      else
        cntools_pool_validate_add "${counter}" Invalid "${counter} is not a valid issue counter for ${cold}" danger
      fi
    fi
  else
    cntools_pool_validate_add "${counter}" Missing "${counter} is missing. KES rotation needs the current issue counter." warning
  fi

  if cntools_pool_validate_present "${directory}/${cert}"; then
    cntools_pool_artifact_problem_into problem "${directory}/${cert}" || return 1
    if [[ -n "${problem}" ]]; then
      cntools_pool_validate_add "${cert}" Invalid "${problem}" danger
    elif [[ "${cold_vkey_ok}" != Y ]]; then
      cntools_pool_validate_add "${cert}" Unchecked "${cert} cannot be checked without a valid ${cold}" danger
    elif ! cntools_pool_validate_present "${directory}/${kes}"; then
      cntools_pool_validate_add "${cert}" Unchecked "${kes} is missing, but ${cert} is present" danger
    else
      cntools_pool_key_problem_into problem "${directory}/${kes}" kes verification || return 1
      if [[ -n "${problem}" ]]; then
        cntools_pool_validate_add "${cert}" Unchecked "${cert} cannot be checked because ${problem}" danger
      else
        public="$(jq -r '.cborHex[4:]|ascii_downcase' "${directory}/${cold}")"
        hot="$(jq -r '.cborHex[4:]|ascii_downcase' "${directory}/${kes}")"
        if jq -es 'length == 1 and .[0].type == "NodeOperationalCertificate" and (.[0].cborHex | type == "string")' \
            "${directory}/${cert}" >/dev/null; then
          cbor="$(jq -esr --arg pattern "^82845820${hot}${uint}${uint}5840[0-9a-f]{128}5820${public}$" '
            select(length == 1 and .[0].type == "NodeOperationalCertificate") | .[0].cborHex |
            select(type == "string") | ascii_downcase | select(test($pattern))' "${directory}/${cert}")" || cbor=""
          if [[ -n "${cbor}" ]]; then
            cntools_pool_validate_add "${cert}" Present "Certificate matches ${kes} and ${cold}" success
          else
            cntools_pool_validate_add "${cert}" Invalid "${cert} does not match ${kes} and ${cold}" danger
          fi
        else
          cntools_pool_validate_add "${cert}" Invalid "${cert} is not a readable operational certificate" danger
        fi
      fi
    fi
  elif [[ "${producer}" == Y || "${cold_skey_here}" != Y ]]; then
    cntools_pool_validate_add "${cert}" Missing "${cert} is missing. A block producer needs an operational certificate." warning
  else
    cntools_pool_validate_add "${cert}" Missing "OK on a signing host until a certificate is issued." success
  fi

  if cntools_pool_validate_present "${directory}/${start}"; then
    cntools_pool_artifact_problem_into problem "${directory}/${start}" 64 || return 1
    if [[ -n "${problem}" ]]; then
      cntools_pool_validate_add "${start}" Invalid "${problem}" danger
    elif [[ ! "$(< "${directory}/${start}")" =~ ^(0|[1-9][0-9]{0,9})$ ]]; then
      cntools_pool_validate_add "${start}" Invalid "${start} is not a KES period" danger
    else
      cntools_pool_validate_add "${start}" Present "KES start period $(< "${directory}/${start}")" success
    fi
  elif cntools_pool_validate_present "${directory}/${cert}"; then
    cntools_pool_validate_add "${start}" Missing "${start} is missing. Show and KES health use it with ${cert}." warning
  else
    cntools_pool_validate_add "${start}" Missing "OK until an operational certificate is issued." success
  fi

  if [[ "${cold_vkey_ok}" == Y ]] && cntools_pool_validate_cli_ready; then
    cntools_transaction_temp_file stdout pool-validate-id || return 1
    cntools_transaction_temp_file errors pool-validate-id-errors || return 1
    if cntools_transaction_run_cli "${stdout}" "${errors}" -- "${CNTOOLS_CLI}" latest stake-pool id \
        --cold-verification-key-file "${directory}/${cold}" --output-bech32 &&
       cntools_pool_id_into pool_id pool_hex "$(< "${stdout}")"; then
      for name in "${idfile}" "${idfile}-bech32"; do
        path="${directory}/${name}"
        if cntools_pool_validate_present "${path}"; then
          cntools_pool_artifact_problem_into problem "${path}" 1024 || return 1
          if [[ -n "${problem}" ]]; then
            cntools_pool_validate_add "${name}" Invalid "${problem}" danger
          elif cntools_pool_id_into cached cached_hex "$(< "${path}")" && [[ "${cached}" == "${pool_id}" ]]; then
            cntools_pool_validate_add "${name}" Present "Matches the pool ID from ${cold}" success
          else
            cntools_pool_validate_add "${name}" Invalid "${name} does not match the pool ID derived from ${cold}" danger
          fi
        else
          cntools_pool_validate_add "${name}" Missing "OK. CNTools can derive the pool ID from ${cold}." success
        fi
      done
    else
      cntools_pool_validate_add "${idfile}" Unchecked "cardano-cli could not derive the pool ID from ${cold}" warning
    fi
  else
    for name in "${idfile}" "${idfile}-bech32"; do
      path="${directory}/${name}"
      if cntools_pool_validate_present "${path}"; then
        cntools_pool_artifact_problem_into problem "${path}" 1024 || return 1
        if [[ -n "${problem}" ]]; then
          cntools_pool_validate_add "${name}" Invalid "${problem}" danger
        elif cntools_pool_id_into cached cached_hex "$(< "${path}")"; then
          cntools_pool_validate_add "${name}" Present "Stored pool ID; ${cold} was not used to verify it" warning
        else
          cntools_pool_validate_add "${name}" Invalid "${name} is not a pool ID" danger
        fi
      else
        cntools_pool_validate_add "${name}" Missing "No stored pool ID" warning
      fi
    done
  fi

  # Optional BLS and Calidus files
  for name in bls-skey bls-vkey; do
    cntools_pool_file_name_into path "${name}" || return 1
    if cntools_pool_validate_present "${directory}/${path}"; then
      cntools_pool_validate_key_row "${directory}" "${name}" bls "${name#bls-}" Present '' success
    else
      cntools_pool_validate_add "${path}" Missing 'Optional. Needed only after a BLS key is registered.' muted
    fi
  done
  cntools_pool_validate_pair "${directory}" bls

  cntools_pool_file_name_into name calidus-skey
  if [[ -e "${directory}/${name}" || -L "${directory}/${name}" ]]; then
    if cntools_wallet_key_normal_envelope_valid "${directory}/${name}" payment signing ||
       cntools_wallet_key_extended_envelope_valid "${directory}/${name}" payment signing; then
      cntools_pool_validate_add "${name}" Present 'Valid Calidus signing key' success
    else
      cntools_pool_validate_add "${name}" Invalid "${name} is not a valid Calidus signing key" danger
    fi
  elif [[ -e "${directory}/${name}.gpg" || -L "${directory}/${name}.gpg" ]]; then
    cntools_pool_artifact_problem_into problem "${directory}/${name}.gpg" 1048576 || return 1
    [[ -z "${problem}" ]] && cntools_pool_validate_add "${name}.gpg" Encrypted 'Encrypted Calidus signing key' success ||
      cntools_pool_validate_add "${name}.gpg" Invalid "${problem}" danger
  else
    cntools_pool_validate_add "${name}" Missing 'Optional. Needed only for Calidus registration from this host.' muted
  fi
  cntools_pool_file_name_into name calidus-vkey
  if cntools_pool_validate_present "${directory}/${name}"; then
    if cntools_wallet_key_normal_envelope_valid "${directory}/${name}" payment verification ||
       cntools_wallet_key_extended_envelope_valid "${directory}/${name}" payment verification; then
      cntools_pool_validate_add "${name}" Present 'Valid Calidus verification key' success
    else
      cntools_pool_validate_add "${name}" Invalid "${name} is not a valid Calidus verification key" danger
    fi
  else
    cntools_pool_validate_add "${name}" Missing 'Optional.' muted
  fi
  cntools_pool_file_name_into name calidus-id
  if cntools_pool_validate_present "${directory}/${name}"; then
    cntools_pool_artifact_problem_into problem "${directory}/${name}" 256 || return 1
    [[ -z "${problem}" ]] && cntools_pool_validate_add "${name}" Present 'Calidus ID file is readable' success ||
      cntools_pool_validate_add "${name}" Invalid "${problem}" danger
  else
    cntools_pool_validate_add "${name}" Missing 'Optional.' muted
  fi

  cntools_pool_file_name_into name config
  if cntools_pool_validate_present "${directory}/${name}"; then
    cntools_pool_validate_json_object "${directory}/${name}"
  else
    cntools_pool_validate_add "${name}" Missing 'Optional local registration draft.' muted
  fi
  if cntools_pool_validate_present "${directory}/poolmeta.json"; then
    cntools_pool_validate_json_object "${directory}/poolmeta.json"
  else
    cntools_pool_validate_add poolmeta.json Missing 'Optional local metadata draft.' muted
  fi

  for entry in "${directory}"/* "${directory}"/.[!.]* "${directory}"/..?*; do
    [[ -e "${entry}" || -L "${entry}" ]] || continue
    base="${entry##*/}"
    case "${base}" in
      "${cold}"|"${cold_skey}"|"${cold_skey}.gpg"|"${hws}"|"${kes}"|"${kes_skey}"|"${vrf}"|"${vrf_skey}"|"${counter}"|"${cert}"|"${start}"|"${idfile}"|"${idfile}-bech32"|pool.config|poolmeta.json) continue ;;
    esac
    cntools_pool_file_name_into name calidus-skey; [[ "${base}" != "${name}" && "${base}" != "${name}.gpg" ]] || continue
    cntools_pool_file_name_into name calidus-vkey; [[ "${base}" != "${name}" ]] || continue
    cntools_pool_file_name_into name calidus-id; [[ "${base}" != "${name}" ]] || continue
    cntools_pool_file_name_into name bls-skey; [[ "${base}" != "${name}" ]] || continue
    cntools_pool_file_name_into name bls-vkey; [[ "${base}" != "${name}" ]] || continue
    cntools_pool_file_name_into name config; [[ "${base}" != "${name}" ]] || continue
    if [[ -L "${entry}" ]]; then
      cntools_pool_validate_add "${base}" Invalid "${base} is a symbolic link" danger
    elif [[ -d "${entry}" ]]; then
      cntools_pool_validate_add "${base}" Extra "${base} is a directory; pool files stay in the top-level folder" warning
    else
      cntools_pool_validate_add "${base}" Extra 'Not a standard pool file' muted
    fi
  done
}

cntools_pool_validate_rows() {
  local index=0 value=""
  cntools_table_pair Layout "${CNTOOLS_POOL_VALIDATE_LAYOUT}" value
  for index in "${!CNTOOLS_POOL_VALIDATE_FILE[@]}"; do
    value="${CNTOOLS_POOL_VALIDATE_STATE[index]}"
    [[ -z "${CNTOOLS_POOL_VALIDATE_DETAIL[index]}" ]] || value+=" · ${CNTOOLS_POOL_VALIDATE_DETAIL[index]}"
    cntools_table_pair "${CNTOOLS_POOL_VALIDATE_FILE[index]}" "${value}" "${CNTOOLS_POOL_VALIDATE_ROLE[index]}"
  done
}

cntools_pool_action_validate() {
  local selected="" status=0
  cntools_ui_action_begin Validate '/ Pool / Validate'
  if ! cntools_pool_catalog_build; then
    cntools_ui_render_status error "The pool directory could not be read safely. See ${CNTOOLS_LOG}."; cntools_ui_wait; return 1
  fi
  if (( ${#CNTOOLS_POOL_NAMES[@]} == 0 )); then cntools_pool_empty_notice; return 0; fi
  cntools_pool_choose_into selected 'Pool to validate' || status=$?
  ((status != 1)) || return 0
  ((status == 0)) || return "${status}"
  cntools_ui_action_begin Validate '/ Pool / Validate'
  cntools_ui_spin_function 'Checking pool files…' cntools_pool_validate_collect "${CNTOOLS_POOL_DIRECTORIES[selected]}" || return 1
  cntools_pool_validate_rows | cntools_table_render "Validate · ${CNTOOLS_POOL_NAMES[selected]}" || return 1
  if (( CNTOOLS_POOL_VALIDATE_ERRORS > 0 )); then
    cntools_ui_render_status error "${CNTOOLS_POOL_VALIDATE_ERRORS} problem(s) need attention. Nothing was changed."
  elif (( CNTOOLS_POOL_VALIDATE_WARNINGS > 0 )); then
    cntools_ui_render_status warn "${CNTOOLS_POOL_VALIDATE_WARNINGS} warning(s). Nothing was changed."
  else
    cntools_ui_render_status info 'The pool files that are present are usable. Nothing was changed.'
  fi
  cntools_transaction_log POOL "Validated pool=${CNTOOLS_POOL_NAMES[selected]} errors=${CNTOOLS_POOL_VALIDATE_ERRORS} warnings=${CNTOOLS_POOL_VALIDATE_WARNINGS}"
  cntools_ui_wait
}
