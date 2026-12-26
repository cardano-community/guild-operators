#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016,SC2034,SC2154,SC2329
# gLiveView's block list: blocks and forks read from cardano-node's and
# Amaru's logs, rows for blocks passed between two looks at the metrics, and
# what Koios adds (tickers, groups, transactions, the last 100 blocks, one
# block's details), with Koios answering and failing. The lines are what the
# nodes logged, shortened to the fields that are read.
set -euo pipefail

if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4) )); then
  printf 'gliveview-blocks skipped: Bash 4.4+ required\n'
  exit 0
fi
command -v jq >/dev/null 2>&1 || { printf 'gliveview-blocks skipped: jq required\n'; exit 0; }

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_eq() {
  [[ "$1" == "$2" ]] || fail "$3: expected '$2', got '$1'"
}

assert_has() {
  [[ "$1" == *"$2"* ]] || fail "$3: '$2' not in '$1'"
}

assert_lacks() {
  [[ "$1" != *"$2"* ]] || fail "$3: '$2' should not be in '$1'"
}

GLIVEVIEW="${REPO_ROOT}/scripts/common-helper-scripts/gLiveView.sh"

# glv_load <function>...: define functions copied from gLiveView.sh.
glv_load() {
  local name definition
  for name in "$@"; do
    definition="$(awk -v name="${name}" '
      !found && index($0, name "() {") == 1 {
        found = 1
        print
        if ($0 ~ /}[[:space:]]*$/) exit
        next
      }
      found { print; if ($0 == "}") exit }' "${GLIVEVIEW}")"
    [[ -n "${definition}" ]] || fail "gLiveView.sh no longer defines ${name}"
    eval "${definition}"
  done
}

glv_load ui_colour_256 ui_colour ui_theme ui_put ui_gap ui_putw ui_kv ui_endl ui_grid ui_box_top ui_panel \
  ui_scale ui_fmt_int ui_fmt_delay ui_fmt_bytes ui_delay_colour glv_is_int glv_push glv_event_colour \
  glv_data_stamp glv_data_blocks glv_ada_short glv_ada_int glv_koios_usable glv_koios \
  glv_row_split glv_row_id glv_chain_pattern glv_chain_read glv_chain_records glv_chain_has_hash glv_chain_row \
  glv_chain_block glv_chain_row_delay glv_chain_replace glv_chain_fork glv_chain_switch glv_chain_take \
  glv_chain_collect glv_chain_columns glv_pool_own glv_block_pool glv_pool_label glv_pool_group glv_fork_text \
  glv_pools_load glv_pools_add glv_pools_print glv_pools_lookup glv_pools_job_run glv_blocks_wanted \
  glv_blocks_job_run glv_blocks_job_poll glv_last100_job_run glv_last100_failed glv_last100_job_poll \
  glv_last100_sum glv_detail_job_run glv_detail_job_start glv_detail_job_poll glv_detail_tick \
  glv_chain_selected glv_chain_select \
  glv_row_koios glv_row_who glv_row_tx glv_row_start glv_row_event glv_panel_recent glv_panel_events \
  glv_panel_blocks glv_lovelace_ada glv_panel_block_detail glv_panel_last100
# The block section's state, as the script declares it.
eval "$(sed -n "/^CHAIN_CURSOR=''/,/^OWN_POOL_HEX=''/p" "${GLIVEVIEW}")"
[[ "${CHAIN_LOG}" == N ]] || fail "the block section's state could not be loaded"
eval "$(grep -E '^(UI_RESET|UI_BOLD|UI_L|UI_LW|GLV_ROWS_MAX|GLV_EVENTS_MAX|GLV_HISTORY_MAX)=' "${GLIVEVIEW}")"
printf -v UI_SPACES '%500s' ''
UI_DASHES="${UI_SPACES// /─}"
UI_DOUBLE="${UI_SPACES// /═}"
UI_BARS="${UI_SPACES// /▇}"
UI_HELP=''
UI_FOCUS=''
declare -gA UI_PANEL_KEY=() UI_PANEL_TITLE=()
GLV_COLORS=none
ui_theme default
strip() { sed $'s/\e\\[[0-9;]*m//g'; }
panel_text() { local -n _lines="$1"; printf '%s\n' "${_lines[@]}" | strip; }

node_metric_has() { [[ -n "${!1+set}" ]]; }
D_ROWS=(); D_EVENTS=(); H_DELAY=()
D_COLLECTED_AT=1797525100; D_NOW=1797525100
D_LAST_BLOCK=''; D_LAST_FORKS=''
POOL_FOLDER="${TEST_ROOT}/priv/pool"; POOL_NAME=POOL1; POOL_ID=''; POOL_ID_B32=''
NETWORK_NAME=Mainnet
VIEW=2; PAGE_FOCUS=N; PAGE_SCROLL=0
REFRESH_RATE=2
KOIOS_API="https://koios.test/api/v1"; KOIOS_API_HEADERS=(); ENABLE_KOIOS=Y
mkdir -p "${POOL_FOLDER}/${POOL_NAME}"

# Pools, as Koios knows them.
SHARE=ea7cdd8918204b6c53e41ac6b0c319a1ffa95312660eeeb2ced8be3a
CAFE2=e24313f4a277d8c18b04374cd1b3aca3e6df7454f9382bd56fbc4015
KLF=37303e39fb8cebe6c4d4d6a3b2bb0b8bb4e00ef5bf227e05a3b6ab64
TLK=fe59e2206cb9cc0f5363e9f2a76f3707f1de6a5c3f7f8e1a5b0e29b1
NOTICKER=b6f7db82d6f1e66b1d0b9b2b8b6f7e0c76e8a3e7f2b5ab4f6f3b5d2c
OTHER=8db4b0de498200d07aeaf06a63e87cc5f0d428cff47fc71c336de3d9
b32() { printf 'pool1%s' "${1:0:51}"; }

# ── cardano-node: a slot battle, as r3pub logged it on 2026-12-17 ───────────
cnode_lines=(
  '{"at":"2026-12-17T16:19:18.16Z","ns":"BlockFetch.Client.CompletedBlockFetch","data":{"block":"9624980ade1f","delay":0.167987905,"size":4122}}'
  '{"at":"2026-12-17T16:19:18.17Z","ns":"ChainDB.AddBlockEvent.AddedToCurrentChain","data":{"newSuffixSelectView":{"blockNo":14341255,"issuerHash":"'"${OTHER}"'","slotNo":205958067},"newtip":"9624980ade1f@205958067"}}'
  '{"at":"2026-12-17T16:19:21.04Z","ns":"BlockFetch.Client.CompletedBlockFetch","data":{"block":"19977c244c69","delay":0.045784334,"size":2041}}'
  '{"at":"2026-12-17T16:19:21.04Z","ns":"ChainDB.AddBlockEvent.AddedToCurrentChain","data":{"newSuffixSelectView":{"blockNo":14341256,"issuerHash":"'"${CAFE2}"'","slotNo":205958070},"newtip":"19977c244c69@205958070"}}'
  '{"at":"2026-12-17T16:19:21.12Z","ns":"BlockFetch.Client.CompletedBlockFetch","data":{"block":"048eab9b3189","delay":0.123215046,"size":2042}}'
  '{"at":"2026-12-17T16:19:21.12Z","ns":"BlockFetch.Client.CompletedBlockFetch","data":{"block":"048eab9b3189","delay":0.2,"size":2042}}'
  '{"at":"2026-12-17T16:19:21.12Z","ns":"ChainDB.AddBlockEvent.SwitchedToAFork","data":{"newSuffixSelectView":{"blockNo":14341256,"issuerHash":"'"${SHARE}"'","slotNo":205958070},"newtip":"048eab9b3189@205958070","oldSuffixSelectView":{"blockNo":14341256,"issuerHash":"'"${CAFE2}"'","slotNo":205958070},"reason":{"era":"Conway","reason":"VRFTiebreak"}}}'
  'not json at all'
  '{"at":"2026-12-17T16:19:28.19Z","ns":"ChainDB.AddBlockEvent.AddedToCurrentChain","data":{"newSuffixSelectView":{"blockNo":14341257,"issuerHash":"'"${KLF}"'","slotNo":205958077},"newtip":"7ed158763112@205958077"}}'
)
NODE_IMPLEMENTATION=cnode
GLV_CHAIN_LINES=("${cnode_lines[@]}")
glv_chain_take
assert_eq "${#D_ROWS[@]}" 5 "four blocks and a fork are five rows"
glv_row_split "${D_ROWS[0]}"
assert_eq "${R_KIND}|${R_BLOCK}|${R_SLOT}|${R_DELAY}|${R_ISSUER}" "B|14341257|205958077|-1|${KLF}" "a block without a fetch line has no delay"
glv_row_split "${D_ROWS[1]}"
assert_eq "${R_BLOCK}|${R_DELAY}|${R_HASH}|${R_ISSUER}|${R_SIZE}" "14341256|123|048eab9b3189|${SHARE}|2042" \
  "the winner of the fork, with the first fetch's delay and size"
glv_row_split "${D_ROWS[2]}"
assert_eq "${R_KIND}|${R_BLOCK}|${R_FKIND}|${R_NEW}|${R_OLD}|${R_REASON}" "F|14341256|slot|${SHARE}|${CAFE2}|VRFTiebreak" \
  "two pools, one slot: a slot battle"
glv_row_split "${D_ROWS[3]}"
assert_eq "${R_BLOCK}|${R_NOTE}|${R_ISSUER}" "14341256|replaced|${CAFE2}" "the loser's row is marked"
assert_eq "${D_EVENTS[0]}" "${D_ROWS[2]}" "the fork is an event"
assert_eq "${H_DELAY[*]}" "167 45 123" "the delays go to the spread"
assert_eq "${CHAIN_LOG_SEEN}" 14341257 "the newest height the log gave"
# The same lines again (a reader that started over) add nothing.
glv_chain_take
assert_eq "${#D_ROWS[@]}" 5 "blocks already listed are not listed twice"

# Fork texts, before and after Koios named the pools.
glv_row_split "${D_ROWS[2]}"
glv_fork_text text colour
assert_eq "${text}" "fork · slot battle: ea7cdd89… beat e24313f4…" "without the pool list, the start of the pool IDs"

# ── the other kinds of fork ──────────────────────────────────────────────────
fork_kind() {
  D_ROWS=("B|00:00:00|$3|$4|-1||oldhash|$5|")
  glv_chain_fork 1797525000 newhash "$1" "$2" "$6" "$3" "$4" "$5" ''
  glv_row_split "${D_ROWS[1]}"
  printf '%s' "${R_FKIND}"
}
assert_eq "$(fork_kind 100 5000 100 4990 "${CAFE2}" "${SHARE}")" height "one height, different slots"
assert_eq "$(fork_kind 101 5010 100 5000 "${CAFE2}" "${SHARE}")" longer "a longer chain"
D_ROWS=()
printf '%s\n' "${OTHER}" > "${POOL_FOLDER}/${POOL_NAME}/pool.id"
OWN_POOL_HEX=''
glv_chain_fork 1797525000 newhash 100 5000 "${OTHER}" 100 5000 "${OTHER}" IssueNoTiebreak
glv_row_split "${D_ROWS[1]}"
assert_eq "${R_FKIND}" same "one pool, two blocks for one slot"
assert_eq "${CHAIN_DOUBLE}" "1797525000|5000" "your own pool's two blocks for one slot are remembered for the notice"
glv_fork_text text colour
assert_eq "${text}|${colour}" "fork · 8db4b0de… ★ made two blocks for one slot|${C_WARN}" "the same pool, named once"
rm -f "${POOL_FOLDER}/${POOL_NAME}/pool.id"; OWN_POOL_HEX=''; CHAIN_DOUBLE=''

# ── Amaru: it names the tip it leaves and the fork point ────────────────────
amaru_lines=(
  '2026-12-17T15:25:58.438704Z DEBUG amaru::blockperf: block.adopted header_hash="dbd62d43" peer="10.20.30.210:2101" slot_latency_ms=438'
  '2026-12-17T15:25:58.440239Z  INFO amaru::consensus: tip.adopt slot=141837958 header_hash="dbd62d43" block_height=5540341 max_block_height=5540341 suppressed=0'
  '2026-12-17T15:26:03.388317Z  INFO amaru::consensus: tip.adopt slot=141837963 header_hash="600468b2" block_height=5540342 max_block_height=5540342 suppressed=0'
  '2026-12-17T15:26:03.390000Z DEBUG amaru::blockperf: block.adopted header_hash="600468b2" peer="10.20.30.210:2101" slot_latency_ms=376'
  "2026-12-17T15:26:03.412149Z  INFO amaru::consensus: block.switch_fork current=\"[141837963, h'600468b2', 5540342]\" parent=\"[141837958, h'dbd62d43', 5540341]\""
  '2026-12-17T15:26:03.426907Z  INFO amaru::consensus: tip.adopt slot=141837963 header_hash="2afd2a6e" block_height=5540342 max_block_height=5540342 suppressed=0'
)
NODE_IMPLEMENTATION=amaru
D_ROWS=(); D_EVENTS=(); H_DELAY=(); CHAIN_DELAY=(); CHAIN_SIZE=()
GLV_CHAIN_LINES=("${amaru_lines[@]}")
glv_chain_take
assert_eq "${#D_ROWS[@]}" 4 "three blocks and a fork"
glv_row_split "${D_ROWS[2]}"
assert_eq "${R_BLOCK}|${R_DELAY}|${R_NOTE}" "5540342|376|replaced" \
  "a delay logged after the block's row fills it in, and the block left is replaced"
glv_row_split "${D_ROWS[1]}"
assert_eq "${R_KIND}|${R_BLOCK}|${R_SLOT}|${R_FKIND}|${R_ROLLBACK}" "F|5540342|141837963|slot|1" \
  "the block adopted next at the same slot makes it a slot battle"
assert_eq "${D_EVENTS[0]}" "${D_ROWS[1]}" "the event follows the fork's kind"
glv_fork_text text colour
assert_eq "${text}" "fork · slot battle" "Amaru does not name the pools"
BLK_KOIOS[5540342]="2afd2a6e|141837963|3|1500|10.6|$(b32 "${SHARE}")"
glv_fork_text text colour
assert_eq "${text}" "fork · slot battle won by $(b32 "${SHARE}" | cut -c1-11)…" "Koios names the winner"
unset 'BLK_KOIOS[5540342]'

# ── the metrics, for a node whose log gives no blocks ───────────────────────
NODE_IMPLEMENTATION=dingo
D_ROWS=(); D_EVENTS=(); H_DELAY=(); CHAIN_LOG=N
D_LAST_BLOCK=100; blocknum=103; slotnum=3000; block_delay=0.42; forks=0; D_LAST_FORKS=0
glv_data_blocks
assert_eq "${#D_ROWS[@]}" 3 "the blocks passed between two looks get rows of their own"
glv_row_split "${D_ROWS[0]}"
assert_eq "${R_BLOCK}|${R_SLOT}|${R_DELAY}" "103|3000|420" "the new tip"
glv_row_split "${D_ROWS[2]}"
assert_eq "${R_BLOCK}|${R_SLOT}|${R_DELAY}" "101||-1" "a block passed in between: no slot, no delay"
blocknum=120
glv_data_blocks
glv_row_split "${D_ROWS[0]}"
assert_eq "${#D_ROWS[@]}|${R_NOTE}" "4|16 more since the last look" "a node far behind gets one row"
CHAIN_LOG=Y; blocknum=121
glv_data_blocks
assert_eq "${#D_ROWS[@]}|${D_LAST_BLOCK}" "4|121" "while the log gives the rows the metrics add none"
CHAIN_LOG=N

# ── Koios ────────────────────────────────────────────────────────────────────
KOIOS_MODE=ok
CURL_CALLS="${TEST_ROOT}/curl.calls"
pool_json() { printf '{"pool_id_hex":"%s","pool_id_bech32":"%s","ticker":%s,"pool_group":%s}' "$1" "$(b32 "$1")" "$2" "$3"; }
curl() {
  local url='' body=''
  while (( $# > 0 )); do
    case "$1" in
      -d) body="$2"; shift ;;
      -D|-H|-X|-m) shift ;;
      http*) url="$1" ;;
    esac
    shift
  done
  printf '%s %s\n' "${url}" "${body}" >> "${CURL_CALLS}"
  case "${KOIOS_MODE}" in
    down) return 7 ;;
    html) printf '<html>502</html>\n'; return 0 ;;
  esac
  case "${url}" in
    *pool_list\?select=*offset=0)
      printf '[%s,%s,%s,%s,%s,%s,%s]\n' "$(pool_json "${SHARE}" '"SHARE"' null)" "$(pool_json "${CAFE2}" '"CAFE2"' '"CAFE"')" \
        "$(pool_json "${KLF}" '"KLF"' '"COINBASE"')" "$(pool_json "${TLK}" '"TLK"' '"COINBASE"')" \
        "$(pool_json "${NOTICKER}" null '"ADALITE"')" "$(pool_json 0000000000000000000000000000000000000000000000000000000a '"ADA2"' '"ADALITE"')" \
        "$(pool_json "${OTHER}" '"OTH"' '"SOLO"')" ;;
    *pool_list\?pool_id_bech32=in.*) printf '[%s]\n' "$(pool_json 1111111111111111111111111111111111111111111111111111111b '"NEW"' null)" ;;
    *pool_list\?pool_id_hex=in.*) printf '[]\n' ;;
    *blocks\?block_height=in.*)
      printf '[{"block_height":14341256,"hash":"048eab9b3189","abs_slot":205958070,"tx_count":2,"block_size":2000,"pool":"%s","proto_major":11,"proto_minor":0},' "$(b32 "${SHARE}")"
      printf '{"block_height":14341257,"hash":"7ed158763112","abs_slot":205958077,"tx_count":7,"block_size":4600,"pool":"%s","proto_major":11,"proto_minor":786448}]\n' "$(b32 1111111111111111111111111111111111111111111111111111111b)" ;;
    *blocks\?limit=100*)
      printf '[{"pool":"%s","tx_count":0,"block_size":4,"proto_major":11,"proto_minor":2,"block_time":1797525060},' "$(b32 "${KLF}")"
      printf '{"pool":"%s","tx_count":7,"block_size":9000,"proto_major":11,"proto_minor":2,"block_time":1797525030},' "$(b32 "${TLK}")"
      printf '{"pool":"%s","tx_count":3,"block_size":4512,"proto_major":11,"proto_minor":786448,"block_time":1797524460},' "$(b32 "${SHARE}")"
      # A header with a version below zero, as one mainnet block has.
      printf '{"pool":"%s","tx_count":1,"block_size":800,"proto_major":11,"proto_minor":-16319,"block_time":1797524400}]\n' "$(b32 "${SHARE}")" ;;
    *epoch_params*) printf '[{"max_block_size":90112}]\n' ;;
    *block_info*) printf '[{"hash":"048eab9b3189","total_fees":"3957844","total_output":"417325556209","num_confirmations":9,"op_cert_counter":25,"block_size":13299}]\n' ;;
    *pool_info*) printf '[{"pool_id_bech32":"%s","meta_json":{"name":"Share Pool","ticker":"SHARE"},"active_stake":"24457781881640","live_saturation":31.31,"block_count":13086}]\n' "$(b32 "${SHARE}")" ;;
    *) printf '[]\n' ;;
  esac
}

# The pool list, a thousand at a time; one short page ends it.
POOLS_JOB_FILE="${TEST_ROOT}/pools"; GLV_POOLS_FILE="${TEST_ROOT}/gLiveView.sh.pools"
glv_pools_job_run > "${POOLS_JOB_FILE}"
glv_pools_load "${POOLS_JOB_FILE}" || fail "a complete pool list loads"
assert_eq "${#POOLS[@]}|${GROUP_POOLS[COINBASE]}|${GROUP_POOLS[SOLO]}" "7|2|1" "pools and the size of their groups"
assert_eq "${POOLS_B32[$(b32 "${KLF}")]}" "${KLF}" "bech32 to hex"
glv_pool_label label "${KLF}" ''; glv_pool_group group "${KLF}"
assert_eq "${label}|${group}" "KLF|COINBASE" "a ticker and a group of two pools"
glv_pool_group group "${OTHER}"
assert_eq "${group}" "" "a group of one pool is not shown"
glv_pool_label label "${NOTICKER}" ''; glv_pool_group group "${NOTICKER}"
assert_eq "${label}|${group}" "$(b32 "${NOTICKER}" | cut -c1-11)…|ADALITE" "no ticker: the start of the bech32 ID"
glv_pool_label label '' ''
assert_eq "${label}" "—" "nothing known"
cp "${POOLS_JOB_FILE}" "${TEST_ROOT}/other-network"
sed -i.bak 's/|Mainnet$/|Preprod/' "${TEST_ROOT}/other-network"
NETWORK_NAME=Mainnet
if glv_pools_load "${TEST_ROOT}/other-network"; then fail "another network's pool list is not used"; fi
KOIOS_MODE=down
glv_pools_job_run > "${POOLS_JOB_FILE}"
if glv_pools_load "${POOLS_JOB_FILE}"; then fail "a failed pool list does not replace the one there is"; fi
assert_eq "${#POOLS[@]}" 7 "the pools stay"
KOIOS_MODE=ok

# Block details, for the rows Koios has not described, a few seconds old.
NODE_IMPLEMENTATION=cnode
D_ROWS=(); D_EVENTS=(); CHAIN_DELAY=(); CHAIN_SIZE=(); CHAIN_ROW_AT=(); CHAIN_BLOCK_AT=()
D_NOW=1797524370; D_COLLECTED_AT=1797524370
GLV_CHAIN_LINES=("${cnode_lines[@]}")
glv_chain_take
glv_blocks_wanted || fail "rows without details are wanted"
assert_eq "${GLV_WANT_HEIGHTS}|${GLV_WANT_HEX}" "14341256,14341255|" "blocks under 8 seconds old wait for Koios"
D_NOW=1797524400
glv_blocks_wanted
assert_eq "${GLV_WANT_HEIGHTS}" "14341257,14341256,14341255" "then all of them, once each"
BLK_JOB_FILE="${TEST_ROOT}/blocks"; BLK_JOB_PID=999999
glv_blocks_job_run "${GLV_WANT_HEIGHTS}" "${GLV_WANT_HEX}" > "${BLK_JOB_FILE}"
glv_blocks_job_poll
assert_eq "${BLK_KOIOS[14341257]}" "7ed158763112|205958077|7|4600|11|$(b32 1111111111111111111111111111111111111111111111111111111b)" "a block as Koios describes it"
assert_eq "${POOLS[1111111111111111111111111111111111111111111111111111111b]}" "$(b32 1111111111111111111111111111111111111111111111111111111b)|NEW|" \
  "a pool the pool list did not have is looked up"
D_NOW=1797525200
glv_blocks_wanted || true
assert_eq "${GLV_WANT_HEIGHTS}" "" "Koios had 10 minutes for the block it does not know"
assert_eq "${BLK_GAVEUP[14341255]:-}" 1 "and is not asked for it again"

# What the rows say now.
glv_row_split "${D_ROWS[3]}"; glv_row_koios koios
assert_eq "${koios}|${R_NOTE}" "|replaced" "the replaced block takes nothing from Koios"
glv_row_split "${D_ROWS[1]}"; glv_row_koios koios; glv_row_tx tx "${koios}"; glv_row_who label group own
assert_eq "${tx}|${label}|${group}" "2|SHARE|" "the winner's transactions and ticker"
glv_row_split "${D_ROWS[0]}"
glv_row_koios koios
assert_eq "${R_NOTE}|${koios}" "|7ed158763112|205958077|7|4600|11|$(b32 1111111111111111111111111111111111111111111111111111111b)" \
  "a block the log gave without a hash would take Koios's"
glv_row_split "B|00:00:00|14341257|205958077|-1||ffffffffffff|${KLF}|"
glv_row_koios koios
assert_eq "${R_NOTE}|${koios}" "replaced|" "Koios knows another block at that height: this one was replaced"

# ── drawing ──────────────────────────────────────────────────────────────────
D_ROWS=(); D_EVENTS=()
GLV_CHAIN_LINES=("${cnode_lines[@]}")
glv_chain_take
D_ROWS=("E|16:20:00|startup|opening the ledger" "${D_ROWS[@]}")
CHAIN_LOG=Y
glv_panel_recent 94 12 all
overview="$(panel_text P_RECENT)"
assert_has "${overview}" "Minted by" "the Overview names the pools"
assert_has "${overview}" "fork · slot battle: SHARE beat CAFE2" "a fork row with both tickers"
assert_has "${overview}" "14,341,256  205,958,070       —  fork" "the fork's height and slot"
assert_has "${overview}" "CAFE2                   replaced" "the replaced block; CAFE runs one pool, so no group"
line="$(grep -F '14,341,257' <<< "${overview}")"
assert_has "${line}" "KLF          COINBASE" "the pool the log names wins over Koios's, with its group"
assert_has "${line}" "  7 │" "transactions at the right edge"
assert_has "${overview}" "startup · opening the ledger" "events stay in the list"
glv_panel_recent 94 12 blocks
assert_lacks "$(panel_text P_RECENT)" "fork ·" "the wide layout's list keeps the forks for the Events panel"
glv_panel_events 80 8
assert_has "$(panel_text P_EVENTS)" "fork · slot battle: SHARE beat CAFE2 · block 14,341,256" "the Events panel names the height"
ENABLE_KOIOS=N; NODE_IMPLEMENTATION=dingo
glv_panel_recent 94 12 all
assert_lacks "$(panel_text P_RECENT)" "Minted by" "without pool data the list stays as it was"
ENABLE_KOIOS=Y; NODE_IMPLEMENTATION=cnode

# The Chain page's list, with a block selected and described.
L100_MAX=90112
DETAIL_JOB_FILE="${TEST_ROOT}/detail"; DETAIL_JOB_PID=999999; DETAIL_JOB_HASH=048eab9b3189
glv_detail_job_run 048eab9b3189 "$(b32 "${SHARE}")" > "${DETAIL_JOB_FILE}"
glv_detail_job_poll
assert_eq "${DETAIL_BLK[048eab9b3189]}" "3957844|417325556209|9|25|13299" "the block's fees, output and confirmations"
assert_eq "${DETAIL_DONE[048eab9b3189]:-}|${DETAIL_FAILED[048eab9b3189]:-}" "${D_NOW}|" "a block that was found is not a failure"
PAGE_SCROLL=0; CHAIN_SEL=''
glv_chain_select 2
glv_chain_selected index
assert_eq "${index}" 2 "the selection moves down the list"
glv_row_split "${D_ROWS[index]}"
assert_eq "${R_BLOCK}|${R_HASH}" "14341256|048eab9b3189" "the selected row"

# How often the selected block is asked for: every ten minutes, and every 30
# seconds while Koios does not answer.
glv_focus_key() { GLV_FOCUS_KEY=recent; }
# detail_asked <variable> <seconds>: how many times Koios is asked for the
# block in that time.
detail_asked() {
  local -n _asked="$1"
  local end=$((D_NOW + $2))
  : > "${CURL_CALLS}"
  while (( D_NOW < end )); do
    D_NOW=$((D_NOW + 1))
    glv_detail_tick
    [[ -n "${DETAIL_JOB_PID}" ]] || continue
    wait "${DETAIL_JOB_PID}" || true
    glv_detail_job_poll
  done
  _asked="$(grep -c 'block_info' "${CURL_CALLS}" || true)"
}
detail_now="${D_NOW}"
VIEW=2; PAGE_FOCUS=Y; DETAIL_WANT=''; DETAIL_DONE=(); DETAIL_FAILED=()
detail_asked asked 590
assert_eq "${asked}" 1 "a block that was found is asked for once in ten minutes"
detail_asked asked 20
assert_eq "${asked}" 1 "and again after them"
KOIOS_MODE=down; DETAIL_DONE=()
detail_asked asked 60
assert_eq "${asked}" 2 "a failure is tried again after 30 seconds"
KOIOS_MODE=ok; D_NOW="${detail_now}"; PAGE_FOCUS=N

glv_panel_blocks 94 10 0 "${index}"
chain="$(panel_text P_RECENT)"
assert_has "${chain}" "Pool         Group        Tx      Size  Proto" "the Chain page's columns"
assert_has "$(grep -F '14,341,256' <<< "${chain}" | head -1)" "SHARE                      2   1.9 KiB   11.0" \
  "pool, transactions, the size from the log and the protocol from Koios"
glv_panel_block_detail 94 || fail "a block row is described"
detail="$(panel_text P_DETAIL)"
assert_has "${detail}" "Block 14,341,256" "the detail's title"
assert_has "${detail}" "Share Pool (SHARE) · $(b32 "${SHARE}")" "the pool's name and ID"
assert_has "${detail}" "Stake 24.45 M ₳ · saturation 31 % · 13,086 blocks in total" "its stake and blocks"
assert_has "${detail}" "2 tx · 15 % full · fees 3.95 ₳ · output 417,325 ₳ · protocol 11.0 · op cert 25" "what the block holds"
assert_has "${detail}" "Hash 048eab9b3189 · 9 confirmations" "its hash"
glv_chain_select -10
glv_chain_selected index
assert_eq "${index}" 0 "the selection stops at the newest row"
glv_chain_select 1000000
glv_chain_selected index
assert_eq "${index}" $(( ${#D_ROWS[@]} - 1 )) "and at the oldest"
glv_panel_blocks 60 10 0 -1
narrow="$(panel_text P_RECENT)"
assert_lacks "${narrow}" "Group" "a narrow list drops the group"
assert_lacks "${narrow}" "Proto" "and the protocol"

# The last 100 blocks.
L100_JOB_FILE="${TEST_ROOT}/last100"; L100_JOB_PID=999999; L100_STATE=waiting; epochnum=674
glv_last100_job_run 674 > "${L100_JOB_FILE}"
glv_last100_job_poll
assert_eq "${L100_STATE}|${#L100[@]}|${L100_MAX}" "ok|4|90112" "four blocks and the maximum body size"
grep -qF 'blocks?limit=100&select=' "${CURL_CALLS}" || fail "the newest 100 blocks are asked for"
if grep -qF 'blocks?order=' "${CURL_CALLS}"; then fail "an explicit order makes Koios sort every block"; fi
glv_last100_sum
assert_eq "${L100_SUM[0]}|${L100_SUM[1]}|${L100_SUM[2]}|${L100_SUM[3]}" "3|1|11|40" "pools, empty blocks, transactions, fill in tenths"
assert_eq "${L100_SUM[4]}|${L100_SUM[5]}|${L100_SUM[6]}" "COINBASE 2|11.2 50 % · 11 25 %|11" "groups, protocol versions without a software tag, a version below zero left out, and the minutes"
glv_panel_last100 P_D 47 6
last="$(panel_text P_D)"
assert_has "${last}" "Last 100 blocks" "the title"
assert_has "${last}" "11 min · Koios" "the span"
assert_has "${last}" "Groups  COINBASE 2" "the groups"
assert_has "${last}" "Protocol  11.2 50 % · 11 25 %" "the versions"
glv_panel_last100 P_D 120 4
line="$(panel_text P_D | grep -F Pools)"
assert_has "${line}" "Average fill          4.0 %" "one line of figures across the page"
assert_has "$(panel_text P_D)" "Groups  COINBASE 2    Protocol  11.2 50 %" "and one for the groups and versions"
KOIOS_MODE=down; D_NOW=$((D_NOW + 700)); L100_JOB_PID=999999
glv_last100_job_run 674 > "${L100_JOB_FILE}"
glv_last100_job_poll
assert_eq "${L100_STATE}|${#L100[@]}" "stale|4" "a failure keeps the last answer"
glv_panel_last100 P_D 47 6
assert_has "$(panel_text P_D)" "Koios did not answer" "and says so"
KOIOS_MODE=ok

printf 'gliveview-blocks: ok\n'
