#!/usr/bin/env bash
# Content-sized property tables. Uses presentation.sh text/TSV helpers and Gum.
# Producers emit sanitized label/value/theme-role records, not pre-wrapped text.

cntools_table_pair() {
  local label="$1" value="$2" role="${3:-value}"
  cntools_text_sanitize_into label "${label}" || return 1
  cntools_text_sanitize_into value "${value}" || return 1
  printf '%s\037%s\037%s\n' "${label}" "${value}" "${role}"
}

cntools_table_content_width() {
  local width=""
  if declare -F cntools_ui_content_width >/dev/null 2>&1; then
    width="$(cntools_ui_content_width 100000 20)" || return 1
  elif [[ "${COLUMNS:-}" =~ ^[0-9]+$ ]] && (( COLUMNS > 2 )); then
    width=$((COLUMNS - 2))
  else
    width="${CNTOOLS_UI_COLUMNS:-98}"
  fi
  [[ "${width}" =~ ^[0-9]+$ ]] || return 2
  width=$((width - ${CNTOOLS_TABLE_MARGIN:-0}))
  (( width >= 20 )) || width=20
  printf '%s\n' "${width}"
}

cntools_table_heading() {
  local text="$1" role="${2:-accent}" width="" chunk="" styled=""
  cntools_text_sanitize_into text "${text}" || return 1
  width="$(cntools_table_content_width)" || return 1
  while [[ -n "${text}" ]]; do
    cntools_text_chunk "${text}" "${width}" chunk text Y || return 1
    cntools_text_style_into styled "${role}" "${chunk}" || return 1
    printf '%s\n' "${styled}"
  done
}

# The widest word of TEXT, in columns: where a cell has to cut a word in half.
cntools_table_longest_word_into() {
  local _cntools_tlword_name="$1" _cntools_tlword_text="$2" _cntools_tlword_word='' _cntools_tlword_size=0 _cntools_tlword_longest=0
  local -a _cntools_tlword_words=()
  local -n _cntools_tlword_ref="${_cntools_tlword_name}"
  IFS=' ' read -r -a _cntools_tlword_words <<< "${_cntools_tlword_text}"
  for _cntools_tlword_word in "${_cntools_tlword_words[@]}"; do
    cntools_text_width_into _cntools_tlword_size "${_cntools_tlword_word}" || return 1
    (( _cntools_tlword_size <= _cntools_tlword_longest )) || _cntools_tlword_longest="${_cntools_tlword_size}"
  done
  _cntools_tlword_ref="${_cntools_tlword_longest}"
}

# The label column width for a table that does not fit AVAILABLE columns: the
# one that gives the fewest lines, each row taking as many lines as its longer
# cell. On a tie, the one that cuts fewer words in half (an address or ID is
# one word; text wraps between words), then the wider label column, so labels,
# which are fixed text, stay on one line and long values wrap.
cntools_table_label_width_into() {
  local _cntools_tlw_name="$1" _cntools_tlw_available="$2" _cntools_tlw_labels_name="$3" _cntools_tlw_values_name="$4"
  local _cntools_tlw_label_words_name="$5" _cntools_tlw_value_words_name="$6"
  local _cntools_tlw_longest=0 _cntools_tlw_candidate=0 _cntools_tlw_room=0 _cntools_tlw_lines=0 _cntools_tlw_cuts=0
  local _cntools_tlw_best=0 _cntools_tlw_best_lines=-1 _cntools_tlw_best_cuts=0 _cntools_tlw_index=0 _cntools_tlw_label=0 _cntools_tlw_value=0
  local -n _cntools_tlw_ref="${_cntools_tlw_name}" _cntools_tlw_labels="${_cntools_tlw_labels_name}" _cntools_tlw_values="${_cntools_tlw_values_name}"
  local -n _cntools_tlw_label_words="${_cntools_tlw_label_words_name}" _cntools_tlw_value_words="${_cntools_tlw_value_words_name}"
  for _cntools_tlw_label in "${_cntools_tlw_labels[@]}"; do
    (( _cntools_tlw_label <= _cntools_tlw_longest )) || _cntools_tlw_longest="${_cntools_tlw_label}"
  done
  for (( _cntools_tlw_candidate = _cntools_tlw_longest; _cntools_tlw_candidate >= 4; _cntools_tlw_candidate-- )); do
    _cntools_tlw_room=$((_cntools_tlw_available - _cntools_tlw_candidate))
    (( _cntools_tlw_room >= 8 )) || continue
    _cntools_tlw_lines=0 _cntools_tlw_cuts=0
    for (( _cntools_tlw_index = 0; _cntools_tlw_index < ${#_cntools_tlw_labels[@]}; _cntools_tlw_index++ )); do
      _cntools_tlw_label=$(( (_cntools_tlw_labels[_cntools_tlw_index] + _cntools_tlw_candidate - 1) / _cntools_tlw_candidate ))
      _cntools_tlw_value=$(( (_cntools_tlw_values[_cntools_tlw_index] + _cntools_tlw_room - 1) / _cntools_tlw_room ))
      (( _cntools_tlw_value <= _cntools_tlw_label )) || _cntools_tlw_label="${_cntools_tlw_value}"
      _cntools_tlw_lines=$((_cntools_tlw_lines + _cntools_tlw_label))
      (( _cntools_tlw_label_words[_cntools_tlw_index] <= _cntools_tlw_candidate )) || _cntools_tlw_cuts=$((_cntools_tlw_cuts + 1))
      (( _cntools_tlw_value_words[_cntools_tlw_index] <= _cntools_tlw_room )) || _cntools_tlw_cuts=$((_cntools_tlw_cuts + 1))
    done
    if (( _cntools_tlw_best_lines < 0 || _cntools_tlw_lines < _cntools_tlw_best_lines ||
          ( _cntools_tlw_lines == _cntools_tlw_best_lines && _cntools_tlw_cuts < _cntools_tlw_best_cuts ) )); then
      _cntools_tlw_best="${_cntools_tlw_candidate}"; _cntools_tlw_best_lines="${_cntools_tlw_lines}"; _cntools_tlw_best_cuts="${_cntools_tlw_cuts}"
    fi
  done
  (( _cntools_tlw_best_lines >= 0 )) || return 1
  _cntools_tlw_ref="${_cntools_tlw_best}"
}

cntools_table_render() {
  local title="$1" label="" value="" role="" width=0 size=0 index=0
  local label_width=1 value_width=8 available=0
  local -a labels=() values=() roles=() label_sizes=() value_sizes=() label_words=() value_words=()
  # Dynamically scoped width consumed by the shared wrapped-pair helper.
  local CNTOOLS_TABLE_RENDER_WIDTH=""
  width="$(cntools_table_content_width)" || return 1
  while IFS=$'\037' read -r label value role; do
    # Existing producers may emit their old TSV header. It is not a data row.
    [[ -n "${role}" ]] || continue
    labels+=("${label}"); values+=("${value}"); roles+=("${role}")
    cntools_text_width_into size "${label}" || return 1
    label_sizes+=("${size}")
    (( size <= label_width )) || label_width="${size}"
    cntools_text_width_into size "${value:-—}" || return 1
    value_sizes+=("${size}")
    (( size <= value_width )) || value_width="${size}"
    cntools_table_longest_word_into size "${label}" || return 1
    label_words+=("${size}")
    cntools_table_longest_word_into size "${value:-—}" || return 1
    value_words+=("${size}")
  done
  (( ${#labels[@]} > 0 )) || return 0
  available=$((width - 7)) # Two cell paddings and three table borders.
  if (( label_width + value_width > available )); then
    # The table takes the whole width; only then do cells wrap.
    if ! cntools_table_label_width_into label_width "${available}" label_sizes value_sizes label_words value_words; then
      (( label_width <= available / 3 )) || label_width=$((available / 3))
    fi
    value_width=$((available - label_width))
  fi
  # shellcheck disable=SC2034
  CNTOOLS_TABLE_RENDER_WIDTH=$((label_width + value_width + 7))
  cntools_table_heading "${title}" "${CNTOOLS_TABLE_TITLE_ROLE:-accent}" || return 1
  {
    # Blank headers cannot wrap when a content-sized column is very narrow.
    cntools_table_row '' ''
    for ((index=0; index<${#labels[@]}; index++)); do
      cntools_table_wrapped_pair "${labels[index]}" "${values[index]}" "${label_width}" "${roles[index]}" || return 1
    done
  } | cntools_ui_table --separator $'\t' --widths "${label_width},${value_width}"
}
