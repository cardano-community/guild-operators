#!/usr/bin/env bash
# Settings / IPFS Gateways: the gateways that ipfs:// anchors are downloaded
# through, in order. core/settings.sh owns the list and its file, and
# lib/public-metadata.sh downloads through it.

CNTOOLS_IPFS_ACTION_PATH="/ Settings / IPFS Gateways"
# The identity CID of empty content. A working path gateway serves it at once,
# without looking anything up on the IPFS network.
CNTOOLS_IPFS_TEST_CID="bafkqaaa"
# The last test result of each gateway, shown in the table.
declare -gA CNTOOLS_IPFS_TEST_RESULTS=()

cntools_action_cleanup() {
  cntools_settings_cleanup || true
}

# Asks <gateway> for the test CID and records what happened. Returns 0 when it
# answered.
cntools_ipfs_action_test_one() {
  local gateway="${1:-}" file='' result=''

  [[ -n "${gateway}" && -n "${CNTOOLS_TMP_DIR:-}" ]] || return 2
  file="$(mktemp "${CNTOOLS_TMP_DIR}/.ipfs-gateway-test.XXXXXX")" || return 2
  cntools_api_request GET "${gateway}${CNTOOLS_IPFS_TEST_CID}" "${file}" \
    --location --max-redirs 3 --proto '=https' --proto-redir '=https' --max-filesize 1024 || true
  rm -f -- "${file}"
  case "${CNTOOLS_HTTP_LAST_STATUS:-}" in
    2??) result='Answers' ;;
    429) result='Refused: HTTP 429 (rate limited or closed to programs)' ;;
    curl:28) result="No answer within ${CNTOOLS_CURL_TIMEOUT:-10} seconds" ;;
    curl:6) result='Host not found' ;;
    curl:*) result="Connection failed (curl error ${CNTOOLS_HTTP_LAST_STATUS#curl:})" ;;
    '') result='Not tested: the request was blocked' ;;
    *) result="Refused: HTTP ${CNTOOLS_HTTP_LAST_STATUS}" ;;
  esac
  CNTOOLS_IPFS_TEST_RESULTS["${gateway}"]="${result}"
  cntools_log CHOICE "IPFS gateway test ${gateway}: ${result}" || true
  [[ "${result}" == Answers ]]
}

cntools_ipfs_action_test_all() {
  local gateway=''
  local -a gateways=()

  cntools_ipfs_gateways_into gateways || return 2
  for gateway in "${gateways[@]}"; do
    cntools_ipfs_action_test_one "${gateway}" || true
  done
}

cntools_ipfs_action_render() {
  local index=0 table_width='' available=0 gateway_width=0 heading=''
  local -a gateways=()

  cntools_ipfs_gateways_into gateways || return 1
  table_width="$(cntools_ui_content_width 140 64)" || return 1
  available=$((table_width - 13))
  gateway_width=$((available * 55 / 100))
  (( gateway_width <= 46 )) || gateway_width=46
  heading='IPFS gateways · built-in list'
  [[ -z "${CNTOOLS_IPFS_GATEWAYS:-}" ]] || heading='IPFS gateways · your list'
  cntools_ui_render_detail "${heading}" || return 1
  {
    printf '#\tGateway\tTest\n'
    for (( index = 0; index < ${#gateways[@]}; index++ )); do
      printf '%s\t%s\t%s\n' "$((index + 1))" "${gateways[index]}" \
        "${CNTOOLS_IPFS_TEST_RESULTS[${gateways[index]}]:-Not tested}"
    done
  } | cntools_ui_table --keep-header --separator $'\t' \
    --widths "3,${gateway_width},$((available - gateway_width))"
}

# Picks one of the gateways in use; returns 0 with it.
cntools_ipfs_action_pick_into() {
  local _ciap_output="${1:-}" _ciap_placeholder="${2:-Gateway…}" _ciap_row='' _ciap_index=0
  local -a _ciap_gateways=() _ciap_rows=()

  [[ "${_ciap_output}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  printf -v "${_ciap_output}" '%s' ''
  cntools_ipfs_gateways_into _ciap_gateways || return 2
  for (( _ciap_index = 0; _ciap_index < ${#_ciap_gateways[@]}; _ciap_index++ )); do
    _ciap_rows+=("$((_ciap_index + 1)). ${_ciap_gateways[_ciap_index]}")
  done
  cntools_ui_choose _ciap_row "${_ciap_placeholder}" "${_ciap_rows[@]}" Cancel || return $?
  [[ "${_ciap_row}" != Cancel ]] || return 1
  for (( _ciap_index = 0; _ciap_index < ${#_ciap_rows[@]}; _ciap_index++ )); do
    if [[ "${_ciap_rows[_ciap_index]}" == "${_ciap_row}" ]]; then
      printf -v "${_ciap_output}" '%s' "${_ciap_gateways[_ciap_index]}"
      return 0
    fi
  done
  return 2
}

# Asks for a gateway until it is a usable address that is not in the list yet.
cntools_ipfs_action_input_into() {
  local _ciai_output="${1:-}" _ciai_entered='' _ciai_gateway='' _ciai_known=''
  local -a _ciai_gateways=()

  [[ "${_ciai_output}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  printf -v "${_ciai_output}" '%s' ''
  cntools_ipfs_gateways_into _ciai_gateways || return 2
  while true; do
    cntools_ui_input _ciai_entered 'Gateway address' 'https://example.org/ipfs/' || return $?
    [[ -n "${_ciai_entered}" ]] || return 1
    if [[ "${_ciai_entered,,}" == http://* ]]; then
      cntools_ui_render_status warn 'Gateways are used over HTTPS only. Enter the https:// address.'
      continue
    fi
    if ! cntools_ipfs_gateway_normalize_into _ciai_gateway "${_ciai_entered}"; then
      cntools_ui_render_status warn \
        'Enter an HTTPS gateway address such as https://example.org/ipfs/, without spaces, a login, a query or a fragment.'
      continue
    fi
    for _ciai_known in "${_ciai_gateways[@]}"; do
      [[ "${_ciai_known}" != "${_ciai_gateway}" ]] || break
    done
    if [[ "${_ciai_known}" == "${_ciai_gateway}" ]]; then
      cntools_ui_render_status warn "${_ciai_gateway} is already in the list."
      continue
    fi
    printf -v "${_ciai_output}" '%s' "${_ciai_gateway}"
    return 0
  done
}

cntools_action_main() {
  local selected='' status=0 level='' message='' gateway='' result='' answered=N
  local -a gateways=() choices=() changed=()

  while true; do
    cntools_ipfs_gateways_into gateways || return 2
    cntools_ui_action_begin "IPFS Gateways" "${CNTOOLS_IPFS_ACTION_PATH}"
    if [[ -n "${message}" ]]; then
      cntools_ui_render_status "${level}" "${message}"
      message=''
    else
      cntools_ui_render_status info \
        $'ipfs:// links in proposals, DRep metadata and vote rationales are\ndownloaded through these gateways, in order, until one answers. Where\nthe chain holds a hash, the downloaded bytes are checked against it.'
    fi
    # A failed render is not shown yet: 2 gives the menu banner.
    cntools_ipfs_action_render || return 2
    choices=()
    (( ${#gateways[@]} >= CNTOOLS_IPFS_GATEWAYS_MAX )) || choices+=('Add a gateway')
    # Move before Remove: a filter typed "move" also matches "Remove".
    (( ${#gateways[@]} < 2 )) || choices+=('Move a gateway to the top' 'Remove a gateway')
    choices+=('Test the gateways')
    [[ -z "${CNTOOLS_IPFS_GATEWAYS:-}" ]] || choices+=('Restore the built-in gateways')
    choices+=('Done')

    status=0
    cntools_ui_choose selected 'Choose…' "${choices[@]}" || status=$?
    if (( status == 1 )); then
      cntools_gum_clear
      return 0
    elif (( status != 0 )); then
      return "${status}"
    fi

    # Escape (1) in a step returns to the overview; Ctrl+C (130) leaves.
    status=0
    changed=()
    case "${selected}" in
      'Add a gateway')
        cntools_ui_action_begin "IPFS Gateways" "${CNTOOLS_IPFS_ACTION_PATH} / Add"
        cntools_ui_render_status info \
          $'A path gateway serves content at <address>/<CID>, for example\nhttps://example.org/ipfs/. New gateways are tried after the others.'
        cntools_ipfs_action_input_into gateway || status=$?
        if (( status == 0 )); then
          # Tested before saving so the warning names what went wrong; it is
          # added either way, since a gateway can be down for a moment.
          answered=N
          if cntools_ui_spin_function "Testing ${gateway}…" cntools_ipfs_action_test_one "${gateway}"; then
            answered=Y
          fi
          changed=("${gateways[@]}" "${gateway}")
          if cntools_ipfs_gateways_save "${changed[*]}"; then
            if [[ "${answered}" == Y ]]; then
              level=success
              message="Added ${gateway}. It answers and is tried after the gateways above it."
            else
              result="${CNTOOLS_IPFS_TEST_RESULTS[${gateway}]:-Not tested}"
              level=warn
              message="Added ${gateway}, but it did not pass the test: ${result}. Downloads skip to the next gateway while it fails; remove it if it keeps failing."
            fi
          else
            level=error
            message="The gateway could not be saved and the list is unchanged. See ${CNTOOLS_LOG:-the CNTools log}."
          fi
        fi
        ;;
      'Remove a gateway')
        cntools_ui_action_begin "IPFS Gateways" "${CNTOOLS_IPFS_ACTION_PATH} / Remove"
        cntools_ipfs_action_pick_into gateway 'Gateway to remove…' || status=$?
        if (( status == 0 )); then
          for result in "${gateways[@]}"; do
            [[ "${result}" == "${gateway}" ]] || changed+=("${result}")
          done
          if cntools_ipfs_gateways_save "${changed[*]}"; then
            level=success
            message="Removed ${gateway}."
          else
            level=error
            message="The gateway could not be removed. See ${CNTOOLS_LOG:-the CNTools log}."
          fi
        fi
        ;;
      'Move a gateway to the top')
        cntools_ui_action_begin "IPFS Gateways" "${CNTOOLS_IPFS_ACTION_PATH} / Move"
        cntools_ipfs_action_pick_into gateway 'Gateway to try first…' || status=$?
        if (( status == 0 )) && [[ "${gateway}" == "${gateways[0]}" ]]; then
          level=info
          message="${gateway} is already tried first."
        elif (( status == 0 )); then
          changed=("${gateway}")
          for result in "${gateways[@]}"; do
            [[ "${result}" == "${gateway}" ]] || changed+=("${result}")
          done
          if cntools_ipfs_gateways_save "${changed[*]}"; then
            level=success
            message="${gateway} is now tried first."
          else
            level=error
            message="The order could not be saved and is unchanged. See ${CNTOOLS_LOG:-the CNTools log}."
          fi
        fi
        ;;
      'Test the gateways')
        if ! cntools_ui_spin_function 'Testing the gateways…' cntools_ipfs_action_test_all; then
          level=error
          message="The gateways could not be tested. See ${CNTOOLS_LOG:-the CNTools log}."
        fi
        ;;
      'Restore the built-in gateways')
        cntools_ui_confirm 'Replace your list with the built-in gateways?' false || status=$?
        if (( status == 0 )); then
          if cntools_ipfs_gateways_save ''; then
            level=success
            message="Restored the built-in gateways. They follow future CNTools releases."
          else
            level=error
            message="The built-in gateways could not be restored. See ${CNTOOLS_LOG:-the CNTools log}."
          fi
        fi
        ;;
      'Done')
        return 0
        ;;
      *)
        return 2
        ;;
    esac
    (( status == 0 || status == 1 )) || return "${status}"
  done
}
