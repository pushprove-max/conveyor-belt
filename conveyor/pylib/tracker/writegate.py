# SPDX-License-Identifier: Apache-2.0
"""Argument parsing, payload scrubbing, and privacy-scan input preparation for tracker_write and gh_write.

Single source of truth for GitHub write option tables (GHVALUE, COMMAND_VALUE_OPTS, API_VALUE_OPTS) and normalized
tracker/forge write-op preparation (WRITE_OPS, prepare_op). Escape decoding stays in Bash via jq and UNESCAPE
(conveyor/lib/tracker.sh). Never invokes gh or any tracker driver, and never reads caller stdin (fd 0) unless a
parsed gh argument extracts `-`.
"""
from __future__ import annotations

import json
import os
import sys
from dataclasses import dataclass
from typing import Any

# Options that take the next argument as their value in every gh write command.
GHVALUE = (
    "--body", "--title", "--label", "--reason", "--assignee", "--milestone", "--project", "--repo", "--template",
    "--base", "--head", "--reviewer", "--add-label", "--remove-label", "--add-assignee", "--remove-assignee",
    "--add-project", "--remove-project", "--add-reviewer", "--remove-reviewer", "--method", "--raw-field", "--header",
    "--jq", "--subject", "--duplicate-of", "-b", "-t", "-l", "-R", "-T", "-B", "-H", "-X", "-q",
)
GHVALUE_BYTES = frozenset(o.encode("ascii") for o in GHVALUE)

# Additional value options for commands where a name is a switch in other commands (pr review's --comment, -c, -a;
# pr merge's -m). Keeping a switch out prevents it from hiding a following -F from the privacy check.
COMMAND_VALUE_OPTS: dict[str, tuple[str, ...]] = {
    "issue close": ("--comment", "-c", "-r"),
    "issue reopen": ("--comment", "-c"),
    "pr close": ("--comment", "-c"),
    "pr reopen": ("--comment", "-c"),
    "issue create": ("-a", "-m", "-p"),
    "issue new": ("-a", "-m", "-p"),
    "pr create": ("-a", "-m", "-p", "-r"),
    "pr new": ("-a", "-m", "-p", "-r"),
    "issue edit": ("-m",),
    "pr edit": ("-m",),
    "pr merge": ("--author-email", "-A"),
    "label create": ("--color", "--description", "--name", "-c", "-d", "-n"),
    "label edit": ("--color", "--description", "--name", "-c", "-d", "-n"),
}
API_VALUE_OPTS = ("--preview", "-f", "-p")

# Allowlist of mutating normalized tracker and forge operations accepted by tracker_write.
WRITE_OPS = frozenset({
    "create_issue",
    "edit_issue",
    "comment_issue",
    "close_issue",
    "reopen_issue",
    "create_label",
    "remove_label",
    "attach_subissues",
    "forge.pr_create",
    "forge.pr_edit",
    "forge.pr_merge",
    "forge.commit_status_set",
    "forge.release_create",
})

_FILE_FLAGS = (b"--body-file", b"--input", b"--notes-file")
_FILE_FLAG_EQ = tuple(f + b"=" for f in _FILE_FLAGS)
_LONG_WANT = {
    **{f: "src" for f in _FILE_FLAGS},
    b"--field": "field",
    b"--body": "body",
    b"--title": "title",
    b"--repo": "repo",
}


class GhWriteError(RuntimeError):
    """A preparation error that must exit 3 so tracker_write/gh_write fails closed without posting."""


@dataclass(frozen=True)
class ParsedItem:
    """One parsed gh argument and any extracted file source."""

    n: int
    arg: bytes
    pre: bytes
    src: bytes
    body_val: bytes | None = None
    title_val: bytes | None = None


@dataclass(frozen=True)
class ParsedArgs:
    """Structured result of parsing a gh_write command line."""

    cmd: bytes
    value_opts: tuple[bytes, ...]
    repo: bytes
    body_arg: bytes
    items: tuple[ParsedItem, ...]


@dataclass
class _ArgState:
    want: str = ""
    ended: str = ""
    body_arg: bytes = b""
    repo: bytes = b"-"


def _is_ascii_alpha(byte: int) -> bool:
    return (65 <= byte <= 90) or (97 <= byte <= 122)


def gh_cmd(argv: list[bytes]) -> bytes:
    """Return the command's first two non-option words, space-separated."""
    skip = False
    words: list[bytes] = []
    for a in argv:
        if skip:
            skip = False
        elif a.startswith(b"-"):
            if a in GHVALUE_BYTES:
                skip = True
        else:
            words.append(a)
            if len(words) >= 2:
                break
    w0 = words[0] if len(words) >= 1 else b""
    w1 = words[1] if len(words) >= 2 else b""
    return w0 + b" " + w1


def gh_value(argv: list[bytes]) -> tuple[bytes, ...]:
    """Return the value options of this gh command (matches Bash ghvalue())."""
    cmd_str = gh_cmd(argv).decode("utf-8", "replace")
    if cmd_str.startswith("api "):
        more = API_VALUE_OPTS
    else:
        more = COMMAND_VALUE_OPTS.get(cmd_str, ())
    return tuple(o.encode("ascii") for o in (*GHVALUE, *more))


def gh_named(data: bytes, cards: bytes, state_dir: bytes) -> bytes:
    """Replace absolute cards and state paths with <cards> and <state> (matches Bash ghnamed())."""
    if cards:
        data = data.replace(cards, b"<cards>")
    if state_dir:
        data = data.replace(state_dir, b"<state>")
    return data


def _parse_pending(w: str, a: bytes, st: _ArgState) -> tuple[bytes, bytes, bool, bytes | None, bytes | None]:
    if w == "src":
        return a, b"", False, None, None
    if w == "F":
        return b"", a, False, None, None
    if w == "field":
        return b"", a, True, None, None
    if w == "body":
        st.body_arg = a
        return b"", b"", False, a, None
    if w == "title":
        return b"", b"", False, None, a
    if w == "repo":
        st.repo = a
    return b"", b"", False, None, None


def _parse_long_opt(
    a: bytes, val_set: frozenset[bytes], st: _ArgState
) -> tuple[bytes, bytes, bytes, bool, bytes | None, bytes | None]:
    if a in _LONG_WANT:
        st.want = _LONG_WANT[a]
        return b"", b"", b"", False, None, None
    if a in val_set:
        st.want = "text"
        return b"", b"", b"", False, None, None
    if a.startswith(_FILE_FLAG_EQ):
        k, src = a.split(b"=", 1)
        return k + b"=", src, b"", False, None, None
    if a.startswith(b"--field="):
        return b"--field=", b"", a[len(b"--field="):], True, None, None
    if a.startswith(b"--body="):
        st.body_arg = a[len(b"--body="):]
        return b"", b"", b"", False, st.body_arg, None
    if a.startswith(b"--title="):
        return b"", b"", b"", False, None, a[len(b"--title="):]
    if a.startswith(b"--repo="):
        st.repo = a[len(b"--repo="):]
    return b"", b"", b"", False, None, None


def _parse_short_opt(a: bytes, val_set: frozenset[bytes], st: _ArgState) -> tuple[bytes, bytes, bytes | None, bytes | None]:
    for i in range(1, len(a)):
        ch = a[i]
        if not _is_ascii_alpha(ch):
            break
        if ch == ord("F"):
            pre = a[:i + 1]
            v = a[i + 1:]
            if v.startswith(b"="):
                pre += b"="
                v = v[1:]
            if pre == a:
                st.want = "F"
            return pre, v, None, None
        if bytes((ord("-"), ch)) in val_set:
            if i + 1 == len(a):
                st.want = "text"
            return _parse_short_value(ch, a[i + 1:], st)
    return b"", b"", None, None


def _parse_short_value(ch: int, rest: bytes, st: _ArgState) -> tuple[bytes, bytes, bytes | None, bytes | None]:
    if ch == ord("b"):
        if st.want:
            st.want = "body"
            return b"", b"", None, None
        st.body_arg = rest.removeprefix(b"=")
        return b"", b"", st.body_arg, None
    if ch == ord("t"):
        if st.want:
            st.want = "title"
            return b"", b"", None, None
        return b"", b"", None, rest.removeprefix(b"=")
    if ch == ord("R"):
        if st.want:
            st.want = "repo"
        else:
            st.repo = rest.removeprefix(b"=")
    return b"", b"", None, None


def _extract_file_source(pre: bytes, v: bytes, src: bytes, is_api: bool, fld: bool) -> tuple[bytes, bytes]:
    if not v:
        return pre, src
    if not is_api and not fld:
        return pre, v
    if b"=@" in v:
        key_part, new_src = v.split(b"=@", 1)
        return pre + key_part + b"=@", new_src
    return b"", src


def parse_args(argv: list[bytes]) -> ParsedArgs:
    """Parse gh arguments without touching files or stdin.

    Returns a ParsedArgs record containing cmd, value_opts, repo, body_arg, and 1-based items.
    """
    val_opts = gh_value(argv)
    val_set = frozenset(val_opts)
    cmd = gh_cmd(argv)
    is_api = cmd.startswith(b"api ")
    st = _ArgState()
    items: list[ParsedItem] = []

    for n, a in enumerate(argv, 1):
        pre = b""
        src = b""
        v = b""
        fld = False
        body_val: bytes | None = None
        title_val: bytes | None = None
        w = st.ended or st.want
        st.want = ""

        if w:
            src, v, fld, body_val, title_val = _parse_pending(w, a, st)
        elif a == b"--":
            st.ended = "text"
        elif a.startswith(b"--"):
            pre, src, v, fld, body_val, title_val = _parse_long_opt(a, val_set, st)
        elif len(a) >= 2 and a[0] == ord("-") and _is_ascii_alpha(a[1]):
            pre, v, body_val, title_val = _parse_short_opt(a, val_set, st)

        pre, src = _extract_file_source(pre, v, src, is_api, fld)
        items.append(ParsedItem(n=n, arg=a, pre=pre, src=src, body_val=body_val, title_val=title_val))

    return ParsedArgs(cmd=cmd, value_opts=val_opts, repo=st.repo, body_arg=st.body_arg, items=tuple(items))


def _read_nul_bytes(data: bytes) -> list[bytes]:
    if not data:
        return []
    if data.endswith(b"\x00"):
        data = data[:-1]
    return data.split(b"\x00")


def _read_source(src: bytes) -> bytes:
    if src == b"-":
        return sys.stdin.buffer.read()
    path = os.fsdecode(src)
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError:
        raise GhWriteError(f"conveyor: privacy: {path} cannot be read; nothing posted") from None


def _write_meta(meta_file: str, fields: tuple[bytes, ...]) -> None:
    with open(meta_file, "wb") as mf:
        for field in fields:
            mf.write(field.replace(b"\x00", b""))
            mf.write(b"\x00")


def prepare_files(
    argv: list[bytes],
    cards: bytes,
    state_dir: bytes,
    scan_file: str,
    body_prefix: str,
    meta_file: str,
) -> dict[str, object]:
    """Parse gh argv, read extracted files (and stdin only for `-`), and write raw scan/body/meta files."""
    parsed = parse_args(argv)
    body = b""
    out_args: list[bytes] = []
    scan_parts: list[bytes] = []
    body_prefix_b = os.fsencode(body_prefix)

    for item in parsed.items:
        if item.body_val is not None:
            body = item.body_val
        if item.src:
            raw = _read_source(item.src)
            body = raw
            named = gh_named(raw, cards, state_dir)
            body_path = f"{body_prefix}.{item.n}"
            with open(body_path, "wb") as bf:
                bf.write(named)
            out_args.append(item.pre + body_prefix_b + b"." + str(item.n).encode("ascii"))
            scan_parts.append(named)
        else:
            named = gh_named(item.arg, cards, state_dir)
            out_args.append(named)
            scan_parts.append(named)

    scan_raw = b"".join(part + b"\n" for part in scan_parts)
    with open(scan_file, "wb") as sf:
        sf.write(scan_raw)

    _write_meta(meta_file, (parsed.cmd, parsed.repo, body, *out_args))
    return {"cmd": parsed.cmd, "repo": parsed.repo, "body": body, "args": out_args}


def split_fields(argv: list[bytes], out_prefix: str) -> None:
    """Split prepared gh issue-create argv into title, body, and other scan files using parse_args()."""
    parsed = parse_args(argv)
    buckets: dict[str, list[bytes]] = {"title": [], "body": [], "other": []}
    for item in parsed.items:
        if item.title_val is not None:
            buckets["title"].append(item.title_val + b"\n")
        elif item.body_val is not None:
            buckets["body"].append(item.body_val + b"\n")
        elif item.src:
            buckets["body"].append(_read_source(item.src) + b"\n")
        else:
            buckets["other"].append(item.arg + b"\n")
    for name, parts in buckets.items():
        with open(f"{out_prefix}.{name}", "wb") as bf:
            bf.write(b"".join(parts))


def _scrub_value(value: Any, cards: str, state_dir: str, scan_parts: list[bytes]) -> Any:
    if isinstance(value, str):
        named = gh_named(value.encode("utf-8"), cards.encode("utf-8"), state_dir.encode("utf-8"))
        scan_parts.append(named)
        return named.decode("utf-8")
    if isinstance(value, list):
        return [_scrub_value(item, cards, state_dir, scan_parts) for item in value]
    if isinstance(value, dict):
        out: dict[str, Any] = {}
        for k, v in value.items():
            key_s = k if isinstance(k, str) else str(k)
            named_k = gh_named(key_s.encode("utf-8"), cards.encode("utf-8"), state_dir.encode("utf-8"))
            scan_parts.append(named_k)
            out[named_k.decode("utf-8")] = _scrub_value(v, cards, state_dir, scan_parts)
        return out
    return value


def prepare_op(
    op: str,
    payload_bytes: bytes,
    cards: bytes,
    state_dir: bytes,
    scan_file: str,
    body_prefix: str,
    meta_file: str,
) -> dict[str, object]:
    """Validate an allowlisted tracker/forge write op, scrub its JSON payload, and write scan/payload/meta files."""
    if op not in WRITE_OPS:
        raise GhWriteError(f"conveyor: privacy: unknown or read-only tracker write op {op!r}; nothing posted")
    try:
        raw_text = payload_bytes.decode("utf-8")
        payload = json.loads(raw_text)
    except (UnicodeDecodeError, ValueError):
        raise GhWriteError(f"conveyor: privacy: invalid JSON payload for {op}; nothing posted") from None
    if not isinstance(payload, dict):
        raise GhWriteError(f"conveyor: privacy: payload for {op} must be a JSON object; nothing posted")

    raw_body = payload.get("body")
    body = raw_body.encode("utf-8") if isinstance(raw_body, str) else b""
    raw_repo = payload.get("repo")
    repo = raw_repo.encode("utf-8") if isinstance(raw_repo, str) and raw_repo else b"-"

    scan_parts: list[bytes] = [op.encode("utf-8")]
    scrubbed = _scrub_value(payload, os.fsdecode(cards), os.fsdecode(state_dir), scan_parts)
    payload_path = f"{body_prefix}.payload"
    with open(payload_path, "wb") as pf:
        pf.write(json.dumps(scrubbed, ensure_ascii=False, sort_keys=True).encode("utf-8"))
        pf.write(b"\n")

    scan_raw = b"".join(part + b"\n" for part in scan_parts)
    with open(scan_file, "wb") as sf:
        sf.write(scan_raw)

    _write_meta(meta_file, (op.encode("utf-8"), repo, body, os.fsencode(payload_path)))
    return {"op": op, "repo": repo, "body": body, "payload": scrubbed, "payload_path": payload_path}


def _read_fd(fd: int) -> bytes:
    with os.fdopen(fd, "rb", closefd=True) as fh:
        return fh.read()


def _dispatch(args: list[str]) -> int:
    sub = args[0]
    if sub == "value":
        vals = gh_value(_read_nul_bytes(sys.stdin.buffer.read()))
        sys.stdout.buffer.write(b" " + b" ".join(vals) + b" ")
        return 0
    if sub == "prepare":
        if len(args) != 6:
            sys.stderr.write("usage: writegate.py prepare <cards> <state_dir> <scan> <body_prefix> <meta>\n")
            return 3
        prepare_files(_read_nul_bytes(_read_fd(3)), os.fsencode(args[1]), os.fsencode(args[2]), *args[3:6])
        return 0
    if sub == "split-fields":
        if len(args) != 2:
            sys.stderr.write("usage: writegate.py split-fields <out_prefix>\n")
            return 3
        split_fields(_read_nul_bytes(_read_fd(3)), args[1])
        return 0
    if sub == "prepare-op":
        if len(args) != 7:
            sys.stderr.write("usage: writegate.py prepare-op <op> <cards> <state_dir> <scan> <body_prefix> <meta>\n")
            return 3
        prepare_op(args[1], _read_fd(3), os.fsencode(args[2]), os.fsencode(args[3]), *args[4:7])
        return 0
    sys.stderr.write(f"writegate: unknown command: {sub}\n")
    return 2


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else list(argv)
    try:
        if not args:
            sys.stderr.write(
                "usage: writegate.py value | prepare <cards> <state_dir> <scan> <body_prefix> <meta>"
                " | split-fields <out_prefix>"
                " | prepare-op <op> <cards> <state_dir> <scan> <body_prefix> <meta>\n"
            )
            return 2
        return _dispatch(args)
    except GhWriteError as e:
        sys.stderr.write(f"{e}\n")
        return 3
    except OSError as e:
        sys.stderr.write(f"conveyor: privacy: {e}; nothing posted\n")
        return 3
    except Exception as e:  # noqa: BLE001 -- fail closed with exit 3 so tracker_write never posts on unexpected errors
        sys.stderr.write(f"conveyor: privacy: unexpected error ({type(e).__name__}); nothing posted\n")
        return 3


if __name__ == "__main__":
    sys.exit(main())
