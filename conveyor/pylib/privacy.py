# SPDX-License-Identifier: Apache-2.0
"""Privacy scanner and term masker (conveyor/privacy/check.sh).

Orchestrates argument validation, terms reading, and output formatting in stdlib-only Python while
retaining jq masking and GNU grep/sed binary-safe scanning verbatim. Default output never prints
matched secret text; --json includes each hit's matched text for callers that show it to the author.
"""
from __future__ import annotations

import contextlib
import json
import os
import re
import subprocess
import sys
import tempfile

USAGE = "usage: check.sh [--terms <file>] [--json] [<file>...] | check.sh --terms <file> --mask <key>..."
MEDIA_RE = re.compile(r"\.(gif|mp4|png|jpe?g|webm|webp)$", re.IGNORECASE)

# name, extended regular expression, matched with grep -E. An email is a hit unless it is the login of a web address
# (<scheme>://<user>[:<pass>]@<host>, with only RFC 3986 userinfo characters minus ' ( ) , ; between :// and @; a
# login that holds another @ in the authority or literal %40 stays a hit), or holds "noreply", or is at a domain reserved
# for examples (example.com, example.org, example.net or a subdomain of one, RFC 2606), or is a git SSH address, not a
# person's: git@ after ssh://, git@<host> before a colon, or git@<host> alone where the host is github.com or
# gitlab.com (any other user at those hosts is still a hit), or is support@github.com (any case), the fixed address
# GitHub's bots write in a Signed-off-by line, or is a systemd instance unit name (<name>@<instance>.service, also
# .slice, .socket, .scope, .target, .mount, .timer or .path), not an address. A home path is a hit unless its user is
# dev, the neutral user of the demo's container (docs/demo/record-terminal.sh). A folder after /home/ or /Users/ that
# starts with a dot (/home/.claude) is no user's home, as no user name starts with a dot. A /home/ or /Users/ right
# after a shell variable, a closing } or ) or another path part ($C/home/hf, ${T}/Users/a, tmp/home/x) is a folder
# under that path, not an absolute home path; at the start of a path, after a space, a quote, = or : it is still a hit.
# An sk- key starts a word: sk- right after a letter or digit is part of another word, as in a SWE-bench task ID
# (task-django__django-15347), not a key.
EMAIL_RX = r"[A-Za-z0-9._%+-]*[A-Za-z0-9][A-Za-z0-9._%+-]*@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"
# Allow only RFC 3986 userinfo characters (minus common prose/code separators ' ( ) , ;) so a URL login cannot cross
# |, \, ^, quotes, brackets, whitespace or non-ASCII separators into a following email.
_EMAIL_URL_USERINFO = r"[A-Za-z0-9._~:%!$&*+=-]*"
_EMAIL_URL_PRE = rf"[A-Za-z][A-Za-z0-9+.-]*://{_EMAIL_URL_USERINFO}"
_EMAIL_URL_TAIL = r"""([^]/?#[:space:]"'`,;()<>{}[]*@|:)?"""
_EMAIL_URL_RE = re.compile(rf"^[A-Za-z][A-Za-z0-9+.-]*://({_EMAIL_URL_USERINFO})@".encode("ascii"))
_EMAIL_EXAMPLE_RE = re.compile(rb"@([a-z0-9-]+\.)*example\.(com|org|net):?$", re.IGNORECASE)
_EMAIL_GIT_SSH_RE = re.compile(rb"^(git@[^:]+:$|git@(github\.com|gitlab\.com)$)")
_EMAIL_SUPPORT_RE = re.compile(rb"^support@github\.com:?$", re.IGNORECASE)
_EMAIL_UNIT_RE = re.compile(rb"^[^@]+@[^@]*\.(service|slice|socket|scope|target|mount|timer|path):?$")
HOME_RX = r"/(Users|home)/[^./[:space:]][^/[:space:]]*"
TOKEN_RX = (r"(gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}"
            r"|(^|[^A-Za-z0-9])sk-[A-Za-z0-9_-]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY-----)")
PATTERNS = (
    ("email", EMAIL_RX),
    ("home path", HOME_RX),
    ("token", TOKEN_RX),
)
HOME_SED = ":a\ns#([A-Za-z0-9_.~$})*-])/(Users|home)/#\\1/\\2_/#g\nta"
_NESTED_HOME_PREV_RE = re.compile(rb"[A-Za-z0-9_.~$})*-]")
_RENAMED_HOME_RE = re.compile(rb"/(Users|home)/(Users|home)_$")
# Each term as "<grep options>\t<term>", split at its first tab, so a tab or a space in the term is kept. A whole word
# as grep -w finds it: no word character just before or after it; an empty term (`case:` alone) masks nothing.
MASK_BUILD_JQ = (
    r'split("\n") | map(select(. != "") | capture("^(?<o>[^\t]*)\t(?<t>.*)$") | select(.t != "") '
    r'| {r: (.t | gsub("(?<c>[\\[\\]\\\\.^$|?*+(){}])"; "\\\(.c)")), '
    r'f: (if .o | contains("i") then "gi" else "g" end)})'
)
MASK_APPLY_JQ = (
    r'def m: reduce $t[0][] as $x (.; gsub("(?<!\\w)" + $x.r + "(?!\\w)"; "[private]"; $x.f)); '
    r'reduce $ARGS.positional[] as $k (.; if has($k) then .[$k] |= walk(if type == "string" then m else . end) else . end)'
)


class PrivacyError(RuntimeError):
    """A read or scanner failure that must exit 2 without printing matched content."""


def _usage():
    sys.stderr.write(f"{USAGE}\n")
    return 2


def parse_args(argv):
    """Parse check.sh CLI arguments. Returns (terms, mask, as_json, rest) or None on usage error."""
    args = list(argv)
    terms = ""
    mask = False
    as_json = False
    while args:
        if args[0] == "--terms":
            if len(args) < 2 or terms:
                return None
            terms = args[1]
            args = args[2:]
        elif args[0] == "--json":
            if as_json:
                return None
            as_json = True
            args = args[1:]
        else:
            break
    if args and args[0] == "--mask":
        if as_json or not terms or len(args) < 2:
            return None
        mask = True
        args = args[1:]
        if "--json" in args:
            return None
    return terms, mask, as_json, args


def read_terms(path):
    """Read private terms once, whole, preserving 1-based line numbering and the case: prefix.

    The terms file holds one private term per line (blank lines and lines starting with # are skipped). A term matches
    as a whole word, case-insensitively; a line starting with `case:` holds a term matched case-sensitively, for a word
    that is also code (`case:Ann` matches Ann, not ann). A term's hit is named by its line in the terms file, never by
    the term.
    """
    if not path:
        return []
    # The terms are read once, whole: a file that passed the access check and then fails to read (it became a
    # directory, or a read error) is an error, not a check with no terms. Bug: a loop that read the file line by line
    # ended on the error as it does at the end of the file, and the check passed.
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        raise PrivacyError("privacy: the terms file cannot be read") from None
    body = data.rstrip(b"\n")
    if not body:
        return []
    out = []
    for n, line in enumerate(body.split(b"\n"), 1):
        if not line or line.startswith(b"#"):
            continue
        if line.startswith(b"case:"):
            out.append((n, "-anwF", line[5:]))
        else:
            out.append((n, "-anwiF", line))
    return out


def _grep_lines(raw):
    out = []
    for line in raw.split(b"\n"):
        if not line:
            continue
        head = line.split(b":", 1)[0]
        if head.isdigit():
            out.append(int(head))
    return out


def _stop_procs(procs):
    for _, p in procs:
        if p.poll() is None:
            p.kill()
            p.wait()


def _wait_pipeline(procs):
    stdout = procs[-1][1].communicate()[0]
    for tool, p in procs:
        rc = p.wait()
        if tool == "grep":
            if rc >= 2:
                raise PrivacyError(f"privacy: grep failed (exit {rc})")
        elif rc != 0:
            raise PrivacyError(f"privacy: {tool} failed (exit {rc})")
    return stdout


def _run_pipeline(stages, src_path=None):
    """Run a sequence of (cmd, env) stages piping stdout to stdin; raise PrivacyError on tool errors."""
    procs = []
    try:
        with contextlib.ExitStack() as stack:
            prev_out = stack.enter_context(open(src_path, "rb")) if src_path is not None else None
            for cmd, env in stages:
                p = subprocess.Popen(
                    cmd, stdin=prev_out, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env,
                )
                if prev_out is not None:
                    prev_out.close()
                prev_out = p.stdout
                procs.append((cmd[0], p))
        return _wait_pipeline(procs)
    except OSError as e:
        _stop_procs(procs)
        raise PrivacyError(f"privacy: scanner could not run: {e}") from None
    except PrivacyError:
        _stop_procs(procs)
        raise


def _keep_email_match(match):
    # A trailing @ means another @ follows in the same authority or token, so keep it as a hit before any exemption
    # (including noreply in an adjacent user or password) can hide a real address.
    if match.endswith(b"@"):
        return True
    url_m = _EMAIL_URL_RE.match(match)
    if url_m is not None:
        return b"%40" in url_m.group(1)
    if b"noreply" in match.lower():
        return False
    if _EMAIL_EXAMPLE_RE.search(match):
        return False
    if _EMAIL_GIT_SSH_RE.match(match):
        return False
    if _EMAIL_SUPPORT_RE.match(match):
        return False
    return not _EMAIL_UNIT_RE.match(match)


def _email_pattern(rx):
    # Take any <scheme>://<userinfo> prefix and trailing : or ...@ with each match so URL logins and git SSH
    # addresses can be told apart from real email addresses without scanning the rest of the line.
    return f"({_EMAIL_URL_PRE})?{rx}{_EMAIL_URL_TAIL}"


def _home_pipeline(rx, src):
    # A nested home or Users folder is renamed (home_) first, so the pattern needs no character before the slash:
    # a match that took that character would take it from the next path too (the : between the exempt dev home and
    # another user's home in one PATH value).
    c_env = {**os.environ, "LC_ALL": "C"}
    stages = [
        (["sed", "-E", HOME_SED], c_env),
        (["grep", "-anoE", "--", rx], None),
        (["grep", "-avE", r"^[0-9]+:/(Users|home)/dev\.*([^A-Za-z0-9._-].*)?$"], None),
    ]
    return _run_pipeline(stages, src_path=src)


# grep -a: a file holding a NUL or bytes that are not text is still searched line by line; without it grep reports
# only "binary file matches", and every hit in the file is missed.
def _scan_pattern(name, rx, src):
    # Each match alone (grep -o, as <line>:<match>), so an exception passes over that match, never its whole line.
    if name == "email":
        raw = _run_pipeline([(["grep", "-anoE", "--", _email_pattern(rx), src], None)])
        found = set()
        for line in raw.split(b"\n"):
            head, sep, match = line.partition(b":")
            if sep and head.isdigit() and _keep_email_match(match):
                found.add(int(head))
        return [f"{n}: {name}" for n in sorted(found)]
    elif name == "home path":
        raw = _home_pipeline(rx, src)
    else:
        raw = _run_pipeline([(["grep", "-anE", "--", rx, src], None)])
    return [f"{n}: {name}" for n in sorted(set(_grep_lines(raw)))]


def _split_file_lines(raw_bytes):
    raw_lines = raw_bytes.split(b"\n")
    starts = []
    off = 0
    for rl in raw_lines:
        starts.append(off)
        off += len(rl) + 1
    return raw_lines, starts


def _parse_grep_ob(raw):
    out = []
    for line in raw.split(b"\n"):
        if not line:
            continue
        parts = line.split(b":", 2)
        if len(parts) == 3 and parts[0].isdigit() and parts[1].isdigit():
            out.append((int(parts[0]), int(parts[1]), parts[2]))
    return out


def _utf16_len(s):
    return len(s.encode("utf-16-le")) // 2


def _span_to_utf16(raw_line, start_b, end_b):
    prefix = raw_line[:start_b].decode("utf-8", errors="replace")
    matched = raw_line[start_b:end_b].decode("utf-8", errors="replace")
    start = _utf16_len(prefix)
    return start, start + _utf16_len(matched), matched


def _find_home_match(rl, match, pos):
    # HOME_SED inserts "_" only before "/" after a nested home or Users folder, so a match ending in
    # "/(Users|home)/(Users|home)_" can come from either literal text or ".../(Users|home)/" in the source line.
    renamed = match[:-1] + b"/" if _RENAMED_HOME_RE.match(match) else None
    while True:
        i_lit = rl.find(match, pos)
        i_ren = rl.find(renamed, pos) if renamed is not None else -1
        if i_lit == -1 and i_ren == -1:
            return None
        if i_ren != -1 and (i_lit == -1 or i_ren < i_lit):
            idx, end = i_ren, i_ren + len(match) - 1
        else:
            idx, end = i_lit, i_lit + len(match)
        if idx > 0 and _NESTED_HOME_PREV_RE.match(rl[idx - 1:idx]):
            pos = idx + 1
            continue
        return idx, end


def _scan_home_json(shown, rx, src, raw_lines):
    raw = _home_pipeline(rx, src)
    hits = []
    cursors = {}
    for line in raw.split(b"\n"):
        head, sep, match = line.partition(b":")
        if not (sep and head.isdigit() and match):
            continue
        n = int(head)
        if n < 1 or n > len(raw_lines):
            continue
        rl = raw_lines[n - 1]
        found = _find_home_match(rl, match, cursors.get(n, 0))
        if found is None:
            raise PrivacyError("privacy: could not locate matched home path")
        idx, end_b = found
        cursors[n] = end_b
        start, end, text = _span_to_utf16(rl, idx, end_b)
        hits.append({"field": shown, "line": n, "start": start, "end": end, "text": text, "kind": "home path"})
    return hits


def _scan_pattern_json(name, rx, src, shown, raw_lines, starts):
    if name == "home path":
        return _scan_home_json(shown, rx, src, raw_lines)
    pat = _email_pattern(rx) if name == "email" else rx
    raw = _run_pipeline([(["grep", "-anobE", "--", pat, src], None)])
    hits = []
    for n, b_off, match in _parse_grep_ob(raw):
        if n < 1 or n > len(raw_lines):
            continue
        if name == "email" and not _keep_email_match(match):
            continue
        rel_start = b_off - starts[n - 1]
        rel_end = rel_start + len(match)
        if name == "email" and match.endswith(b":") and not match.endswith(b"@"):
            rel_end -= 1
        elif name == "token" and len(match) >= 4 and match[1:4] == b"sk-" and not match[:1].isalnum():
            rel_start += 1
        if rel_start < 0 or rel_end <= rel_start or rel_end > len(raw_lines[n - 1]):
            continue
        start, end, text = _span_to_utf16(raw_lines[n - 1], rel_start, rel_end)
        hits.append({"field": shown, "line": n, "start": start, "end": end, "text": text, "kind": name})
    return hits


def _scan_terms_json(src, shown, terms, raw_lines, starts):
    hits = []
    for _, opts, term in terms:
        if b"\0" in term:
            raise PrivacyError("privacy: the terms file cannot be read")
        raw = _run_pipeline([(["grep", opts.replace("-anw", "-anobw", 1), "--", term, src], None)])
        for n, b_off, match in _parse_grep_ob(raw):
            if n < 1 or n > len(raw_lines):
                continue
            rel_start = b_off - starts[n - 1]
            rel_end = rel_start + len(match)
            if rel_start < 0 or rel_end <= rel_start or rel_end > len(raw_lines[n - 1]):
                continue
            start, end, text = _span_to_utf16(raw_lines[n - 1], rel_start, rel_end)
            hits.append({"field": shown, "line": n, "start": start, "end": end, "text": text, "kind": "private term"})
    return hits


def _scan_file_json(src, shown, terms, media):
    with open(src, "rb") as fh:
        raw_lines, starts = _split_file_lines(fh.read())
    hits = []
    for name, rx in PATTERNS:
        if name == "email" and media:
            continue
        hits.extend(_scan_pattern_json(name, rx, src, shown, raw_lines, starts))
    if terms and not media:
        hits.extend(_scan_terms_json(src, shown, terms, raw_lines, starts))
    seen = set()
    unique = []
    for h in sorted(hits, key=lambda x: (x["line"], x["start"], x["end"], x["kind"], x["text"])):
        key = (h["field"], h["line"], h["start"], h["end"], h["text"], h["kind"])
        if key not in seen:
            seen.add(key)
            unique.append(h)
    return unique


def scan_file(src, shown, terms, *, as_json=False):
    """Scan src (shown as shown in output) for built-in patterns and private terms."""
    # Compressed bytes can read as emails or private terms. OCR checks the rendered media where it is made (docs/demo/make.sh).
    media = bool(MEDIA_RE.search(shown))
    if as_json:
        return _scan_file_json(src, shown, terms, media)
    hits = []
    for name, rx in PATTERNS:
        if name == "email" and media:
            continue
        for entry in _scan_pattern(name, rx, src):
            hits.append(f"{shown}:{entry}")
    if terms and not media:
        for line_no, opts, term in terms:
            if b"\0" in term:
                raise PrivacyError("privacy: the terms file cannot be read")
            raw = _run_pipeline([(["grep", opts, "--", term, src], None)])
            for n in _grep_lines(raw):
                hits.append(f"{shown}:{n}: private term (terms file line {line_no})")
    return hits


def run_mask(terms, keys):
    """Mask private terms in JSON objects on stdin under the named keys (at any depth) using jq.

    With --mask, each JSON object on standard input is printed (one a line) with each match of a term, as the check
    matches it, in each string under the keys named (at any depth) made [private]: termmask() (lib/records.sh) masks
    so first, then masks what the check itself still flags. The other patterns are not masked. Exit 2 when the terms
    file or the input cannot be read.
    """
    rows = b"".join(opts.encode("ascii") + b"\t" + term + b"\n" for _, opts, term in terms)
    try:
        built = subprocess.run(["jq", "-csR", MASK_BUILD_JQ], input=rows, capture_output=True, check=False)
    except OSError as e:
        sys.stderr.write(f"privacy: {e}\n")
        return 2
    if built.returncode != 0:
        if built.stderr:
            sys.stderr.buffer.write(built.stderr)
        return 2
    try:
        with tempfile.TemporaryDirectory() as d:
            rules_path = os.path.join(d, "rules.json")
            with open(rules_path, "wb") as f:
                f.write(built.stdout)
            proc = subprocess.run(
                ["jq", "-c", "--slurpfile", "t", rules_path, MASK_APPLY_JQ, "--args", *keys],
                input=sys.stdin.buffer.read(),
                capture_output=True,
                check=False,
            )
    except OSError as e:
        sys.stderr.write(f"privacy: {e}\n")
        return 2
    if proc.stdout:
        sys.stdout.buffer.write(proc.stdout)
    if proc.stderr:
        sys.stderr.buffer.write(proc.stderr)
    return 0 if proc.returncode == 0 else 2


def _scan_inputs(files, terms, as_json=False):
    hit = 0
    json_hits = []
    try:
        with tempfile.TemporaryDirectory() as d:
            stdin_tmp = os.path.join(d, "stdin")
            for f in files:
                if f == "-":
                    data = sys.stdin.buffer.read()
                    with open(stdin_tmp, "wb") as fh:
                        fh.write(data)
                    src = stdin_tmp
                elif not os.access(f, os.R_OK) or os.path.isdir(f):
                    sys.stderr.write(f"privacy: {f} cannot be read\n")
                    return 2
                else:
                    src = f
                out = scan_file(src, f, terms, as_json=as_json)
                if out:
                    if as_json:
                        json_hits.extend(out)
                    else:
                        sys.stdout.write("\n".join(out) + "\n")
                    hit = 1
    except OSError as e:
        sys.stderr.write(f"privacy: {e}\n")
        return 2
    if as_json:
        sys.stdout.write(json.dumps(json_hits, separators=(",", ":")) + "\n")
    return hit


def _main(argv=None):
    parsed = parse_args(sys.argv[1:] if argv is None else argv)
    if parsed is None:
        return _usage()
    terms_path, mask, as_json, files = parsed
    terms = read_terms(terms_path)
    if mask:
        return run_mask(terms, files)
    if not files:
        if sys.stdin.isatty():
            sys.stderr.write("privacy: no files given and stdin is a terminal; pass file paths, or pipe stdin (or pass -)\n")
            return _usage()
        files = ["-"]
    return _scan_inputs(files, terms, as_json=as_json)


def main(argv=None):
    try:
        return _main(argv)
    except PrivacyError as e:
        sys.stderr.write(f"{e}\n")
        return 2
    except OSError as e:
        sys.stderr.write(f"privacy: {e}\n")
        return 2
    except Exception as e:  # noqa: BLE001 -- never let an unexpected error exit 1 (the "hit" code); exit 2 fails closed
        sys.stderr.write(f"privacy: unexpected error ({type(e).__name__})\n")
        return 2


if __name__ == "__main__":
    sys.exit(main())
