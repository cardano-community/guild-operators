#!/usr/bin/env bash
# Static check for jq bindings whose meaning depends on the jq version.
#
# jq 1.7 and earlier read `A and B as $x | C` as `A and (B as $x | C)`. From jq
# 1.8 on, a binding takes the whole operator expression before it, so the same
# text means `(A and B) as $x | C`. That broke CNTools transaction packages
# (#1950). It applies to every binary operator (and, or, //, + - * / %,
# comparisons, assignments) and to unary minus; only `,` and `|` still end the
# bound expression. Put such a binding in its own parentheses:
# `A and ((B) as $x | C)`.
#
# For each `as $name`, `as [` and `as {` in the scripts, outside comment lines,
# this steps back over the bound term (fields, calls, brackets, variables,
# literals) and fails when an operator comes before it.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
command -v python3 >/dev/null 2>&1 || { printf 'SKIP: python3 is required for the jq binding scan\n'; exit 0; }

mapfile -t files < <(
  cd "${REPO_ROOT}" &&
    git ls-files -- scripts files 2>/dev/null |
    grep -E '(\.(sh|library|adapter|jq)|/env|/activate)$' |
    grep -v -E '^(scripts/grest-helper-scripts|files/grest)/' || true
)
if (( ${#files[@]} == 0 )); then
  mapfile -t files < <(
    cd "${REPO_ROOT}" &&
      find scripts files -type f \( -name '*.sh' -o -name '*.library' -o -name '*.adapter' \
        -o -name '*.jq' -o -name env -o -name activate \) \
        -not -path 'scripts/grest-helper-scripts/*' -not -path 'files/grest/*' | sort
  )
fi

hits="$(cd "${REPO_ROOT}" && python3 -I - "${files[@]}" <<'PY'
import re
import sys

OPENERS = {')': '(', ']': '[', '}': '{'}
OPERATOR_WORDS = ('and', 'or')
SYMBOL_OPERATORS = ('//=', '|=', '+=', '-=', '*=', '/=', '%=', '==', '!=', '<=', '>=',
                    '//', '+', '-', '*', '/', '%', '<', '>', '=')
# A binding right after one of these starts a new expression, which is safe.
SAFE_WORDS = ('then', 'else', 'elif', 'if', 'reduce', 'foreach', 'def', 'label',
              'try', 'catch', 'end')
# Variables are written \$x inside double-quoted shell strings.
BINDING = re.compile(r'(?<![A-Za-z0-9_])as\s*(\\?\$[A-Za-z_]|\[|\{)')


def skip_space_back(text, i):
    while i >= 0 and (text[i].isspace() or
                      (text[i] == '\\' and i + 1 < len(text) and text[i + 1] == '\n')):
        i -= 1
    return i


def term_start(text, i):
    """i is the last character of the bound term; return its first."""
    while i >= 0:
        c = text[i]
        if c in OPENERS:
            depth = 0
            while i >= 0:
                if text[i] in OPENERS:
                    depth += 1
                elif text[i] in OPENERS.values():
                    depth -= 1
                    if depth == 0:
                        break
                i -= 1
            i -= 1
            continue
        if c == '"':
            i -= 1
            while i > 0 and not (text[i] == '"' and text[i - 1] != '\\'):
                i -= 1
            i -= 1
            continue
        if c.isalnum() or c in '_.$?@\\':
            i -= 1
            continue
        break
    return i + 1


def token_before(text, i):
    i = skip_space_back(text, i)
    if i < 0:
        return ''
    for operator in SYMBOL_OPERATORS:
        if text[max(0, i - len(operator) + 1):i + 1] == operator:
            return operator
    word = re.search(r'([A-Za-z_][A-Za-z0-9_]*)$', text[:i + 1])
    return word.group(1) if word else text[i]


for path in sys.argv[1:]:
    text = open(path, encoding='utf-8', errors='replace').read()
    for match in BINDING.finditer(text):
        line_start = text.rfind('\n', 0, match.start()) + 1
        if text[line_start:match.start()].lstrip().startswith('#'):
            continue  # a comment line, in shell or in jq
        end = skip_space_back(text, match.start() - 1)
        if end < 0:
            continue
        start = term_start(text, end)
        token = token_before(text, start - 1)
        if token in SAFE_WORDS:
            continue
        if token in OPERATOR_WORDS or token in SYMBOL_OPERATORS:
            line = text.count('\n', 0, match.start()) + 1
            excerpt = ' '.join(text[max(0, start - 50):match.end() + 15].split())
            print(f"{path}:{line}: '{token}' before a binding: ...{excerpt}...")
PY
)"

if [[ -n "${hits}" ]]; then
  printf '%s\n' "${hits}" >&2
  printf 'FAIL: these jq bindings mean something else from jq 1.8 on; put each in its own parentheses\n' >&2
  exit 1
fi
printf 'jq binding precedence scan passed (%s files)\n' "${#files[@]}"
