#!/usr/bin/env bash
# Sanitized terminal text, theme roles and wrapped TSV cells. No wallet/query dependency.
# shellcheck disable=SC2034

cntools_text_sanitize_into() {
  local _cntools_output_name="${1:-}"
  local _cntools_value="${2:-}"
  local _cntools_character=""
  local _cntools_sanitized=""
  local _cntools_index=0

  [[ "${_cntools_output_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_output_ref="${_cntools_output_name}"
  _cntools_value="${_cntools_value//$'\r'/ }"
  _cntools_value="${_cntools_value//$'\n'/ }"
  _cntools_value="${_cntools_value//$'\t'/ }"
  _cntools_value="${_cntools_value//$'\033'/}"
  case "${_cntools_value}" in
    *[[:cntrl:]]*|*$'\u061c'*|*$'\u200e'*|*$'\u200f'*|\
    *$'\u202a'*|*$'\u202b'*|*$'\u202c'*|*$'\u202d'*|*$'\u202e'*|\
    *$'\u2066'*|*$'\u2067'*|*$'\u2068'*|*$'\u2069'*) ;;
    *)
      _cntools_output_ref="${_cntools_value}"
      return 0
      ;;
  esac
  for (( _cntools_index = 0;
         _cntools_index < ${#_cntools_value};
         _cntools_index++ )); do
    _cntools_character="${_cntools_value:_cntools_index:1}"
    if [[ "${_cntools_character}" == [[:cntrl:]] ]]; then
      _cntools_sanitized+=" "
      continue
    fi
    case "${_cntools_character}" in
      $'\u061c'|$'\u200e'|$'\u200f'|\
      $'\u202a'|$'\u202b'|$'\u202c'|$'\u202d'|$'\u202e'|\
      $'\u2066'|$'\u2067'|$'\u2068'|$'\u2069')
        _cntools_sanitized+=" "
        ;;
      *) _cntools_sanitized+="${_cntools_character}" ;;
    esac
  done
  _cntools_output_ref="${_cntools_sanitized}"
}


cntools_table_row() {
  local cell=""
  local separator=""

  (( $# > 0 )) || return 2
  for cell in "$@"; do
    cntools_text_sanitize_into cell "${cell}" || return 1
    if [[ "${cell}" == *'"'* ]]; then
      cell="${cell//\"/\"\"}"
      cell="\"${cell}\""
    fi
    printf '%s%s' "${separator}" "${cell}"
    separator=$'\t'
  done
  printf '\n'
}


cntools_table_row_prepared() {
  local cell=""
  local separator=""

  (( $# > 0 )) || return 2
  for cell in "$@"; do
    if [[ "${cell}" == *'"'* ]]; then
      cell="${cell//\"/\"\"}"
      cell="\"${cell}\""
    fi
    printf '%s%s' "${separator}" "${cell}"
    separator=$'\t'
  done
  printf '\n'
}


cntools_table_width() {
  local width=""
  local terminal_columns=""

  if [[ "${CNTOOLS_TABLE_RENDER_WIDTH:-}" =~ ^[0-9]+$ ]]; then
    printf '%s\n' "${CNTOOLS_TABLE_RENDER_WIDTH}"
    return 0
  fi

  if declare -F cntools_ui_content_width >/dev/null 2>&1; then
    cntools_ui_content_width 180 42
    return $?
  fi

  # The general menu frame intentionally stays compact, but Wallet List and
  # Show often contain full Cardano addresses and credential hashes. Read the
  # live terminal width for these tables so a wider terminal is actually used
  # after a resize. Keep two columns clear to avoid right-edge autowrapping and
  # cap exceptionally wide tables at a readable size.
  if [[ "${CNTOOLS_UI_INTERACTIVE:-N}" == "Y" || -t 1 ]]; then
    terminal_columns="$(tput cols 2>/dev/null || true)"
    if [[ "${terminal_columns}" =~ ^[0-9]+$ &&
          ${terminal_columns} -gt 2 ]]; then
      width="$((terminal_columns - 2))"
    fi
  fi
  if [[ -z "${width}" ]] &&
     declare -F cntools_gum_width >/dev/null 2>&1; then
    width="$(COLUMNS='' cntools_gum_width 2>/dev/null || true)"
  fi
  [[ -n "${width}" ]] || width="${CNTOOLS_UI_COLUMNS:-${COLUMNS:-98}}"
  [[ "${width}" =~ ^[0-9]+$ ]] || width=98
  (( width >= 42 )) || width=42
  (( width <= 180 )) || width=180
  printf '%s\n' "${width}"
}


cntools_text_style_into() {
  local _cntools_output_name="${1:-}"
  local _cntools_role="${2:-value}"
  local _cntools_value="${3:-}"

  [[ "${_cntools_output_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_output_ref="${_cntools_output_name}"
  _cntools_output_ref="${_cntools_value}"
  [[ -n "${_cntools_value}" ]] || return 0
  if declare -F cntools_theme_style_value_into >/dev/null 2>&1; then
    cntools_theme_style_value_into \
      "${_cntools_output_name}" "${_cntools_role}" "${_cntools_value}"
  fi
}


cntools_text_format_number_into() {
  local _cntools_output_name="${1:-}"
  local _cntools_value="${2:-}"
  local _cntools_formatted=""

  [[ "${_cntools_output_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_output_ref="${_cntools_output_name}"
  _cntools_output_ref="${_cntools_value}"
  [[ "${_cntools_value}" =~ ^[0-9]+([.][0-9]+)?$ ]] || return 0
  if declare -F cntools_number_format_into >/dev/null 2>&1; then
    cntools_number_format_into \
      _cntools_formatted "${_cntools_value}" || return 1
    _cntools_output_ref="${_cntools_formatted}"
  fi
}


cntools_text_status_role() {
  local value="${1:-}"

  case "${value,,}" in
    *invalid*|*failed*|*error*) printf 'danger\n' ;;
    registered|delegated|protected|encrypted|yes|ready|available)
      printf 'success\n'
      ;;
    open|unprotected|*not\ registered*|*not\ delegated*|*missing*)
      printf 'warning\n'
      ;;
    unavailable|unknown|none|no|offline|—) printf 'muted\n' ;;
    *) printf 'value\n' ;;
  esac
}


cntools_text_number_role() {
  if [[ "${1:-}" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf 'number\n'
  else
    printf 'muted\n'
  fi
}


# Terminal columns of one character, as Gum (Lip Gloss) counts them: East
# Asian wide characters and emoji take two, combining marks none, and the rest
# one, so · … → — and box lines are one column, not two.
cntools_text_character_width_into() {
  local _cntools_tcw_name="${1:-}" _cntools_tcw_character="${2:-}" _cntools_tcw_point=0
  [[ "${_cntools_tcw_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_tcw_ref="${_cntools_tcw_name}"
  _cntools_tcw_ref=1
  [[ "${_cntools_tcw_character}" != [[:ascii:]] ]] || return 0
  printf -v _cntools_tcw_point '%d' "'${_cntools_tcw_character}" 2>/dev/null || return 0
  if (( (_cntools_tcw_point >= 0x300 && _cntools_tcw_point <= 0x36F) ||
        (_cntools_tcw_point >= 0x200B && _cntools_tcw_point <= 0x200D) )); then
    _cntools_tcw_ref=0
  elif (( (_cntools_tcw_point >= 0x1100 && _cntools_tcw_point <= 0x115F) ||
          _cntools_tcw_point == 0x231A || _cntools_tcw_point == 0x231B ||
          (_cntools_tcw_point >= 0x23E9 && _cntools_tcw_point <= 0x23EC) ||
          _cntools_tcw_point == 0x23F0 || _cntools_tcw_point == 0x23F3 ||
          (_cntools_tcw_point >= 0x25FD && _cntools_tcw_point <= 0x25FE) ||
          (_cntools_tcw_point >= 0x2614 && _cntools_tcw_point <= 0x2615) ||
          (_cntools_tcw_point >= 0x2648 && _cntools_tcw_point <= 0x2653) ||
          _cntools_tcw_point == 0x267F || _cntools_tcw_point == 0x2693 || _cntools_tcw_point == 0x26A1 ||
          (_cntools_tcw_point >= 0x26AA && _cntools_tcw_point <= 0x26AB) ||
          (_cntools_tcw_point >= 0x26BD && _cntools_tcw_point <= 0x26BE) ||
          (_cntools_tcw_point >= 0x26C4 && _cntools_tcw_point <= 0x26C5) ||
          _cntools_tcw_point == 0x26CE || _cntools_tcw_point == 0x26D4 || _cntools_tcw_point == 0x26EA ||
          (_cntools_tcw_point >= 0x26F2 && _cntools_tcw_point <= 0x26F3) ||
          _cntools_tcw_point == 0x26F5 || _cntools_tcw_point == 0x26FA || _cntools_tcw_point == 0x26FD ||
          _cntools_tcw_point == 0x2705 || (_cntools_tcw_point >= 0x270A && _cntools_tcw_point <= 0x270B) ||
          _cntools_tcw_point == 0x2728 || _cntools_tcw_point == 0x274C || _cntools_tcw_point == 0x274E ||
          (_cntools_tcw_point >= 0x2753 && _cntools_tcw_point <= 0x2755) || _cntools_tcw_point == 0x2757 ||
          (_cntools_tcw_point >= 0x2795 && _cntools_tcw_point <= 0x2797) ||
          _cntools_tcw_point == 0x27B0 || _cntools_tcw_point == 0x27BF ||
          (_cntools_tcw_point >= 0x2B1B && _cntools_tcw_point <= 0x2B1C) ||
          _cntools_tcw_point == 0x2B50 || _cntools_tcw_point == 0x2B55 ||
          (_cntools_tcw_point >= 0x2E80 && _cntools_tcw_point <= 0x303E) ||
          (_cntools_tcw_point >= 0x3041 && _cntools_tcw_point <= 0x33FF) ||
          (_cntools_tcw_point >= 0x3400 && _cntools_tcw_point <= 0x4DBF) ||
          (_cntools_tcw_point >= 0x4E00 && _cntools_tcw_point <= 0x9FFF) ||
          (_cntools_tcw_point >= 0xA000 && _cntools_tcw_point <= 0xA4CF) ||
          (_cntools_tcw_point >= 0xA960 && _cntools_tcw_point <= 0xA97F) ||
          (_cntools_tcw_point >= 0xAC00 && _cntools_tcw_point <= 0xD7A3) ||
          (_cntools_tcw_point >= 0xF900 && _cntools_tcw_point <= 0xFAFF) ||
          (_cntools_tcw_point >= 0xFE10 && _cntools_tcw_point <= 0xFE19) ||
          (_cntools_tcw_point >= 0xFE30 && _cntools_tcw_point <= 0xFE6F) ||
          (_cntools_tcw_point >= 0xFF00 && _cntools_tcw_point <= 0xFF60) ||
          (_cntools_tcw_point >= 0xFFE0 && _cntools_tcw_point <= 0xFFE6) ||
          (_cntools_tcw_point >= 0x1F004 && _cntools_tcw_point <= 0x1F0CF) ||
          (_cntools_tcw_point >= 0x1F18E && _cntools_tcw_point <= 0x1F2FF) ||
          (_cntools_tcw_point >= 0x1F300 && _cntools_tcw_point <= 0x1F64F) ||
          (_cntools_tcw_point >= 0x1F680 && _cntools_tcw_point <= 0x1F6FF) ||
          (_cntools_tcw_point >= 0x1F7E0 && _cntools_tcw_point <= 0x1F7EB) ||
          (_cntools_tcw_point >= 0x1F90C && _cntools_tcw_point <= 0x1F9FF) ||
          (_cntools_tcw_point >= 0x1FA70 && _cntools_tcw_point <= 0x1FAFF) ||
          (_cntools_tcw_point >= 0x20000 && _cntools_tcw_point <= 0x3FFFD) )); then
    _cntools_tcw_ref=2
  fi
}


cntools_text_width_into() {
  local _cntools_tw_name="${1:-}" _cntools_tw_value="${2:-}" _cntools_tw_character=''
  local _cntools_tw_index=0 _cntools_tw_width=0 _cntools_tw_size=0
  [[ "${_cntools_tw_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_tw_ref="${_cntools_tw_name}"
  if [[ "${_cntools_tw_value}" != *[![:ascii:]]* ]]; then
    _cntools_tw_ref="${#_cntools_tw_value}"
    return 0
  fi
  for (( _cntools_tw_index = 0; _cntools_tw_index < ${#_cntools_tw_value}; _cntools_tw_index++ )); do
    _cntools_tw_character="${_cntools_tw_value:_cntools_tw_index:1}"
    cntools_text_character_width_into _cntools_tw_size "${_cntools_tw_character}" || return 1
    _cntools_tw_width=$((_cntools_tw_width + _cntools_tw_size))
  done
  _cntools_tw_ref="${_cntools_tw_width}"
}


cntools_text_width() {
  local width=0
  cntools_text_width_into width "${1:-}" || return 1
  printf '%s\n' "${width}"
}


# The first MAXIMUM columns of VALUE into CHUNK and the rest into REST. With
# WORDS=Y a cut inside a word moves back to the last space when that keeps at
# least half the line, and the spaces at the cut are dropped, so text breaks
# between words; identifiers without spaces are still cut where they reach
# the edge.
cntools_text_chunk() {
  local _cntools_value="${1:-}"
  local _cntools_maximum="${2:-}"
  local _cntools_chunk_name="${3:-}"
  local _cntools_rest_name="${4:-}"
  local _cntools_words="${5:-N}"
  local _cntools_character=""
  local _cntools_character_width=0
  local _cntools_display_width=0
  local _cntools_index=0
  local _cntools_chunk=""
  local _cntools_rest=""
  local _cntools_head=""

  [[ "${_cntools_maximum}" =~ ^[1-9][0-9]*$ &&
     "${_cntools_chunk_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ &&
     "${_cntools_rest_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 2
  local -n _cntools_chunk_ref="${_cntools_chunk_name}"
  local -n _cntools_rest_ref="${_cntools_rest_name}"
  for (( _cntools_index = 0;
         _cntools_index < ${#_cntools_value};
         _cntools_index++ )); do
    _cntools_character="${_cntools_value:_cntools_index:1}"
    cntools_text_character_width_into \
      _cntools_character_width "${_cntools_character}" || return 1
    if (( _cntools_display_width + _cntools_character_width >
          _cntools_maximum )); then
      break
    fi
    _cntools_chunk+="${_cntools_character}"
    _cntools_display_width=$((
      _cntools_display_width + _cntools_character_width
    ))
  done
  _cntools_rest="${_cntools_value:_cntools_index}"
  # A character wider than the whole column still has to go somewhere.
  if [[ -z "${_cntools_chunk}" && -n "${_cntools_rest}" ]]; then
    _cntools_chunk="${_cntools_rest:0:1}"; _cntools_rest="${_cntools_rest:1}"
  fi
  if [[ "${_cntools_words}" == Y && -n "${_cntools_rest}" ]]; then
    if [[ "${_cntools_rest}" != ' '* && "${_cntools_chunk}" == *' '* ]]; then
      _cntools_head="${_cntools_chunk% *}"
      _cntools_head="${_cntools_head%"${_cntools_head##*[! ]}"}"
      if (( ${#_cntools_head} * 2 >= ${#_cntools_chunk} )); then
        _cntools_rest="${_cntools_chunk:${#_cntools_head}}${_cntools_rest}"
        _cntools_chunk="${_cntools_head}"
      fi
    fi
    _cntools_chunk="${_cntools_chunk%"${_cntools_chunk##*[! ]}"}"
    _cntools_rest="${_cntools_rest#"${_cntools_rest%%[! ]*}"}"
  fi
  _cntools_chunk_ref="${_cntools_chunk}"
  _cntools_rest_ref="${_cntools_rest}"
}


cntools_table_wrapped_pair() {
  local label="${1:-}"
  local value="${2:-—}"
  local label_width="${3:-20}"
  local value_role="${4:-value}"
  local table_width=""
  local value_width=0
  local label_chunk=""
  local value_chunk=""
  local styled_value_chunk=""

  [[ "${label_width}" =~ ^[1-9][0-9]*$ ]] || return 2
  table_width="$(cntools_table_width)" || return 1
  value_width=$((table_width - label_width - 7))
  while (( value_width < 8 && label_width > 10 )); do
    label_width=$((label_width - 1))
    value_width=$((value_width + 1))
  done
  (( value_width >= 8 )) || return 1
  cntools_text_sanitize_into label "${label}" || return 1
  cntools_text_sanitize_into value "${value}" || return 1
  [[ -n "${value}" ]] || value="—"
  while [[ -n "${label}" || -n "${value}" ]]; do
    cntools_text_chunk \
      "${label}" "${label_width}" label_chunk label Y || return 1
    cntools_text_chunk \
      "${value}" "${value_width}" value_chunk value Y || return 1
    cntools_text_style_into \
      styled_value_chunk "${value_role}" "${value_chunk}" || return 1
    cntools_table_row_prepared \
      "${label_chunk}" "${styled_value_chunk}" || return 1
  done
}


cntools_table_wrapped_triple() {
  local first="${1:-}"
  local second="${2:-}"
  local third="${3:-—}"
  local first_width="${4:-22}"
  local second_width="${5:-20}"
  local table_width="${6:-}"
  local first_role="${7:-value}"
  local third_role="${8:-value}"
  local third_width=0
  local first_chunk=""
  local second_chunk=""
  local third_chunk=""
  local styled_first_chunk=""
  local styled_third_chunk=""

  [[ "${first_width}" =~ ^[1-9][0-9]*$ &&
     "${second_width}" =~ ^[1-9][0-9]*$ ]] || return 2
  if [[ -z "${table_width}" ]]; then
    table_width="$(cntools_table_width)" || return 1
  fi
  [[ "${table_width}" =~ ^[1-9][0-9]*$ ]] || return 2
  third_width=$((table_width - first_width - second_width - 10))
  while (( third_width < 8 && first_width > 10 )); do
    first_width=$((first_width - 1))
    third_width=$((third_width + 1))
  done
  while (( third_width < 8 && second_width > 10 )); do
    second_width=$((second_width - 1))
    third_width=$((third_width + 1))
  done
  (( third_width >= 8 )) || return 1
  cntools_text_sanitize_into first "${first}" || return 1
  cntools_text_sanitize_into second "${second}" || return 1
  cntools_text_sanitize_into third "${third}" || return 1
  [[ -n "${third}" ]] || third="—"
  while [[ -n "${first}" || -n "${second}" || -n "${third}" ]]; do
    cntools_text_chunk \
      "${first}" "${first_width}" first_chunk first Y || return 1
    cntools_text_chunk \
      "${second}" "${second_width}" second_chunk second Y || return 1
    cntools_text_chunk \
      "${third}" "${third_width}" third_chunk third Y || return 1
    cntools_text_style_into \
      styled_first_chunk "${first_role}" "${first_chunk}" || return 1
    cntools_text_style_into \
      styled_third_chunk "${third_role}" "${third_chunk}" || return 1
    cntools_table_row_prepared \
      "${styled_first_chunk}" "${second_chunk}" \
      "${styled_third_chunk}" || return 1
  done
}
