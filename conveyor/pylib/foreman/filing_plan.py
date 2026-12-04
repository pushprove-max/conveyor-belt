# SPDX-License-Identifier: Apache-2.0
"""The plan gate of the Foreman's filing hook (filing_cause.main): while the session has opened a plan that
`planissues` has not filed, a feature issue (a body with no `## What happens now` section) filed any other way
(`gh issue create`, `ask <project> card`, `ask <project> testissue`) is refused. Nothing is stored: the session's
transcript (the hook input's `transcript_path`, Claude Code's JSONL of the session) is the record, and this is its one
reader.

- Opened: a Read tool call of the path, or a Bash call that names the path as an argument of a cat, sed, head, tail,
  less or awk word, or as a source of a cp word (OPENERS), anywhere in the command. Only a Markdown path (`.md`,
  `.markdown`) counts.
- A plan: the file at that path now has at least 2 lines that hold `Done when` as a heading or a bold label
  (DONE_WHEN), in its first PLAN_MAX bytes; a path that no longer exists, or a file that cannot be read, counts as one.
- Filed: a later Bash call that is one plain `<launcher> ask <project> planissues ...` run (_planrun) whose result is
  no error (Claude Code marks a call that ended with an exit other than 0 as one) and whose output has the line
  `Plan filed: <the plan's absolute path> <first 12 hex of its sha256>` that planissues prints after it files
  (commands/parts.sh, FILED_LINE), the path that of the plan opened and the sha that of the file now.
- The transcript is read from its end, at most TAIL_MAX bytes (the first line of the window, cut, is skipped, and so
  is a last line with no line end, being written). A transcript the hook cannot read, or a line of it that is no JSON
  object, refuses a feature filing (fail closed)."""
import hashlib
import json
import os
import re
import shlex

from . import common

# TAIL_MAX: the most of the transcript read, in bytes, from its end.
TAIL_MAX = 20 * 1024 * 1024
# PLAN_MAX: the most of a plan file read, in bytes: the largest plan planissues files (commands/parts.sh).
PLAN_MAX = 1048576
DONE_WHEN = re.compile(r"^(?: {0,3}#{1,6}[ \t]+|[ \t]*(?:[-*+][ \t]+)?\*\*)done when\b", re.IGNORECASE | re.MULTILINE)
OPENERS = {"cat", "sed", "head", "tail", "less", "awk", "cp"}
SEPS = {";", "&&", "||", "|", "&", "(", ")", "|&", ";;"}
MARKDOWN = re.compile(r"\.(?:md|markdown)\Z", re.IGNORECASE)
# FILED_LINE: the line planissues prints once it filed a plan (commands/parts.sh): the plan's absolute path, as the
# run read it in the project's main checkout, and the first 12 hex of its sha256.
FILED_LINE = re.compile(r"^Plan filed: (/.*) ([0-9a-f]{12})[ \t]*$", re.MULTILINE)
# CATSUB: the one command substitution a planissues run's words may hold, a body read from a file: its path bare, in
# single quotes, or in double quotes with no `$`, backquote, quote or backslash in it (so a path with a space reads, and
# no quoted path runs a command); no control character in it, as a cat that cannot open the path prints it in its error
# (macOS prints a line break as it is), which would put a line of the path's own in the run's output; BRACE: `${NAME}`.
CATSUB = re.compile(r"""\$\(cat (?:[A-Za-z0-9_./~+@%:,=-]+|'[^'\x00-\x1f\x7f]+'|"[^"$`\\\x00-\x1f\x7f]+")\)""")
BRACE = re.compile(r"\$\{[A-Za-z_][A-Za-z0-9_]*\}")
GATE = ('Not run: this session opened the plan file %s, and ask <project> planissues has not filed it. While a plan the '
        'session opened is not filed, a feature issue is filed only with ask <project> planissues <plan-file> <title 1> '
        '<body 1> <title 2> <body 2>..., which checks that each item of the plan is in a body: file the plan that way, '
        'as one plain command with the foreman.sh path the start gives and each body as text or "$(cat <file>)". '
        'A plan changed since its planissues run needs that run again. A fix issue (a body with a "## What happens now" '
        'section) still goes through.')
UNREAD = ('Not run: the filing hook could not read this session\'s transcript (%s), so it cannot tell whether the '
          'session opened a plan that ask <project> planissues has not filed, and a feature issue is refused. A fix issue '
          '(a body with a "## What happens now" section) still goes through. Tell the owner.')


class Unread(Exception):
    """A transcript that is not read; its text says why."""


def _lines(path):
    """[(byte offset, line)] of the last TAIL_MAX bytes of the transcript at path, each a whole line with its line
    end; raises Unread."""
    if not isinstance(path, str) or not path:
        raise Unread("the hook's input names no transcript")
    if not os.path.isfile(path):
        raise Unread(f"{path}: no such file")
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOCTTY | os.O_NONBLOCK)
    except OSError:
        raise Unread(f"{path}: the file cannot be read") from None
    try:
        start = max(0, os.fstat(fd).st_size - TAIL_MAX)
        os.lseek(fd, start, os.SEEK_SET)
        out, left = [], TAIL_MAX
        while left > 0:
            b = os.read(fd, min(left, 1048576))
            if not b:
                break
            out.append(b)
            left -= len(b)
    except OSError:
        raise Unread(f"{path}: the file cannot be read") from None
    finally:
        os.close(fd)
    data = b"".join(out)
    at = start
    if start > 0:  # the window starts inside a line: skip it
        cut = data.find(b"\n") + 1
        data, at = data[cut:], start + cut
        if cut == 0:
            return []
    lines = []
    for raw in data.split(b"\n")[:-1]:  # the last part has no line end: being written, or empty
        lines.append((at, raw))
        at += len(raw) + 1
    return lines


def _entries(path):
    """The transcript's entries, in order, each a dict; raises Unread naming the byte offset of a line that is no JSON
    object."""
    out = []
    for at, raw in _lines(path):
        if not raw.strip():
            continue
        try:
            e = json.loads(raw)
        except ValueError:
            e = None
        if not isinstance(e, dict):
            raise Unread(f"{path}: the line at byte {at} is no JSON object")
        out.append(e)
    return out


def _abs(p, cwd):
    """p made absolute against cwd (a `~` path against $HOME), all links resolved as far as they are there."""
    p = os.path.expanduser(p)
    return os.path.realpath(p if os.path.isabs(p) or not isinstance(cwd, str) or not cwd else os.path.join(cwd, p))


def _words(cmd):
    """The words of the Bash command cmd, a line break read as `;`, with each command list mark, pipe and parenthesis a
    word of its own; split on blanks when shlex does not read it (a quote left open in a here-document)."""
    c = cmd.replace("\n", " ; ")
    try:
        lx = shlex.shlex(c, posix=True, punctuation_chars=True)
        lx.whitespace_split = True
        return list(lx)
    except ValueError:
        return c.split()


def _opened(cmd):
    """The Markdown paths, as written, that the Bash command cmd names as an argument of an OPENERS word (a cp: its
    sources, not its last argument), a redirection's target not counted. The word counts anywhere in the command, not
    only at its start: after a prefix (`LC_ALL=C sed`, `env cat`, `xargs cat`, `timeout 5 cat`) it still opens the
    file, and a word that only looks like one makes the gate refuse more, never less."""
    out, w, i = [], _words(cmd), 0
    while i < len(w):
        head = os.path.basename(w[i].lstrip("$(`"))
        i += 1
        if head not in OPENERS:
            continue
        args = []
        while i < len(w) and w[i] not in SEPS:
            # A redirection mark (shlex gives `>`, `>>`, `<`, `<<`, `<<<`, `>&` as words of their own): its target is
            # written or fed, not opened as the command's argument.
            if set(w[i]) <= set("<>&"):
                i += 2
                continue
            args.append(w[i].rstrip(")`"))
            i += 1
        out += [a for a in (args[:-1] if head == "cp" else args) if not a.startswith("-") and MARKDOWN.search(a)]
    return out


def _plain(cmd):
    """Whether the Bash command cmd is one simple command that runs no other: outside single quotes no backquote, no
    `$(` but a CATSUB and no `${` but a `${NAME}`; outside quotes no command list, pipe, redirection, parenthesis or
    line break; every quote closed."""
    i, q, n = 0, "", len(cmd)
    while i < n:
        c = cmd[i]
        if q == "'":
            q = "" if c == "'" else q
        elif c == "\\":
            i += 1  # the next character is quoted
        elif c == "`":
            return False
        elif c == "$" and cmd[i + 1:i + 2] in ("(", "{"):
            m = CATSUB.match(cmd, i) or BRACE.match(cmd, i)
            if not m:
                return False
            i = m.end() - 1
        elif c == '"':
            q = "" if q else '"'
        elif c == "'" and not q:
            q = "'"
        elif not q and c in ";&|<>()\n":
            return False
        i += 1
    return q == ""


def _planrun(cmd):
    """Whether the Bash command cmd is a planissues run whose output only planissues writes: `[ASK_LIMIT=<seconds>]
    [bash] <launcher> ask <project> planissues <plan> ...`, a _plain command whose program is the launcher the
    Foreman's start gives (common_claim.launcher_path). Any other shape (a list, a pipe, a second command, another
    foreman.sh or conveyor.sh) is no proof: its output can hold a Plan filed: line that planissues did not print."""
    from . import common_claim, filing_cause  # filing_cause imports this module

    if not _plain(cmd):
        return False
    w = _words(cmd)
    w = w[1:] if w[:1] and re.fullmatch(r"ASK_LIMIT=[0-9]+", w[0]) else w
    w = w[1:] if w[:1] == ["bash"] else w
    if len(w) < 5 or w[1] != "ask" or not filing_cause.PROJECT.fullmatch(w[2]) or w[3] != "planissues":
        return False
    return os.path.realpath(os.path.expandvars(os.path.expanduser(w[0]))) == os.path.realpath(common_claim.launcher_path())


def _text(content):
    """The text of a tool result's content: a string, or a list of {type: text, text} parts."""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(p["text"] for p in content if isinstance(p, dict) and isinstance(p.get("text"), str))
    return ""


def _calls(entries):
    """([(index, cwd, tool name, input, id)] of each tool call, {id: (is_error, output)} of each tool result)."""
    calls, results = [], {}
    for k, e in enumerate(entries):
        m = e.get("message")
        content = m.get("content") if isinstance(m, dict) else None
        if not isinstance(content, list):
            continue
        for p in content:
            if not isinstance(p, dict):
                continue
            if p.get("type") == "tool_use" and isinstance(p.get("input"), dict):
                calls.append((k, e.get("cwd"), p.get("name"), p["input"], p.get("id")))
            elif p.get("type") == "tool_result" and isinstance(p.get("tool_use_id"), str):
                results[p["tool_use_id"]] = (p.get("is_error") is True, _text(p.get("content")))
    return calls, results


def _sha12(path):
    """The first 12 hex of the sha256 of the file at path; None when it cannot be read."""
    h = hashlib.sha256()
    try:
        with open(path, "rb") as fh:
            for b in iter(lambda: fh.read(1048576), b""):
                h.update(b)
    except OSError:
        return None
    return h.hexdigest()[:12]


def is_plan(path):
    """Whether the file at path is a plan: at least 2 DONE_WHEN lines in its first PLAN_MAX bytes; a path that is not
    there, or a file that cannot be read, is one. A path that is there and is no file (a folder) is none."""
    if not os.path.lexists(path) or (os.path.islink(path) and not os.path.exists(path)):
        return True
    if not os.path.isfile(path):
        return False
    try:
        with open(path, "rb") as fh:
            text = fh.read(PLAN_MAX).decode("utf-8", "surrogateescape")
    except OSError:
        return True
    return len(DONE_WHEN.findall(text)) >= 2


def unfiled(transcript):
    """The plans, by absolute path in the order first opened, that the transcript opened and no later successful
    planissues run filed as they are now; raises Unread."""
    calls, results = _calls(_entries(transcript))
    first, runs = {}, []
    for k, cwd, name, inp, cid in calls:
        cmd = inp.get("command")
        if name == "Read" and isinstance(inp.get("file_path"), str) and MARKDOWN.search(inp["file_path"]):
            first.setdefault(_abs(inp["file_path"], cwd), k)
        elif name == "Bash" and isinstance(cmd, str):
            for p in _opened(cmd):
                first.setdefault(_abs(p, cwd), k)
            if isinstance(cid, str) and _planrun(cmd):
                runs.append((k, cid))
    out = []
    for path, k in first.items():
        if not is_plan(path):
            continue
        sha = _sha12(path)
        ok = sha is not None and any(
            rk > k and cid in results and not results[cid][0]
            and any(_abs(m.group(1), None) == path and m.group(2) == sha for m in FILED_LINE.finditer(results[cid][1]))
            for rk, cid in runs)
        if not ok:
            out.append(path)
    return out


def gate(f, hi):
    """The refusal text of the Filing f (filing_cause.filing_read), of the hook input hi, by the plan gate; "" for a fix
    issue (a body read, with a `## What happens now` section) and when the session has no plan open that is not
    filed."""
    if not f.refuse and common.has_heading(f.text, "What happens now"):
        return ""
    try:
        plans = unfiled(hi.get("transcript_path"))
    except Unread as e:
        return UNREAD % e
    if not plans:
        return ""
    more = f" (and {len(plans) - 3} more)" if len(plans) > 3 else ""
    return GATE % (", ".join(plans[:3]) + more)
