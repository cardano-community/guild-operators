#!/usr/bin/env bash
# Read-only snapshots of the block log: written by cncli.sh on cardano-node and
# amaru-leaderlog.sh on Amaru, with block details from their validate
# services. No env helpers, node queries or migrations.
# shellcheck disable=SC2034
CNTOOLS_BLOCKLOG_WORK=''
CNTOOLS_BLOCKLOG_ERROR=''
CNTOOLS_BLOCKLOG_DATA='[]'
CNTOOLS_BLOCKLOG_HAS_EPOCHDATA=N
# Y when the block log has the blockdetail table (schema 2).
CNTOOLS_BLOCKLOG_HAS_DETAIL=N
# N while no slot has a status other than leader: nothing validates the blocks
# of this node, so the block log holds the schedule only.
CNTOOLS_BLOCKLOG_HAS_RESULTS=Y
CNTOOLS_BLOCKLOG_EPOCH_STATS='{}'
# The leader schedule of the epoch last read: recorded (it has slots), empty
# (calculated, no slots assigned), pending (later than every calculated epoch),
# missing (an earlier epoch nothing was calculated for) or unknown (a block log
# without epochdata cannot tell an epoch without slots from one never calculated).
CNTOOLS_BLOCKLOG_EPOCH_SCHEDULE=unknown
# The latest epoch with a calculated schedule; empty when there is none.
CNTOOLS_BLOCKLOG_LATEST_EPOCH=''

cntools_blocklog_error() {
  CNTOOLS_BLOCKLOG_ERROR="$1"
  cntools_log ERROR "${CNTOOLS_BLOCKLOG_ERROR}" || true
  return 1
}

cntools_blocklog_cleanup() {
  if [[ -n "${CNTOOLS_BLOCKLOG_WORK}" && -d "${CNTOOLS_BLOCKLOG_WORK}" &&
        ! -L "${CNTOOLS_BLOCKLOG_WORK}" &&
        "${CNTOOLS_BLOCKLOG_WORK}" == "${CNTOOLS_TMP_DIR}/.cntools-blocklog."* ]]; then
    rm -f -- "${CNTOOLS_BLOCKLOG_WORK}/result" "${CNTOOLS_BLOCKLOG_WORK}/error"
    rmdir -- "${CNTOOLS_BLOCKLOG_WORK}" || true
  fi
  CNTOOLS_BLOCKLOG_WORK=''
}

cntools_blocklog_prepare() {
  local schema='' results='' problem=''
  CNTOOLS_BLOCKLOG_ERROR=''; CNTOOLS_BLOCKLOG_DATA='[]'
  command -v sqlite3 >/dev/null 2>&1 || {
    cntools_blocklog_error 'sqlite3 is not installed. Re-run guild-deploy.sh -s p, or install the OS package sqlite3 on Debian/Ubuntu or sqlite on Rocky/RHEL, to read the block log.'
    return 1
  }
  [[ "${CNTOOLS_BLOCKLOG_DB:-}" == /* && -f "${CNTOOLS_BLOCKLOG_DB}" &&
     ! -L "${CNTOOLS_BLOCKLOG_DB}" && -r "${CNTOOLS_BLOCKLOG_DB}" ]] || {
    cntools_blocklog_error "No readable block log at ${CNTOOLS_BLOCKLOG_DB:-unset}. Configure BLOCKLOG_DIR, or start the leader schedule first: CNCLI on cardano-node, amaru-leaderlog.sh on Amaru."
    return 1
  }
  if [[ -z "${CNTOOLS_BLOCKLOG_WORK}" ]]; then
    cntools_log_private_directory_safe "${CNTOOLS_TMP_DIR:-}" || {
      cntools_log_temporary_directory_problem_into problem "${CNTOOLS_TMP_DIR:-}"
      cntools_blocklog_error "${problem}"; return 1
    }
    CNTOOLS_BLOCKLOG_WORK="$(umask 077; mktemp -d "${CNTOOLS_TMP_DIR}/.cntools-blocklog.XXXXXX")" || return 1
  fi
  # Only real base tables are accepted. Optional epochdata can be absent in old
  # journals; ambiguous multi-pool statistics are deliberately not selected.
  cntools_blocklog_sql schema "SELECT json_object(
    'blocklog', EXISTS(SELECT 1 FROM main.sqlite_master WHERE name='blocklog' AND type='table')
      AND (SELECT count(*) FROM pragma_table_info('blocklog') WHERE name IN
        ('slot','at','epoch','block','slot_in_epoch','hash','size','status'))=8,
    'epochdata', EXISTS(SELECT 1 FROM main.sqlite_master WHERE name='epochdata' AND type='table')
      AND (SELECT count(*) FROM pragma_table_info('epochdata') WHERE name IN
        ('epoch','pool_id','epoch_slots_ideal','max_performance'))=4,
    'blockdetail', EXISTS(SELECT 1 FROM main.sqlite_master WHERE name='blockdetail' AND type='table')
      AND (SELECT count(*) FROM pragma_table_info('blockdetail') WHERE name IN
        ('slot','reason','forge_ms','winner_slot','winner_pool','winner_ticker','winner_ms','winner_vrf','vrf',
         'prev_slot','prev_pool','prev_ticker','prev_ms','next_slot','next_pool','next_ticker','next_ms'))=17);" || return 1
  jq -e '.blocklog == 1' <<< "${schema}" >/dev/null || { cntools_blocklog_error 'The block log does not contain a supported blocklog table.'; return 1; }
  CNTOOLS_BLOCKLOG_HAS_EPOCHDATA=N
  if jq -e '.epochdata == 1' <<< "${schema}" >/dev/null; then CNTOOLS_BLOCKLOG_HAS_EPOCHDATA=Y; fi
  CNTOOLS_BLOCKLOG_HAS_DETAIL=N
  if jq -e '.blockdetail == 1' <<< "${schema}" >/dev/null; then CNTOOLS_BLOCKLOG_HAS_DETAIL=Y; fi
  cntools_blocklog_sql results "SELECT json_object('results',
    EXISTS(SELECT 1 FROM main.blocklog WHERE status <> 'leader'));" || return 1
  CNTOOLS_BLOCKLOG_HAS_RESULTS=N
  if jq -e '.results == 1' <<< "${results}" >/dev/null; then CNTOOLS_BLOCKLOG_HAS_RESULTS=Y; fi
}

# SQL is internal, with bounded, normalized decimal inputs only. SQLite opens
# the original read-only (including current WAL contents), never immutable.
# One connection/transaction captures each screen snapshot; .sqliterc is bypassed.
cntools_blocklog_sql() {
  local -n _blocklog_output="$1"
  local sql="$2" status=0 mask='' detail=''
  # Limit the SQLite child only: a large existing CNTools log must not hit the
  # query-output file-size limit while the parent records the command/result.
  local -a arguments=("${BASH}" -c 'ulimit -f 32768 || exit 1; exec "$@"' cntools-blocklog
    sqlite3 -readonly -batch -bail -init /dev/null -cmd '.timeout 3000'
    "${CNTOOLS_BLOCKLOG_DB}" "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; BEGIN; ${sql} COMMIT;")
  _blocklog_output=''
  printf -v mask '%*s' "${#arguments[@]}" ''; mask="${mask// /0}"
  # ulimit uses 1024-byte blocks in Bash: cap disk output at 32 MiB. Timeouts
  # and errors are recorded without leaking terminal control bytes to the UI.
  (umask 077
    cntools_run_command_timeout 15 "${mask}" -- "${arguments[@]}" \
      > "${CNTOOLS_BLOCKLOG_WORK}/result" 2> "${CNTOOLS_BLOCKLOG_WORK}/error") || status=$?
  if (( status != 0 )); then
    IFS= read -r -n 4096 detail < "${CNTOOLS_BLOCKLOG_WORK}/error" || true
    cntools_log ERROR "Block log query status=${status}: ${detail}" || true
    cntools_blocklog_error 'Could not read the block log. Check permissions, database locks and the CNTools log.'
    return 1
  fi
  _blocklog_output="$(< "${CNTOOLS_BLOCKLOG_WORK}/result")"
  jq -e . <<< "${_blocklog_output}" >/dev/null || { cntools_blocklog_error 'The block log returned invalid JSON; sqlite3 with JSON functions is required.'; return 1; }
}

cntools_blocklog_integer_into() {
  local -n _blocklog_integer="$1"
  local _blocklog_normalized=''
  _blocklog_integer=''
  cntools_number_normalize_into _blocklog_normalized "$2" || return 1
  [[ "${_blocklog_normalized}" =~ ^(0|[1-9][0-9]{0,8})$ ]] || return 1
  _blocklog_integer="${_blocklog_normalized}"
}

cntools_blocklog_summary() {
  local count='' sql='' epoch_source='' stats=''
  cntools_blocklog_integer_into count "$1" && (( count >= 1 && count <= 100 )) || return 2
  cntools_blocklog_prepare || return 1
  epoch_source='SELECT epoch FROM main.blocklog'
  stats="NULL AS ideal, NULL AS luck"
  if [[ "${CNTOOLS_BLOCKLOG_HAS_EPOCHDATA}" == Y ]]; then
    epoch_source+=' UNION SELECT epoch FROM main.epochdata'
    stats="(SELECT CASE WHEN count(*)=1 THEN max(epoch_slots_ideal) END FROM main.epochdata e WHERE e.epoch=epochs.epoch) AS ideal,
      (SELECT CASE WHEN count(*)=1 THEN max(max_performance) END FROM main.epochdata e WHERE e.epoch=epochs.epoch) AS luck"
  fi
  sql="WITH epochs AS (SELECT DISTINCT epoch FROM (${epoch_source}) WHERE typeof(epoch)='integer' AND epoch BETWEEN 0 AND 999999999 ORDER BY epoch DESC LIMIT ${count}),
    totals AS (SELECT epochs.epoch, ${stats}, count(b.slot) AS scheduled,
      coalesce(sum(b.status IN ('adopted','confirmed')),0) AS adopted,
      coalesce(sum(b.status='confirmed'),0) AS confirmed,
      coalesce(sum(b.status='leader'),0) AS pending,
      coalesce(sum(b.status='missed'),0) AS missed,
      coalesce(sum(b.status='ghosted'),0) AS ghosted,
      coalesce(sum(b.status='stolen'),0) AS stolen,
      coalesce(sum(b.status='heightbattle'),0) AS heightbattle,
      coalesce(sum(b.status='invalid'),0) AS invalid,
      coalesce(sum(b.status IS NOT NULL AND b.status NOT IN ('leader','adopted','confirmed','missed','ghosted','stolen','heightbattle','invalid')),0) AS unknown
      FROM epochs LEFT JOIN main.blocklog b ON b.epoch=epochs.epoch GROUP BY epochs.epoch ORDER BY epochs.epoch DESC)
    SELECT coalesce(json_group_array(json_object('epoch',epoch,'ideal',ideal,'luck',luck,
      'scheduled',scheduled,'adopted',adopted,'confirmed',confirmed,'pending',pending,
      'missed',missed,'ghosted',ghosted,'stolen',stolen,'heightbattle',heightbattle,'invalid',invalid,'unknown',unknown)),json('[]')) FROM totals;"
  cntools_blocklog_sql CNTOOLS_BLOCKLOG_DATA "${sql}" || return 1
  jq -e 'type=="array" and all(.[];
    all(.epoch,.scheduled,.adopted,.confirmed,.pending,.missed,.ghosted,.stolen,.heightbattle,.invalid,.unknown;
      type=="number" and .>=0 and .<=9007199254740991 and .==floor) and
    all(.ideal,.luck; .==null or (type=="number" and .>=0 and .<=9007199254740991)))' \
    <<< "${CNTOOLS_BLOCKLOG_DATA}" >/dev/null || { cntools_blocklog_error 'The block log contains malformed epoch statistics.'; return 1; }
}

cntools_blocklog_epoch() {
  local epoch=''
  cntools_blocklog_integer_into epoch "$1" || return 2
  cntools_blocklog_prepare || return 1
  # Read one more than the bound so truncation is rejected, not hidden. Block
  # details join in when the block log has them; texts are cut to safe lengths.
  # A slot battle goes to the lower VRF output, 64 bytes; a 32-byte value is a
  # leader value an older cncli.sh stored, which says nothing about it.
  local detail="json('null')"
  if [[ "${CNTOOLS_BLOCKLOG_HAS_DETAIL}" == Y ]]; then
    detail="(SELECT json_object('reason',substr(d.reason,1,64),'forge_ms',d.forge_ms,
      'winner_slot',d.winner_slot,'winner_pool',substr(d.winner_pool,1,64),'winner_ticker',substr(d.winner_ticker,1,16),'winner_ms',d.winner_ms,
      'vrf_lower',CASE WHEN length(d.vrf) = 128 AND length(d.winner_vrf) = 128 THEN d.winner_vrf < d.vrf END,
      'prev_slot',d.prev_slot,'prev_pool',substr(d.prev_pool,1,64),'prev_ticker',substr(d.prev_ticker,1,16),'prev_ms',d.prev_ms,
      'next_slot',d.next_slot,'next_pool',substr(d.next_pool,1,64),'next_ticker',substr(d.next_ticker,1,16),'next_ms',d.next_ms)
      FROM main.blockdetail d WHERE d.slot=b.slot)"
  fi
  cntools_blocklog_sql CNTOOLS_BLOCKLOG_DATA "SELECT coalesce(json_group_array(json_object(
    'slot',slot,'epoch',epoch,'block',block,'slot_in_epoch',slot_in_epoch,'hash',substr(coalesce(hash,''),1,8192),
    'size',size,'status',substr(status,1,128),'at',at,'timestamp',cast(strftime('%s',at) AS INTEGER),'detail',json(detail))),json('[]'))
    FROM (SELECT b.*, ${detail} AS detail FROM main.blocklog b WHERE b.epoch=${epoch} ORDER BY b.slot ASC LIMIT 100001);" || return 1
  jq -e 'length <= 100000 and all(.[]; (.status|type)=="string" and
    all(.slot,.block,.slot_in_epoch,.size; type=="number" and .>=0 and .<=9007199254740991 and .==floor))' \
    <<< "${CNTOOLS_BLOCKLOG_DATA}" >/dev/null || { cntools_blocklog_error 'This epoch exceeds the safe display limit or contains malformed block records.'; return 1; }
  cntools_blocklog_schedule "${epoch}"
  # Ideal blocks and luck are optional: without them the epoch view omits the rows.
  CNTOOLS_BLOCKLOG_EPOCH_STATS='{}'
  [[ "${CNTOOLS_BLOCKLOG_HAS_EPOCHDATA}" == Y ]] || return 0
  if ! cntools_blocklog_sql CNTOOLS_BLOCKLOG_EPOCH_STATS "SELECT json_object(
      'ideal',(SELECT CASE WHEN count(*)=1 THEN max(epoch_slots_ideal) END FROM main.epochdata WHERE epoch=${epoch}),
      'luck',(SELECT CASE WHEN count(*)=1 THEN max(max_performance) END FROM main.epochdata WHERE epoch=${epoch}));" ||
     ! jq -e 'type=="object" and all(.ideal,.luck; .==null or (type=="number" and .>=0 and .<=9007199254740991))' \
       <<< "${CNTOOLS_BLOCKLOG_EPOCH_STATS}" >/dev/null; then
    CNTOOLS_BLOCKLOG_EPOCH_STATS='{}'; CNTOOLS_BLOCKLOG_ERROR=''
  fi
}

# Sets CNTOOLS_BLOCKLOG_EPOCH_SCHEDULE and CNTOOLS_BLOCKLOG_LATEST_EPOCH for an
# epoch whose slots are in CNTOOLS_BLOCKLOG_DATA. Both writers of the block log,
# cncli.sh leaderlog and amaru-leaderlog.sh, store an epochdata row for every
# epoch they calculate, also for one without slots. A failed read leaves unknown.
cntools_blocklog_schedule() {
  local epoch="$1" schedule=''
  CNTOOLS_BLOCKLOG_EPOCH_SCHEDULE=unknown; CNTOOLS_BLOCKLOG_LATEST_EPOCH=''
  if [[ "$(jq 'length' <<< "${CNTOOLS_BLOCKLOG_DATA}")" != 0 ]]; then
    CNTOOLS_BLOCKLOG_EPOCH_SCHEDULE=recorded
    return 0
  fi
  [[ "${CNTOOLS_BLOCKLOG_HAS_EPOCHDATA}" == Y ]] || return 0
  if ! cntools_blocklog_sql schedule "SELECT json_object(
      'calculated',EXISTS(SELECT 1 FROM main.epochdata WHERE epoch=${epoch}),
      'latest',(SELECT max(epoch) FROM (SELECT epoch FROM main.blocklog UNION ALL SELECT epoch FROM main.epochdata)
        WHERE typeof(epoch)='integer' AND epoch BETWEEN 0 AND 999999999));" ||
     ! jq -e 'type=="object" and (.calculated|IN(0,1)) and
       (.latest==null or (.latest|type=="number" and .>=0 and .<=999999999 and .==floor))' \
       <<< "${schedule}" >/dev/null; then
    CNTOOLS_BLOCKLOG_ERROR=''
    return 0
  fi
  CNTOOLS_BLOCKLOG_LATEST_EPOCH="$(jq -r '.latest // ""' <<< "${schedule}")"
  if jq -e '.calculated == 1' <<< "${schedule}" >/dev/null; then
    CNTOOLS_BLOCKLOG_EPOCH_SCHEDULE=empty
  elif [[ -z "${CNTOOLS_BLOCKLOG_LATEST_EPOCH}" ]] || (( epoch > CNTOOLS_BLOCKLOG_LATEST_EPOCH )); then
    CNTOOLS_BLOCKLOG_EPOCH_SCHEDULE=pending
  else
    CNTOOLS_BLOCKLOG_EPOCH_SCHEDULE=missing
  fi
}
