#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016,SC2034,SC2153,SC2154,SC2329
# gLiveView's notices: what raises and clears them, the pending configuration
# a guild-deploy.sh refresh records in the manifest, acknowledgements kept
# beside the script, the Attention lines and the Notices count in the side
# rail, the pulse of a new error, the terminal title, and the Notices page;
# and a node that lost its peers: no outgoing connection, or no new blocks.
set -euo pipefail

if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4) )); then
  printf 'gliveview-notices skipped: Bash 4.4+ required\n'
  exit 0
fi
command -v jq >/dev/null 2>&1 || { printf 'gliveview-notices skipped: jq required\n'; exit 0; }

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

for test_locale in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do
  if LC_ALL="${test_locale}" "${BASH}" -c '[[ ${#1} -eq 1 ]]' _ '█' 2>/dev/null; then
    export LC_ALL="${test_locale}"
    break
  fi
done
[[ "${LC_ALL:-}" == *[Uu][Tt][Ff]* ]] || fail "no UTF-8 locale is available for the test"

GLIVEVIEW="${REPO_ROOT}/scripts/common-helper-scripts/gLiveView.sh"

# glv_load <file> <function>...: define functions copied from a script, both
# one-line and multi-line ones, without running the script.
glv_load() {
  local file="$1" name definition
  shift
  for name in "$@"; do
    definition="$(awk -v name="${name}" '
      !found && index($0, name "() {") == 1 {
        found = 1
        print
        if ($0 ~ /}[[:space:]]*$/) exit
        next
      }
      found { print; if ($0 == "}") exit }' "${file}")"
    [[ -n "${definition}" ]] || fail "${file##*/} no longer defines ${name}"
    eval "${definition}"
  done
}

glv_load "${GLIVEVIEW}" ui_colour_256 ui_colour ui_theme ui_put ui_gap ui_putw ui_endl ui_wrap ui_scale \
  ui_fmt_int ui_fmt_duration ui_box_top ui_panel glv_is_int glv_role_badge glv_identity_lines glv_rail \
  glv_rail_slim glv_title_update glv_data_init glv_data_stamp glv_data_event glv_notice glv_notices_sweep \
  glv_notices_tally glv_notices_seen glv_notices_ackable glv_notices_acknowledge glv_notices_save \
  glv_notices_load glv_data_pending glv_notices_check glv_notices_node glv_mithril_enabled glv_notices_mithril \
  glv_launch_text glv_fmt_span \
  glv_notice_colour glv_pulse_now glv_event_colour \
  glv_data_feed glv_data_roots glv_notices_roots glv_gap_colour glv_status glv_slots \
  glv_attention glv_kes_colour glv_opcert_text glv_pool_vital glv_binary_state glv_binary_pin \
  glv_main_begin glv_main_room glv_main_add glv_page_window glv_view_notices glv_key_notices \
  glv_row_split glv_row_event glv_fork_text glv_pool_label glv_pool_own
eval "$(grep -E '^(GLV_RAIL_W|GLV_SLIM_W|VIEW_KEYS|VIEW_NAMES|GLV_VERSION|UI_RESET|UI_BOLD|UI_REVERSE|UI_L|UI_LW|GLV_TITLE_SHOWN|GLV_TITLE_PUSHED|GLV_ROWS_MAX|GLV_EVENTS_MAX|GLV_NOTICE_NEEDS_NODE|GLV_NOTICE_QUIET|GLV_FEED_SECONDS|GLV_FEED_BLOCKS|GLV_ROOTS_SECONDS|PAGE_LISTS)=' "${GLIVEVIEW}")"
printf -v UI_SPACES '%500s' ''
UI_DASHES="${UI_SPACES// /─}"
UI_DOUBLE="${UI_SPACES// /═}"
UI_HELP=''
UI_FOCUS=''
declare -gA UI_PANEL_KEY=() UI_PANEL_TITLE=()
UI_PANELS=()
GLV_LOGO=()
GLV_LOGO_SGR=()
GLV_EXTRA_KEYS=()
GLV_PAGE_KEYS=()
GLV_FOOTER_NOTE=''
PAGE_SCROLL=0
PAGE_TOTAL=0
POOL_STATE=off
declare -gA POOL_INFO=()

# Stand-ins for the live parts of the rail and the node's metrics.
glv_vitals() {
  ui_put '' "Sync  in sync"; ui_endl "$1" "$2"
  ui_put '' "Peers 20 out · 5 in"; ui_endl "$1" "$2"
  ui_put '' "Host  12 %"; ui_endl "$1" "$2"
}
glv_next_block() { :; }
declare -A METRIC=()
NODE_LOCAL_ROOTS=()
node_metric_has() { [[ -n "${METRIC[$1]+set}" ]]; }
NODE_CAPABILITIES="metrics n2c topology_file"
node_has() { [[ " ${NODE_CAPABILITIES} " == *" $1 "* ]]; }
glv_strip() { sed $'s/\e\\[[0-9;]*m//g'; }

GLV_COLORS=truecolor
ui_theme default

NODE_HOME="${TEST_ROOT}/node"
mkdir -p "${NODE_HOME}/files"
GLV_NOTICE_STATE_FILE="${TEST_ROOT}/gLiveView.sh.notices"
NODE_SERVICE=cnode

# fresh_state: gLiveView as it starts, with a relay that reports metrics.
fresh_state() {
  glv_data_init
  D_OK=Y; D_DOWN=''; D_FAILS=0; D_ROLE=Relay; D_IMPL=cardano-node; D_NAME=relay1
  D_VERSION=11.1.3; D_NETWORK=preprod; D_UPTIME=1000; D_COLLECTED_AT=1000; D_NOW=1000; D_PID=''
  VIEW=1
  METRIC=()
}

# event <index>: an event row without its time stamp.
event() {
  local record="${D_EVENTS[$1]:-}"
  record="${record#E|}"
  printf '%s' "${record#*|}"
}

# ── the configuration a refresh kept ─────────────────────────────────────────
fresh_state
printf '{}\n' > "${NODE_HOME}/files/config.json"
printf '{}\n' > "${NODE_HOME}/files/topology.json"
touch -t 202001010000 "${NODE_HOME}/files/config.json" "${NODE_HOME}/files/topology.json"
jq -n '{schemaVersion: 1, pendingConfigUpdate: {
  reason: "GenesisMode: the public bootstrap peers are being shut down",
  files: ["files/config.json", "files/topology.json"]}}' > "${NODE_HOME}/.deployment.json"
touch -t 202101010000 "${NODE_HOME}/.deployment.json"
glv_data_pending
assert_eq "${D_PENDING_FILES}" "files/config.json files/topology.json" "pending files from the manifest"
glv_notices_check
assert_eq "${N_LEVEL[config]:-}" warning "a pending update is a warning"
assert_eq "${N_TITLE[config]}" "Config update pending" "pending update title"
[[ "${N_TEXT[config]}" == *"kept config.json and topology.json as they were"* ]] || fail "the text names the files: ${N_TEXT[config]}"
[[ "${N_TEXT[config]}" == *"(GenesisMode: the public bootstrap peers are being shut down)"* ]] || fail "the text gives the reason"
[[ "${N_TEXT[config]}" == *"guild-deploy.sh -s u"* ]] || fail "the text says how to update"
assert_eq "$(event 0)" "warning|Config update pending" "raising a notice is an event"
assert_eq "${N_RAIL[*]}" config "the warning is in the rail"
assert_eq "${N_WORST}" warning "worst level"

# A file changed after the refresh may have been fixed by hand.
touch "${NODE_HOME}/files/config.json"
glv_data_pending
assert_eq "${D_PENDING_FILES}" "" "a file newer than the manifest is not reported"
glv_notices_check
assert_eq "${N_LEVEL[config]:-}" "" "the pending notice clears"
assert_eq "$(event 0)" "cleared|Config update pending" "clearing is an event"
touch -t 202001010000 "${NODE_HOME}/files/config.json"
jq 'del(.pendingConfigUpdate)' "${NODE_HOME}/.deployment.json" > "${TEST_ROOT}/m" && mv "${TEST_ROOT}/m" "${NODE_HOME}/.deployment.json"
glv_data_pending
assert_eq "${D_PENDING_FILES}" "" "a manifest without the key reports nothing"

# ── levels, the node going away, and the order in the rail ──────────────────
fresh_state
D_DISK=91
glv_notices_check
assert_eq "${N_LEVEL[disk]:-}" warning "disk at 91 % is a warning"
D_DISK=96
glv_notices_check
assert_eq "${N_LEVEL[disk]}" error "disk at 96 % is an error"
assert_eq "$(event 0)" "error|Disk 96 % full" "a change of level is an event"
assert_eq "${N_NEW}" 1 "a new error is unseen"
D_DISK=50
glv_notices_check
assert_eq "${N_LEVEL[disk]:-}" "" "the disk notice clears"

D_ROLE=Core
METRIC=([remaining_kes_periods]=1)
remaining_kes_periods=12
glv_notices_check
assert_eq "${N_LEVEL[kes]:-}" warning "12 KES periods left is a warning"
remaining_kes_periods=4
glv_notices_check
assert_eq "${N_LEVEL[kes]}" error "4 KES periods left is an error"
events_before=${#D_EVENTS[@]}
D_OK=N; D_DOWN="no metrics"; D_FAILS=1
glv_notices_check
assert_eq "${N_LEVEL[node]:-}" "" "one failed read raises nothing"
assert_eq "${N_LEVEL[kes]:-}" error "a notice that needs the node stays while it is away"
D_FAILS=2
glv_notices_check
assert_eq "${N_LEVEL[node]:-}" error "the node without metrics is an error"
[[ "${N_TEXT[node]}" == *"sudo systemctl status cnode"* ]] || fail "the node notice names its service"
assert_eq "${#D_EVENTS[@]}" "${events_before}" "the node's own notice adds no event"
D_OK=Y; D_DOWN=''; D_FAILS=0; remaining_kes_periods=40
D_DISK=92
glv_notices_check
assert_eq "${N_LEVEL[node]:-}${N_LEVEL[kes]:-}" "" "the node and KES notices clear"
assert_eq "${#D_EVENTS[@]}" "$((events_before + 2))" "only the KES clearing and the disk warning are events"
D_DISK=97
D_OPCERT_DISK=3; D_OPCERT_CHAIN=5
glv_notices_check
assert_eq "${N_RAIL[*]}" "disk opcert" "errors in the order they came"
D_DISK=91
glv_notices_check
assert_eq "${N_RAIL[*]}" "opcert disk" "errors before warnings"

# ── acknowledging ────────────────────────────────────────────────────────────
D_PENDING_FILES="files/config.json"; D_PENDING_REASON="test"
glv_notices_check
glv_notices_ackable || fail "warnings can be acknowledged"
glv_key_notices x || fail "x acknowledges"
assert_eq "${N_RAIL[*]}" opcert "acknowledged warnings leave the rail, errors stay"
assert_eq "${N_OPEN}" 1 "only the error is open"
glv_notices_ackable && fail "nothing is left to acknowledge"
glv_key_notices x && fail "x with nothing to acknowledge falls through"
assert_eq "$(sort "${GLV_NOTICE_STATE_FILE}" | paste -sd, -)" "config|files/config.json|test,disk|warning" "acknowledgements are saved"
# The next start remembers them, and a change of level brings one back.
fresh_state
D_ROLE=Core; D_OPCERT_DISK=3; D_OPCERT_CHAIN=5
D_PENDING_FILES="files/config.json"; D_PENDING_REASON="test"; D_DISK=91
glv_notices_check
assert_eq "${N_RAIL[*]}" opcert "acknowledgements survive a restart"
D_DISK=96
glv_notices_check
assert_eq "${N_RAIL[*]}" "opcert disk" "an acknowledged warning that turns into an error is back"
D_DISK=91
glv_notices_check
assert_eq "${N_RAIL[*]}" "opcert" "back to the acknowledged warning"

# ── the pulse of a new error ─────────────────────────────────────────────────
D_NOW=1000
errors=(); warnings=()
glv_attention errors warnings 24
[[ "${errors[0]}" == *"${UI_REVERSE}"* ]] || fail "a new error is lit on even seconds"
D_NOW=1001
glv_attention errors warnings 24
[[ "${errors[0]}" != *"${UI_REVERSE}"* ]] || fail "a new error is not lit on odd seconds"
D_NOW=1000; GLV_PULSE=N
glv_attention errors warnings 24
[[ "${errors[0]}" != *"${UI_REVERSE}"* ]] || fail "GLV_PULSE=N keeps errors steady"
unset GLV_PULSE
glv_notices_seen
assert_eq "${N_NEW}" 0 "the Notices page has shown the errors"
glv_attention errors warnings 24
[[ "${errors[0]}" != *"${UI_REVERSE}"* ]] || fail "a seen error does not pulse"
assert_eq "$(glv_strip <<< "${errors[0]}" | sed 's/ *$//')" "✗ Op cert counter wrong" "error line in the rail"

# ── a binary replaced under the running node ─────────────────────────────────
fresh_state
D_PID=4242; D_VERSION=11.2.0; D_BIN_VERSION=11.2.0; D_BIN_REV=dac0d7ab; D_BIN_DELETED=Y; D_BIN_MTIME=900; D_BIN_PIN=''
glv_notices_check
assert_eq "${N_LEVEL[restart]:-}|${N_TITLE[restart]:-}" "info|Binary reinstalled" "the same version installed again is info"
[[ "${N_RAIL[*]:-}" != *restart* ]] || fail "info is in the rail"
D_BIN_VERSION=11.2.1; D_BIN_MTIME=950
glv_notices_check
assert_eq "${N_LEVEL[restart]}|${N_TITLE[restart]}" "warning|Restart for new binary" "a new version waiting for a restart is a warning"
D_BIN_DELETED=N; D_BIN_VERSION=11.2.0; D_BIN_MTIME=10; D_UPTIME=100
glv_notices_check
assert_eq "${N_LEVEL[restart]:-}" "" "the notice clears once the node runs the binary on disk"
D_BIN_PIN=11.2.1; D_BIN_TAG=''; D_BIN_MANIFEST=cnode-release.json
glv_notices_check
assert_eq "${N_LEVEL[release]:-}|${N_TITLE[release]:-}" "info|cardano-node 11.2.1 is pinned" "a pin the binary does not meet is info"
[[ "${N_TEXT[release]}" == *"guild-deploy.sh -s d"* ]] || fail "the pin notice says how to install"

# ── no outgoing peers ────────────────────────────────────────────────────────
fresh_state
METRIC=([conn_outgoing]=1 [conn_incoming]=1)
conn_outgoing=0; conn_incoming=0; D_UPTIME=299
glv_notices_check
assert_eq "${N_LEVEL[peers]:-}" "" "the first five minutes without outgoing peers are normal"
D_UPTIME=300
glv_notices_check
assert_eq "${N_LEVEL[peers]:-}|${N_TITLE[peers]:-}" "error|No outgoing peers" "no connection at all"
[[ "${N_TEXT[peers]}" == *"Check its topology"* ]] || fail "cardano-node finds its peers in the topology: ${N_TEXT[peers]}"
# Amaru fetches blocks over a connection a peer opened, too.
NODE_IMPLEMENTATION=amaru; D_IMPL=Amaru
conn_incoming=2
glv_notices_check
assert_eq "${N_LEVEL[peers]:-}" "" "incoming peers, and blocks arrive"
D_FEED_SLOW=Y
glv_notices_check
assert_eq "${N_LEVEL[peers]:-}" error "incoming peers, but no blocks arrive"
[[ "${N_TEXT[peers]}" == *"AMARU_PEER in scripts/amaru.env"* ]] || fail "Amaru finds its peers in amaru.env: ${N_TEXT[peers]}"
# Peers that are dropped and dialled again every few seconds: one event, not
# one for each time the count is seen above zero.
events_before=${#D_EVENTS[@]}
for ((i = 0; i < 41; i++)); do
  D_COLLECTED_AT=$((D_COLLECTED_AT + 5)); conn_outgoing=$((i % 3 == 0 ? 0 : 1))
  glv_notices_check
done
assert_eq "${N_LEVEL[peers]:-}|${#D_EVENTS[@]}" "error|${events_before}" "connections that do not last"
[[ "${N_TEXT[peers]}" == "Amaru has no outgoing connection that lasts,"* ]] || fail "what it says of them: ${N_TEXT[peers]}"
conn_outgoing=0; glv_notices_check
conn_outgoing=1; D_COLLECTED_AT=$((D_COLLECTED_AT + 59)); glv_notices_check
assert_eq "${N_LEVEL[peers]:-}" error "not a minute yet"
D_COLLECTED_AT=$((D_COLLECTED_AT + 1)); glv_notices_check
assert_eq "${N_LEVEL[peers]:-}" "" "a minute with an outgoing peer clears it"
# An Amaru release without those gauges: only the number of sessions is known.
D_FEED_SLOW=''
METRIC=([conn_total]=1); conn_total=0
glv_notices_check
[[ "${N_TEXT[peers]:-}" == "Amaru has no connection to any peer,"* ]] || fail "no session at all: ${N_TEXT[peers]:-no notice}"
conn_total=1
glv_notices_check
assert_eq "${N_LEVEL[peers]:-}" "" "a session of unknown direction is no reason for the notice"
unset NODE_IMPLEMENTATION

# ── peers of the topology that are not connected ─────────────────────────────
# roots <seconds> <entry>...: a collection that long after the last one, with
# these local roots.
roots() {
  D_COLLECTED_AT=$((D_COLLECTED_AT + $1)); D_NOW="${D_COLLECTED_AT}"
  shift
  NODE_LOCAL_ROOTS=("$@")
  glv_data_roots
  glv_notices_check
}
fresh_state
D_IMPL=Dingo; D_ROLE=Core; D_TIP_GAP=20
METRIC=([conn_following]=1); conn_following=2
roots 0 "relay1.example.com:3001|1|1|1" "[2001:db8::1]:3001|0|0|0"
roots 299 "relay1.example.com:3001|1|1|1" "[2001:db8::1]:3001|0|0|0"
assert_eq "${N_LEVEL[roots]:-}" "" "a relay that restarts is back within five minutes"
roots 1 "relay1.example.com:3001|1|1|1" "[2001:db8::1]:3001|0|0|0"
assert_eq "${N_LEVEL[roots]:-}|${N_TITLE[roots]:-}" "warning|Relay not connected" "a relay that stays away"
[[ "${N_TEXT[roots]}" == "[2001:db8::1]:3001 in the node's topology, not connected for up to 5 min."* ]] ||
  fail "the notice names the relay: ${N_TEXT[roots]}"
# A second one is a new notice for an acknowledgement.
key="${N_KEY[roots]:-}"
roots 300 "relay1.example.com:3001|0|0|0" "[2001:db8::1]:3001|0|0|0"
assert_eq "${N_TITLE[roots]:-}" "Relay not connected" "the second one has just gone"
roots 300 "relay1.example.com:3001|0|0|0" "[2001:db8::1]:3001|0|0|0"
assert_eq "${N_TITLE[roots]:-}" "2 peers not connected" "two relays that stay away"
[[ "${N_TEXT[roots]}" == "[2001:db8::1]:3001, relay1.example.com:3001 in"* ]] || fail "both are named: ${N_TEXT[roots]}"
[[ "${N_KEY[roots]:-}" != "${key}" ]] || fail "an acknowledged notice comes back when another relay goes"
roots 5 "relay1.example.com:3001|1|0|1" "[2001:db8::1]:3001|1|0|1"
assert_eq "${N_LEVEL[roots]:-}" "" "both are back"
# On a relay the same peer is no relay of its own.
D_ROLE=Relay
roots 5 "producer.example.com:3001|0|0|0"
roots 300 "producer.example.com:3001|0|0|0"
assert_eq "${N_TITLE[roots]:-}" "Peer not connected" "a relay's own peer"
# Five minutes after a start at the earliest.
D_UPTIME=200
roots 5 "producer.example.com:3001|0|0|0"
assert_eq "${N_LEVEL[roots]:-}" "" "a node that has just started"

# A producer whose blocks nobody fetches.
fresh_state
D_IMPL=Dingo; D_ROLE=Core; D_TIP_GAP=20
METRIC=([conn_following]=1); conn_following=0
roots 0 "relay1.example.com:3001|1|0|1"
roots 299 "relay1.example.com:3001|1|0|1"
assert_eq "${N_LEVEL[unfollowed]:-}" "" "nobody follows for a moment"
roots 1 "relay1.example.com:3001|1|0|1"
assert_eq "${N_LEVEL[unfollowed]:-}|${N_TITLE[unfollowed]:-}" "error|No relay takes blocks" "nobody fetches the producer's blocks"
D_TIP_GAP=5000
roots 5 "relay1.example.com:3001|1|0|1"
assert_eq "${N_LEVEL[unfollowed]:-}" "" "a node that syncs has nothing to give"
D_TIP_GAP=20; D_ROLE=Relay
roots 5 "relay1.example.com:3001|1|0|1"
assert_eq "${N_LEVEL[unfollowed]:-}" "" "a relay without followers loses no block"
D_ROLE=Core; conn_following=1
roots 5 "relay1.example.com:3001|1|1|1"
assert_eq "${N_LEVEL[unfollowed]:-}" "" "a relay follows again"
# A node that does not report any of this.
METRIC=()
roots 900
assert_eq "${N_LEVEL[unfollowed]:-}${N_LEVEL[roots]:-}" "" "no figures, no notice"

# ── a node that does not follow the chain ────────────────────────────────────
# step <seconds> <blocks> <gap>: a collection that long after the last one,
# with that many new blocks and that tip gap.
step() {
  D_COLLECTED_AT=$((D_COLLECTED_AT + $1)); D_NOW="${D_COLLECTED_AT}"
  blocknum=$((blocknum + $2)); D_TIP_GAP="$3"
  glv_data_feed
  glv_notices_check
}
follow_state() {
  fresh_state
  D_IMPL=Amaru; D_PID=77; D_STAGE=ready; NODE_SERVICE=amaru; SLOT_LENGTH=1; D_BLOCK_EVERY=20
  METRIC=([blocknum]=1); blocknum=5000; D_DISK=50
}
# In sync: three blocks within five minutes, whatever a quiet spell does.
follow_state
for ((i = 0; i < 20; i++)); do step 40 2 15; done
step 200 0 190
assert_eq "${N_LEVEL[stall]:-}${D_FEED_SLOW}" "" "a node that gets blocks"
# The peers go away: no block any more. Amber is no reason yet, red is.
step 100 0 290; step 200 0 590
assert_eq "${D_FEED_SLOW}|${N_LEVEL[stall]:-}" "Y|" "no blocks for minutes, the gap still amber"
step 11 0 601
assert_eq "${N_LEVEL[stall]:-}|${N_TITLE[stall]:-}" "error|Not following chain" "the gap turned red"
[[ "${N_TEXT[stall]}" == "Fewer than 3 blocks joined the node's chain in 5 minutes, while the network makes one every 20 s on average, so Amaru does not follow it. Its tip is 10 min old. Check "*"journalctl -u amaru -n 100" ]] ||
  fail "what a stalled relay reads: ${N_TEXT[stall]}"
assert_eq "$(event 0)" "error|Not following chain" "the notice is an event"
glv_status text colour
assert_eq "${text}|${colour}" "601 slots behind|${C_DANGER}" "the status line of a stalled node"
(( ${#N_TITLE[stall]} <= 22 )) || fail "the title does not fit the rail"
# The same node after a restart can be stuck on its fork: what only Amaru does.
NODE_IMPLEMENTATION=amaru glv_notices_check
[[ "${N_TEXT[stall]}" == *"journalctl -u amaru -n 100. If that shows chainsync.intersect_not_found for every peer, "*"a restart does not help"*"run scripts/amaru.sh bootstrap." ]] ||
  fail "what an Amaru stuck on its fork reads: ${N_TEXT[stall]}"
# A producer without peers forges now and then. Its own block closes the gap,
# but the node is as alone as before: the notice stays, with no event.
events_before=${#D_EVENTS[@]}
D_ROLE=Core
step 3600 1 0
assert_eq "${N_LEVEL[stall]:-}" error "a block of its own does not end it"
[[ "${N_TEXT[stall]}" != *"Its tip is"* && "${N_TEXT[stall]}" == *"extend a chain only this node has, and are lost."* ]] ||
  fail "what a stalled producer reads: ${N_TEXT[stall]}"
glv_status text colour
assert_eq "${text}|${colour}" "Not following|${C_DANGER}" "a small gap is not in sync while the node is alone"
glv_gap_colour colour
assert_eq "${colour}" C_DANGER "nor is the gap green"
for ((i = 0; i < 100; i++)); do step 60 0 $((60 + i * 60)); done
step 60 1 0; step 60 0 60; step 240 1 0
assert_eq "${N_LEVEL[stall]:-}|${#D_EVENTS[@]}" "error|${events_before}" "nor do a few of them, hours apart"
# A read that fails says nothing, and the notice waits for the next one.
D_OK=N; D_FAILS=1
step 5 0 5
assert_eq "${N_LEVEL[stall]:-}" error "the notice stays over a failed read"
D_OK=Y; D_FAILS=0
# The peers are back: the node catches up, still far behind at first.
step 5 400 9000
assert_eq "${N_LEVEL[stall]:-}" "" "a node that catches up follows the chain"
assert_eq "$(event 0)" "cleared|Not following chain" "the end is an event"
for ((i = 9; i >= 1; i--)); do step 60 400 $((i * 900)); done
assert_eq "${N_LEVEL[stall]:-}" "" "catching up is no stall, however wide the gap"

# gLiveView started on a node that has been alone for days: five minutes tell.
follow_state
step 0 0 700000; step 299 0 700299
assert_eq "${N_LEVEL[stall]:-}" "" "not known yet"
step 1 0 700300
assert_eq "${N_LEVEL[stall]:-}" error "five minutes without blocks"
# The restart that follows: the new process starts over, and replays first.
D_PID=78; D_STAGE=starting
step 5 0 700305
assert_eq "${N_LEVEL[stall]:-}${D_FEED_SLOW}" "" "a starting node is not stalled"
for ((i = 0; i < 10; i++)); do step 60 0 700400; done
assert_eq "${N_LEVEL[stall]:-}" "" "nor is one that replays its ledger for long"
D_STAGE=ready
step 5 0 700500; step 200 0 700700
assert_eq "${N_LEVEL[stall]:-}" "" "the five minutes count from when it is ready"
step 100 0 700800
assert_eq "${N_LEVEL[stall]:-}" error "ready, and no blocks"
# Dingo names its sync phase, such as a Mithril restore.
METRIC+=([sync_phase]=1); sync_phase="Mithril download"
step 5 0 700805
assert_eq "${N_LEVEL[stall]:-}" "" "a sync phase is not a stall"
for ((i = 0; i < 10; i++)); do step 60 0 701000; done
assert_eq "${N_LEVEL[stall]:-}" "" "however long it takes"
# Genesis pre-syncing has its own notice; a node that drops back to it after it
# lost its peers keeps this one.
follow_state
D_GSM=0; D_GSM_SINCE="${D_COLLECTED_AT}"
step 0 0 900; step 200 0 1100; step 100 0 1200
assert_eq "${N_LEVEL[stall]:-}|${N_LEVEL[genesis]:-}" "|warning" "Genesis pre-syncing"
D_GSM=2
step 5 0 1205
D_GSM=0
step 5 0 1210
assert_eq "${N_LEVEL[stall]:-}" error "pre-syncing again after the chain was lost"
# gLiveView started on it days later finds it in that state.
follow_state
D_GSM=0; D_GSM_SINCE="${D_COLLECTED_AT}"; D_UPTIME=777600
step 0 0 777000; step 200 0 777200; step 100 0 777300
assert_eq "${N_LEVEL[stall]:-}" error "pre-syncing on a node that started days ago"
# A switch to another chain takes blocks away before it adds them, and reads
# that stopped for a while, as on a suspended host, start the count again.
follow_state
step 0 0 5; step 60 -2 60; step 60 3 5; step 200 0 200
assert_eq "${D_FEED_SLOW}" "" "a fork switch that added three blocks"
step 4000 0 4200
assert_eq "${D_FEED_SLOW}${N_LEVEL[stall]:-}" "" "a break in the reads is not a stall"
NODE_SERVICE=cnode

# ── the side rail ────────────────────────────────────────────────────────────
rm -f -- "${GLV_NOTICE_STATE_FILE}"
fresh_state
D_DISK=96; D_PENDING_FILES="files/config.json"; D_PENDING_REASON="test"
glv_notices_check
rail_text() { glv_rail "$1"; printf '%s\n' "${RAIL[@]}" | glv_strip; }
mapfile -t rail < <(rail_text 80)
full=0
for index in "${!rail[@]}"; do [[ "${rail[index]// /}" == '' ]] || full=$((index + 1)); done
rail_order="$(printf '%s\n' "${rail[@]}" | grep -n -E 'ATTENTION|✗ Disk|! Config|VITALS|VIEWS' | cut -d: -f2- | sed 's/ *$//' | paste -sd'|' -)"
assert_eq "${rail_order}" " ATTENTION| ✗ Disk 96 % full| ! Config update pending| VITALS| VIEWS" "rail order"
printf '%s\n' "${rail[@]}" | grep -q -E '^   ! Notices +2 $' || fail "the Notices entry counts the open notices"
glv_rail 80
[[ "$(printf '%s\n' "${RAIL[@]}" | grep 'Notices')" == *"${C_DANGER}2"* ]] || fail "the count takes the colour of the worst notice"
# On a shorter terminal the warning leaves before the vitals, the error after.
mapfile -t rail < <(rail_text $((full - 1)))
printf '%s\n' "${rail[@]}" | grep -q '! Config' && fail "the warning stays on a rail without room for it"
printf '%s\n' "${rail[@]}" | grep -q 'VITALS' || fail "the vitals left before the warning"
mapfile -t rail < <(rail_text $((full - 6)))
printf '%s\n' "${rail[@]}" | grep -q 'VITALS' && fail "the vitals stay on a rail without room for them"
printf '%s\n' "${rail[@]}" | grep -q '✗ Disk' || fail "the error left before the vitals"
# More than three notices: the rest are counted.
D_OPCERT_DISK=3; D_OPCERT_CHAIN=5; D_ROLE=Core
METRIC=([remaining_kes_periods]=1); remaining_kes_periods=12
glv_notices_check
mapfile -t rail < <(rail_text 80)
printf '%s\n' "${rail[@]}" | grep -q '+1 more · ! Notices' || fail "notices beyond three are counted"
# The slim rail colours the Notices key.
glv_rail_slim 20
[[ "${RAIL[7]}" == *"${C_DANGER}"* && "$(glv_strip <<< "${RAIL[7]}")" == *'!'* ]] || fail "the slim rail's Notices key is red"
# Nothing to report: no Attention block and no count.
fresh_state
glv_notices_check
mapfile -t rail < <(rail_text 80)
printf '%s\n' "${rail[@]}" | grep -q 'ATTENTION' && fail "an empty Attention block is drawn"
printf '%s\n' "${rail[@]}" | grep -q -E '^   ! Notices +$' || fail "the Notices entry without a count"

# ── the terminal title ───────────────────────────────────────────────────────
fresh_state
D_DISK=96
glv_notices_check
assert_eq "$(glv_title_update)" $'\e[22;0t\e]2;(!) gLiveView - relay1 - relay\a' "an error marks the title"
D_DISK=50
glv_notices_check
GLV_TITLE_PUSHED=Y
assert_eq "$(glv_title_update)" $'\e]2;gLiveView - relay1 - relay\a' "the mark goes with the error"

# ── the Notices page ─────────────────────────────────────────────────────────
fresh_state
D_DISK=96; D_PENDING_FILES="files/config.json"; D_PENDING_REASON="test"
glv_notices_check
glv_data_event "node back" "cardano-node"
VIEW=8
glv_main_begin 30
glv_view_notices 80
page="$(printf '%s\n' "${MAIN[@]}" | glv_strip)"
[[ "${page}" == *"Notices"*"1 error · 1 warning"* ]] || fail "the page title counts the notices"
[[ "${page}" == *"✗ Disk 96 % full"*"since "* ]] || fail "the error is listed with its time"
[[ "${page}" == *"│   The disk with"* ]] || fail "the error's text is listed under it"
[[ "${N_TEXT[config]}" == "The last refresh kept config.json as it was, although this release changes it (test). Run guild-deploy.sh -s u to update it in place,"* ]] ||
  fail "one pending file: ${N_TEXT[config]}"
[[ "${page}" == *"! Config update pending"* ]] || fail "the warning is listed"
[[ "${page}" == *"node back · cardano-node"* ]] || fail "the events are listed"
[[ "${page}" == *"error · Disk 96 % full"* ]] || fail "the notice's own event is listed"
assert_eq "${GLV_PAGE_KEYS[*]}" "x Acknowledge" "the page offers to acknowledge"
assert_eq "${N_NEW}" 0 "opening the page sees the errors"
assert_eq "${#MAIN[@]}" 30 "the page fills its rows"
glv_key_notices x
glv_main_begin 30
GLV_PAGE_KEYS=()
glv_view_notices 80
page="$(printf '%s\n' "${MAIN[@]}" | glv_strip)"
[[ "${page}" == *"! Config update pending"*"acknowledged · since"* ]] || fail "an acknowledged warning stays on the page"
assert_eq "${GLV_PAGE_KEYS[*]:-}" "" "nothing left to acknowledge"
fresh_state
glv_notices_check
glv_main_begin 20
glv_view_notices 80
page="$(printf '%s\n' "${MAIN[@]}" | glv_strip)"
[[ "${page}" == *"Nothing needs attention."* ]] || fail "an empty page says so"
[[ "${page}" == *"Nothing has happened since gLiveView started."* ]] || fail "an empty event list says so"

# Help and the page list know the page.
assert_eq "${VIEW_KEYS[8]}${VIEW_NAMES[8]}" '!Notices' "the Notices page is page 8, key !"
assert_eq "${PAGE_LISTS[8]}" eventlist "the event list takes the focus on Tab"
grep -q '^    notices) glv_help_notices ;;$' "${GLIVEVIEW}" || fail "the Notices panel has no help"
grep -q 'not following the chain: its tip is over 600 slots behind' "${GLIVEVIEW}" || fail "the help does not explain Not following chain"
grep -q '^    eventlist) glv_help_events ;;$' "${GLIVEVIEW}" || fail "the event list has no help"

printf 'gliveview-notices: ok\n'
