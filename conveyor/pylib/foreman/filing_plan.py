# SPDX-License-Identifier: Apache-2.0
"""The terminal checks plan and mockup reads against recorded action results. The Claude filing hook's
plan gate is off. Its transcript reader and the terminal share the file checks and ruling rules.

- Opened: a Read tool call of the path, or a Bash call that names the path as an argument of a cat, sed, head, tail,
  less, awk, grep, egrep, fgrep or rg word, or as a source of a cp word (OPENERS), anywhere in the command, or feeds it
  to any command on standard input (`<`), outside a comment and a here-document's body that runs no command
  (filing_heredoc). Only a Markdown path (`.md`, `.markdown`) counts.
- A plan: the file at that path now has at least 2 lines that hold `Done when` as a heading or a bold label
  (DONE_WHEN), in its first PLAN_MAX bytes; a path that no longer exists, or a file that cannot be read, counts as one.
- Filed: a later Bash call that is one plain `<launcher> ask <project> planissues ...` run (_planrun) whose result is
  no error (Claude Code marks a call that ended with an exit other than 0 as one) and whose output has the line
  `Plan filed: <the plan's absolute path> <first 12 hex of its sha256>` that planissues prints after it files
  (commands/parts.sh, FILED_LINE), the path that of the plan opened and the sha that of the file now.
- Dropped: a later Bash call that is one plain `[bash] <launcher> plan-drop <path>` run (_droprun) of the plan's path,
  made absolute against the call's folder, whose result is no error and has the line `plan-drop: <that absolute path>
  is dropped in this session by the owner's yes ...` that plan-drop prints as it ends (DROPPED_LINE): a background
  launch's result has none. plan-drop (drop) ends with exit 0 only on the owner's logged yes, so a dropped plan counts
  as done as a filed one does.
- The transcript is read whole, so a file opened early in a long session still counts (a last line with no line end,
  being written, is skipped). A transcript the hook cannot read, or a line of it that is no JSON object, refuses a
  feature filing (fail closed).

`foreman.sh plan-drop <path>` (drop) lifts the gate for one plan, and only with the owner's yes: in this Foreman's
rulings.jsonl (the log .claude/hooks/ruling-log.sh writes of the owner's picker answers and typed messages), a row of
the session it runs in (common.cc_pid, note.session_of), logged after the time of the transcript entry that first opened
the plan, that is a picker answer (source ask) whose question holds the plan's file name and whose answer starts with
`Drop`, any letter case, or a typed message (source prompt) that holds the file name and the word `drop`. A row's utc
is whole seconds, so a row of the same second as that entry does not count. It writes nothing.

The same transcript reading also serves the Foreman's `ask <project> planissues` (mockup_left, common_filing.ask): a run
with no `--mockup <file>` after its plan file is refused while the session has opened, as above, an `.html` or `.htm`
file over 100 KiB or since removed, unless the owner confirmed this plan has no mockup."""
import glob
import hashlib
import json
import math
import os
import re
import shlex
import sys
import time

from . import common, filing_heredoc, filing_result

# PLAN_MAX: the most of a plan file read, in bytes: the largest plan planissues files (commands/parts.sh).
PLAN_MAX = 1048576
DONE_WHEN = re.compile(r"^(?: {0,3}#{1,6}[ \t]+|[ \t]*(?:[-*+][ \t]+)?\*\*)done when\b", re.IGNORECASE | re.MULTILINE)
# SEARCH: the OPENERS whose first operand is a pattern, not a file (_searched): each (its short options that take a
# value, its long options that take the next word as one). An option missed here only counts one more word as a file.
_GREP = ("ABCDdefm", {"--regexp", "--file", "--after-context", "--before-context", "--context", "--max-count",
                      "--devices", "--directories", "--binary-files", "--label", "--include", "--exclude",
                      "--exclude-from", "--exclude-dir", "--group-separator"})
SEARCH = {"grep": _GREP, "egrep": _GREP, "fgrep": _GREP, "rg": ("ABCEMTdefgjmrt", {
    "--regexp", "--file", "--after-context", "--before-context", "--context", "--max-count", "--max-depth", "--glob",
    "--iglob", "--type", "--type-not", "--type-add", "--type-clear", "--replace", "--encoding", "--threads",
    "--max-columns", "--max-filesize", "--sort", "--sortr", "--pre", "--pre-glob", "--color", "--colors",
    "--ignore-file", "--context-separator", "--field-context-separator", "--field-match-separator",
    "--path-separator", "--dfa-size-limit", "--regex-size-limit", "--engine", "--hostname-bin",
    "--hyperlink-format"})}
OPENERS = {"cat", "sed", "head", "tail", "less", "awk", "cp", *SEARCH}
# SEARCH_FILES: the long options of a search word whose value is a file it reads (as -f is).
SEARCH_FILES = {"--file", "--exclude-from", "--ignore-file"}
# SEARCH_KIN: the starts of the error lines of each search word (egrep and fgrep run grep, which may write them).
_GREP_KIN = ("grep:", "egrep:", "fgrep:")
SEARCH_KIN = {"grep": _GREP_KIN, "egrep": _GREP_KIN, "fgrep": _GREP_KIN, "rg": ("rg:",)}
# EXPANDS: a shell expansion in a word, quotes taken off (`$PWD`, `${x}`, `$(pwd)`, a backquote, a glob, a brace, `~`):
# the shell, not the word, gives the text it stands for (filing_result._may_name).
EXPANDS = re.compile(r"\$\{[^}]*\}|\$\([^)]*\)|\$[A-Za-z0-9_@*#?$!-]*|`[^`]*`|\[[^\]]*\]|\{[^}]*\}|[*?~]")
# OPCHARS: the characters of a shell operator, unquoted (_tokens); REDIR: the redirection that ends an operator run, its
# target the next word (`(<` of `$(<f)` is a parenthesis and then `<`).
OPCHARS = set(";&|<>()`\n")
REDIR = re.compile(r"(?:<<<|<<|<>|<&|<|&>>|&>|>>|>&|>\||>)\Z")
# ANSI: an ANSI-C quoted span (`$'...'`), its text the group, a backslash's character kept in it (`$'a\'b'`).
ANSI = re.compile(r"\$'((?:[^'\\]|\\.)*)'", re.DOTALL)
# LINE_END: the text up to and with the first line break that is no line continuation's (`\` and a line break).
LINE_END = re.compile(r"(?:\\\n|[^\n])*\n")
# FAILED: the start of a Bash result that ended with an exit other than 0, as Claude Code writes it; FAIL_LINE: an
# error line of an OPENERS word (`cat: f: No such file`, `head: cannot open 'f'`, `rg: regex parse error:`).
FAILED = re.compile(r"Exit code ([0-9]+)\n")
FAIL_LINE = re.compile(rf"(?m)^(?:{'|'.join(sorted(OPENERS))}): .*$")
# FILE_FAIL: a whole FAIL_LINE about one file (group 1, as written) that ends with the system's reason for a file it
# could not read (`grep: notes.txt: No such file or directory`, `rg: d/x: Permission denied (os error 13)`). Only one
# whose file the search searched (filing_result.stopped) shows it was past its pattern and options; any other error line
# (`rg: error parsing glob '[: Permission denied': ...`, a pattern file `grep: pats.txt: No such file or directory`)
# is no such sign.
FILE_FAIL = re.compile(rf"(?:{'|'.join(sorted(OPENERS))}): (.+): (?:No such file or directory|Permission denied"
                       r"|Is a directory|Not a directory|Input/output error|Too many levels of symbolic links)"
                       r"(?: \(os error [0-9]+\))?")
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
DROP_WORD = re.compile(r"\bdrop\b", re.IGNORECASE)
NO_MOCKUP_WORDS = re.compile(r"\bno\s+mockup\b", re.IGNORECASE)
# DROPPED_LINE: the line plan-drop (drop) prints when it ends with exit 0, after it read the owner's yes: the plan's
# absolute path. A Bash result with no such line (a background launch's) is no proof that plan-drop ended.
DROPPED_LINE = re.compile(r"^plan-drop: (/.*) is dropped in this session by the owner's yes ", re.MULTILINE)
DROPPED = "plan-drop: %s is dropped in this session by the owner's yes (%s, %s): "
# NAME_BEFORE, NAME_AFTER: the only text a ruling may have beside a file name, or a quoted span (QUOTED) that holds it,
# for it to name that file on its own, an allowlist: before it, the text's start, a space, or an opening bracket; after
# it, closing punctuation ("drop plan.md.", "(plan.md)?") and then a space or the text's end. Any other character
# beside it (other-plan.md, old/plan.md, plan.md.bak, plan.md@example.com, plan.md!draft) makes it part of another name.
NAME_BEFORE = r"(?:(?<=\A)|(?<=[\s(\[]))"
NAME_AFTER = r"(?=[.,;:!?)\]]*(?:\s|\Z))"
# QUOTED: a span in a run of backticks (`x` or ``x``: a whole run, closed by the next whole run of the same length, so
# ``a `b` c`` is one span), straight or curly double quotes, or straight or curly single quotes (a single quote that
# is not an apostrophe: no letter or digit outside it). A quoted span names a file only when all of it, inside its
# quotes (QUOTE_PAIRS, nested ones too), is the file name: a quoted `plan.md draft.md` is one other name, so plan.md
# in it is no name on its own. QUOTE_MARK: every quote mark; one left once the spans are out (an unpaired quote, or a
# quote of a shape QUOTED does not read) refuses every name in the text, bare or quoted, as it may open a quoted name
# the name is part of. An apostrophe between two letters or digits (let's, it’s) is none, nor is one after an s with no
# letter or digit after it (a plural possessive, the reviewers' draft): QUOTED opens no span at a mark after a letter.
# POSSESSIVE: that plural-possessive mark. As it may open or close a shell quote (drafts' plan.md backups' is one other
# name), a name counts beside one only where it stands before every APOSTROPHE in the text (plan.md, the reviewers').
# ODD_BACKSLASH: a backslash with no letter or digit after it, an allowlist: one before a word character (\d+, C:\notes)
# escapes nothing a name can be read through; one before a quote mark (\"), a space (old\ plan.md), a line break or
# anything else may join or end a quoted name, a shape QUOTED does not read.
QUOTED = re.compile(r"(?<!`)(`+)(?!`)(?s:.*?)(?<!`)\1(?!`)|\"[^\"]*\"|“[^“”]*”|(?<!\w)'[^']*'(?!\w)"
                    r"|(?<!\w)‘[^‘’]*’(?!\w)")
QUOTE_PAIRS = {"`": "`", '"': '"', "'": "'", "“": "”", "‘": "’"}
QUOTE_CHARS = "[`\"'“”„‟‘’‚‛«»‹›「」『』〝〞〟＂＇｀´]"
QUOTE_MARK = re.compile(r"(?!(?<=\w)['’](?=\w)|(?<=[sS])['’](?!\w))" + QUOTE_CHARS)
POSSESSIVE = re.compile(r"(?<=[sS])['’](?!\w)")
APOSTROPHE = re.compile(r"['’]")
ODD_BACKSLASH = re.compile(r"\\(?!\w)")
NOYES = ('plan-drop: refused, nothing changed: %s holds no row of session %s logged after %s (when this session first '
         'opened %s) that is a picker answer ("source": "ask") whose question names %s and whose answer starts with '
         '"Drop", or a typed message ("source": "prompt") that holds %s and the word "drop". Ask the owner by the picker '
         'whether to drop the plan, naming %s in the question, then run plan-drop again.')
# HTML: the name of a file the session opened that can be a mockup; MOCKUP_MIN: the size in bytes over which such a
# file, opened, makes a planissues run need --mockup (mockup_left).
HTML = re.compile(r"\.html?\Z", re.IGNORECASE)
MOCKUP_MIN = 100 * 1024
NO_MOCKUP = ('this session opened the HTML file %s, of over 100 KiB or not there now, and this planissues run gives '
             'no mockup. Give the mockup with --mockup <file> after the plan file, and put in '
             'each body that builds part of the mockup a line "Mockup lines: M<a>-<b>, M<c>" of the mockup lines it '
             'builds: ask <project> planissues '
             '<plan-file> --mockup <file> <title 1> <body 1> <title 2> <body 2>... '
             'If the plan has no mockup, open the plan in this session, ask the owner by the picker '
             '"Does the plan `%s` have no mockup?" and run the ask again after a Yes.')
NO_MOCKUP_UNREAD = ('the Foreman cannot read this session\'s transcript (%s), so it cannot tell whether the session '
                    'opened a mockup, and a planissues run with no --mockup <file> is refused. Give the mockup with '
                    '--mockup <file> after the plan file, or tell the owner.')
UNREAD = ('Not run: the filing hook could not read this session\'s transcript (%s), so it cannot tell whether the '
          'session opened a plan that ask <project> planissues has not filed, and a feature issue is refused. A fix issue '
          '(a body with a "## What happens now" section) still goes through. Tell the owner.')


class Unread(Exception):
    """A transcript that is not read; its text says why."""


def _lines(path):
    """[(byte offset, line)] of the whole transcript at path, each a whole line with its line end; raises Unread."""
    if not isinstance(path, str) or not path:
        raise Unread("the hook's input names no transcript")
    if not os.path.isfile(path):
        raise Unread(f"{path}: no such file")
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOCTTY | os.O_NONBLOCK)
    except OSError:
        raise Unread(f"{path}: the file cannot be read") from None
    try:
        # Read to the size it has now: a session goes on writing it, and what it writes after is no part of this read.
        left, out = os.fstat(fd).st_size, []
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
    data, at = b"".join(out), 0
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


def _opened(cmd, kind=MARKDOWN):
    """The paths, as written, whose name kind matches (Markdown by default) that the Bash command cmd names as an
    argument of an OPENERS word (a cp: its sources, not its last argument), or as the target of an input redirection
    (`<`, `<>`) of any command; no other redirection's target counted. The word counts anywhere in the command, not
    only at its start: after a prefix (`LC_ALL=C sed`, `env cat`, `xargs cat`, `timeout 5 cat`) it still opens the
    file, and a word that only looks like one makes the gate refuse more, never less."""
    out, cmds, _muted = _commands(cmd)
    for r in filter(None, map(_reads, cmds)):
        out += r[1] + r[2]
    return [a for a in out if kind.search(a)]


def _reads(w):
    """None for the words w of a command with no OPENERS word; else (its first OPENERS word; the files it reads before
    any operand: a search's pattern and rule files (-f, SEARCH_FILES); its operands that are files (a cp: its sources);
    the pattern files of -f and --file), each path as written, no `-` word."""
    i = next((i for i, x in enumerate(w) if os.path.basename(x) in OPENERS), None)
    if i is None:
        return None
    head, args = os.path.basename(w[i]), w[i + 1:]
    files, pats = [], []
    if head in SEARCH:
        files, args, pats = _searched(SEARCH[head], args)
    elif head == "cp":
        args = args[:-1]
    return head, [a for a in files if not a.startswith("-")], [a for a in args if not a.startswith("-")], pats


def _commands(cmd):
    """(the targets of the input redirections, `<` and `<>`, of the Bash command cmd; the words of each command in it,
    a list mark, pipe or parenthesis ending one; whether any command's standard error may not reach the result, so
    its error lines may be missing: _redirect). The target of any other redirection is no word of a command."""
    out, cmds, words, toks, k, muted, seen = [], [], [], _tokens(cmd), 0, False, {1: True, 2: True}
    while k < len(toks):
        text, op = toks[k]
        k += 1
        if not op:
            words.append(text)
            continue
        r = REDIR.search(text)
        pre = text[:r.start() if r else len(text)]
        if pre and not pre.isdigit():  # a list mark, pipe or parenthesis ends the command
            cmds.append(words)
            muted, words, seen = muted or not seen[2], [], {1: True, 2: True}
        if r:  # `<&` may dup or close stderr (`2<&-`): _redirect reads it as muting
            _redirect(seen, r.group(), int(pre) if pre.isdigit() else None,
                      toks[k][0] if k < len(toks) and not toks[k][1] else None)
        if r and k < len(toks) and not toks[k][1]:
            # A file fed on standard input (`head < f`, `< f head`, `$(<f)`, `<>`) is read by whatever command it
            # feeds; the target of any other redirection (`>`, `<<`, `<<<`, `>&`) is written or no file, not opened.
            if r.group() in ("<", "<>"):
                out.append(toks[k][0])
            k += 1
    cmds.append(words)
    return out, cmds, muted or not seen[2]


def _redirect(seen, op, fd, target):
    """Set in seen, of fd 1 and 2 of a command whether what it writes there reaches the result, what the redirection
    op (REDIR) of fd number fd (None: none written) to the word target (None: none) does. Only a copy of a shown fd
    (`2>&1` while fd 1 reaches the result) keeps one shown; a file, a closed fd (`2>&-`, `2<&-`) or any other target
    hides it, and `&>f`, `&>>f` and `>&f` hide both."""
    if op in ("&>", "&>>") or (op == ">&" and fd is None and not re.fullmatch(r"[0-9]+|-", target or "")):
        seen[1] = seen[2] = False
        return
    n = fd if fd is not None else 0 if op.startswith("<") else 1
    if n in seen:
        seen[n] = op in (">&", "<&") and target in ("1", "2") and seen[int(target)]


def _tokens(cmd):
    """The words of the Bash command cmd, each (text, whether it is an operator): a run of unquoted `;&|<>()`,
    backquotes or line breaks is an operator; a quoted or backslash-escaped one is part of a word, with its quotes
    taken off, so a quoted `>` or `<` is a word and no redirection; `$'...'` is its text with its escapes read, as
    Bash reads it (`$'E\\x4fF'` is EOF: filing_heredoc.ansi), and one whose escapes the reader does not read is `$` and
    its text, with a line break after it as a here-document's delimiter (ANSI). A quote left open ends
    at the command's end. A command substitution in double quotes runs, but in a here-document's delimiter, so its words are read as a command of their own after the command's words. An fd
    number (unquoted digits right before a redirection, not themselves a redirection's target) starts the operator
    (`2>`), as in Bash: `2 >f` and `"2">f` redirect fd 1. As Bash runs neither, a comment (an unquoted `#` that starts
    a word, to the line's end) is no word, and nor is the body of a here-document (filing_heredoc) but for the command
    substitutions in one whose delimiter is not quoted, which run."""
    toks, buf, inword, plain, i, n, subs = [], "", False, True, 0, len(cmd), []  # subs: of each double quote, the
    # commands Bash runs in it, each `$(...)` and backquoted one (filing_heredoc.subs), read after the command's words
    docs, want = [], None  # the here-documents whose bodies start after the next line break; want: one's `-`, its
    # delimiter the next word
    while i < n:
        c = cmd[i]
        if c == "#" and not inword:
            i = n if (e := cmd.find("\n", i)) < 0 else e
        elif m := ANSI.match(cmd, i):  # Bash reads `$'E\x4fF'` as EOF (filing_heredoc.ansi); one whose text the
            # reader cannot know keeps its `$` (EXPANDS: it may name any file) and, as a here-document's delimiter,
            # ends in a line break, as no line can be: the body it ends is read as commands
            s = filing_heredoc.ansi(m[1])
            s = "$" + m[1] + ("\n" if want is not None else "") if s is None else s
            buf, inword, plain, i = buf + s, True, False, m.end()
        elif c in "'\"":
            s, i = _quote(cmd, i, subs, want)
            buf, inword, plain = buf + s, True, False
        elif cmd[i:i + 2] == "\\\n":  # a line continuation: Bash takes both out, so `2\<newline>>` is `2>`
            i += 2
        elif c == "\\":
            buf, inword, plain, i = buf + cmd[i + 1:i + 2], True, False, i + 2
        elif c in " \t" or c in OPCHARS:
            i, want = _split(cmd, i, (buf if inword else None, plain), want, toks, docs)
            buf, inword, plain = "", False, True
        else:
            buf, inword, i = buf + c, True, i + 1
    if inword:
        toks.append((buf, False))
    for s in subs:
        toks += [("\n", True), *_tokens(s)]
    return toks


def _quote(cmd, i, subs, want):
    """(the text, its quotes taken off, of the quote that opens at cmd[i]; the index after it), for _tokens. Of a
    double quote, it ends it past a `"` in a `$(...)` in it (filing_heredoc.dquote), and adds to subs the commands Bash
    runs in it (filing_heredoc.subs) but in a here-document's delimiter (want not None), where Bash runs none."""
    if cmd[i] == "'":
        return _quoted(cmd, i)
    e = filing_heredoc.dquote(cmd, i + 1)
    if want is None:
        subs += filing_heredoc.subs(cmd[i + 1:e])
    return _quoted(cmd[:e], i)[0], e + 1


def _split(cmd, i, word, want, toks, docs):
    """For _tokens, at the unquoted blank or OPCHARS cmd[i] that ends the word word (its text, None when no word is
    open; whether it had no quote): add to toks the word and the operator, and to docs the here-document whose
    delimiter the word is when want (its `-`) is not None; read the here-document bodies that start at the operator's
    line break, and clear docs. Return (the index after them, the new want)."""
    buf, plain = word
    c = cmd[i]
    op, j = _operator(cmd, i) if c in OPCHARS else (c, i + 1)
    fd = buf is not None and plain and c in OPCHARS and re.fullmatch(r"[0-9]+", buf) and REDIR.fullmatch(op) \
        and not (toks and toks[-1][1] and REDIR.search(toks[-1][0]))
    if buf is not None and not fd:
        toks.append((buf, False))
        if want is not None:
            docs.append((buf, plain, want))
        want = None
    if docs and (m := LINE_END.match(cmd, i)) and m.end() < j:  # the operator ends at its line break (not a line
        # continuation's): the bodies start after it
        op, j = _operator(cmd[:m.end()], i)
    if c in OPCHARS:
        toks.append(((buf if fd else "") + op, True))
        want = None
        if (r := REDIR.search(op)) and r.group() == "<<":
            want = cmd[j:j + 1] == "-"
            j += want
        if op.endswith("\n") and docs:
            j, runs = filing_heredoc.heredocs(cmd, j, docs)
            docs.clear()
            for s in runs:
                toks += [*_tokens(s), ("\n", True)]
    return j, want


def _operator(cmd, i):
    """(the run of unquoted operator characters (OPCHARS) that starts at cmd[i], with each line continuation in it
    taken out, as Bash does: `&\\<newline>>` is `&>`; the index after it)."""
    op, j = cmd[i], i + 1
    while j < len(cmd) and (cmd[j] in OPCHARS or cmd[j:j + 2] == "\\\n"):
        op, j = (op, j + 2) if cmd[j] == "\\" else (op + cmd[j], j + 1)
    return op, j


def _quoted(cmd, i):
    """(the text of the quoted span that starts at cmd[i], a ' or ", with its quotes off, the index after it); in
    double quotes a backslash before ", \\, $ or a backquote quotes it, and one before a line break takes both out."""
    qc, buf, i = cmd[i], "", i + 1
    while i < len(cmd) and cmd[i] != qc:
        if qc == '"' and cmd[i:i + 2] == "\\\n":
            i += 2
            continue
        if qc == '"' and cmd[i] == "\\" and cmd[i + 1:i + 2] in ('"', "\\", "$", "`"):
            i += 1
        buf += cmd[i]
        i += 1
    return buf, i + 1


def _searched(opts, args):
    """(the files a search word (SEARCH) of arguments args reads patterns or rules from: -f and SEARCH_FILES values;
    its operands: the pattern, its first operand when no -e or -f (--regexp, --file) gives one, left out, as are the
    values of its options that take one (opts); the pattern files among the first: -f and --file values)."""
    short, long_ = opts
    ops, files, pats, given, i = [], [], [], False, 0
    while i < len(args):
        a = args[i]
        i += 1
        if a == "--":
            ops += args[i:]
            break
        if a.startswith("--"):
            name, eq, val = a.partition("=")
            given = given or name in ("--regexp", "--file")
            if name in long_ and not eq:
                val = args[i] if i < len(args) else ""
                i += 1
            if name in SEARCH_FILES:
                files.append(val)
                pats += [val] if name == "--file" else []
        elif a.startswith("-") and len(a) > 1:
            for j, c in enumerate(a[1:], 1):
                if c in short:  # the rest of the word, or else the next word, is its value
                    given = given or c in "ef"
                    val = a[j + 1:] or (args[i] if i < len(args) else "")
                    i += j == len(a) - 1
                    if c == "f":
                        files.append(val)
                        pats.append(val)
                    break
        else:
            ops.append(a)
    return files, (ops if given else ops[1:]), pats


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
    from . import filing_cause  # filing_cause imports this module

    if not _plain(cmd):
        return False
    w = _words(cmd)
    w = w[1:] if w[:1] and re.fullmatch(r"ASK_LIMIT=[0-9]+", w[0]) else w
    w = w[1:] if w[:1] == ["bash"] else w
    if len(w) < 5 or w[1] != "ask" or not filing_cause.PROJECT.fullmatch(w[2]) or w[3] != "planissues":
        return False
    return _launcher(w[0])


def _launcher(word):
    """Whether the word is the launcher the Foreman's start gives (common_claim.launcher_path)."""
    from . import common_claim

    return os.path.realpath(os.path.expandvars(os.path.expanduser(word))) == os.path.realpath(common_claim.launcher_path())


def _droprun(cmd):
    """The plan path, as written, of the Bash command cmd when it is a plan-drop run whose exit only plan-drop gives:
    `[bash] <launcher> plan-drop <path>`, a _plain command with no `$` in its path; None for any other shape (a list, a
    prefix, a second command, a path that expands), which is no proof of the owner's yes."""
    if not _plain(cmd):
        return None
    w = _words(cmd)
    w = w[1:] if w[:1] == ["bash"] else w
    if len(w) != 3 or w[1] != "plan-drop" or "$" in w[2] or not _launcher(w[0]):
        return None
    return w[2]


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


def _first(calls, kind=MARKDOWN):
    """{absolute path: index of the entry that first opened it}, in the order first opened, of the calls (_calls), each
    a path whose name kind matches (Markdown by default)."""
    first = {}
    for k, cwd, name, inp, _cid in calls:
        cmd = inp.get("command")
        if name == "Read" and isinstance(inp.get("file_path"), str) and kind.search(inp["file_path"]):
            first.setdefault(_abs(inp["file_path"], cwd), k)
        elif name == "Bash" and isinstance(cmd, str):
            for p in _opened(cmd, kind):
                first.setdefault(_abs(p, cwd), k)
    return first


def _options(args):
    return 3 if args[1] == "--mockup" else 1


def check_only(args):
    return args[_options(args)] == "--check"


def filed(path, digest, output):
    return (path, digest[:12]) in FILED_LINE.findall(output)


def original(act):
    args = act["args"]
    i = _options(args)
    return dict(act, args=args[:i] + args[i + 2:]) if args[i] == "--filed" else act


def resuming(history, act, rid):
    args = act["args"]
    i = _options(args)
    if args[i] != "--filed":
        return False
    previous = None
    for row, request in history.evidence():
        if row["kind"] != "result" or "sha256" not in request:
            continue
        old = request["act"]
        if old["verb"] == "planissues" and original(old) == dict(original(act), rulingId=rid):
            previous = old["args"], row["data"]
    if not previous:
        return False
    prior, result = previous
    prefix = prior[i + 1].split(",") if prior[i] == "--filed" else []
    return (bool(result.get("exit")) and bool(prefix or result["refs"])
            and prefix + [r.rsplit("/", 1)[-1] for r in result["refs"]] == args[i + 1].split(","))


def _terminal_reads(history, repo, main):
    from .step import Pause

    first, shown, closed = {}, {}, {}
    for row, value in history.evidence():
        if row["kind"] == "read":
            if not isinstance(value, dict) or "root" not in value:
                raise Pause("Incomplete read history. Check turns.jsonl before filing.")
            if value["root"] != repo:
                continue
            path = os.path.join(main, value["path"])
            if not path.startswith(main + "/") or os.path.normpath(path) != path:
                raise Pause("Check the project path in turns.jsonl before filing.")
            if MARKDOWN.search(path):
                first.setdefault(path, value["utc"])
            elif HTML.search(path):
                shown[path] = max(shown.get(path, 0), value["size"])
        elif row["kind"] == "result" and "sha256" in value and row["data"].get("exit") == 0:
            act = value["act"]
            if act["project"] == repo and act["rulingId"] and act["verb"] in ("planissues", "plan-drop"):
                path = os.path.join(main, act["args"][0])
                closed.update(_closure(path, first.get(path), row["mark"], value))
    return first, shown, closed


def _closure(path, after, mark, request):
    if after is None:
        return {}
    act = request["act"]
    if act["verb"] == "plan-drop":
        return {path: None} if _drop_yes(act, mark, after) else {}
    return {} if check_only(act["args"]) else {path: request["files"][:12]}


def _drop_yes(act, mark, after):
    name = os.path.basename(act["args"][0])
    return any(yes(r, mark, name, after) and r.get("id") == act["rulingId"]
               for r in _rulings(common.FD + "/rulings.jsonl"))


def _ordinary(history, repo, main, verb, args):
    from .. import fences
    from .step import Pause

    if verb == "parts" and args[1] != "--new":
        return
    try:
        bodies = args[1::2] if verb == "card" else args[3::2]
        if all(common.has_heading(common.unfenced(b), "What happens now") for b in bodies):
            return
    except fences.Unparsed as exc:
        raise Pause(str(exc)) from exc
    first, _, closed = _terminal_reads(history, repo, main)
    for path in first:
        if (path not in closed or closed[path] and closed[path] != _sha12(path)) and is_plan(path):
            raise Pause(f"File {path} with planissues or ask the owner to drop it first.")


def _mockup_max():
    from .step import Pause

    path = os.path.join(common.CODE, "commands", "mockup.sh")
    try:
        with open(path, encoding="utf-8") as f:
            rows = [(n, s.rstrip("\n")) for n, s in enumerate(f, 1) if s.startswith("MOCKUP_MAX=")]
        if len(rows) == 1:
            m = re.fullmatch(r"MOCKUP_MAX=(?:\$\(\(([0-9]+(?: \* [0-9]+)*)\)\)|([0-9]+))", rows[0][1])
            if m:
                return math.prod(map(int, (m[1] or m[2]).split(" * ")))
    except (OSError, ValueError) as exc:
        raise Pause(f"Cannot read MOCKUP_MAX from {path}: {exc}") from exc
    lines = ", ".join(str(n) for n, _ in rows) or "none"
    raise Pause(f"{path}: expected one valid MOCKUP_MAX assignment, found on lines {lines}.")


def _local(path, limit):
    from . import files
    from .step import Pause

    try:
        with files._directory(os.path.dirname(path)) as fd, files._open(fd, os.path.basename(path)) as f:
            body = f.read(limit + 1)
    except (OSError, ValueError) as exc:
        raise Pause(f"Check {path} and read it again.") from exc
    if len(body) > limit or files.PRIVATE.search(body.decode("utf-8", "replace")):
        raise Pause(f"Check {path} for private data and the {limit} byte limit.")
    return body


def terminal(history, proposal, argv, rid):
    from .step import Pause

    act, main = proposal["act"], proposal["main"]
    verb, args = act["verb"], act["args"]
    if verb in ("card", "parts"):
        _ordinary(history, act["project"], main, verb, args)
        return None
    first, shown, _ = _terminal_reads(history, act["project"], main)
    if verb == "plan-drop":
        path = os.path.join(main, args[0])
        if path not in first or not rid or not _drop_yes(dict(act, rulingId=rid), history.mark, first[path]):
            raise Pause("After reading the plan, ask the owner to Drop it by name and cite that ruling.")
        return None
    digest = ""
    if verb == "planissues":
        path = os.path.join(main, args[0])
        if path not in first:
            raise Pause("Read the plan in this project before filing.")
        argv[1] = path
        digest = hashlib.sha256(_local(path, PLAN_MAX)).hexdigest()[:12]
        if args[1] != "--mockup":
            why = _mockup(shown, history.mark, path, first[path])
            if why:
                raise Pause(why)
            proposal["files"] = digest
            return None
    index = 2 if verb == "mockup" else 3
    path = os.path.join(main, argv[index])
    if path not in shown:
        raise Pause("Read the mockup in this project before sending it.")
    body = _local(path, _mockup_max())
    proposal["files"] = digest + hashlib.sha256(body).hexdigest()
    argv[index] = "-"
    return body


def unfiled(transcript):
    """The plans, by absolute path in the order first opened, that the transcript opened and no later successful
    planissues run filed as they are now, nor a later successful plan-drop run dropped; raises Unread."""
    calls, results = _calls(_entries(transcript))
    first, runs, drops = _first(calls), [], []
    for k, cwd, name, inp, cid in calls:
        cmd = inp.get("command")
        if name == "Bash" and isinstance(cmd, str) and isinstance(cid, str):
            if _planrun(cmd):
                runs.append((k, cid))
            d = _droprun(cmd)
            if d is not None and cid in results and not results[cid][0] and _abs(d, cwd) in {
                    m.group(1) for m in DROPPED_LINE.finditer(results[cid][1])}:
                drops.append((k, _abs(d, cwd)))
    out = []
    for path, k in first.items():
        if any(dk > k and dp == path for dk, dp in drops) or not is_plan(path):
            continue
        sha = _sha12(path)
        ok = sha is not None and any(
            rk > k and cid in results and not results[cid][0]
            and any(_abs(m.group(1), None) == path and m.group(2) == sha for m in FILED_LINE.finditer(results[cid][1]))
            for rk, cid in runs)
        if not ok:
            out.append(path)
    return out


def _names(text, name):
    """Whether the text names the file name on its own (NAME_BEFORE, NAME_AFTER): not as part of another name
    (other-plan.md or old/plan.md for plan.md), quoted or not (QUOTED: `plan.md draft.md` for plan.md)."""
    # A backslash may escape a quote mark or a space (ODD_BACKSLASH), which QUOTED would read as a span's end or a
    # name's edge: a shape it does not read, so the text names no file. One before a word character (\d+) is none.
    if ODD_BACKSLASH.search(text):
        return False
    out, pos, spots = [], 0, []
    for m in QUOTED.finditer(text):
        inner = m.group()
        while len(inner) >= 2 and QUOTE_PAIRS.get(inner[0]) == inner[-1]:
            inner = inner[1:-1]
        out.append(text[pos:m.start()])
        # A quoted span is a name of its own: a mark in its place that is no boundary keeps a name glued to the
        # span (`draft`plan.md) from standing alone. spots: where each span that is the name stands in the text left.
        if (inner == name and re.search(NAME_BEFORE + r"\Z", text[:m.start()]) is not None
                and re.match(NAME_AFTER, text[m.end():]) is not None):
            spots.append(sum(map(len, out)))
        out.append("\x00")
        pos = m.end()
    text = "".join(out) + text[pos:]
    # A quote mark left (an unpaired «) may open a quoted name that a span which is the name is only part of.
    if QUOTE_MARK.search(text):
        return False
    spots += [m.start() for m in re.finditer(NAME_BEFORE + re.escape(name) + NAME_AFTER, text)]
    # A plural possessive (POSSESSIVE) may open or close a shell quote round the name with another apostrophe:
    # the name counts only before every apostrophe.
    first = APOSTROPHE.search(text) if POSSESSIVE.search(text) else None
    return any(first is None or p < first.start() for p in spots)


def _rulings(log):
    for line in common._read(log).split("\n"):
        try:
            yield json.loads(line)
        except ValueError:
            continue


def yes(row, sid, name, after, *, no_mockup=False):
    """A live ruling after the plan first opened in this session, to drop it or to confirm it has no mockup."""
    from ..cardruns import epoch
    from ..snapshot.jqv import truth

    if not isinstance(row, dict) or row.get("session") != sid or truth(row.get("void")):
        return False
    at = epoch(row.get("utc"))
    a, q = row.get("answer"), row.get("question")
    if at is None or at <= after or not isinstance(a, str):
        return False
    if row.get("source") == "ask":
        if not isinstance(q, str) or not _names(q, name):
            return False
        if no_mockup:
            return NO_MOCKUP_WORDS.search(q) is not None and a[:3].casefold() == "yes"
        return a[:4].casefold() == "drop"
    words = NO_MOCKUP_WORDS if no_mockup else DROP_WORD
    return row.get("source") == "prompt" and _names(a, name) and words.search(a) is not None


def _session():
    """(the id of the Claude Code session this runs in, the paths of its transcripts in run.cc()/projects); ("", [])
    when no Claude Code session runs this (common.cc_pid, note.session_of)."""
    from . import note, run

    pid = common.cc_pid()
    sid = note.session_of(pid) if pid else ""
    if not sid:
        return "", []
    return sid, glob.glob(glob.escape(run.cc()) + "/projects/*/" + glob.escape(sid) + ".jsonl")


# READ_PREFIX: the line number and tab (or arrow) that a Read result puts before each line of the file.
READ_PREFIX = re.compile(r"(?m)^ *[0-9]+(?:\t|→)")


def _shown(calls, results, kind=HTML):
    """{absolute path: the most bytes of it the session was shown} of each file whose name kind matches that a call
    opened (a call with no result counts as one with no error): a Read of it, its line prefixes (READ_PREFIX) not
    counted, or a Bash command that opened it alone (_opened). Of a Bash command that opened two or more, or of a call
    that ended in an error, 0 each. What a call opened is read from the call and its result only (_unread), never from
    the file's state now."""
    shown = {}
    for _k, cwd, name, inp, cid in calls:
        cmd = inp.get("command")
        if name == "Read" and isinstance(inp.get("file_path"), str) and kind.search(inp["file_path"]):
            ps = [inp["file_path"]]
        elif name == "Bash" and isinstance(cmd, str):
            ps = _opened(cmd, kind)
        else:
            continue
        err, text = results.get(cid, (False, ""))
        n = len((READ_PREFIX.sub("", text) if name == "Read" else text).encode("utf-8", "surrogatepass")) \
            if len(ps) == 1 and not err else 0
        skip = _unread(name, ps, text, cmd) if err else set()
        for p in ps:
            if p not in skip:
                a = _abs(p, cwd)
                shown[a] = max(shown.get(a, 0), n)
    return shown


def _unread(name, ps, text, cmd):
    """Of the paths ps (as written) of a call of tool name whose result is an error, with output text, the ones its
    result shows it did not read: all of a Read (an error shows none of the file); of a Bash call, command cmd, each
    that an error line of an OPENERS word (FAIL_LINE) names as its whole file name (filing_result.named), when its
    lines can only be its errors (filing_result.owned); and, when it exited 2 (grep's and rg's error exit), the
    operands of the search that returned the exit, run by its bare name (filing_result.searched_bare), if it stopped
    before them
    (filing_result.stopped), that no other part of cmd reads: a pattern
    or rule file of it, another command, an input redirection. Only the command that returned the exit is judged: the
    last that can exit 2 (filing_result.no_exit_2), as none after it can have returned the 2, whatever list mark,
    pipe or group joins them: it returned the 2, or a command before it did and Bash never ran it. An earlier command's
    output (a file it printed) may hold any line, so its lines prove nothing, and a later one that can exit 2 may have
    run after the search; and only when its error lines reach the result (no command's standard error sent away,
    _redirect; no `-s` or --no-messages), as a search that read its operands and exited 2 then wrote an error that
    shows it went on. Any other path was
    read: a search with no match exits 1, a search that fails on another file (`grep x big.html missing.txt`) read
    the rest, a pattern file (`-f big.html -f missing.txt`) may be read before a later one fails, and a cat that
    fails on a second file read the first."""
    if name == "Read":
        return set(ps)
    lines = FAIL_LINE.findall(text)
    if not isinstance(cmd, str):
        return set()
    kept, cmds, muted = _commands(cmd)
    cmds = [w for w in cmds if w]
    named = filing_result.named(ps, lines, {a for w in cmds for a in w} | set(kept) | set(ps)) \
        if filing_result.owned(lines, text, cmds, muted) else set()
    m = FAILED.match(text)
    if not (lines and m and m.group(1) == "2"):
        return named
    i = len(cmds) - 1
    while i > 0 and filing_result.no_exit_2(cmds[i]):
        i -= 1
    parts = [_reads(w) for w in cmds]
    last, gone = parts[i] if parts and not muted else None, set()
    if last and filing_result.searched_bare(cmds[i], last[0], cmds[:i]) and last[0] in SEARCH_KIN \
            and not filing_result.silenced(last[0], cmds[i]) \
            and filing_result.stopped([ln for ln in lines if ln.startswith(SEARCH_KIN[last[0]])], last[2], last[3]):
        gone = set(last[2])
    for r in filter(None, parts):
        kept += r[1] if gone and r is last else r[1] + r[2]
    return named | {p for p in ps if p in gone and p not in kept}


def _size(path):
    """The size in bytes of the file at path now; None when it is not there or is no file (its size is not known)."""
    try:
        return os.path.getsize(path) if os.path.isfile(path) else None
    except OSError:
        return None


def mockup_left(args):
    """The refusal text of an ask of args that is `planissues` with no `--mockup <file>` after its plan file while the
    session this runs in (_session) has opened an HTML file (_shown) of over MOCKUP_MIN bytes: by its size now or by
    the bytes the transcript shows the session got from it, the larger, so a file made smaller since still counts. One
    that is no file now (removed since) counts too. The owner can confirm this plan has no mockup.
    "" for any other ask, and with no Claude Code session, as none opened a file.
    A session whose transcript is not found or cannot be read refuses
    (fail closed)."""
    if args[:1] != ("planissues",) or args[2:3] == ("--mockup",):
        return ""
    sid, trs = _session()
    if not sid:
        return ""
    try:
        if not trs:
            raise Unread(f"no transcript of session {sid}")
        entries = _entries(max(trs, key=os.path.getmtime))
        calls, results = _calls(entries)
    except (Unread, OSError) as e:
        return NO_MOCKUP_UNREAD % e
    from .watch_idle import stamp

    path = _abs(args[1], os.getcwd()) if len(args) > 1 else ""
    k = _first(calls).get(path)
    after = stamp(entries[k]) if k is not None else None
    return _mockup(_shown(calls, results), sid, path, after)


def _mockup(shown, sid, path, after):
    big = [p for p, n in shown.items() if (s := _size(p)) is None or max(s, n) > MOCKUP_MIN]
    if not big:
        return ""
    name = os.path.basename(path)
    if after is not None and any(yes(row, sid, name, after, no_mockup=True)
                                 for row in _rulings(common.FD + "/rulings.jsonl")):
        return ""
    more = f" (and {len(big) - 3} more)" if len(big) > 3 else ""
    return NO_MOCKUP % (", ".join(big[:3]) + more, name or "<plan-file>")


def drop(args):
    """foreman.sh plan-drop <path>: exit 0, saying so, when this Foreman's rulings.jsonl holds the owner's yes (yes) to
    drop the plan at path, of the session this runs in, logged after its transcript first opened the plan; else 1, with
    what it looked for on stderr. Writes nothing."""
    from . import run
    from .watch_idle import stamp

    path = _abs(args[0], os.getcwd())
    name = os.path.basename(path)
    sid, trs = _session()
    if not sid:
        print("plan-drop: refused: no Claude Code session runs this command; run it in your own session", file=sys.stderr)
        return 1
    if not trs:
        print(f"plan-drop: refused: no transcript of session {sid} in {run.cc()}/projects", file=sys.stderr)
        return 1
    try:
        entries = _entries(max(trs, key=os.path.getmtime))
    except (Unread, OSError) as e:
        print(f"plan-drop: refused: the transcript of session {sid} cannot be read ({e})", file=sys.stderr)
        return 1
    k = _first(_calls(entries)[0]).get(path)
    if k is None:
        print(f"plan-drop: refused: this session has not opened {path}, so no plan gate holds it", file=sys.stderr)
        return 1
    after = stamp(entries[k])
    if after is None:
        print(f"plan-drop: refused: the transcript entry that first opened {path} gives no time", file=sys.stderr)
        return 1
    log = common.FD + "/rulings.jsonl"
    hit = next((r for r in _rulings(log) if yes(r, sid, name, after)), None)
    if hit is None:
        print(NOYES % (log, sid, time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(after)), path, name, name, name),
              file=sys.stderr)
        return 1
    print(DROPPED % (path, hit.get("id"), hit.get("utc"))
          + "feature filings go through again once no other plan this session opened is left unfiled")
    return 0
