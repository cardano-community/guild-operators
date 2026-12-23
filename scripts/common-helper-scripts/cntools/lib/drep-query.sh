#!/usr/bin/env bash
# Exact-target DRep registration queries. Never infer identity from metadata.
# shellcheck disable=SC2034
CNTOOLS_DREP_STATUS=""
CNTOOLS_DREP_ACTIVE=""
CNTOOLS_DREP_SOURCE=""
CNTOOLS_DREP_DETAILS='{}'
# Koios activity, voting power and delegators for a local build (see below).
CNTOOLS_DREP_KOIOS_DETAILS='{}'
# One label for the indexed DRep voting power on every screen.
CNTOOLS_DREP_POWER_LABEL='Voting power (snapshot)'

cntools_drep_parse_local() {
  local file="$1" kind="$2" hash="$3" field=keyHash deposit=""
  [[ "${kind}" != script ]] || field=scriptHash
  jq -se 'length == 1 and (.[0] | type == "array" and length <= 1)' "${file}" >/dev/null || return 1
  [[ "$(jq length "${file}")" != 0 ]] || { CNTOOLS_DREP_STATUS=not_registered; return 4; }
  jq -e --arg field "${field}" --arg hash "${hash}" '
    .[0] | type == "array" and length == 2 and
    .[0] == {($field):$hash} and (.[1] | type == "object" and
      (.expiry | type == "number" and . >= 0 and floor == .) and
      (.deposit | type == "number" and . >= 0 and floor == .))' "${file}" >/dev/null || return 1
  # Deposits become transaction refunds: read their exact decimal lexeme before
  # jq 1.6 can round integers above 2^53 into a different lovelace amount.
  cntools_wallet_query_json_uint_field deposit "${file}" deposit || return 1
  CNTOOLS_DREP_STATUS=registered
  # Raw ledger expiry alone does not account for dormant governance epochs.
  CNTOOLS_DREP_ACTIVE=unknown
  CNTOOLS_DREP_DETAILS="$(jq -c --arg deposit "${deposit}" '.[0][1] | {deposit:$deposit, expiry:.expiry,
    meta_url:(.anchor.url // null), meta_hash:(.anchor.dataHash // null)}' "${file}")"
}

cntools_drep_parse_koios() {
  local file="$1" id="$2" kind="$3" hash="$4" deposit=""
  jq -se 'length == 1 and (.[0] | type == "array" and length <= 1)' "${file}" >/dev/null || return 1
  [[ "$(jq length "${file}")" != 0 ]] || { CNTOOLS_DREP_STATUS=not_registered; return 4; }
  jq -e --arg id "${id}" --arg kind "${kind}" --arg hash "${hash}" '
    .[0] | .drep_id == $id and .hex == $hash and .has_script == ($kind == "script") and
    (.drep_status == "registered" or .drep_status == "deregistered" or .drep_status == "not_registered") and
    (.active | type == "boolean")' "${file}" >/dev/null || return 1
  CNTOOLS_DREP_STATUS="$(jq -r '.[0].drep_status' "${file}")"
  [[ "${CNTOOLS_DREP_STATUS}" == registered ]] || return 4
  CNTOOLS_DREP_ACTIVE="$(jq -r '.[0].active' "${file}")"
  CNTOOLS_DREP_DETAILS="$(jq -c '.[0] | {deposit,expiry:.expires_epoch_no,meta_url,meta_hash,
    amount,live_delegator_count}' "${file}")"
  if jq -e '.[0].deposit | type == "number"' "${file}" >/dev/null; then
    cntools_wallet_query_json_uint_field deposit "${file}" deposit || return 1
    CNTOOLS_DREP_DETAILS="$(jq -c --arg deposit "${deposit}" '.deposit=$deposit' <<< "${CNTOOLS_DREP_DETAILS}")" || return 1
  fi
}

cntools_drep_query() {
  local id="$1" kind="$2" hash="$3" backend="$4" output="" errors="" tip="" era="" payload="" status=0 flag=--drep-key-hash
  local verified="" verified_kind="" verified_hash=""
  local -a network=()
  CNTOOLS_DREP_STATUS="" CNTOOLS_DREP_ACTIVE="" CNTOOLS_DREP_SOURCE=""
  CNTOOLS_DREP_DETAILS='{}'
  cntools_drep_id_into verified verified_kind verified_hash "${id}" || return 2
  [[ "${verified}" == "${id}" && "${verified_kind}" == "${kind}" && "${verified_hash}" == "${hash}" ]] || return 2
  [[ "${backend}" == local || "${backend}" == koios ]] || return 2
  if [[ "${kind}" == abstain || "${kind}" == no-confidence ]]; then
    CNTOOLS_DREP_STATUS=predefined CNTOOLS_DREP_ACTIVE=true CNTOOLS_DREP_SOURCE='Predefined ledger option'
    return 0
  fi
  cntools_transaction_temp_file output drep-state || return 1
  if [[ "${backend}" == local ]]; then
    cntools_transaction_temp_file errors drep-errors || return 1
    cntools_transaction_temp_file tip drep-tip || return 1
    cntools_transaction_network_arguments_into network || return 1
    [[ "${kind}" != script ]] || flag=--drep-script-hash
    cntools_transaction_run_cli "${tip}" "${errors}" -- "${CNTOOLS_CLI}" latest query tip "${network[@]}" --socket-path "${CNTOOLS_SOCKET}" || status=$?
    if ((status != 0)); then
      cntools_transaction_log_cli_failure 'Node tip query failed' "${status}" "${errors}" "${tip}"; return 1
    fi
    cntools_query_era_into era "${tip}" || {
      cntools_transaction_set_error 'The node did not report its ledger era, so its DRep state cannot be read.'; return 1;
    }
    cntools_transaction_run_cli "${output}" "${errors}" -- "${CNTOOLS_CLI}" "${era}" query drep-state \
      "${flag}" "${hash}" "${network[@]}" --socket-path "${CNTOOLS_SOCKET}" --output-json || status=$?
    if ((status != 0)); then
      cntools_transaction_log_cli_failure 'DRep state query failed' "${status}" "${errors}" "${output}"; return 1
    fi
    CNTOOLS_DREP_SOURCE='Local node'
    cntools_drep_parse_local "${output}" "${kind}" "${hash}" || return $?
  else
    [[ "${CNTOOLS_KOIOS_ENABLED:-N}" == Y && "${CNTOOLS_KOIOS_API:-}" =~ ^https://[^[:space:]]+$ ]] || return 1
    payload="$(jq -nc --arg id "${id}" '{_drep_ids:[$id]}')" || return 1
    cntools_wallet_query_http "${CNTOOLS_KOIOS_API%/}/drep_info" "${payload}" "${output}" || return 1
    CNTOOLS_DREP_SOURCE='Koios API'
    cntools_drep_parse_koios "${output}" "${id}" "${kind}" "${hash}" || return $?
  fi
  cntools_transaction_log QUERY "DRep=${id} status=${CNTOOLS_DREP_STATUS} active=${CNTOOLS_DREP_ACTIVE} source=${CNTOOLS_DREP_SOURCE}"
}

# The local ledger state has no activity, voting power or delegators. With
# Koios enabled, ask it for them as Info and Cast do; the local registration,
# deposit and anchor stay authoritative, so the CNTOOLS_DREP_* query state is
# left as it was. Sets CNTOOLS_DREP_KOIOS_DETAILS to {amount,
# live_delegator_count, active}; returns 1 when unavailable.
cntools_drep_koios_enrich() {
  local ke_status="${CNTOOLS_DREP_STATUS}" ke_active="${CNTOOLS_DREP_ACTIVE}" ke_source="${CNTOOLS_DREP_SOURCE}" ke_details="${CNTOOLS_DREP_DETAILS}"
  CNTOOLS_DREP_KOIOS_DETAILS='{}'
  [[ "${CNTOOLS_KOIOS_ENABLED:-N}" == Y && "${CNTOOLS_MODE:-offline}" != offline ]] || return 1
  if cntools_drep_query "$1" "$2" "$3" koios && [[ "${CNTOOLS_DREP_STATUS}" == registered ]]; then
    CNTOOLS_DREP_KOIOS_DETAILS="$(jq -c --arg active "${CNTOOLS_DREP_ACTIVE}" \
      '{amount, live_delegator_count, active:(if $active == "true" then true elif $active == "false" then false else null end)}' \
      <<< "${CNTOOLS_DREP_DETAILS}")" || CNTOOLS_DREP_KOIOS_DETAILS='{}'
  fi
  CNTOOLS_DREP_STATUS="${ke_status}" CNTOOLS_DREP_ACTIVE="${ke_active}" CNTOOLS_DREP_SOURCE="${ke_source}" CNTOOLS_DREP_DETAILS="${ke_details}"
  [[ "${CNTOOLS_DREP_KOIOS_DETAILS}" != '{}' ]] || {
    cntools_transaction_log WARN "Koios DRep activity unavailable drep=$1; the local registration is shown alone"
    return 1
  }
}
