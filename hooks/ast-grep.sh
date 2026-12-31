#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The plugin's SessionStart hook for ast-grep (hooks/hooks.json): in a project with a tracked file (git ls-files) in a
# language ast-grep parses, and with ast-grep installed (the plugin's bin/ast-grep runs), it prints one line, which
# Claude Code adds to the session's context: ast-grep is there, how to call it, and the project's languages by
# the names its -l takes. Otherwise it prints nothing. It runs from the plugin, so in any project, and never fails:
# its exit is 0 and it writes nothing to stderr.
# The extension-to-language table lives in conveyor/lib/ast-grep-langs.sh (shared with briefsglang()).
top=${CLAUDE_PROJECT_DIR:-.}
here=$(dirname "${BASH_SOURCE[0]}")
"$here/../bin/ast-grep" --version >/dev/null 2>&1 || exit 0
# shellcheck source=../conveyor/lib/ast-grep-langs.sh
. "$here/../conveyor/lib/ast-grep-langs.sh" 2>/dev/null || exit 0
langs=$(git -C "$top" ls-files -z 2>/dev/null | tr '\0' '\n' | awk -F/ -v pairs="$AST_GREP_EXT_LANGS" '
  BEGIN {
    n = split(pairs, m, " ")
    for (i = 1; i <= n; i++) { split(m[i], p, ":"); L[p[1]] = p[2] }
  }
  # The extension is what follows the last dot, with a character before that dot: a file named .env has none.
  match($NF, /[^.]\.[^.]+$/) { e = substr($NF, RSTART + 2); if (e in L) S[L[e]] = 1 }
  END { for (k in S) print k }' | sort | paste -sd, - | sed 's/,/, /g')
[ -n "$langs" ] || exit 0
echo "ast-grep is installed: a code search that matches syntax, not text. Call it as ast-grep run -p '<pattern>' -l <lang> [<path>...]. Languages in this project: $langs."
exit 0
