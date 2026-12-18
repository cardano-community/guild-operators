#!/usr/bin/env bash
# Shared, verified payment identity and change address for key-wallet actions.
# Every refusal names the wallet, the file and what is wrong with it.
# shellcheck disable=SC2034

cntools_payment_fail() {
  cntools_transaction_set_error "The funding wallet ${CNTOOLS_PAYMENT_FAIL_NAME:-} ${1:-cannot be used}."
  return 1
}

# An address shortened for a message: the start and the end.
cntools_payment_address_short() {
  local address="${1:-}"
  (( ${#address} > 24 )) || { printf '%s' "${address}"; return 0; }
  printf '%s…%s' "${address:0:14}" "${address: -6}"
}

# Why the wallet has no usable payment address, in words.
cntools_payment_address_problem_into() {
  local _cntools_pap_name="${1:-}" _cntools_pap_directory="${2:-}" _cntools_pap_problem=''
  local _cntools_pap_address="${CNTOOLS_WALLET_PAY_ADDR_FILENAME:-payment.addr}"
  local _cntools_pap_vkey="${CNTOOLS_WALLET_PAY_VKEY_FILENAME:-payment.vkey}"
  local _cntools_pap_skey="${CNTOOLS_WALLET_PAY_SKEY_FILENAME:-payment.skey}"
  local _cntools_pap_hardware="${CNTOOLS_WALLET_HW_PAY_SKEY_FILENAME:-payment.hwsfile}"
  [[ "${_cntools_pap_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_pap_ref="${_cntools_pap_name}"
  _cntools_pap_ref=''
  if [[ -e "${_cntools_pap_directory}/${_cntools_pap_address}" || -L "${_cntools_pap_directory}/${_cntools_pap_address}" ]]; then
    cntools_wallet_address_problem_into _cntools_pap_problem "${_cntools_pap_directory}/${_cntools_pap_address}" payment
    _cntools_pap_ref="cannot pay: ${_cntools_pap_address} ${_cntools_pap_problem:-is not valid}"
  elif [[ -e "${_cntools_pap_directory}/${_cntools_pap_vkey}" || -L "${_cntools_pap_directory}/${_cntools_pap_vkey}" ]]; then
    if [[ -z "${CNTOOLS_CLI:-}" || ! -x "${CNTOOLS_CLI}" ]]; then
      _cntools_pap_ref="cannot pay: ${_cntools_pap_address} is missing and cardano-cli (${CNTOOLS_CLI:-not set}) is not available to make it"
    else
      _cntools_pap_ref="cannot pay: ${_cntools_pap_address} is missing and could not be made from ${_cntools_pap_vkey}"
    fi
  elif [[ -e "${_cntools_pap_directory}/${_cntools_pap_skey}.gpg" ]]; then
    _cntools_pap_ref="cannot pay: ${_cntools_pap_vkey} is missing and ${_cntools_pap_skey} is encrypted. Decrypt the wallet (Wallet → Decrypt) once so CNTools can make ${_cntools_pap_vkey} and ${_cntools_pap_address}"
  elif [[ -e "${_cntools_pap_directory}/${_cntools_pap_hardware}" ]]; then
    _cntools_pap_ref="cannot pay: ${_cntools_pap_vkey} is missing beside ${_cntools_pap_hardware}. Import the hardware wallet again to restore it"
  else
    _cntools_pap_ref="cannot pay: it has no payment key (${_cntools_pap_vkey}) and no payment script"
  fi
}

cntools_payment_prepare_wallet() {
  local directory="${1:-}" kind="" identity="" role="" file="" problem="" name="" address_file=""
  name="${directory%/}"; name="${name##*/}"
  CNTOOLS_PAYMENT_FAIL_NAME="${name}"
  cntools_wallet_directory_safe "${directory}" || {
    cntools_wallet_directory_problem_into problem "${directory}"
    cntools_payment_fail "cannot be used: ${problem}"; return 1;
  }
  cntools_wallet_prepare_selected_material "${directory}" || {
    cntools_wallet_material_summary_into problem "The funding wallet ${name}"
    cntools_transaction_set_error "${problem}"; return 1;
  }
  CNTOOLS_PAYMENT_TYPE="$(cntools_wallet_type "${directory}")" || {
    cntools_payment_fail "cannot be used: its folder could not be read"; return 1;
  }
  if [[ "${CNTOOLS_PAYMENT_TYPE}" == MultiSig ]]; then
    if [[ "${2:-}" == multisig ]] && declare -F cntools_multisig_spend_prepare >/dev/null; then
      cntools_multisig_spend_prepare "${directory}"
      return $?
    fi
    cntools_transaction_set_error "Multisig spending is not yet supported for this action."; return 1
  fi
  CNTOOLS_PAYMENT_ADDRESS=""; CNTOOLS_PAYMENT_PAYMENT=""; CNTOOLS_PAYMENT_SOURCE=""
  cntools_wallet_read_address "${directory}" payment CNTOOLS_PAYMENT_PAYMENT || {
    cntools_payment_address_problem_into problem "${directory}"
    cntools_payment_fail "${problem}"; return 1;
  }
  cntools_wallet_read_address "${directory}" base CNTOOLS_PAYMENT_ADDRESS || CNTOOLS_PAYMENT_ADDRESS="${CNTOOLS_PAYMENT_PAYMENT}"
  address_file="${CNTOOLS_WALLET_BASE_ADDR_FILENAME:-base.addr}"
  [[ "${CNTOOLS_PAYMENT_ADDRESS}" != "${CNTOOLS_PAYMENT_PAYMENT}" ]] || address_file="${CNTOOLS_WALLET_PAY_ADDR_FILENAME:-payment.addr}"
  cntools_recipient_validate "${CNTOOLS_PAYMENT_ADDRESS}" || {
    cntools_payment_fail "cannot pay: the address in ${address_file} has a script payment part, which this wallet's payment key cannot spend"; return 1;
  }
  CNTOOLS_PAYMENT_VKEY="${directory}/${CNTOOLS_WALLET_PAY_VKEY_FILENAME}"
  cntools_wallet_key_validate "${CNTOOLS_PAYMENT_VKEY}" payment any || {
    cntools_wallet_key_problem_into problem "${CNTOOLS_PAYMENT_VKEY}" payment any
    cntools_payment_fail "cannot pay: ${CNTOOLS_WALLET_PAY_VKEY_FILENAME} ${problem:-is not a payment verification key}"; return 1;
  }
  cntools_wallet_id_read_credential "${directory}" payment CNTOOLS_PAYMENT_CREDENTIAL || {
    cntools_wallet_id_problem_into problem "${directory}/${CNTOOLS_WALLET_PAY_CRED_FILENAME:-payment.cred}"
    cntools_payment_fail "cannot pay: ${CNTOOLS_WALLET_PAY_CRED_FILENAME:-payment.cred} ${problem:-is not valid}"; return 1;
  }
  file="${directory}/${CNTOOLS_WALLET_PAY_SKEY_FILENAME}"
  [[ "${CNTOOLS_PAYMENT_TYPE}" != Hardware ]] || file="${directory}/${CNTOOLS_WALLET_HW_PAY_SKEY_FILENAME}"
  if cntools_transaction_source_kind_into kind "${file}"; then
    case "${CNTOOLS_PAYMENT_TYPE}:${kind}" in
      Hardware:hardware|CLI:cli|Mnemonic:cli) CNTOOLS_PAYMENT_SOURCE="${file}" ;;
    esac
  fi
  # Re-derive public addresses in private temporary files, never replace cached
  # artifacts. A stale address must not redirect change away from this key.
  for role in payment base; do
    [[ "${role}" != base || "${CNTOOLS_PAYMENT_ADDRESS}" != "${CNTOOLS_PAYMENT_PAYMENT}" ]] || continue
    cntools_transaction_temp_file file payment-address || {
      cntools_payment_fail "could not be checked: CNTools could not create a temporary file in ${CNTOOLS_TRANSACTION_TEMP_DIR:-its temporary folder}"; return 1;
    }
    local errors=""
    cntools_transaction_temp_file errors payment-address-error || {
      cntools_payment_fail "could not be checked: CNTools could not create a temporary file in ${CNTOOLS_TRANSACTION_TEMP_DIR:-its temporary folder}"; return 1;
    }
    local -a args=(--payment-verification-key-file "${CNTOOLS_PAYMENT_VKEY}") network=()
    [[ "${role}" != base ]] || args+=(--stake-verification-key-file "${directory}/${CNTOOLS_WALLET_STAKE_VKEY_FILENAME}")
    cntools_transaction_network_arguments_into network "${CNTOOLS_NETWORK}" || {
      cntools_payment_fail "could not be checked: addresses are not known for network ${CNTOOLS_NETWORK:-unset}"; return 1;
    }
    local status=0
    cntools_transaction_run_cli "${file}" "${errors}" -- "${CNTOOLS_CLI}" address build \
      "${args[@]}" "${network[@]}" || status=$?
    if (( status != 0 )); then
      cntools_transaction_log_cli_failure "The funding wallet ${name} could not be checked: cardano-cli could not build its ${role} address" "${status}" "${errors}" "${file}"
      return 1
    fi
    identity="$(< "${file}")"
    if [[ "${role}" == payment ]]; then
      address_file="${CNTOOLS_WALLET_PAY_ADDR_FILENAME:-payment.addr}" problem="${CNTOOLS_PAYMENT_PAYMENT}"
    else
      address_file="${CNTOOLS_WALLET_BASE_ADDR_FILENAME:-base.addr}" problem="${CNTOOLS_PAYMENT_ADDRESS}"
    fi
    [[ "${identity}" == "${problem}" ]] || {
      cntools_transaction_log ERROR "Funding wallet ${name}: ${address_file} holds ${problem}, its keys give ${identity}"
      cntools_payment_fail "cannot pay: ${address_file} holds $(cntools_payment_address_short "${problem}"), but its keys give $(cntools_payment_address_short "${identity}"). Move ${address_file} out of the wallet folder and CNTools makes it again from the keys"
      return 1
    }
  done
  CNTOOLS_PAYMENT_DIRECTORY="${directory}"; CNTOOLS_PAYMENT_WALLET="${directory##*/}"
}
