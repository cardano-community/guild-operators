#!/usr/bin/env bash
# Public registration parameters, relay validation and metadata hashing.
# shellcheck disable=SC2034
CNTOOLS_POOL_REG_PLEDGE=0
CNTOOLS_POOL_REG_COST=170000000
CNTOOLS_POOL_REG_MARGIN=0
CNTOOLS_POOL_REG_REWARD_VKEY=''
CNTOOLS_POOL_REG_REWARD_HASH=''
CNTOOLS_POOL_REG_REWARD_ADDRESS=''
CNTOOLS_POOL_REG_REWARD_LABEL=''
CNTOOLS_POOL_REG_OWNERS='[]'
CNTOOLS_POOL_REG_RELAYS='[]'
CNTOOLS_POOL_REG_METADATA=null

cntools_pool_parameter_uint() {
  # Keep certificate JSON comparisons exact with jq's numeric representation.
  [[ "$1" =~ ^(0|[1-9][0-9]{0,15})$ ]] && cntools_uint_greater_equal 9007199254740991 "$1"
}

cntools_pool_margin_into() {
  local output="$1" input="$2" units=''
  cntools_number_units_into units "${input}" 6 && cntools_uint_greater_equal 100000000 "${units}" || return 1
  printf -v "${output}" '%s' "${units}/100000000"
}

# Margin as cardano-cli 11.7 decodes it: the reduced fraction, "3/40",
# with "0/1" and "1/1" at the ends. Accepts a ratio or a decimal fraction.
cntools_pool_margin_rational() {
  jq -ner --arg margin "$1" '
    def gcd($a; $b): if $b == 0 then $a else gcd($b; $a % $b) end;
    ($margin | if contains("/") then split("/") | map(tonumber)
      else split(".") as $p | ($p[1] // "") as $f | [($p[0] + $f | tonumber), pow(10; $f | length)] end) as [$n, $d] |
    select($n >= 0 and $d > 0 and $n <= $d and $n == ($n | floor) and $d == ($d | floor)) |
    gcd($n; $d) as $g | "\($n / $g | floor)/\($d / $g | floor)"'
}

# $1 = margin (ratio or decimal fraction), $2 = minimum as a decimal fraction.
# Compared in units of 1/100000000, the precision CNTools stores margins in.
cntools_pool_margin_meets_minimum() {
  jq -ne --arg margin "$1" --arg minimum "${2:-0}" '
    ($margin | if contains("/") then split("/") | (.[0]|tonumber) * 100000000 / (.[1]|tonumber) else tonumber * 100000000 end | round) >=
    ($minimum | tonumber * 100000000 | round)' >/dev/null 2>&1
}

cntools_pool_margin_number() {
  jq -ner --arg margin "$1" '$margin | if contains("/") then split("/") | (.[0]|tonumber)/(.[1]|tonumber) else tonumber end | select(. >= 0 and . <= 1)'
}

# Margin as a percent with at most six decimals, never a float artefact such
# as 3.5000000000000004. Accepts a fraction ("0.035") or a ratio ("units/1e8").
cntools_pool_margin_percent() {
  jq -ner --arg margin "$1" '$margin |
    (if contains("/") then split("/") | (.[0]|tonumber) * (100000000 / (.[1]|tonumber)) else tonumber * 100000000 end | round) as $u |
    select($u >= 0 and $u <= 100000000) |
    ($u / 1000000 | floor | tostring) + (($u % 1000000) as $f | if $f == 0 then "" else "." + ((1000000 + $f) | tostring | .[1:] | sub("0+$"; "")) end)'
}

# Match the CLI's canonical IPv6 spelling before comparing decoded certificates.
cntools_pool_ipv6_into() {
  local -n pi6_result="$1"
  local pi6_ip="${2,,}" pi6_left='' pi6_right='' pi6_tail='' pi6_group='' pi6_hex='' pi6_text=''
  local pi6_i=0 pi6_missing=0 pi6_start=0 pi6_run=0 pi6_best_start=-1 pi6_best_length=0
  local -a pi6_parts=() pi6_lparts=() pi6_rparts=() pi6_octets=()
  [[ "${pi6_ip}" =~ ^[0-9a-f:.]+$ && "${pi6_ip}" != *:::* && ${#pi6_ip} -le 45 ]] || return 1
  [[ "${pi6_ip}" != :* || "${pi6_ip}" == ::* ]] && [[ "${pi6_ip}" != *: || "${pi6_ip}" == *:: ]] || return 1
  if [[ "${pi6_ip}" == *.* ]]; then
    pi6_tail="${pi6_ip##*:}"
    [[ "${pi6_tail}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
    IFS=. read -r -a pi6_octets <<< "${pi6_tail}"
    for pi6_group in "${pi6_octets[@]}"; do ((10#${pi6_group} <= 255)) || return 1; done
    printf -v pi6_hex '%x:%x' "$((10#${pi6_octets[0]}*256+10#${pi6_octets[1]}))" "$((10#${pi6_octets[2]}*256+10#${pi6_octets[3]}))"
    pi6_ip="${pi6_ip%:*}:${pi6_hex}"
  fi
  if [[ "${pi6_ip}" == *::* ]]; then
    pi6_left="${pi6_ip%%::*}"; pi6_right="${pi6_ip#*::}"
    [[ "${pi6_right}" != *::* ]] || return 1
    [[ -z "${pi6_left}" ]] || IFS=: read -r -a pi6_lparts <<< "${pi6_left}"
    [[ -z "${pi6_right}" ]] || IFS=: read -r -a pi6_rparts <<< "${pi6_right}"
    pi6_missing=$((8-${#pi6_lparts[@]}-${#pi6_rparts[@]})); ((pi6_missing > 0)) || return 1
    pi6_parts=("${pi6_lparts[@]}")
    for ((pi6_i=0; pi6_i<pi6_missing; pi6_i++)); do pi6_parts+=(0); done
    pi6_parts+=("${pi6_rparts[@]}")
  else
    [[ "${pi6_ip}" != :* && "${pi6_ip}" != *: ]] || return 1
    IFS=: read -r -a pi6_parts <<< "${pi6_ip}"
    (( ${#pi6_parts[@]} == 8 )) || return 1
  fi
  for pi6_i in "${!pi6_parts[@]}"; do
    pi6_group="${pi6_parts[pi6_i]}"; [[ "${pi6_group}" =~ ^[0-9a-f]{1,4}$ ]] || return 1
    printf -v 'pi6_parts[pi6_i]' '%x' "$((16#${pi6_group}))"
    if [[ "${pi6_parts[pi6_i]}" == 0 ]]; then
      ((pi6_run != 0)) || pi6_start="${pi6_i}"
      pi6_run=$((pi6_run+1))
      if ((pi6_run > pi6_best_length)); then pi6_best_start="${pi6_start}"; pi6_best_length="${pi6_run}"; fi
    else pi6_run=0; fi
  done
  for ((pi6_i=0; pi6_i<8; pi6_i++)); do
    if ((pi6_best_length >= 2 && pi6_i == pi6_best_start)); then
      pi6_text+='::'; pi6_i=$((pi6_i+pi6_best_length-1)); continue
    fi
    [[ -z "${pi6_text}" || "${pi6_text}" == *: ]] || pi6_text+=':'
    pi6_text+="${pi6_parts[pi6_i]}"
  done
  pi6_result="${pi6_text}"
}

cntools_pool_relays_normalize_into() {
  local -n prn_result="$1"
  local prn_json="$2" prn_relay='' prn_ipv6='' prn_normalized='[]'
  jq -e 'type == "array"' <<< "${prn_json}" >/dev/null || return 1
  while IFS= read -r prn_relay; do
    cntools_pool_relay_valid "${prn_relay}" || return 1
    if [[ "$(jq -r '.type' <<< "${prn_relay}")" == ip ]]; then
      prn_ipv6="$(jq -r .ipv6 <<< "${prn_relay}")"
      [[ -z "${prn_ipv6}" ]] || cntools_pool_ipv6_into prn_ipv6 "${prn_ipv6}" || return 1
      prn_relay="$(jq -c --arg ip6 "${prn_ipv6}" '.ipv6=$ip6' <<< "${prn_relay}")" || return 1
    fi
    prn_normalized="$(jq -c --argjson relay "${prn_relay}" '. + [$relay]' <<< "${prn_normalized}")" || return 1
  done < <(jq -c '.[]' <<< "${prn_json}")
  prn_result="${prn_normalized}"
}

# A relay DNS name: up to 64 characters of dot-separated labels; SRV
# records may use underscores (_cardano._tcp.example.com).
cntools_pool_relay_dns_valid() {
  local dns="$1" kind="${2:-dns}" label='' LC_ALL=C
  local -a labels=()
  [[ -n "${dns%.}" && ${#dns} -le 64 && "${dns}" != *..* && "${dns}" != .* ]] || return 1
  [[ "${kind}" != dns || "${dns}" != *_* ]] || return 1
  IFS=. read -r -a labels <<< "${dns%.}"
  for label in "${labels[@]}"; do [[ "${label}" =~ ^[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?$ && ${#label} -le 63 ]] || return 1; done
}

cntools_pool_relay_ipv4_valid() {
  local ip="$1" octet='' LC_ALL=C
  local -a octets=()
  [[ "${ip}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  IFS=. read -r -a octets <<< "${ip}"
  for octet in "${octets[@]}"; do [[ "${octet}" == 0 || "${octet}" != 0* ]] && ((10#${octet} <= 255)) || return 1; done
}

# Why a relay is unreachable for other pools (loopback, private, link-local
# or unspecified address, or a local name); empty for a public relay.
cntools_pool_relay_private_into() {
  local prp_output="$1" prp_relay="$2" prp_note='' prp_ip='' prp_dns='' prp_first=0 prp_second=0
  prp_dns="$(jq -r '.dns // "" | ascii_downcase' <<< "${prp_relay}")"
  if [[ -n "${prp_dns}" ]]; then
    [[ "${prp_dns%.}" != localhost && "${prp_dns%.}" != *.localhost && "${prp_dns%.}" != *.local ]] || prp_note="${prp_dns} is a local name"
  else
    prp_ip="$(jq -r '.ipv4 // ""' <<< "${prp_relay}")"
    if [[ "${prp_ip}" =~ ^([0-9]+)\.([0-9]+)\. ]]; then
      prp_first=$((10#${BASH_REMATCH[1]})) prp_second=$((10#${BASH_REMATCH[2]}))
      if ((prp_first == 0 || prp_first == 10 || prp_first == 127 || (prp_first == 169 && prp_second == 254) ||
           (prp_first == 172 && prp_second >= 16 && prp_second <= 31) || (prp_first == 192 && prp_second == 168) ||
           (prp_first == 100 && prp_second >= 64 && prp_second <= 127))); then
        prp_note="${prp_ip} is a private, loopback or unspecified address"
      fi
    fi
    prp_ip="$(jq -r '.ipv6 // "" | ascii_downcase' <<< "${prp_relay}")"
    if [[ -z "${prp_note}" && -n "${prp_ip}" ]]; then
      cntools_pool_ipv6_into prp_ip "${prp_ip}" || prp_ip=''
      if [[ "${prp_ip}" == :: || "${prp_ip}" == ::1 || "${prp_ip}" =~ ^fe[89ab][0-9a-f]: || "${prp_ip}" =~ ^f[cd][0-9a-f]{2}: ]]; then
        prp_note="${prp_ip} is a private, loopback or unspecified address"
      fi
    fi
  fi
  printf -v "${prp_output}" '%s' "${prp_note}"
}

# One line per relay: "relay.example.com:3001", "1.2.3.4 / ::1:3001", "srv · SRV".
CNTOOLS_POOL_RELAY_TEXT_JQ='(if .type == "ip" then [.ipv4,.ipv6]|map(select(length>0))|join(" / ") else .dns end) +
  (if .port != null then ":"+(.port|tostring) else " · SRV" end)'

# One relay as text, also for a record that is not a relay CNTools can read.
cntools_pool_relay_text_into() {
  local rti_output="$1" rti_text=''
  rti_text="$(jq -r "try (${CNTOOLS_POOL_RELAY_TEXT_JQ} | gsub(\"[[:cntrl:]]\"; \" \")) catch \"an unreadable relay\"" <<< "$2" 2>/dev/null)" ||
    rti_text='an unreadable relay'
  printf -v "${rti_output}" '%s' "${rti_text}"
}

# A value from a setting, safe to quote in a message: control characters
# become spaces and a long value is shortened.
cntools_pool_problem_value_into() {
  local ppv_output="$1" ppv_value="${2//[[:cntrl:]]/ }"
  (( ${#ppv_value} <= 64 )) || ppv_value="${ppv_value:0:63}…"
  printf -v "${ppv_output}" '%s' "${ppv_value}"
}

# Why a relay cannot go into a registration, in words for the operator; empty
# when it can. cntools_pool_relay_valid and the settings review both use it.
cntools_pool_relay_problem_into() {
  local rpi_output="$1" rpi_json="$2" rpi_kind='' rpi_value='' rpi_ipv4='' rpi_ipv6='' rpi_canonical='' rpi_reason='' LC_ALL=C
  rpi_kind="$(jq -r 'if type == "object" and (.type == "dns" or .type == "srv" or .type == "ip") then .type else "" end' <<< "${rpi_json}" 2>/dev/null)" || rpi_kind=''
  if [[ -z "${rpi_kind}" ]]; then
    rpi_reason='it is not a DNS, SRV or IP relay'
  elif ! jq -e 'if .type == "dns" then keys == ["dns","port","type"] and (.dns|type == "string")
      elif .type == "srv" then keys == ["dns","type"] and (.dns|type == "string")
      else keys == ["ipv4","ipv6","port","type"] and (.ipv4|type == "string") and (.ipv6|type == "string") end' <<< "${rpi_json}" >/dev/null 2>&1; then
    rpi_reason='its record is incomplete'
  elif [[ "${rpi_kind}" != srv ]] && ! jq -e '.port|type == "number" and . >= 1 and . <= 65535 and floor == .' <<< "${rpi_json}" >/dev/null 2>&1; then
    rpi_reason='the port must be a whole number from 1 to 65,535'
  elif [[ "${rpi_kind}" == ip ]]; then
    rpi_ipv4="$(jq -r .ipv4 <<< "${rpi_json}")"; rpi_ipv6="$(jq -r .ipv6 <<< "${rpi_json}")"
    if [[ -z "${rpi_ipv4}" && -z "${rpi_ipv6}" ]]; then
      rpi_reason='it has no IP address'
    elif [[ -n "${rpi_ipv4}" ]] && ! cntools_pool_relay_ipv4_valid "${rpi_ipv4}"; then
      cntools_pool_problem_value_into rpi_value "${rpi_ipv4}"
      if [[ "${rpi_ipv4}" == *\"* ]]; then rpi_reason="the IPv4 address ${rpi_value} contains quote marks"
      else rpi_reason="the IPv4 address ${rpi_value} is not valid"; fi
    elif [[ -n "${rpi_ipv6}" ]] && ! cntools_pool_ipv6_into rpi_canonical "${rpi_ipv6}"; then
      cntools_pool_problem_value_into rpi_value "${rpi_ipv6}"
      if [[ "${rpi_ipv6}" == *\"* ]]; then rpi_reason="the IPv6 address ${rpi_value} contains quote marks"
      else rpi_reason="the IPv6 address ${rpi_value} is not valid"; fi
    fi
  else
    rpi_value="$(jq -r .dns <<< "${rpi_json}")"
    if ! cntools_pool_relay_dns_valid "${rpi_value}" "${rpi_kind}"; then
      cntools_pool_problem_value_into rpi_value "${rpi_value}"
      rpi_reason="the ${rpi_kind^^} name ${rpi_value:-(empty)} is not valid: use at most 64 characters of letters, digits, hyphens and dots"
      [[ "${rpi_kind}" != srv ]] || rpi_reason+=' (underscores are allowed)'
    fi
  fi
  printf -v "${rpi_output}" '%s' "${rpi_reason}"
}

cntools_pool_relay_valid() {
  local prv_problem=''
  cntools_pool_relay_problem_into prv_problem "$1" && [[ -z "${prv_problem}" ]]
}

# Why pool metadata cannot go into a registration; empty when it can (none
# at all is fine).
cntools_pool_metadata_problem_into() {
  local mpi_output="$1" mpi_json="$2" mpi_url='' mpi_reason='' LC_ALL=C
  if [[ "${mpi_json}" != null ]]; then
    if ! jq -e 'type == "object" and keys == ["hash","url"]' <<< "${mpi_json}" >/dev/null 2>&1; then
      mpi_reason='the metadata record is incomplete'
    elif ! jq -e '.url|type == "string" and length > 0' <<< "${mpi_json}" >/dev/null; then
      mpi_reason='the metadata URL is missing'
    elif ! jq -e '.hash|type == "string" and length > 0' <<< "${mpi_json}" >/dev/null; then
      mpi_reason='the metadata hash is missing'
    elif ! jq -e '.hash|test("^[0-9a-f]{64}$")' <<< "${mpi_json}" >/dev/null; then
      mpi_reason='the metadata hash is not 64 lowercase hexadecimal characters'
    else
      mpi_url="$(jq -r .url <<< "${mpi_json}")"
      if [[ ! "${mpi_url}" =~ ^https?://[^[:space:][:cntrl:]]+$ ]]; then
        mpi_reason='the metadata URL must start with http:// or https:// and contain no spaces'
      elif (( ${#mpi_url} > 128 )); then
        mpi_reason="the metadata URL has ${#mpi_url} characters; at most 128 are allowed"
      fi
    fi
  fi
  printf -v "${mpi_output}" '%s' "${mpi_reason}"
}

cntools_pool_metadata_valid() {
  local pmv_problem=''
  cntools_pool_metadata_problem_into pmv_problem "$1" && [[ -z "${pmv_problem}" ]]
}

CNTOOLS_POOL_METADATA_MAX_BYTES=512
cntools_pool_metadata_file_hash_into() {
  local output_name="$1" file="$2" snapshot='' response='' errors='' pmh_hash='' status=0 size=0
  cntools_transaction_snapshot_into snapshot "${file}" 1024 pool-metadata || return 1
  jq -se 'length == 1 and (.[0] | type == "object" and
    (.name|type == "string" and length > 0 and length <= 50) and
    (.description|type == "string" and length <= 255) and
    (.ticker|type == "string" and length >= 3 and length <= 5) and
    (.homepage|type == "string" and test("^https?://[^\\s]+$")))' "${snapshot}" >/dev/null || {
    cntools_transaction_set_error 'Pool metadata needs name (1–50), ticker (3–5), description (up to 255) and an HTTP(S) homepage.'; return 1;
  }
  # Cardano CLI and CIP-6 indexers accept at most 512 bytes, extended
  # metadata included.
  size="$(wc -c < "${snapshot}")"; size="${size//[[:space:]]/}"
  if (( size > CNTOOLS_POOL_METADATA_MAX_BYTES )); then
    cntools_transaction_set_error "Pool metadata is limited to ${CNTOOLS_POOL_METADATA_MAX_BYTES} bytes; this file has $(cntools_number_format "${size}"). Shorten the description or the extended metadata URL."; return 1
  fi
  cntools_transaction_temp_file response pool-metadata-hash || return 1
  cntools_transaction_temp_file errors pool-metadata-errors || return 1
  cntools_transaction_run_cli "${response}" "${errors}" -- "${CNTOOLS_CLI}" latest stake-pool metadata-hash \
    --pool-metadata-file "${snapshot}" || status=$?
  if ((status != 0)); then cntools_transaction_log_cli_failure 'Pool metadata hashing failed' "${status}" "${errors}" "${response}"; return 1; fi
  pmh_hash="$(< "${response}")"; [[ "${pmh_hash}" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf -v "${output_name}" '%s' "${pmh_hash}"
}

# Canonical ledger relay representation used for certificate verification.
cntools_pool_relays_ledger() {
  jq -ce 'map(if .type == "dns" then {"single host name":{dnsName:.dns,port:.port}}
    elif .type == "srv" then {"multi host name":{dnsName:.dns}}
    else {"single host address":{IPv4:(if .ipv4 == "" then null else .ipv4 end),IPv6:(if .ipv6 == "" then null else .ipv6 end),port:.port}} end)' <<< "$1"
}

# The pool parameters as cardano-cli 11.7 decodes them in a transaction view:
# bech32 pool id and reward account, "vrf key hash" and the margin as a reduced
# fraction. cntools_pool_parameters_json below is CNTools's own record of them,
# kept in the transaction plan.
cntools_pool_parameters_view_json() {
  local parameters='' pool='' reward='' margin='' header=e0 hrp=stake_test
  parameters="$(cntools_pool_parameters_json)" || return 1
  [[ "${CNTOOLS_NETWORK}" != mainnet ]] || { header=e1; hrp=stake; }
  cntools_bech32_encode_into pool "${CNTOOLS_POOL_REG_HEX}" pool &&
    cntools_bech32_encode_into reward "${header}${CNTOOLS_POOL_REG_REWARD_HASH}" "${hrp}" || return 1
  margin="$(cntools_pool_margin_rational "${CNTOOLS_POOL_REG_MARGIN}")" || return 1
  jq -c --arg pool "${pool}" --arg reward "${reward}" --arg margin "${margin}" '
    {"pool id":$pool,"vrf key hash":.vrf,pledge,cost,margin:$margin,"reward account":$reward,owners,relays,metadata}' <<< "${parameters}"
}

cntools_pool_parameters_json() {
  local margin='' owners='' relays='' relay=''
  cntools_pool_parameter_uint "${CNTOOLS_POOL_REG_PLEDGE}" && cntools_pool_parameter_uint "${CNTOOLS_POOL_REG_COST}" &&
    cntools_uint_greater_equal "${CNTOOLS_POOL_REG_COST}" "${CNTOOLS_POOL_REG_MIN_COST}" &&
    cntools_pool_margin_meets_minimum "${CNTOOLS_POOL_REG_MARGIN}" "${CNTOOLS_POOL_REG_MIN_MARGIN:-0}" || return 1
  margin="$(cntools_pool_margin_number "${CNTOOLS_POOL_REG_MARGIN}")" || return 1
  jq -e 'type == "array" and length > 0 and
    ((map(.hash)|unique|length) == length) and all(.[]; (.hash|type == "string" and test("^[0-9a-f]{56}$")) and (.vkey|type == "string" and length > 0))' \
    <<< "${CNTOOLS_POOL_REG_OWNERS}" >/dev/null || return 1
  [[ "${CNTOOLS_POOL_REG_REWARD_HASH}" =~ ^[0-9a-f]{56}$ && -n "${CNTOOLS_POOL_REG_REWARD_VKEY}" ]] || return 1
  cntools_pool_metadata_valid "${CNTOOLS_POOL_REG_METADATA}" || return 1
  jq -e 'type == "array"' <<< "${CNTOOLS_POOL_REG_RELAYS}" >/dev/null || return 1
  while IFS= read -r relay; do cntools_pool_relay_valid "${relay}" || return 1; done < <(jq -c '.[]' <<< "${CNTOOLS_POOL_REG_RELAYS}")
  owners="$(jq -c 'map(.hash)|sort' <<< "${CNTOOLS_POOL_REG_OWNERS}")"
  relays="$(cntools_pool_relays_ledger "${CNTOOLS_POOL_REG_RELAYS}")" || return 1
  jq -cn --arg pool "${CNTOOLS_POOL_REG_HEX}" --arg vrf "${CNTOOLS_POOL_REG_VRF_HASH}" \
    --arg pledge "${CNTOOLS_POOL_REG_PLEDGE}" --arg cost "${CNTOOLS_POOL_REG_COST}" --argjson margin "${margin}" \
    --arg reward "${CNTOOLS_POOL_REG_REWARD_HASH}" --arg network "$([[ "${CNTOOLS_NETWORK}" == mainnet ]] && printf Mainnet || printf Testnet)" \
    --argjson owners "${owners}" --argjson relays "${relays}" --argjson metadata "${CNTOOLS_POOL_REG_METADATA}" '
    {poolId:$pool,vrf:$vrf,pledge:($pledge|tonumber),cost:($cost|tonumber),margin:$margin,
     accountAddress:{credential:{keyHash:$reward},network:$network},owners:$owners,relays:$relays,metadata:$metadata}'
}

# Every reason the pool settings cannot be registered, one line each, naming
# the setting and how to fix it. It prints nothing exactly when
# cntools_pool_parameters_json accepts the settings, so keep the two in step.
cntools_pool_parameters_problems() {
  local ppp_value='' ppp_minimum='' ppp_label='' ppp_relay='' ppp_text='' ppp_reason='' ppp_index=0
  cntools_pool_parameter_uint "${CNTOOLS_POOL_REG_PLEDGE}" ||
    printf '%s\n' 'Pledge: not a valid ADA amount. Choose Pledge to enter it again.'
  if ! cntools_pool_parameter_uint "${CNTOOLS_POOL_REG_COST}"; then
    printf '%s\n' 'Fixed cost: not a valid ADA amount. Choose Fixed cost to enter it again.'
  elif ! cntools_uint_greater_equal "${CNTOOLS_POOL_REG_COST}" "${CNTOOLS_POOL_REG_MIN_COST}"; then
    printf "Fixed cost: %s is below this network's minimum of %s. Choose Fixed cost to raise it.\n" \
      "$(cntools_number_format_lovelace "${CNTOOLS_POOL_REG_COST}")" "$(cntools_number_format_lovelace "${CNTOOLS_POOL_REG_MIN_COST}")"
  fi
  if ! cntools_pool_margin_number "${CNTOOLS_POOL_REG_MARGIN}" >/dev/null 2>&1; then
    printf '%s\n' 'Margin: not a valid percentage. Choose Margin to enter it again.'
  elif ! cntools_pool_margin_meets_minimum "${CNTOOLS_POOL_REG_MARGIN}" "${CNTOOLS_POOL_REG_MIN_MARGIN:-0}"; then
    ppp_value="$(cntools_pool_margin_percent "${CNTOOLS_POOL_REG_MARGIN}")" || ppp_value='?'
    ppp_minimum="$(cntools_pool_margin_percent "${CNTOOLS_POOL_REG_MIN_MARGIN:-0}")" || ppp_minimum='?'
    printf "Margin: %s %% is below this network's minimum of %s %%. Choose Margin to raise it.\n" "${ppp_value}" "${ppp_minimum}"
  fi
  if [[ -z "${CNTOOLS_POOL_REG_REWARD_HASH}" ]]; then
    printf '%s\n' 'Reward account: none selected. Choose Reward account.'
  elif [[ ! "${CNTOOLS_POOL_REG_REWARD_HASH}" =~ ^[0-9a-f]{56}$ ]]; then
    printf '%s\n' 'Reward account: not a valid stake key hash. Choose Reward account to select it again.'
  elif [[ -z "${CNTOOLS_POOL_REG_REWARD_VKEY}" ]]; then
    ppp_label="${CNTOOLS_POOL_REG_REWARD_LABEL}"
    [[ -n "${ppp_label}" && "${ppp_label}" != "${CNTOOLS_POOL_REG_REWARD_HASH}" ]] || ppp_label="Unknown account · ${CNTOOLS_POOL_REG_REWARD_HASH}"
    printf 'Reward account (%s): its public key is not here. Choose Reward account to select its wallet or stake public key.\n' "${ppp_label}"
  fi
  jq -r '
    def owner_name: if (.label // "") == "" or .label == .hash then "Unknown owner · " + (.hash | tostring) else .label end;
    if type != "array" then "Owners: the owner list cannot be read. Choose Owners and add them again."
    elif length == 0 then "Owners: none selected. Choose Owners, then Add owner."
    else
      (if (map(if type == "object" then .hash else null end) | unique | length) != length
       then "Owners: an owner is listed twice. Choose Owners and remove the extra entry." else empty end),
      (to_entries[] | (.key + 1 | tostring) as $number | .value |
        if type != "object" then "Owner \($number): the record cannot be read. Choose Owners and remove it."
        elif (.hash | type == "string" and test("^[0-9a-f]{56}$")) | not then "Owner \($number): not a valid stake key hash. Choose Owners and remove it."
        elif (.vkey | type == "string" and length > 0) | not then
          "Owner \($number) (\(owner_name)): its public key is not here. Choose Owners, select it and Supply public key, or remove it."
        else empty end)
    end' <<< "${CNTOOLS_POOL_REG_OWNERS}" 2>/dev/null ||
    printf '%s\n' 'Owners: the owner list cannot be read. Choose Owners and add them again.'
  cntools_pool_metadata_problem_into ppp_reason "${CNTOOLS_POOL_REG_METADATA}"
  [[ -z "${ppp_reason}" ]] || printf 'Metadata: %s. Choose Metadata to enter it again.\n' "${ppp_reason}"
  if ! jq -e 'type == "array"' <<< "${CNTOOLS_POOL_REG_RELAYS}" >/dev/null 2>&1; then
    printf '%s\n' 'Relays: the relay list cannot be read. Choose Relays and add them again.'
  else
    while IFS= read -r ppp_relay; do
      ppp_index=$((ppp_index+1))
      cntools_pool_relay_problem_into ppp_reason "${ppp_relay}"
      [[ -n "${ppp_reason}" ]] || continue
      cntools_pool_relay_text_into ppp_text "${ppp_relay}"
      printf 'Relay %s (%s): %s. Choose Relays, remove it and add it again.\n' "${ppp_index}" "${ppp_text}" "${ppp_reason}"
    done < <(jq -c '.[]' <<< "${CNTOOLS_POOL_REG_RELAYS}")
  fi
}
