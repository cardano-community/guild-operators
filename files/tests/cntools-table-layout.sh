#!/usr/bin/env bash
# CNTools property tables: a table takes the terminal's width before any cell
# wraps, a label stays on one line unless that costs more lines than it saves,
# text wraps between words, and · … → count as one column, as Gum draws them.
# Gum itself is a stub that records the column widths and the rows.
set -o pipefail

if (( BASH_VERSINFO[0] < 5 )); then
  printf 'cntools table layout tests skipped: Bash 5+ required\n'
  exit 0
fi

# CNTools runs in a UTF-8 locale (core/startup.sh); widths are counted in one.
for locale_name in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do
  if [[ "$(LC_ALL="${locale_name}" locale charmap 2>/dev/null)" == UTF-8 ]]; then export LC_ALL="${locale_name}"; break; fi
done
[[ "$(locale charmap 2>/dev/null)" == UTF-8 ]] || { printf 'cntools table layout tests skipped: no UTF-8 locale\n'; exit 0; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
LIB="${REPO_ROOT}/scripts/common-helper-scripts/cntools/lib"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-cntools-table.XXXXXX")"
trap 'rm -rf "${TEST_ROOT}"' EXIT
failures=0
fail() { printf 'FAIL: %s\n' "$*" >&2; failures=$((failures + 1)); }
assert_eq() { [[ "$1" == "$2" ]] || fail "$3: expected '$2', got '$1'"; }

# shellcheck source=/dev/null
for library in presentation table; do
  . "${LIB}/${library}.sh" || { printf 'FAIL: cannot load %s\n' "${library}" >&2; exit 1; }
done
export NO_COLOR=1
TERMINAL_WIDTH=78
cntools_ui_content_width() { printf '%s\n' "${TERMINAL_WIDTH}"; }
# The table runs at the end of a pipeline, in a subshell: it leaves its
# column widths and rows in files, which render() reads back.
WIDTHS='' ROWS=()
cntools_ui_table() {
  local row=''
  while (( $# > 0 )); do [[ "$1" != --widths ]] || printf '%s' "$2" > "${TEST_ROOT}/widths"; shift; done
  IFS= read -r row || return 1 # the blank header
  cat > "${TEST_ROOT}/rows"
}
render() {
  rm -f "${TEST_ROOT}/widths" "${TEST_ROOT}/rows"
  cntools_table_render "$1" > /dev/null || fail "$1: the table was not rendered"
  WIDTHS="$(cat "${TEST_ROOT}/widths" 2>/dev/null)"
  mapfile -t ROWS < "${TEST_ROOT}/rows"
}
width_of() { local size=0; cntools_text_width_into size "$1"; printf '%s' "${size}"; }

# Columns as Gum counts them.
assert_eq "$(width_of 'Next issue counter · cold.counter')" 33 "a middle dot is one column"
assert_eq "$(width_of '…→—–•━')" 6 "ellipsis, arrow, dashes, bullet and box line are one column each"
assert_eq "$(width_of '日本')" 4 "East Asian wide characters are two columns"
assert_eq "$(width_of '🚀')" 2 "an emoji is two columns"
assert_eq "$(width_of $'é')" 1 "a combining mark takes no column"

# Wrapping: between words when that keeps half the line, identifiers where
# they reach the edge, and a character wider than the column still moves on.
chunk='' rest=''
cntools_text_chunk 'A different key is registered · epoch 571' 38 chunk rest Y
assert_eq "${chunk}|${rest}" 'A different key is registered · epoch|571' "text breaks between words"
cntools_text_chunk 'Time until expiry · clock' 22 chunk rest Y
assert_eq "${chunk}|${rest}" 'Time until expiry ·|clock' "a label breaks between words"
cntools_text_chunk 'stake1u85gglswhqvj9mexh7ttkr8t5nzqjaskzjpjckvgjvcyn3ge9vw6g · Rewards_Deleg' 57 chunk rest Y
assert_eq "${chunk}|${rest}" 'stake1u85gglswhqvj9mexh7ttkr8t5nzqjaskzjpjckvgjvcyn3ge9vw|6g · Rewards_Deleg' "an identifier is cut at the edge"
cntools_text_chunk 'ab cdefghijklmnop' 10 chunk rest Y
assert_eq "${chunk}|${rest}" 'ab cdefghi|jklmnop' "no break that would leave most of the line empty"
cntools_text_chunk 'Time until expiry · clock' 22 chunk rest
assert_eq "${chunk}|${rest}" 'Time until expiry · cl|ock' "without words the cut is exact"
cntools_text_chunk '日本' 1 chunk rest Y
assert_eq "${chunk}|${rest}" '日|本' "a wide character in a one-column cell"

# The rows of the operator's Pool Show, an 80-column terminal.
pool_rows() {
  cntools_table_pair 'Calidus key' Open value
  cntools_table_pair 'Calidus registration' 'A different key is registered · epoch 571' warning
  cntools_table_pair 'Registered Calidus ID' calidus158p8yxxksdnzh0al8qzjylur2csd9r8pueney4kjt4qac2s503atn identifier
  cntools_table_pair 'Time until expiry · clock' '91 days 11 hours' number
  cntools_table_pair 'Certificate counter · op.cert' 26 number
  cntools_table_pair 'Certificate counter · ledger' 25 muted
  cntools_table_pair 'Next issue counter · cold.counter' 27 number
  cntools_table_pair 'Data source' 'Local node' muted
}
# Every row as "label|value", continuation lines with an empty label.
rendered() { local row=''; for row in "${ROWS[@]}"; do printf '%s|%s\n' "${row%%$'\t'*}" "${row#*$'\t'}"; done; }
check_fits() { # every cell within its column
  local row='' label='' value='' label_width="${WIDTHS%,*}" value_width="${WIDTHS#*,}"
  for row in "${ROWS[@]}"; do
    label="${row%%$'\t'*}"; value="${row#*$'\t'}"
    (( $(width_of "${label}") <= label_width && $(width_of "${value}") <= value_width )) || fail "$1: '${row}' does not fit ${WIDTHS}"
  done
}
pool_rows > "${TEST_ROOT}/input"; render Pool < "${TEST_ROOT}/input"
assert_eq "${WIDTHS}" 33,38 "80 columns: the whole width, labels on one line"
check_fits "80 columns"
[[ "$(rendered)" == *$'Next issue counter · cold.counter|27\n'* ]] || fail "80 columns: the longest label is whole: $(rendered)"
[[ "$(rendered)" == *$'Calidus registration|A different key is registered · epoch\n|571\n'* ]] || fail "80 columns: a status breaks between words: $(rendered)"

TERMINAL_WIDTH=120
pool_rows > "${TEST_ROOT}/input"; render Pool < "${TEST_ROOT}/input"
assert_eq "${WIDTHS}" 33,61 "a wide terminal: every cell at its natural width"
assert_eq "${#ROWS[@]}" 8 "a wide terminal: one line per row"

# One label longer than the room an identifier needs. Either way one row takes
# two lines; the label wraps between words and the identifier stays whole,
# rather than the identifier losing its last character to the next line.
TERMINAL_WIDTH=100
pool_rows > "${TEST_ROOT}/input"; render Pool < "${TEST_ROOT}/input"
assert_eq "${WIDTHS}" 32,61 "fewer lines: the identifier whole, one label on two"
check_fits "100 columns"
[[ "$(rendered)" == *$'Next issue counter ·|27\ncold.counter|\n'* ]] || fail "100 columns: the label breaks between words: $(rendered)"

# Long nested labels next to long values share the width.
TERMINAL_WIDTH=60
{
  cntools_table_pair 'Wallet files · /opt/cardano/cnode/priv/wallet/Rewards_Deleg/payment.addr' 'addr1v8xjk4l5s3yv9l7y6x2a0c3h5q8w2e4r6t8y0u2i4o6p8a0s2d4f6' identifier
  cntools_table_pair Name Rewards_Deleg identifier
} > "${TEST_ROOT}/input"; render Files < "${TEST_ROOT}/input"
check_fits "60 columns"
(( ${WIDTHS%,*} + ${WIDTHS#*,} == 53 )) || fail "60 columns: the table takes the whole width: ${WIDTHS}"

if (( failures > 0 )); then
  printf 'cntools table layout tests: %d failure(s)\n' "${failures}" >&2
  exit 1
fi
printf 'cntools table layout tests passed\n'
