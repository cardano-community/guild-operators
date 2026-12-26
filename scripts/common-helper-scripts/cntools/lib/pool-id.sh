#!/usr/bin/env bash
# Pool IDs are 28-byte hashes, with a fixed pool Bech32 prefix. No key material.
# shellcheck disable=SC2034 # Output namerefs are read by callers.

# jq: the pools of "query pool-state" in the layout of cardano-cli 11.9, which
# prints a pool as one flat object. 11.8 nests the same values in poolParams and
# futurePoolParams, with other names. A pool in neither layout is left as it is,
# for the reader to refuse.
CNTOOLS_POOL_STATE_JQ='
  def pool_parameters: {pledge:.spsPledge, cost:.spsCost, margin:.spsMargin, vrf:.spsVrf, owners:.spsOwners,
    relays:.spsRelays, metadata:.spsMetadata, deposit:.spsDeposit};
  def pool_bls_key($name): .spsBlsKey.bksKey.blsPubKey | if . == null then null else {($name):.} end;
  def pool_state: if type != "object" then . else map_values(
    if type == "object" and has("poolParams") and has("futurePoolParams") and has("retiring") then
      (.poolParams | pool_parameters + {accountId:.spsAccountId, blsKey:pool_bls_key("key")}) + {retiring,
       futureStakePoolParams:(.futurePoolParams | if . == null then null else
         pool_parameters + {accountAddress:{credential:.spsAccountId}, blsKey:pool_bls_key("blsPubKey")} end)}
    else . end) end;
'

cntools_pool_id_encode_into() {
  [[ "${2,,}" =~ ^[0-9a-f]{56}$ ]] || return 1
  cntools_bech32_encode_into "$1" "$2" pool
}
cntools_pool_id_into() {
  local -n pd_bech32="$1" pd_hex="$2"
  local pd_input="${3:-}" pd_raw='' pd_encoded=''
  pd_input="${pd_input#"${pd_input%%[![:space:]]*}"}"
  pd_input="${pd_input%"${pd_input##*[![:space:]]}"}"
  if [[ "${pd_input}" =~ ^[0-9a-fA-F]{56}$ ]]; then pd_raw="${pd_input,,}"
  else
    [[ "${pd_input}" =~ ^pool1[qpzry9x8gf2tvdw0s3jn54khce6mua7l]{51}$ ]] || return 1
    cntools_bech32_decode_into pd_raw "${pd_input}" pool || return 1
  fi
  cntools_pool_id_encode_into pd_encoded "${pd_raw}" || return 1
  pd_bech32="${pd_encoded}"; pd_hex="${pd_raw}"
}
