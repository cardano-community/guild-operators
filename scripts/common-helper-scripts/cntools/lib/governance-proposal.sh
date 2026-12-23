#!/usr/bin/env bash
# Active proposal catalog. On-chain identities, not off-chain titles, are authoritative.
# shellcheck disable=SC2034
CNTOOLS_PROPOSALS='[]'
CNTOOLS_PROPOSAL_EPOCH=0
CNTOOLS_PROPOSAL_BACKEND=''
CNTOOLS_PROPOSAL_SELECTED='{}'
CNTOOLS_PROPOSAL_GOV_STATE=''

# CIP-129 uses a one-byte action index. The ledger/CLI also accepts Word16:
# retain hash#index for larger indices instead of truncating them to a CIP ID.
cntools_proposal_id_into() {
  local -n gp_id_result="$1"
  local gp_tx="$2" gp_ix="$3" gp_hex=''
  [[ "${gp_tx}" =~ ^[0-9a-f]{64}$ && "${gp_ix}" =~ ^(0|[1-9][0-9]{0,4})$ ]] || return 2
  (( gp_ix <= 65535 )) || return 2
  if (( gp_ix > 255 )); then gp_id_result="${gp_tx}#${gp_ix}"; return 0; fi
  printf -v gp_hex '%02x' "${gp_ix}"
  cntools_drep_bech32_into "${1}" "${gp_tx}${gp_hex}" gov_action
}

cntools_proposals_parse() {
  local file="$1" backend="$2" epoch="$3" normalized=''
  [[ "${epoch}" =~ ^(0|[1-9][0-9]{0,7})$ && "${backend}" =~ ^(local|koios)$ ]] || return 2
  normalized="$(jq -cse --arg backend "${backend}" --argjson epoch "${epoch}" '
    def epoch: type == "number" and . >= 0 and . <= 99999999 and floor == .;
    def voteMap: type == "object" and all(.[]; . == "VoteYes" or . == "VoteNo" or . == "Abstain" or . == "VoteAbstain");
    def totals: [to_entries[].value] | {Yes:(map(select(. == "VoteYes"))|length),No:(map(select(. == "VoteNo"))|length),Abstain:(map(select(. == "Abstain" or . == "VoteAbstain"))|length)};
    select(length == 1) | .[0] |
    (if $backend == "local" then
      # Ratified this epoch and awaiting enactment: no longer worth a vote.
      ([(.nextRatifyState.enactedGovActions // [])[] |
        (if type == "object" and has("actionId") then .actionId else . end) |
        select(type == "object" and (.txId|type) == "string" and (.govActionIx|type) == "number") |
        .txId + "#" + (.govActionIx|tostring)]) as $ratified |
      .proposals | if type == "object" then [.[]] else . end |
      if type != "array" then error("Missing proposal array") else . end |
      map(if (.actionId.txId | type == "string") and (.actionId.govActionIx | type == "number") and
        (.proposedIn | epoch) and (.expiresAfter | epoch) and
        (.proposalProcedure.govAction | type == "object") and
        (.dRepVotes | voteMap) and (.committeeVotes | voteMap) and (.stakePoolVotes | voteMap)
        then {tx:.actionId.txId,index:.actionId.govActionIx,type:.proposalProcedure.govAction.tag,
          proposed:.proposedIn,expires:.expiresAfter,action:.proposalProcedure.govAction,
          anchor:(.proposalProcedure.anchor // null),deposit:(.proposalProcedure.deposit|tostring),
          returnAddress:.proposalProcedure.returnAddr,metadata:null,title:null,
          ratified:((.actionId.txId + "#" + (.actionId.govActionIx|tostring)) as $key | any($ratified[]; . == $key)),
          votes:.dRepVotes,counts:{DRep:(.dRepVotes|totals),Committee:(.committeeVotes|totals),SPO:(.stakePoolVotes|totals)}}
        else error("Malformed local proposal") end)
    else
      if type != "array" then error("Missing Koios proposal array") else . end |
      map(if (.proposal_tx_hash | type == "string") and (.proposal_index | type == "number") and
        (.proposed_epoch | epoch) and (.expiration | epoch) and (.proposal_description | type == "object")
        then {tx:.proposal_tx_hash,index:.proposal_index,type:(if .proposal_type == "NewCommittee" then "UpdateCommittee" else .proposal_type end),proposed:.proposed_epoch,expires:.expiration,
          action:.proposal_description,anchor:(if .meta_url == null then null else {url:.meta_url,dataHash:.meta_hash} end),
          deposit:(.deposit|tostring),returnAddress:.return_address,metadata:null,
          title:null,ratified:(.ratified_epoch != null),
          closed:(.enacted_epoch != null or .dropped_epoch != null or .expired_epoch != null),votes:null,counts:null,
          id:.proposal_id}
        else error("Malformed Koios proposal") end)
    end) |
    if all(.[]; (.tx | test("^[0-9a-f]{64}$")) and
      (.index >= 0 and .index <= 65535 and (.index|floor) == .index) and
      (.type | type == "string" and IN("ParameterChange","HardForkInitiation","TreasuryWithdrawals","NoConfidence","UpdateCommittee","NewConstitution","InfoAction")) and
      .type == .action.tag and .proposed <= $epoch and .expires >= .proposed and
      (.anchor == null or (.anchor.url | type == "string") and (.anchor.dataHash | type == "string" and test("^[0-9a-f]{64}$"))))
    then map(select(.expires >= $epoch and .closed != true)) | sort_by(.proposed,.tx,.index) | reverse
    else error("Invalid proposal identity or epoch") end |
    if ([.[] | [.tx,.index]] | length == (unique|length)) then . else error("Duplicate proposal") end
  ' "${file}")" || {
    cntools_transaction_set_error 'The governance proposal response could not be interpreted safely.'; return 1;
  }
  local id='' expected='' tx='' index='' result='[]'
  local -a identities=()
  # Validate every Koios CIP-129 identity against its transaction and index.
  while IFS=$'\037' read -r tx index id; do
    [[ -n "${tx}" ]] || continue
    cntools_proposal_id_into expected "${tx}" "${index}" || return 1
    [[ -z "${id}" || "${id}" == "${expected}" ]] || {
      cntools_transaction_set_error 'Koios returned a proposal ID that does not match its transaction and index.'; return 1;
    }
    identities+=("${expected}")
  done < <(jq -r '.[] | [.tx,(.index|tostring),(.id // "")] | join("\u001f")' <<< "${normalized}")
  result="$(jq -cs '.[0] as $list | .[1] as $ids | $list | to_entries | map(.value + {id:$ids[.key]})' \
    <(printf '%s\n' "${normalized}") <(printf '%s\n' "${identities[@]}" | jq -Rsc 'split("\n") | map(select(length>0))'))" || return 1
  CNTOOLS_PROPOSALS="${result}" CNTOOLS_PROPOSAL_EPOCH="${epoch}" CNTOOLS_PROPOSAL_BACKEND="${backend}"
}

# The proposal_list columns the catalog reads. Off-chain metadata is not one
# of them: it comes from each anchor (cntools_proposals_metadata_collect).
CNTOOLS_PROPOSAL_KOIOS_SELECT='select=proposal_id,proposal_tx_hash,proposal_index,proposal_type,proposal_description,deposit,return_address,proposed_epoch,ratified_epoch,enacted_epoch,dropped_epoch,expired_epoch,expiration,meta_url,meta_hash'

# Active proposals from Koios, paginated below PostgREST's row cap, into
# OUTPUT (one JSON array). Never silently presents a truncated catalog.
cntools_proposals_koios_fetch() {
  local output="$1" epoch="$2" part='' combined='' offset=0 count=0
  cntools_transaction_temp_file part proposals-page || return 1
  cntools_transaction_temp_file combined proposals-combined || return 1
  printf '[]\n' > "${output}"
  while ((offset < 10000)); do
    cntools_wallet_query_http "${CNTOOLS_KOIOS_API%/}/proposal_list?expiration=gte.${epoch}&enacted_epoch=is.null&dropped_epoch=is.null&expired_epoch=is.null&${CNTOOLS_PROPOSAL_KOIOS_SELECT}&order=proposal_tx_hash.asc%2Cproposal_index.asc&limit=500&offset=${offset}" '' "${part}" 33554432 GET || return 1
    count="$(jq -er 'select(type == "array" and length <= 500) | length' "${part}")" || return 1
    jq -cs '.[0]+.[1]' "${output}" "${part}" > "${combined}" || return 1
    cntools_transaction_file_safe "${combined}" 33554432 || {
      cntools_transaction_set_error 'The active proposal catalog exceeded the 32 MiB safety limit.'; return 1;
    }
    cp -- "${combined}" "${output}" || return 1
    (( count == 500 )) || break
    offset=$((offset+500))
  done
  ((offset < 10000)) || { cntools_transaction_set_error 'The proposal catalog exceeded the safety limit. Nothing was truncated or selected.'; return 1; }
}

cntools_proposals_query_backend() {
  local backend="$1" output='' errors='' tip='' era='' epoch='' status=0
  local -a network=()
  [[ "${CNTOOLS_MODE:-}" != offline ]] || { cntools_transaction_set_error 'Proposal lookup needs a local node or Koios; saved transactions can still be signed offline.'; return 1; }
  cntools_transaction_temp_file output proposals || return 1
  cntools_transaction_temp_file tip proposals-tip || return 1
  if [[ "${backend}" == local ]]; then
    cntools_transaction_temp_file errors proposals-errors || return 1
    cntools_transaction_network_arguments_into network || return 1
    cntools_transaction_run_cli "${tip}" "${errors}" -- "${CNTOOLS_CLI}" latest query tip "${network[@]}" --socket-path "${CNTOOLS_SOCKET}" || status=$?
    if ((status == 0)); then
      cntools_query_era_into era "${tip}" || {
        cntools_transaction_set_error 'The node did not report its ledger era, so its governance state cannot be read.'; return 1;
      }
      cntools_transaction_run_cli "${output}" "${errors}" -- "${CNTOOLS_CLI}" "${era}" query gov-state "${network[@]}" --socket-path "${CNTOOLS_SOCKET}" --output-json || status=$?
    fi
    if ((status != 0)); then cntools_transaction_log_cli_failure 'Governance state query failed' "${status}" "${errors}" "${output}"; return 1; fi
    CNTOOLS_PROPOSAL_GOV_STATE="${output}"
    epoch="$(jq -er '.epoch | select(type == "number")' "${tip}")" || return 1
  elif [[ "${backend}" == koios && "${CNTOOLS_KOIOS_ENABLED:-N}" == Y && "${CNTOOLS_KOIOS_API:-}" =~ ^https://[^[:space:]]+$ ]]; then
    cntools_wallet_query_http "${CNTOOLS_KOIOS_API%/}/tip" '' "${tip}" 4194304 GET || return 1
    epoch="$(jq -er 'select(type == "array" and length == 1) | .[0].epoch_no | select(type == "number")' "${tip}")" || return 1
    [[ "${epoch}" =~ ^(0|[1-9][0-9]{0,7})$ ]] || return 1
    cntools_proposals_koios_fetch "${output}" "${epoch}" || return 1
  else return 2; fi
  cntools_transaction_file_safe "${output}" 33554432 || return 1
  cntools_proposals_parse "${output}" "${backend}" "${epoch}" || return 1
  cntools_transaction_log QUERY "Active proposals backend=${backend} epoch=${epoch} count=$(jq length <<< "${CNTOOLS_PROPOSALS}")"
}

# Titles and metadata come from each proposal's own anchor, downloaded by
# cntools_public_metadata_fetch (ipfs:// through Settings → IPFS Gateways),
# checked against the on-chain hash and cached by it. The same for a local or
# a Koios catalog: no indexer is asked for them. Each entry gets
# .metadataStatus: verified, mismatch, failed, unavailable or pending.
CNTOOLS_PROPOSAL_METADATA_LIMIT=262144
# Downloads for one catalog stop after this many seconds; the rest are tried
# when the proposal is opened.
CNTOOLS_PROPOSAL_METADATA_SECONDS=20

# Fills catalog entry <n> (from 0) from its anchor; with "cached", only from
# the cache. Returns 0 when verified.
cntools_proposal_metadata_load() {
  local n="$1" only_cached="${2:-}" url='' hash='' status=0 state='' error='' updated=''
  [[ "${n}" =~ ^[0-9]+$ ]] || return 2
  IFS=$'\037' read -r url hash < <(jq -r --argjson n "${n}" \
    '.[$n] | [(.anchor.url // ""), (.anchor.dataHash // "")] | join("\u001f")' <<< "${CNTOOLS_PROPOSALS}") || return 2
  if ! declare -F cntools_public_metadata_fetch >/dev/null || ! cntools_public_metadata_verifiable "${url}" "${hash}"; then
    state=unavailable error='This proposal has no public HTTP(S) or IPFS metadata link to download.'
    [[ "${CNTOOLS_MODE:-offline}" != offline ]] || error='Metadata is not downloaded in offline mode.'
  elif [[ "${only_cached}" == cached ]]; then
    state=pending error='Not downloaded yet: the list took too long. It is tried again when the proposal is opened.'
    ! cntools_public_metadata_cache_read "${hash}" "${CNTOOLS_PROPOSAL_METADATA_LIMIT}" || state=verified
  else
    cntools_public_metadata_fetch "${url}" "${hash}" "${CNTOOLS_PROPOSAL_METADATA_LIMIT}" || status=$?
    case "${status}" in
      0) state=verified ;;
      3) state=mismatch error="${CNTOOLS_PUBLIC_METADATA_ERROR}" ;;
      *) state=failed error="${CNTOOLS_PUBLIC_METADATA_ERROR}" ;;
    esac
  fi
  if [[ "${state}" == verified ]]; then
    updated="$(jq -c --argjson n "${n}" --slurpfile document "${CNTOOLS_PUBLIC_METADATA_FILE}" '
      .[$n] |= (.metadata = $document[0] | .metadataStatus = "verified" | .metadataError = null |
        .title = ($document[0].body | if type == "object" then .title else null end |
          if type == "string" and length > 0 then . else null end))' <<< "${CNTOOLS_PROPOSALS}")" || state=failed
  fi
  if [[ "${state}" != verified ]]; then
    updated="$(jq -c --argjson n "${n}" --arg state "${state}" --arg error "${error:-Published metadata could not be read.}" '
      .[$n] |= (.metadata = null | .title = null | .metadataStatus = $state | .metadataError = $error)' <<< "${CNTOOLS_PROPOSALS}")" || return 2
  fi
  CNTOOLS_PROPOSALS="${updated}"
  [[ "${state}" == verified ]]
}

# Loads the metadata of every catalog entry that has none yet. Downloads stop
# after CNTOOLS_PROPOSAL_METADATA_SECONDS; cached documents are still used.
# Failures only leave entries untitled.
cntools_proposals_metadata_collect() {
  local count=0 n=0 started="${SECONDS}" loaded=0 pending=0 only_cached=''
  count="$(jq length <<< "${CNTOOLS_PROPOSALS}")" || return 0
  for ((n=0; n<count; n++)); do
    jq -e --argjson n "${n}" '.[$n].metadataStatus != "verified"' <<< "${CNTOOLS_PROPOSALS}" >/dev/null || { loaded=$((loaded+1)); continue; }
    ((SECONDS - started < CNTOOLS_PROPOSAL_METADATA_SECONDS)) || only_cached=cached
    if cntools_proposal_metadata_load "${n}" "${only_cached}"; then loaded=$((loaded+1))
    elif jq -e --argjson n "${n}" '.[$n].metadataStatus == "pending"' <<< "${CNTOOLS_PROPOSALS}" >/dev/null; then pending=$((pending+1)); fi
  done
  cntools_transaction_log QUERY "Proposal metadata verified=${loaded} of ${count} pending=${pending} seconds=$((SECONDS - started))"
}

# The catalog index (from 0) of proposal <id>.
cntools_proposal_index_into() {
  local pi_index=''
  pi_index="$(jq -er --arg id "$2" 'map(.id) | index($id) | select(. != null)' <<< "${CNTOOLS_PROPOSALS}")" || return 1
  printf -v "$1" '%s' "${pi_index}"
}

cntools_proposals_query() {
  CNTOOLS_PROPOSAL_GOV_STATE='' CNTOOLS_VOTING_STATS=() CNTOOLS_VOTING_PARAMETERS_SOURCE=''
  CNTOOLS_VOTING_PARAMETERS_CHECKED=N
  if cntools_transaction_local_backend_ready && cntools_proposals_query_backend local; then return 0; fi
  if [[ "${CNTOOLS_KOIOS_ENABLED:-N}" == Y ]] && cntools_proposals_query_backend koios; then return 0; fi
  cntools_transaction_set_error 'Active governance proposals could not be collected. Check the local node or Koios and the log.'
  return 1
}

cntools_proposal_select() {
  local selection="$1" count=0
  count="$(jq length <<< "${CNTOOLS_PROPOSALS}")" || return 1
  if [[ "${selection}" =~ ^[1-9][0-9]{0,4}$ ]] && ((selection <= count)); then
    CNTOOLS_PROPOSAL_SELECTED="$(jq -c --argjson n "$((selection-1))" '.[$n]' <<< "${CNTOOLS_PROPOSALS}")"
  else
    CNTOOLS_PROPOSAL_SELECTED="$(jq -ce --arg id "${selection}" '[.[] | select(.id == $id or (.tx+"#"+(.index|tostring)) == $id)] | select(length == 1) | .[0]' <<< "${CNTOOLS_PROPOSALS}")" || return 1
  fi
}

# Ledger action tags in plain words.
cntools_proposal_type_label_into() {
  local pt_label=''
  case "$2" in
    ParameterChange) pt_label='Protocol parameter change' ;;
    HardForkInitiation) pt_label='Hard fork initiation' ;;
    TreasuryWithdrawals) pt_label='Treasury withdrawal' ;;
    NoConfidence) pt_label='Motion of no confidence' ;;
    UpdateCommittee) pt_label='Committee update' ;;
    NewConstitution) pt_label='New constitution' ;;
    InfoAction) pt_label='Info action' ;;
    *) pt_label="$2" ;;
  esac
  printf -v "$1" '%s' "${pt_label}"
}

# A proposal ID short enough for a menu line: its start and its checksum end.
cntools_proposal_short_id_into() {
  local si_id="$2"
  if ((${#si_id} <= 24)); then :
  elif [[ "${si_id}" == *#* ]]; then si_id="${si_id:0:10}…#${si_id##*#}"
  else si_id="${si_id:0:14}…${si_id: -6}"; fi
  printf -v "$1" '%s' "${si_id}"
}

# One picker line: ordinal, short ID, type and title (when known), cut to the
# menu width with an ellipsis. Display only; the leading ordinal selects.
cntools_proposal_label_into() {
  local pl_record="$2" pl_ordinal="$3" pl_title='' pl_kind='' pl_id='' pl_label='' pl_width=0
  pl_title="$(jq -r '.title | if type == "string" and length > 0 then . else "" end' <<< "${pl_record}")" || pl_title=''
  cntools_text_sanitize_into pl_title "${pl_title}" || pl_title=''
  cntools_proposal_type_label_into pl_kind "$(jq -r .type <<< "${pl_record}")"
  cntools_proposal_short_id_into pl_id "$(jq -r .id <<< "${pl_record}")"
  pl_label="${pl_ordinal} · ${pl_id} · ${pl_kind}"
  [[ -z "${pl_title}" ]] || pl_label+=" · ${pl_title}"
  # Room for the menu's indicator and padding.
  pl_width="$(cntools_gum_width 2>/dev/null)" || pl_width=78
  [[ "${pl_width}" =~ ^[0-9]+$ ]] || pl_width=78
  pl_width=$((pl_width - 6)); ((pl_width >= 30)) || pl_width=30
  ((${#pl_label} <= pl_width)) || pl_label="${pl_label:0:pl_width-1}…"
  printf -v "$1" '%s' "${pl_label}"
}

# The deposit return account as a stake address. The local ledger gives a
# {network, credential} object; Koios already gives the address.
cntools_proposal_return_address_into() {
  local ra_value="$2" ra_fields='' ra_network='' ra_kind='' ra_hash='' ra_header='' ra_hrp=stake ra_address=''
  printf -v "$1" '%s' ''
  ra_fields="$(jq -r 'if type == "string" then "string\u001f\u001f" + .
    elif type == "object" and (.credential | type == "object") then
      [(.network // ""), (if .credential.keyHash then "key" elif .credential.scriptHash then "script" else "" end),
       (.credential.keyHash // .credential.scriptHash // "")] | join("\u001f")
    else empty end' <<< "${ra_value}" 2>/dev/null)" || ra_fields=''
  IFS=$'\037' read -r ra_network ra_kind ra_hash <<< "${ra_fields}"
  if [[ "${ra_network}" == string ]]; then printf -v "$1" '%s' "${ra_hash}"; return 0; fi
  if [[ "${ra_kind}" =~ ^(key|script)$ && "${ra_hash,,}" =~ ^[0-9a-f]{56}$ && "${ra_network}" =~ ^(Mainnet|Testnet)$ ]]; then
    ra_header=e; [[ "${ra_kind}" == key ]] || ra_header=f
    if [[ "${ra_network}" == Mainnet ]]; then ra_header+='1'; else ra_header+='0'; ra_hrp=stake_test; fi
    if cntools_bech32_encode_into ra_address "${ra_header}${ra_hash,,}" "${ra_hrp}"; then printf -v "$1" '%s' "${ra_address}"; return 0; fi
  fi
  # Unknown shape: show it compactly rather than hide it.
  printf -v "$1" '%s' "$(jq -c . <<< "${ra_value}" 2>/dev/null || printf '%s' "${ra_value}")"
}
