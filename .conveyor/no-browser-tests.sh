#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# No real-browser tests in this project, by the owner's order of 2026-11-14: the Board's
# browser layout tests ran a Chromium per case side by side, timed out Board cards on a busy machine and blocked them
# for hours. Exit 1, naming each line, when a tracked or new file under conveyor/, .claude/ or bin/ (outside conveyor/state)
# starts or names a browser for a test: playwright, puppeteer, a headless Chrome or Chromium, or CONVEYOR_BROWSER.
# Two exact paths are left out:
# - conveyor/commands/shots.sh (owner ruling of 2026-12-05), which holds `conveyor.sh shots`, the one browser step of
#   a card (one browser on the machine at a time, under a time limit).
# - conveyor/browser/launch.py (owner ruling of 2026-12-30), the sole file holding browser-discovery and launch
#   strings for the per-terminal browser manager.
# Allow the runner name in the header and assignment in conveyor/lib/filerun.sh and in the fixture assignment
# in conveyor/tests/universal.test.sh. The check still refuses any other file that names a browser.
# A test file is refused when it runs:
# - the shots command (`conveyor.sh shots`, `loop shots`, `"$X" shots`, with any quotes, or commands/shots.sh), in files
#   under conveyor/tests/, any __tests__/ folder, or named *.test.*, except exact path conveyor/tests/shotscmd.test.sh,
#   whose cases stub the browser;
# - the per-terminal browser manager (`cb-browser`, `browserd`, `browserd.py`, `launch.py`, `browser.launch`,
#   `browser.browserd`, with or without `conveyor.`, or `import`/`from ... import` of `browser`/`conveyor.browser`, with
#   any quotes), in those test files plus conveyor/pylib/tests/**/test_*.py, conveyor/pylib/foreman/tests/**/test_*.py,
#   and conveyor/unit/*.unit.sh, except exact path .claude/scripts/__tests__/dashboard-term-browser.test.py, the fake-CDP
#   test with mocked processes.
# The project's checks (.conveyor/checks.sh) run it.
set -u
cd "$(dirname "$0")/.." || exit 1
# Scan each eligible file once in inline python3 -IS (no external helper needed, so tests that copy this script work
# standalone): quote/backslash stripping and ANSI-C ($'...'/$"...") plus nested $(...) / backtick subcommand checks.
exec python3 -IS - <<'PY'
import os
import re
import subprocess
import sys

PREFIX = "no browser tests (the owner's order, 2026-11-14): "
# PAT_RE scans all eligible non-binary files; CMDPAT_RE and BCMDPAT_RE scan quote/backslash-stripped test lines
# (as bash runs `"shots"`, `sh'o'ts`, `\shots` and `cb'-'browser` without them) and ANSI-C/subcommand word splits.
PAT_RE = re.compile(
    r'playwright|puppeteer|chrome-headless|headless[-_ ]?(?:chrome|chromium|shell)|--headless|CONVEYOR_BROWSER|chromium\.launch',
    re.ASCII,
)
PAT_EXEMPT_RE = re.compile(
    r'^(?:conveyor/lib/filerun\.sh:[0-9]+:# +`npx --no playwright test <absolute path regex>`$'
    r'|(?:conveyor/lib/filerun\.sh:[0-9]+:    pw|conveyor/tests/universal\.test\.sh:[0-9]+:  local pw)=playwright$)',
    re.ASCII,
)
CMDPAT_RE = re.compile(
    r'(?:conveyor\.sh|(?:^|[^A-Za-z0-9_-])loop|\$\{?[A-Za-z_][A-Za-z0-9_]*\}?)\s+shots(?:[^A-Za-z0-9_-]|$)|commands/shots\.sh',
    re.ASCII,
)
BCMDPAT_RE = re.compile(
    r'(?:^|[^A-Za-z0-9_-])(?:(?:cb-browser|browserd(?:\.py)?|launch\.py|(?:conveyor\.)?browser\.(?:browserd|launch))(?:[^A-Za-z0-9_-]|$)|(?:from|import)\s+(?:conveyor\.)?browser(?:[^A-Za-z0-9_.-]|$|\.))',
    re.ASCII,
)
# Python unit modules match share_pyunit (.conveyor/test-share.sh) and shell unit tests match conveyor/unit/unit.sh.
TEST_RE = re.compile(r'^conveyor/tests/|(?:^|/)__tests__/|\.test\.')
BTEST_RE = re.compile(
    r'^conveyor/tests/|(?:^|/)__tests__/|\.test\.'
    r'|^conveyor/pylib/(?:tests|foreman/tests)/(?:[A-Za-z0-9_]+/)*test_[A-Za-z0-9_]+\.py$'
    r'|^conveyor/unit/[^/]+\.unit\.sh$'
)
QUOTE_BYTES = b"\"'\\"
_PAT_BYTES = (b"playwright", b"puppeteer", b"headless", b"CONVEYOR_BROWSER", b"chromium.launch")
_DQ_STOP_RE = re.compile(r'[\\"]')
_FD_AMP_RE = re.compile(r'^(?:[0-9]*|&)$')
_SUBCMD_RE = re.compile(r'(\$\(|`)(.*)', re.S)
_BQ_UNESC_RE = re.compile(r'\\([$`\\])')
_HEX_DIGITS = frozenset("0123456789abcdefABCDEF")
_OCT_DIGITS = frozenset("01234567")
_SIMPLE_ESC = {
    "a": "\a",
    "b": "\b",
    "e": "\x1b",
    "E": "\x1b",
    "f": "\f",
    "n": "\n",
    "r": "\r",
    "t": "\t",
    "v": "\v",
    "\\": "\\",
    "'": "'",
    '"': '"',
    "?": "?",
}


def _sw_ansi(text, start):
    parts = []
    j = start + 2
    n = len(text)
    while j < n:
        c = text[j]
        if c == "\\":
            parts.append(text[j:j + 2])
            j += 2
        elif c == "'":
            break
        else:
            parts.append(c)
            j += 1
    return "".join(parts), j


def _decode_ansi_c(raw):
    out = []
    i = 0
    n = len(raw)
    while i < n:
        c = raw[i]
        if c != "\\" or i + 1 >= n:
            out.append(c)
            i += 1
            continue
        nx = raw[i + 1]
        if nx in _SIMPLE_ESC:
            out.append(_SIMPLE_ESC[nx])
            i += 2
        elif nx in _OCT_DIGITS:
            j = i + 1
            end = min(j + 3, n)
            while j < end and raw[j] in _OCT_DIGITS:
                j += 1
            val = int(raw[i + 1:j], 8) & 0xFF
            if val == 0:
                break
            out.append(chr(val))
            i = j
        elif nx == "x":
            j = i + 2
            end = min(j + 2, n)
            while j < end and raw[j] in _HEX_DIGITS:
                j += 1
            if j == i + 2:
                out.append("\\x")
            else:
                val = int(raw[i + 2:j], 16)
                if val == 0:
                    break
                out.append(chr(val))
            i = j
        elif nx in "uU":
            maxd = 4 if nx == "u" else 8
            j = i + 2
            end = min(j + maxd, n)
            while j < end and raw[j] in _HEX_DIGITS:
                j += 1
            if j == i + 2:
                out.append("\\" + nx)
            else:
                val = int(raw[i + 2:j], 16)
                if val == 0:
                    break
                out.append(chr(val) if val <= 0x10FFFF else "\\" + raw[i + 1:j])
            i = j
        elif nx == "c" and i + 2 < n:
            cc = raw[i + 2]
            if cc == "\\" and i + 3 < n:
                cc = raw[i + 3]
                i += 4
            else:
                i += 3
            val = 0x7F if cc == "?" else ord(cc) & 0x1F
            if val == 0:
                break
            out.append(chr(val))
        else:
            out.append("\\" + nx)
            i += 2
    return "".join(out)


def seg_words(text):
    words = []
    w = []
    quote = ""
    have = False
    i = 0
    n = len(text)
    while i < n:
        if quote:
            if quote == "'":
                j = text.find("'", i)
                if j == -1:
                    w.append(text[i:])
                    break
                w.append(text[i:j])
                i = j
            else:
                m = _DQ_STOP_RE.search(text, i)
                if m is None:
                    w.append(text[i:])
                    break
                if m.start() > i:
                    w.append(text[i:m.start()])
                i = m.start()
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if ch == "\\" and quote != "'" and nxt == "\n":
            i += 2
            continue
        if ch == "\\" and quote != "'":
            have = True
            if quote == '"' and (not nxt or nxt not in '"\\$`'):
                w.append(ch)
                i += 1
            else:
                w.append(nxt)
                i += 2
            continue
        if quote:
            if ch == quote:
                quote = ""
            else:
                w.append(ch)
            i += 1
            continue
        if ch in "'\"":
            quote = ch
            have = True
            i += 1
        elif ch == "$":
            have = True
            if nxt == '"':
                i += 1
                continue
            if nxt != "'":
                w.append(ch)
                i += 1
                continue
            raw, end = _sw_ansi(text, i)
            w.append(_decode_ansi_c(raw))
            i = end + 1
        elif ch in " \t\n":
            if have:
                words.append("".join(w))
            w = []
            have = False
            i += 1
        elif ch == ">":
            if have:
                cur = "".join(w)
                if not _FD_AMP_RE.match(cur) and "<" not in cur and ">" not in cur:
                    words.append(cur)
                    w = []
            w.append(ch)
            have = True
            i += 1
        else:
            w.append(ch)
            have = True
            i += 1
    if have:
        words.append("".join(w))
    return words


def _has_pat_token(text):
    return (
        "playwright" in text
        or "puppeteer" in text
        or "headless" in text
        or "CONVEYOR_BROWSER" in text
        or "chromium.launch" in text
    )


# A `$'...'` or `$"..."` quote keeps its `$` after quote stripping, and `$'...'` can spell letters with escapes.
# A command substitution in double quotes (`"$(...)"`) stays one word on the first split, so re-split the raw text
# after each `$(` or backquote; after a backquote, unescape `\$`, `` \` `` and `\\` as bash does before running it.
def line_matches_ansi(line, want_cmd, want_bcmd):
    hit_cmd = False
    hit_bcmd = False
    text = line
    while text:
        joined = " " + " ".join(seg_words(text))
        if want_cmd and not hit_cmd and CMDPAT_RE.search(joined):
            hit_cmd = True
        if want_bcmd and not hit_bcmd and BCMDPAT_RE.search(joined):
            hit_bcmd = True
        if (not want_cmd or hit_cmd) and (not want_bcmd or hit_bcmd):
            break
        m = _SUBCMD_RE.search(text)
        if m is None:
            break
        delim, rest = m.group(1), m.group(2)
        if delim == "`":
            rest = _BQ_UNESC_RE.sub(r"\1", rest)
        text = rest
    return hit_cmd, hit_bcmd


def main():
    sys.stderr.reconfigure(errors="replace")
    proc = subprocess.run(
        ["git", "ls-files", "-z", "-co", "--exclude-standard", "conveyor", ".claude", "bin"],
        capture_output=True,
    )
    if proc.returncode != 0:
        sys.stderr.buffer.write(proc.stderr)
        return proc.returncode or 1

    pat_hits = []
    cmd_hits = []
    bcmd_hits = []
    cmd_ansi_hits = []
    bcmd_ansi_hits = []

    for raw_path in proc.stdout.split(b"\0"):
        if not raw_path:
            continue
        path = os.fsdecode(raw_path)
        if (
            path.startswith("conveyor/state/")
            or path.startswith(".conveyor/no-browser-tests")
            or path in ("conveyor/commands/shots.sh", "conveyor/browser/launch.py")
        ):
            continue
        if not os.path.isfile(path):
            continue
        is_test = bool(TEST_RE.search(path)) and path != "conveyor/tests/shotscmd.test.sh"
        is_btest = bool(BTEST_RE.search(path)) and path != ".claude/scripts/__tests__/dashboard-term-browser.test.py"
        try:
            with open(path, "rb") as fh:
                raw = fh.read()
        except FileNotFoundError:
            continue
        except OSError as exc:
            sys.stderr.write(f"{PREFIX}{path}: {exc}\n")
            return 1

        is_bin = b"\x00" in raw
        if is_bin and not (is_test or is_btest):
            continue
        check_pat = (not is_bin) and any(tok in raw for tok in _PAT_BYTES)
        check_cmd = False
        check_bcmd = False
        check_ansi = False
        if is_test or is_btest:
            qraw = raw.translate(None, QUOTE_BYTES)
            check_cmd = is_test and (b"shots" in qraw)
            check_bcmd = is_btest and (b"browser" in qraw or b"launch.py" in qraw)
            check_ansi = b"$'" in raw or b'$\"' in raw
        if not (check_pat or check_cmd or check_bcmd or check_ansi):
            continue
        text = raw.decode("utf-8", "replace")
        if check_pat and not PAT_RE.search(text):
            check_pat = False
        if not (check_pat or check_cmd or check_bcmd or check_ansi):
            continue
        lines = text.split("\n")
        if lines and lines[-1] == "":
            lines.pop()
        qlines = None
        if check_cmd or check_bcmd:
            qtext = qraw.decode("utf-8", "replace")
            qlines = qtext.split("\n")
            if qlines and qlines[-1] == "":
                qlines.pop()

        for idx, line in enumerate(lines):
            lineno = idx + 1
            if check_pat and _has_pat_token(line) and PAT_RE.search(line):
                entry = f"{path}:{lineno}:{line}"
                if not PAT_EXEMPT_RE.match(entry):
                    pat_hits.append(entry)
            if qlines is not None:
                qline = qlines[idx]
                if check_cmd and "shots" in qline and CMDPAT_RE.search(qline):
                    cmd_hits.append(f"{path}:{lineno}:{line}")
                if check_bcmd and ("browser" in qline or "launch.py" in qline) and BCMDPAT_RE.search(qline):
                    bcmd_hits.append(f"{path}:{lineno}:{line}")
            if check_ansi and ("$'" in line or '$"' in line):
                hit_cmd, hit_bcmd = line_matches_ansi(line, is_test, is_btest)
                if hit_cmd:
                    cmd_ansi_hits.append(f"{path}:{lineno}:{line}")
                if hit_bcmd:
                    bcmd_ansi_hits.append(f"{path}:{lineno}:{line}")

    hits = pat_hits + cmd_hits + bcmd_hits + cmd_ansi_hits + bcmd_ansi_hits
    if not hits:
        return 0
    for entry in hits:
        sys.stderr.write(f"{PREFIX}{entry}\n")
    return 1


sys.exit(main())
PY
