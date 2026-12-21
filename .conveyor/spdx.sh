#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# spdx.sh [<file>...]: each source file without the `SPDX-License-Identifier: Apache-2.0` line in its language's comment
# form, on the line after the shebang or the HTML doctype where there is one, one a line; of the files named (paths
# from the working folder), or with none, of every file git tracks here. The source files are the shell, Python,
# JavaScript, TypeScript, CSS and HTML files, the YAML under .github/ and any file with no extension that starts with a
# shebang; the vendored files (.claude/dashboard/vendor/ and conveyor/vendor/) keep their own license, and a named file of another kind is
# skipped. Exit 1 when a file is named, 2 when a named file is not there or the files cannot be read. The project's
# checks (.conveyor/checks.sh) run it on the files a change adds or changes.
set -uo pipefail
src=()
for f in "$@"; do [ -f "$f" ] || { echo "spdx.sh: no such file: $f" >&2; exit 2; }; done
[ $# -gt 0 ] || git rev-parse --git-dir > /dev/null 2>&1 || { echo "spdx.sh: $PWD is not a git repository" >&2; exit 2; }
# The loop's own status is its last file's kind test, so it says nothing of the read: bug, a list that ended with a
# file of another kind (a page) made the check exit 2 with no file named.
while IFS= read -r -d '' f; do
  case $f in
    .claude/dashboard/vendor/* | conveyor/vendor/*) ;;
    *.sh | *.py | *.js | *.mjs | *.cjs | *.ts | *.tsx | *.css | *.html | .github/*.yml | .github/*.yaml) src+=("$f") ;;
    *) [[ ${f##*/} != *.* ]] && [ "$(head -c 2 "$f")" = '#!' ] && src+=("$f") ;;
  esac
done < <(if [ $# -gt 0 ]; then printf '%s\0' "$@"; else git ls-files -z; fi)
[ ${#src[@]} -gt 0 ] || exit 0
# An empty file, or one of a shebang or doctype line alone, has no header line either: awk reads no line of the
# first, and the line after the shebang of the second is not there (s: the file has a line past them).
out=$(for f in "${src[@]}"; do [ -s "$f" ] || echo "$f"; done; awk '
  BEGIN { H = "SPDX-License-Identifier: Apache-2.0" }
  function want(f) {
    if (f ~ /\.(js|mjs|cjs|ts|tsx)$/) return "// " H
    if (f ~ /\.css$/) return "/* " H " */"
    if (f ~ /\.html$/) return "<!-- " H " -->"
    return "# " H
  }
  FNR == 1 { if (p != "" && !s) print p; p = FILENAME; s = 0 }
  FNR == 1 && (/^#!/ || (FILENAME ~ /\.html$/ && tolower($0) ~ /^<!doctype /)) { next }
  { s = 1; if ($0 != want(FILENAME)) print FILENAME; nextfile }
  END { if (p != "" && !s) print p }
' "${src[@]}") || exit 2
[ -z "$out" ] || { printf '%s\n' "$out"; exit 1; }
