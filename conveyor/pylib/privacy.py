# SPDX-License-Identifier: Apache-2.0
"""Privacy scanner and term masker (conveyor/privacy/check.sh).

Orchestrates argument validation, terms reading, and output formatting in stdlib-only Python while
retaining jq masking and GNU grep/sed binary-safe scanning verbatim. Default output never prints
matched secret text; --json includes each hit's matched text for callers that match or show hits without logging them.
"""
from __future__ import annotations

import contextlib
import json
import os
import re
import subprocess
import sys
import tempfile
import zlib

USAGE = "usage: check.sh [--terms <file>] [--json | --vendored | --vendored-emails] [<file>...] | check.sh --terms <file> --mask <key>..."
_MEDIA_PICTURES = r"gif|png|jpe?g|webp"
MEDIA_RE = re.compile(rf"\.({_MEDIA_PICTURES}|mp4|webm)$", re.IGNORECASE)

# name, extended regular expression, matched with grep -E. An email is a hit unless it is the login of a web address
# (<scheme>://<user>[:<pass>]@<host>, with only RFC 3986 userinfo characters minus ' ( ) , ; between :// and @; a
# login that holds another @ in the authority or literal %40 stays a hit), or holds "noreply", or is at a domain reserved
# for examples (example.com, example.org, example.net or a subdomain of one, RFC 2606), or is a git SSH address, not a
# person's: git@ after ssh://, git@<host> before a colon, or git@<host> alone where the host is github.com or
# gitlab.com (any other user at those hosts is still a hit), or is support@github.com (any case), the fixed address
# GitHub's bots write in a Signed-off-by line, or is a systemd instance unit name (<name>@<instance>.service, also
# .slice, .socket, .scope, .target, .mount, .timer or .path), or is a scaled picture name such as icon@2x.png.
# A home path is a hit unless its user is dev, the neutral user of the demo's container (docs/demo/record-terminal.sh).
# A folder that starts with a dot under /home/ or /Users/ (/home/.claude) is no user's home. A /home/ or /Users/ right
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
_EMAIL_PICTURE_RE = re.compile(
    rf"@[0-9]+x\.({_MEDIA_PICTURES}|svg|avif|bmp|ico|tiff?|heic|heif):?$".encode("ascii"), re.IGNORECASE
)
_EMAIL_UNIT_RE = re.compile(rb"^[^@]+@[^@]*\.(service|slice|socket|scope|target|mount|timer|path):?$")
HOME_RX = r"/(Users|home)/[^./[:space:]][^/[:space:]]*"
TOKEN_RX = (r"(gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}"
            r"|(^|[^A-Za-z0-9])sk-[A-Za-z0-9_-]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY-----)")
PATTERNS = (
    ("email", EMAIL_RX),
    ("home path", HOME_RX),
    ("token", TOKEN_RX),
)
PRIVACY_KINDS = frozenset(name for name, _ in PATTERNS) | frozenset({"private term"})
ACCEPTABLE_KINDS = PRIVACY_KINDS - frozenset({"token"})
ACCEPTED_FIELDS = frozenset({"title", "body"})
ACCEPTED_KEYS = frozenset({"field", "kind", "text"})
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


def parse_accepted_hits(raw):
    """Validate accepted privacy hits ({field, kind, text}) and deduplicate them; refuse token hits."""
    if not isinstance(raw, list):
        raise TypeError("accepted privacy hits must be a list")
    out = []
    seen = set()
    for item in raw:
        if not isinstance(item, dict) or set(item) != ACCEPTED_KEYS:
            raise ValueError("each accepted privacy hit must have field, kind and text")
        field, kind, text = item["field"], item["kind"], item["text"]
        if field not in ACCEPTED_FIELDS:
            raise ValueError("accepted privacy hit field must be title or body")
        if kind not in PRIVACY_KINDS:
            raise ValueError("unknown accepted privacy hit kind")
        if kind == "token":
            raise ValueError("token hits cannot be accepted")
        if not isinstance(text, str) or not text or "\n" in text or "\r" in text:
            raise ValueError("accepted privacy hit text must be a non-empty line")
        key = (field, kind, text)
        if key not in seen:
            seen.add(key)
            out.append({"field": field, "kind": kind, "text": text})
    return out


def load_accepted_file(path):
    """Read and validate an accepted-hits JSON file; raise PrivacyError on unreadable, malformed, or token input."""
    try:
        with open(path, encoding="utf-8") as f:
            raw = json.load(f)
    except (OSError, ValueError):
        raise PrivacyError("the accepted privacy hits file cannot be read") from None
    try:
        return parse_accepted_hits(raw)
    except (TypeError, ValueError) as e:
        raise PrivacyError(str(e)) from None


def partition_accepted(hits, accepted):
    """Split privacy hits into (matched, unaccepted) using exact (field, kind, text) triples."""
    allowed = {(a["field"], a["kind"], a["text"]) for a in accepted}
    matched = []
    unaccepted = []
    for h in hits:
        if (h["field"], h["kind"], h["text"]) in allowed:
            matched.append(h)
        else:
            unaccepted.append(h)
    return matched, unaccepted


def accepted_counts_note(hits):
    """Format an audit-log suffix containing only counts per kind, never matched text."""
    if not hits:
        return ""
    counts = {}
    for h in hits:
        kind = h["kind"]
        counts[kind] = counts.get(kind, 0) + 1
    parts = ", ".join(f"{kind}: {counts[kind]}" for kind in sorted(counts))
    return f" (accepted privacy hits: {parts})"


def _validate_scan_entries(raw):
    if not isinstance(raw, list):
        raise PrivacyError("the privacy check failed")
    for entry in raw:
        if (not isinstance(entry, dict) or type(entry.get("line")) is not int or entry["line"] < 1
                or entry.get("kind") not in PRIVACY_KINDS
                or not isinstance(entry.get("text"), str) or not entry["text"]):
            raise PrivacyError("the privacy check failed")
    return raw


def validate_scan_output(raw_json, rc):
    """Parse check.sh --json output and verify its exit code matches whether hits were found."""
    if rc not in (0, 1):
        raise PrivacyError("the privacy check failed")
    try:
        raw = json.loads(raw_json)
    except ValueError:
        raise PrivacyError("the privacy check failed") from None
    if not isinstance(raw, list) or (rc == 1) != bool(raw):
        raise PrivacyError("the privacy check failed")
    return _validate_scan_entries(raw)


def check_accepted_hits(raw_json, field, accepted):
    """Return redacted '<field> line <n>: <kind>' strings for unaccepted hits in check.sh --json output."""
    try:
        raw = json.loads(raw_json)
    except ValueError:
        raise PrivacyError("the privacy check failed") from None
    entries = _validate_scan_entries(raw)
    allowed = {(a["field"], a["kind"], a["text"]) for a in accepted if a["kind"] in ACCEPTABLE_KINDS}
    prefix = f"{field} " if field in ACCEPTED_FIELDS else ""
    blocked = []
    for entry in entries:
        if entry["kind"] == "token" or (field, entry["kind"], entry["text"]) not in allowed:
            blocked.append(f"{prefix}line {entry['line']}: {entry['kind']}")
    return blocked


def _line_offsets(text):
    lines = text.split("\n")
    offsets = []
    pos = 0
    for ln in lines:
        offsets.append(pos)
        pos += len(ln) + 1
    return lines, offsets


def _hit_cp_span(lines, offsets, entry):
    line_no, s, e = entry["line"], entry.get("start"), entry.get("end")
    if (type(s) is not int or type(e) is not int or s < 0 or e <= s
            or not (1 <= line_no <= len(lines))):
        raise PrivacyError("the privacy check failed")
    u16 = lines[line_no - 1].encode("utf-16-le")
    if e * 2 > len(u16):
        raise PrivacyError("the privacy check failed")
    try:
        cp_s = len(u16[:s * 2].decode("utf-16-le"))
        cp_e = len(u16[:e * 2].decode("utf-16-le"))
    except UnicodeDecodeError:
        raise PrivacyError("the privacy check failed") from None
    base = offsets[line_no - 1]
    return base + cp_s, base + cp_e


def _segs_origin(segs, start, end, cursor):
    while cursor < len(segs) and segs[cursor][1] <= start:
        cursor += 1
    idx = cursor
    orig_s = None
    orig_e = None
    while idx < len(segs) and segs[idx][0] < end:
        cs, ce, rs, re, is_lit = segs[idx]
        lo = max(start, cs)
        hi = min(end, ce)
        seg_rs = rs + (lo - cs) if is_lit else rs
        seg_re = rs + (hi - cs) if is_lit else re
        orig_s = seg_rs if orig_s is None else min(orig_s, seg_rs)
        orig_e = seg_re if orig_e is None else max(orig_e, seg_re)
        idx += 1
    if orig_s is None or orig_e is None:
        raise PrivacyError("the privacy check failed")
    return orig_s, orig_e, cursor


def _slice_segs(segs, start, end, out_pos, cursor, out):
    while cursor < len(segs) and segs[cursor][1] <= start:
        cursor += 1
    idx = cursor
    while idx < len(segs) and segs[idx][0] < end:
        cs, ce, rs, re, is_lit = segs[idx]
        lo = max(start, cs)
        hi = min(end, ce)
        n = hi - lo
        if is_lit:
            out.append((out_pos, out_pos + n, rs + (lo - cs), rs + (hi - cs), True))
        else:
            out.append((out_pos, out_pos + n, rs, re, False))
        out_pos += n
        idx += 1
    return out_pos, cursor


def _build_trace_passes(raw_text, trace_passes):
    if not isinstance(trace_passes, list):
        raise PrivacyError("the privacy check failed")
    cur_text = raw_text
    cur_segs = [(0, len(raw_text), 0, len(raw_text), True)] if raw_text else []
    passes = []
    start_line = 1
    rebuilt = []
    for edits in trace_passes:
        if not isinstance(edits, list) or not edits:
            raise PrivacyError("the privacy check failed")
        parts = []
        nxt_segs = []
        pos = 0
        out_pos = 0
        copy_cur = 0
        orig_cur = 0
        for edit in edits:
            if not isinstance(edit, dict):
                raise PrivacyError("the privacy check failed")
            o, l, r = edit.get("o"), edit.get("l"), edit.get("r")
            if (type(o) is not int or type(l) is not int or not isinstance(r, str)
                    or o < pos or l <= 0 or o + l > len(cur_text) or not r):
                raise PrivacyError("the privacy check failed")
            if o > pos:
                parts.append(cur_text[pos:o])
                out_pos, copy_cur = _slice_segs(cur_segs, pos, o, out_pos, copy_cur, nxt_segs)
            esc_rs, esc_re, orig_cur = _segs_origin(cur_segs, o, o + l, orig_cur)
            parts.append(r)
            nxt_segs.append((out_pos, out_pos + len(r), esc_rs, esc_re, False))
            out_pos += len(r)
            pos = o + l
        if pos < len(cur_text):
            parts.append(cur_text[pos:])
            out_pos, copy_cur = _slice_segs(cur_segs, pos, len(cur_text), out_pos, copy_cur, nxt_segs)
        cur_text = "".join(parts)
        cur_segs = nxt_segs
        line_count = cur_text.count("\n") + 1
        passes.append((start_line, start_line + line_count, cur_text, cur_segs))
        rebuilt.append(cur_text + "\n")
        start_line += line_count
    return "".join(rebuilt), passes


def _explained_by_raw_hit(dec_s, dec_e, dec_kind, segs, raw_spans):
    orig_s, orig_e, cursor = _segs_origin(segs, dec_s, dec_e, 0)
    # _segs_origin stops at the first segment with seg[1] > dec_s; when dec_s starts on its boundary, check the prior escape.
    prev_seg = segs[cursor - 1] if cursor > 0 and segs[cursor][0] == dec_s else None
    for raw_s, raw_e, raw_kind in raw_spans:
        if raw_kind != dec_kind or orig_s < raw_s or orig_e > raw_e:
            continue
        if orig_s == raw_s:
            return True
        if prev_seg is not None and not prev_seg[4] and prev_seg[2] < raw_s < prev_seg[3] and prev_seg[3] == orig_s:
            return True
    return False


def check_decoded_hits(raw_text, raw_hits, dec_text, dec_scan, dec_rc, field, accepted, trace_passes=None):
    """Check UNESCAPE-decoded check.sh --json output against accepted hits using exact edit provenance.

    Returns (blocked_lines, needs_trace). Non-token decoded hits that are not literally accepted pass only when
    they match an accepted raw hit of the same kind whose raw span produced the decoded hit (without overlapping
    into unaccepted text or changing kind). Any token hit is always blocked.
    """
    dec_hits = validate_scan_output(dec_scan, dec_rc)
    if not dec_hits:
        return [], False
    allowed = {(a["field"], a["kind"], a["text"]) for a in accepted if a["kind"] in ACCEPTABLE_KINDS}
    prefix = f"{field} " if field in ACCEPTED_FIELDS else ""
    token_blocked = [f"{prefix}line {e['line']}: token" for e in dec_hits if e["kind"] == "token"]
    if token_blocked:
        return token_blocked, False
    unmatched = [e for e in dec_hits if (field, e["kind"], e["text"]) not in allowed]
    if not unmatched:
        return [], False
    if not raw_hits:
        return [f"{prefix}line {e['line']}: {e['kind']}" for e in unmatched], False
    if trace_passes is None:
        return [], True
    rebuilt, passes = _build_trace_passes(raw_text, trace_passes)
    if rebuilt != dec_text:
        raise PrivacyError("the privacy check failed")
    raw_lines, raw_offsets = _line_offsets(raw_text)
    raw_spans = [(*_hit_cp_span(raw_lines, raw_offsets, h), h["kind"]) for h in raw_hits]
    pass_lines = [(lo, hi, *_line_offsets(p_text), p_segs) for lo, hi, p_text, p_segs in passes]
    blocked = []
    for entry in unmatched:
        ln = entry["line"]
        hit_pass = next((p for p in pass_lines if p[0] <= ln < p[1]), None)
        if hit_pass is None:
            raise PrivacyError("the privacy check failed")
        lo, _, p_lines, p_offsets, p_segs = hit_pass
        local = {**entry, "line": ln - lo + 1}
        dec_s, dec_e = _hit_cp_span(p_lines, p_offsets, local)
        if not _explained_by_raw_hit(dec_s, dec_e, entry["kind"], p_segs, raw_spans):
            blocked.append(f"{prefix}line {ln}: {entry['kind']}")
    return blocked, False


def _usage():
    sys.stderr.write(f"{USAGE}\n")
    return 2


def parse_args(argv):
    """Parse check.sh CLI arguments. Returns (terms, mask, as_json, vendored, rest) or None on usage error."""
    args = list(argv)
    terms = ""
    mask = False
    as_json = False
    vendored = False
    while args:
        if args[0] == "--terms":
            if len(args) < 2 or terms:
                return None
            terms = args[1]
            args = args[2:]
        elif args[0] == "--json":
            if as_json or vendored:
                return None
            as_json = True
            args = args[1:]
        elif args[0] in ("--vendored", "--vendored-emails"):
            if vendored or as_json:
                return None
            vendored = args[0][2:]
            args = args[1:]
        else:
            break
    if args and args[0] == "--mask":
        if as_json or vendored or not terms or len(args) < 2:
            return None
        mask = True
        args = args[1:]
        if {"--json", "--vendored", "--vendored-emails"} & set(args):
            return None
    return terms, mask, as_json, vendored, args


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


@contextlib.contextmanager
def _open_src(src):
    """Open the file at a path, or text given as bytes, for reading.

    The bytes go to a file with no name: nothing has approved them yet, and a killed check must not leave them on disk."""
    if isinstance(src, bytes):
        with tempfile.TemporaryFile() as f:
            f.write(src)
            f.seek(0)
            yield f
    else:
        with open(src, "rb") as f:
            yield f


def _run_pipeline(stages, src):
    """Run a sequence of (cmd, env) stages on src, piping stdout to stdin; raise PrivacyError on tool errors."""
    procs = []
    try:
        with contextlib.ExitStack() as stack:
            prev_out = stack.enter_context(_open_src(src))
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
    if _EMAIL_PICTURE_RE.search(match):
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
    return _run_pipeline(stages, src)


# grep -a: a file holding a NUL or bytes that are not text is still searched line by line; without it grep reports
# only "binary file matches", and every hit in the file is missed.
def _scan_pattern(name, rx, src):
    # Each match alone (grep -o, as <line>:<match>), so an exception passes over that match, never its whole line.
    if name == "email":
        raw = _run_pipeline([(["grep", "-anoE", "--", _email_pattern(rx)], None)], src)
        found = set()
        for line in raw.split(b"\n"):
            head, sep, match = line.partition(b":")
            if sep and head.isdigit() and _keep_email_match(match):
                found.add(int(head))
        return [f"{n}: {name}" for n in sorted(found)]
    elif name == "home path":
        raw = _home_pipeline(rx, src)
    else:
        raw = _run_pipeline([(["grep", "-anE", "--", rx], None)], src)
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
    raw = _run_pipeline([(["grep", "-anobE", "--", pat], None)], src)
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
        raw = _run_pipeline([(["grep", opts.replace("-anw", "-anobw", 1), "--", term], None)], src)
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
    with _open_src(src) as fh:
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


_TEST_TOKEN = re.compile(TOKEN_RX.encode())
_BASE62 = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"


def _github_checksum(body):
    """GitHub appends the CRC32 of the payload as six base62 digits."""
    value = zlib.crc32(body)
    digits = bytearray()
    for _ in range(6):
        value, digit = divmod(value, 62)
        digits.append(_BASE62[digit])
    return digits[::-1]


def _real_token(token):
    if token.startswith(b"-----BEGIN "):
        return True
    if token.startswith(b"gh"):
        body = token[4:]
        if len(body) != (76 if token.startswith(b"ghr_") else 36):
            return False
        return _github_checksum(body[:-6]) == body[-6:]
    if token.startswith(b"github_pat_"):
        body = token[len(b"github_pat_"):]
        return (len(body) == 82 and body[22:23] == b"_"
                and _github_checksum(body[:-6]) == body[-6:])
    if token.startswith(b"AKIA"):
        body = token[4:]
    elif token.startswith(b"xox"):
        body = token.rsplit(b"-", 1)[-1]
        if len(body) < 24:
            return False
    else:
        # The grep pattern includes the character before sk- at a word boundary.
        body = token.partition(b"sk-")[2].removeprefix(b"proj-").removeprefix(b"svcacct-")
        if len(body) < 48:
            return False
    if len(set(body)) < 10 or re.search(rb"012345|123456|987654|abcdef|fedcba", body, re.IGNORECASE):
        return False
    # AWS uses base32. A random ID can consist entirely of capitals.
    if token.startswith(b"AKIA"):
        return re.fullmatch(rb"[A-Z2-7]{16}", body) is not None
    # A capital at the start of each word can mimic a random mix of cases.
    compact = body.replace(b"-", b"").replace(b"_", b"")
    if re.fullmatch(rb"[a-z]*(?:[A-Z][a-z]+)*[0-9]*", compact):
        return False
    runs = re.findall(rb"[A-Z]+|[a-z]+|[0-9]+", compact)
    return len(runs) >= max(3, len(body) // 5)


def _test_hits(src, shown, identities):
    home, email = identities
    with _open_src(src) as stream:
        for n, line in enumerate(stream, 1):
            if b"@" in line and email and email.search(line):
                yield f"{shown}:{n}: email"
            if home.search(line):
                yield f"{shown}:{n}: home path"
            if any(_real_token(m[0]) for m in _TEST_TOKEN.finditer(line)):
                yield f"{shown}:{n}: token"


def _scan_file_lines(src, shown, terms, media, *, vendored=False, identities=None):
    hits = []
    passed = 0
    patterns = PATTERNS
    if identities and not media:
        hits.extend(_test_hits(src, shown, identities))
        patterns = ()
    for name, rx in patterns:
        if name == "email" and media:
            continue
        found = _scan_pattern(name, rx, src)
        if vendored and name == "email":
            passed += len(found)
        else:
            for entry in found:
                hits.append(f"{shown}:{entry}")
    if terms and not media:
        for line_no, opts, term in terms:
            if b"\0" in term:
                raise PrivacyError("privacy: the terms file cannot be read")
            raw = _run_pipeline([(["grep", opts, "--", term], None)], src)
            found = _grep_lines(raw)
            if vendored == "vendored":
                passed += len(found)
            else:
                for n in found:
                    hits.append(f"{shown}:{n}: private term (terms file line {line_no})")
    return hits, passed


def scan_file(src, shown, terms, *, as_json=False):
    """Scan src, a path or the text as bytes (shown as shown in output), for built-in patterns and private terms."""
    # Compressed bytes can read as emails or private terms. OCR checks the rendered media where it is made (docs/demo/make.sh).
    media = bool(MEDIA_RE.search(shown))
    if as_json:
        return _scan_file_json(src, shown, terms, media)
    hits, _ = _scan_file_lines(src, shown, terms, media)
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


def _scan_inputs(files, terms, as_json=False, vendored=False, identities=None):
    hit = 0
    json_hits = []
    passed_notes = []
    try:
        for f in files:
            if f == "-":
                src = sys.stdin.buffer.read()
            elif not os.access(f, os.R_OK) or os.path.isdir(f):
                sys.stderr.write(f"privacy: {f} cannot be read\n")
                return 2
            else:
                src = f
            if vendored or identities:
                out, passed = _scan_file_lines(src, f, terms, bool(MEDIA_RE.search(f)), vendored=vendored,
                                               identities=identities)
                if passed:
                    passed_notes.append((f, passed))
            else:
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
    elif passed_notes:
        for name, count in passed_notes:
            sys.stderr.write(f"privacy: passed over {count} {'hit' if count == 1 else 'hits'} in {name}\n")
    return hit


def _main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    # Internal to relprivtests: only the engine knows the original paths of a
    # commit's added lines. Its pipe supplies the account followed by Git emails.
    tests = argv[:1] == ["--test-files"]
    parsed = parse_args(argv[1:] if tests else argv)
    if parsed is None:
        return _usage()
    terms_path, mask, as_json, vendored, files = parsed
    terms = read_terms(terms_path)
    if tests:
        if mask or as_json or vendored or not files or "-" in files:
            return _usage()
        user, *addresses = sys.stdin.buffer.read().split(b"\n")
        if not user or not addresses or addresses[-1]:
            raise PrivacyError("privacy: incomplete account or Git history input")
        home = re.compile(rb"/(?:Users|home)/" + re.escape(user) + rb"(?![\w-]|\.\w)")
        emails = [re.escape(a) for a in addresses if b"@" in a and b"noreply" not in a.lower()]
        email = emails and re.compile(rb"(?<![\w.%+-])(?:" + b"|".join(emails) + rb")(?![\w-]|\.\w)", re.IGNORECASE)
        return _scan_inputs(files, terms, identities=(home, email))
    if mask:
        return run_mask(terms, files)
    if not files:
        if sys.stdin.isatty():
            sys.stderr.write("privacy: no files given and stdin is a terminal; pass file paths, or pipe stdin (or pass -)\n")
            return _usage()
        files = ["-"]
    return _scan_inputs(files, terms, as_json=as_json, vendored=vendored)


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
