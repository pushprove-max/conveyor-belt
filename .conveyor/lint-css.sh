#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Usage: bash .conveyor/lint-css.sh <file>...
exec python3 - "$@" <<'PY'
import re
import sys
from pathlib import Path

literal = re.compile(r'''/\*.*?\*/|'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"''', re.S)
transition = re.compile(r'(?:^|[;{}])\s*(transition)\s*:([^;{}]*)', re.I)
costly = re.compile(r'(?<![\w-])(all|background|border-color|box-shadow|width|height|color)(?![\w-])', re.I)


def check(path):
    css = Path(path).read_text(encoding="utf-8")
    allowed = set()

    def mask(match):
        text = match.group()
        if re.fullmatch(r'/\*[ \t]*lint-css:[ \t]*\S.*\*/', text):
            allowed.add(css.count('\n', 0, match.start()) + 1)
        return re.sub(r'[^\n]', ' ', text)

    # Keep line numbers while ignoring comments and quoted content.
    code = literal.sub(mask, css)
    found = False
    for decl in transition.finditer(code):
        prop = costly.search(decl[2])
        if not prop:
            continue
        line = code.count('\n', 0, decl.start(1)) + 1
        if line in allowed or line - 1 in allowed:
            continue
        print(f"{path}:{line}: non-composited-transition: {prop[0]} triggers layout or paint. Use transform or opacity.")
        found = True
    return found


bad = False
for path in sys.argv[1:]:
    try:
        bad |= check(path)
    except (OSError, UnicodeError) as error:
        print(f"lint-css: {path}: {error}", file=sys.stderr)
        sys.exit(2)
sys.exit(int(bad))
PY
