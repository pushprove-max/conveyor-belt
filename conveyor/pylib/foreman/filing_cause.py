# SPDX-License-Identifier: Apache-2.0
"""filing-cause.sh: the Foreman's filing checks, on the PreToolUse hook's input (stdin). foreman.sh filing runs the same
checks in its own process (filing._cause). Exit 3, with nothing printed, when its command files no issue (filing_read);
else exit 0, with the refusal text the hook denies the command with on stdout, or nothing when the issue passes.
foreman.sh filing refuses the command when a check stops on an error, as the checks could not be made.

filing_read reads a filing command by an allowlist (filing_shape): one plain command, `gh issue create` with
`--body-file <path>` (or `-F <path>`), or `foreman.sh ask <project> testissue <test file> <title> <body>`. Any other
shape is refused whole (FS_REFUSAL), and its parts are never read. The checks then read the issue's body: the body file
(body_read), or the testissue body word, with its fenced code taken out (pylib/fences.py unfenced()), by the section
reader of common.py (sections()), in this order, the first that fails giving the refusal:
- PLAN: a line that starts (after blanks) with `Plan:`. Only `ask <project> planissues` (conveyor/commands/parts.sh)
  ends a body with it, after it finds each item of the plan in the bodies; a body filed with it by hand skips that check.
- issue_no_cause: a fix issue with no `## Cause` section holding at least 20 real characters (excluding whitespace,
  filing metadata lines and placeholder lines): it has a `## What happens now` section or a `bug` label (`--label bug`,
  `-l foo,bug`, `--label=bug`); `testissue` always files with the pack's type label (`bug` in this pack), so it counts
  as a fix issue too.
- issue_no_design: a `## What to build` section and no `## Design` section holding at least 20 real characters.
- filing_exceptions.issue_no_exceptions: a flat docs rule in `## Done when` with no `Exceptions:` line in `## Design`.
- issue_no_benefit: no line `Benefit: <text>` or `Guards: <text>`, as lib.sh benefit_line asks of `ask <project> card`
  and `testissue`: a direct `gh issue create` goes through no ask.
- filing_donewhen.issue_no_donewhen: the body does not pass its issueform, the Python twin of gh_write's (lib/issueform.sh).
- filing_actions.issue_no_actions: a body with a `Mockup lines:` line and no `## Controls` section that says what each
  control does, or an action no `## Done when` bullet operates.
- The Data check (filing_data.issue_no_data) is not in this chain: it needs the main checkout of the record the command
  files in, so the hook runs it once it has read the records (filing.py _data).
- It also reads `foreman.sh ask <project> card [--release <version>] <title> <body>` (card_words), and gives a card no
  check: the plan gate (filing_plan) is off (owner 2026-12-04).
check_issue.py (`conveyor.sh foreman check-issue`) reads a body file with the same body_read and checks (all
but PLAN); filing_target.py reads the command with the same filing_shape."""
import json
import os
import re
import stat
import subprocess
import sys

from .. import fences
from . import common, filing_actions, filing_donewhen, filing_exceptions, filing_plan

NO_CAUSE = ('Not run: a fix issue needs a "## Cause" section with at least 20 characters of real content (spaces, '
            'placeholders and metadata lines do not count), and this one is missing or too short. Name the source of the '
            'problem, not only what the reader sees. The section holds three things. First, where the bad data or '
            'behaviour comes from and why it is there at all. Second, a place in the code that already solves the same '
            'problem, or that none was found. Third, what the reader sees when the data is stale or missing. Add or fill '
            'in the section and file it again.')
PLAN_LINE = ('Not run: this body has a "Plan:" line, and only ask <project> planissues writes that line, after it finds '
             'each item of the plan in the bodies. File the issues of a plan with ask <project> planissues <plan-file> '
             '<title 1> <body 1> <title 2> <body 2>... and no "Plan:" line in a body. An issue that is not part of a '
             'plan: take the "Plan:" line out of the body and file it again.')
NO_DESIGN = ('Not run: an issue with a "## What to build" section needs a "## Design" section with at least 20 characters '
             'of real content (spaces, placeholders and metadata lines do not count), and this one is missing or too '
             'short. The section decides what "## What to build" leaves open, so the builder does not choose it. It names '
             'four things. First, where each new piece of data is kept (the file or record) and its key. Second, each '
             'limit as a number with its unit. Third, the one place that reads it. Fourth, each choice made where the '
             'text says "for example" or "A or B". Add or fill in the section and file the issue again.')
NO_BENEFIT = ('Not run: each issue you file needs a line "Benefit: <the live case it fixes, or the gain as measured>" or '
              '"Guards: <the risk>", and this one has none. The benefit hold reads that line to know why the issue is '
              'worth building. Add the line to the body and file it again.')
FS_REFUSAL = ("Not run: the filing hook reads only one plain filing command, and this one has %s. Write the issue body to "
              "a temp file first. Then file it with one command, with nothing before or after it: gh issue create --title "
              "'<title>' --body-file <path>. A test file's issue is filed as foreman.sh ask <project> testissue <test file> "
              "<title> <body>, each word in plain quotes. You can check the body file first with conveyor.sh foreman "
              "check-issue <path>.")
FS_WHY = ("Not run: {why}: {part}. If this command files no issue, pass a plain address (or remove the unreadable part) "
          "and run it again. To file an issue, write the body to a temp file first, then run gh issue create --title "
          "'<title>' --body-file <path>.")
FS_UNREAD = ("Not run: the body file was not read (%s), so its sections could not be checked. Write the body to a file in "
             "the temp folder or in the repository, and file it with gh issue create --title '<title>' --body-file "
             "<path>.")
# BODY_MAX: the largest body file body_read reads, in bytes.
BODY_MAX = 262144
CLAUDE_PARENTS = ("/private/tmp", "/tmp")
# The blanks of bash's [[:space:]], in the C locale.
SP = " \t\n\v\f\r"
# FILING_TI: a `testissue` word after `ask <project>` or a conveyor.sh word, in a command's card_text (its quote marks
# taken out, a search command's words left out).
FILING_TI = re.compile(rf"(?:^|[{SP};&|])(?:ask[{SP}]+[^{SP}]+|[^{SP};&|]*conveyor\.sh)[{SP}]+testissue(?:[{SP}]|\Z)")
# FILING_CARD: a `card` word after `ask <project>`, in a command with its quote marks taken out.
FILING_CARD = re.compile(rf"(?:^|[{SP};&|])ask[{SP}]+[^{SP}]+[{SP}]+card(?:[{SP}]|\Z)")
# SEARCH_TOOLS: the first words of a search command, whose words are text it looks for (card_text). git grep is left
# out: its -O option runs a shell command. The plan gate's search words (filing_plan.SEARCH) are the one list.
SEARCH_TOOLS = tuple(filing_plan.SEARCH)
PLAN = re.compile(r"^[ \t]*Plan:", re.MULTILINE)
BENEFIT = re.compile(r"^[ \t]*(?:Benefit|Guards):[ \t]*[^" + SP + "]", re.MULTILINE)
# Minimum non-whitespace, non-placeholder, non-metadata characters required in ## Cause and ## Design.
SECTION_MIN = 20
META_LINE = re.compile(r"^(?:Benefit|Guards|Depends on|Labels|Mockup lines|Plan|Release fix):")
LIST_MARK = re.compile(r"^(?:[-*+]|[0-9]+[.)])(?:\s+|$)")
STUB_LINE = re.compile(
    r"^(?:(?:todo|tbd|fixme|xxx)(?:[^\w].*)?|n/a|\.{3,}|…|-{3,}|<[^>]*>|\[[^\]]*\])[*_`~]*[.:]?$",
    re.IGNORECASE,
)
REPO = re.compile(r"[A-Za-z0-9._-]+/[A-Za-z0-9._-]+")
PROJECT = re.compile(r"[A-Za-z0-9._-]+")
# The characters that start a shell construct strict_words does not read, outside a quote.
BAD = set("\n|;&<>$`(){}*?[]~")
# The glob characters of BAD.
GLOB = set("*?[]")


class Refused(Exception):
    """A command filing_shape does not read; its text names what was refused."""


class Unread(Exception):
    """A body file body_read does not read; its text, which starts with the path as given, says why."""


def sw_bad(c, nxt, after):
    """The construct an unquoted character c starts (a `$`, a backquote or a backslash in a "..." quote too), with the
    one after it and the one after that."""
    if c == "|":
        return "a command list (||)" if nxt == "|" else "a pipe (|)"
    if c == "&":
        return "a command list (&&)" if nxt == "&" else "a background job or a redirection (&)"
    if c == "<":
        if nxt + after == "<<":
            return "a here-string (<<<)"
        return {"<": "a here-document (<<)", "(": "a process substitution (<(...))"}.get(nxt, "a redirection (<)")
    if c == ">":
        return {"(": "a process substitution (>(...))", "|": "a redirection (>|)"}.get(nxt, "a redirection (>)")
    if c == "$":
        return {"(": "a command substitution ($(...))", "'": "a $'...' quote"}.get(nxt, "an expansion ($)")
    if c in "()":
        return f"a subshell or a group ({c})"
    if c in "{}":
        return f"a brace ({c})"
    return {";": "a command list (;)", "\n": "a line break, which starts a second command",
            "`": "a command substitution (`...`)", "\\": "a backslash (\\)", "~": "a tilde (~)",
            "#": "a comment (#)"}.get(c, f"a glob ({c})")


def strict_words(s, glob=False):
    """The words of the command s as Bash gives them to its program, when it is one plain command: words of plain
    characters, '...' quotes (their text as written, line breaks too) and "..." quotes with no `$`, backquote or
    backslash in them, apart by blanks; a backslash before a line break (a line continuation) is dropped, as Bash drops
    it. Raises Refused naming the first construct of any other kind, in the order written (sw_bad). With glob, a glob
    character (GLOB) is a plain one, the word kept as written: for a search's words alone (_part_words), whose file
    names a glob gives run nothing."""
    words, w, on, i, n = [], "", False, 0, len(s)
    while i < n:
        c = s[i]
        if c in " \t":
            if on:
                words.append(w)
            w, on, i = "", False, i + 1
        elif c in "'\"":
            r = _quoted(s, i)
            w, on, i = w + r, True, i + len(r) + 2
        elif c == "\\":
            if s[i + 1:i + 2] != "\n":
                raise Refused(sw_bad("\\", "", ""))
            i += 2
        elif c == "#" and not on:
            raise Refused(sw_bad("#", "", ""))
        elif c in BAD and not (glob and c in GLOB):
            raise Refused(sw_bad(c, s[i + 1:i + 2], s[i + 2:i + 3]))
        else:
            w, on, i = w + c, True, i + 1
    if on:
        words.append(w)
    return words


def _quoted(s, i):
    """The text of the quote that opens at s[i] ('...' as written; "..." with no `$`, backquote or backslash in it);
    raises Refused for a quote left open, or for one of those in a "..." quote."""
    c = s[i]
    end = s.find(c, i + 1)
    if end < 0:
        raise Refused(f"a quote left open ({c})")
    r = s[i + 1:end]
    k = next((j for j, x in enumerate(r) if x in "$`\\"), -1) if c == '"' else -1
    if k >= 0:
        raise Refused(sw_bad(r[k], r[k + 1:k + 2], ""))
    return r


class Shape:
    """What filing_shape read: kind (gh or testissue), file (the --body-file path, as written), repo (the -R value),
    title (gh's --title value), project (testissue's), ti (a testissue), bug (a label `bug`) and words (strict_words)."""

    def __init__(self, words):
        self.kind = self.file = self.repo = self.title = self.project = ""
        self.ti = self.bug = False
        self.words = words


def filing_shape(cmd, body=True):
    """The Shape of cmd when it is, word for word (strict_words), one of the two filing commands the hook reads: `gh
    issue create` with only these options, each as `<option> <value>` or (a long one) `<option>=<value>`: --title/-t,
    --label/-l, --assignee/-a, --milestone/-m, --project/-p, --repo/-R (once, as owner/name) and --body-file/-F (once,
    not `-`, which is stdin); or `[bash] [<path>/]foreman.sh ask <project> testissue <test file> <title> <body>`. With
    body False (filing_target, which reads only where it files) a gh command with no --body-file is read too. bug is a
    label `bug` (one item of a comma list, in any letter case, as GitHub reads a label). Else raises Refused naming
    what was refused: an inline body (`--body`, `-b`), any other option or word, or a construct strict_words refused."""
    sw = strict_words(cmd)
    return _gh_shape(Shape(sw), body) if sw[:1] == ["gh"] else _testissue_shape(Shape(sw))


def _gh_shape(sh, body):
    """filing_shape of a command whose first word is gh."""
    sw, n = sh.words, len(sh.words)
    if sw[1:3] != ["issue", "create"]:
        raise Refused(f"a gh command that is not gh issue create (gh {' '.join(sw[1:3])})"[:200])
    sh.kind, i = "gh", 3
    while i < n:
        w, i = sw[i], i + 1
        if w in ("--body", "-b") or w.startswith("--body=") or (w.startswith("-b") and len(w) > 2):
            raise Refused(f"an inline body ({w[:40]}), which the hook does not read")
        if w.startswith("--") and "=" in w[3:]:
            o, v = w.split("=", 1)
        elif re.fullmatch(r"-[A-Za-z]|--[A-Za-z].*", w, re.DOTALL):
            if i >= n:
                raise Refused(f"the option {w} with no value")
            o, v, i = w, sw[i], i + 1
        else:
            raise Refused(f"a word that is no option of gh issue create the hook reads ({w[:80]})")
        _gh_option(sh, o, v)
    if body and not sh.file:
        raise Refused("no --body-file")
    return sh


def _body_file(sh, v):
    """Reads the value v of --body-file into the Shape sh; raises Refused for a second, a stdin or an empty one."""
    if sh.file:
        raise Refused("a second --body-file")
    if v == "-":
        raise Refused("a body read from stdin (--body-file -)")
    if not v:
        raise Refused("an empty --body-file")
    sh.file = v


def _gh_option(sh, o, v):
    """Reads the option o of gh issue create, with its value v, into the Shape sh; raises Refused for one it does not
    read."""
    if o in ("--body-file", "-F"):
        _body_file(sh, v)
    elif o in ("--repo", "-R"):
        if sh.repo:
            raise Refused("a second --repo")
        if not REPO.fullmatch(v):
            raise Refused(f"a repository that is not owner/name ({v[:80]})")
        sh.repo = v
    elif o in ("--label", "-l"):
        sh.bug = sh.bug or ",bug," in "," + v.lower().replace(" ", "") + ","
    elif o in ("--title", "-t"):
        sh.title = v
    elif o not in ("--assignee", "-a", "--milestone", "-m", "--project", "-p"):
        raise Refused(f"an option the hook does not read ({o[:40]})")


def _testissue_shape(sh):
    """filing_shape of any command whose first word is not gh: `[bash] [<path>/]foreman.sh ask <project> testissue
    <test file> <title> <body>`."""
    sw, n = sh.words, len(sh.words)
    i = 1 if sw[:1] == ["bash"] else 0
    at = sw[i:i + 4] + [""] * 4
    if not ((at[0] == "foreman.sh" or at[0].endswith("/foreman.sh")) and at[1] == "ask" and at[3] == "testissue"):
        raise Refused(f"a command that is neither gh issue create nor foreman.sh ask <project> testissue "
                      f"({' '.join(sw[:i + 4])})"[:240])
    if not PROJECT.fullmatch(at[2]):
        raise Refused(f"a project name that is not one plain word ({at[2][:80]})")
    if n - i - 4 != 3:
        raise Refused(f"a testissue with {n - i - 4} words after it, not its test file, title and body")
    sh.kind, sh.project, sh.ti = "testissue", at[2], True
    return sh


def _devino(st):
    return st.st_dev, st.st_ino


def _enter(d):
    """chdir into the folder d (`cd -P`); the one step of _at the tests run a change of the folder around."""
    os.chdir(d)


def _devino_at(name):
    """The device and inode of name in the folder this is in, not followed if a link; None when it is not there."""
    try:
        return _devino(os.stat(name, follow_symlinks=False))
    except OSError:
        return None


def _dirpath(p):
    """The folder p, all its links resolved, as getcwd names it from inside it; else p made absolute and normal (as
    `realpath -m` names a folder that is not there)."""
    keep = os.open(".", os.O_RDONLY)
    try:
        os.chdir(p)
        return os.getcwd()
    except OSError:
        return os.path.normpath(os.path.join(os.getcwd(), p))
    finally:
        os.fchdir(keep)
        os.close(keep)


def _safe(allowed):
    """0 when the folder this is in, or one above it, is an allowed folder (by device and inode, read as the walk up by
    `..` reaches it), and each folder below that one is the user's own and writable by no other user (no group or other
    write bit; also not when its group is the user's own: that group can have other members, as staff on macOS has): a
    folder another user can write to, a parent of the body path they control, can be moved out of the allowed folder,
    or be given a file from outside, after the check. (2, None) when the walk reaches the root (/) first; (3, the path
    of the folder) when a folder is another user's or writable by one; (1, None) when a folder cannot be read. The
    folder this is in is left as it was."""
    ok = set()
    for a in allowed:
        try:
            ok.add(_devino(os.stat(a, follow_symlinks=False)))
        except OSError:
            pass
    start = os.open(".", os.O_RDONLY)
    fd = os.dup(start)
    try:
        s = os.fstat(fd)
        for _ in range(256):
            if _devino(s) in ok:
                return 0, None
            if s.st_uid != os.geteuid() or s.st_mode & 0o022:
                os.fchdir(fd)
                bad = os.getcwd()
                os.fchdir(start)
                return 3, bad
            up = os.open("..", os.O_RDONLY, dir_fd=fd)
            os.close(fd)
            fd = up
            u = os.fstat(fd)
            if _devino(u) == _devino(s):
                return 2, None
            s = u
        return 1, None
    except OSError:
        return 1, None
    finally:
        os.close(fd)
        os.close(start)


def _scratch(path):
    for parent in CLAUDE_PARENTS:
        if path.startswith(parent + "/"):
            folder, slash, _ = path[len(parent) + 1:].partition("/")
            if slash and re.fullmatch(r"claude-[0-9]+", folder):
                return parent + "/" + folder
    return ""


def _at(d, name, allowed):
    """(rc, device and inode of <name> in <d> or None, its path (the folder it is in, and its name there), the folder
    _safe refused): a <name> that is a link is followed, a folder at a time, up to 40 links. The folder is resolved and
    checked, and the inode read, from inside it: all name that one folder, whatever a link in the path names before or
    after. rc 1 when a folder cannot be entered or the name is no file name, else _safe's. The folder this runs in is
    set back after."""
    keep = os.open(".", os.O_RDONLY)
    try:
        _enter(d)
        n = 0
        while os.path.islink(name) and n < 40:
            n += 1
            t = os.readlink(name)
            if not t:
                return 1, None, "", None
            if "/" in t:
                os.chdir(t[:t.rindex("/")] + "/")
            name = t.rsplit("/", 1)[-1]
        if name in ("", ".", ".."):
            return 1, None, "", None
        path = os.getcwd().rstrip("/") + "/" + name
        # Checked before the inode is read: once each folder up to the allowed one is the user's alone, no other user
        # can move it or put a file in it, so the file read by name is one the user put in the allowed folder.
        # Check the scratch folder itself, even when it is TMPDIR.
        scratch = _scratch(path)
        rc, bad = _safe([os.path.dirname(scratch)] if scratch else allowed)
        if rc == 1:
            return 1, None, "", None
        return rc, _devino_at(name), path, bad
    except OSError:
        return 1, None, "", None
    finally:
        os.fchdir(keep)
        os.close(keep)


def _upto(fd, limit):
    """What the file open on fd holds from where it is, up to limit bytes, read by no more."""
    out = []
    while limit > 0:
        b = os.read(fd, min(limit, 65536))
        if not b:
            break
        out.append(b)
        limit -= len(b)
    return b"".join(out)


def body_read(p, root):
    """The issue body in the file p (a CRLF line end read as LF, its NULs and last line breaks out, as bash reads it),
    or raises Unread, whose text, why it read none, starts with p as given. The file is opened first, and each check is
    of the file it opened: after the open, its folder is resolved from inside it (_at), and a path, or a link, that ends
    outside $TMPDIR (/tmp when unset), root (the repository) and the user's Claude scratch folder is refused,
    and so is a file in a folder below them that is another user's or writable by another user
    (_safe), a file whose device and inode are not those of the file open, as named in that folder (a link changed
    between the open and the check) or, after the read, as the path names it then (a link changed during the check: gh
    opens the path again), a file that is no readable regular file, and one over BODY_MAX bytes, counted in the one
    read of the open file, which stops one byte past the limit. The checks cover the file only at hook time: gh opens
    the path again after the hook ends, so a swap of the path or a rewrite of the file in place after the last check
    still reaches gh. No check of the path can close that gap: only a hook that changed the command to a copy of the
    checked body could, and this one does not."""
    if not os.path.exists(p):
        raise Unread(f"{p}: no such file")
    # Checked before the open too: opening a FIFO for read waits for a writer.
    if not os.path.isfile(p):
        raise Unread(f"{p}: not a regular file")
    try:
        fd = os.open(p, os.O_RDONLY | os.O_NOCTTY | os.O_NONBLOCK)
    except OSError:
        raise Unread(f"{p}: the file cannot be read") from None
    try:
        return _body_open(p, root, fd)
    finally:
        os.close(fd)


def _body_open(p, root, fd):
    """body_read's checks of the file open on fd as p, and its read."""
    d, name = (p[:p.rindex("/")] + "/", p.rsplit("/", 1)[1]) if "/" in p else (".", p)
    tmp = _dirpath(os.environ.get("TMPDIR") or "/tmp")
    root = _dirpath(root) if root else ""
    rc, ino, path, bad = _at(d, name, [tmp] + ([root] if root else []))
    if rc == 1:
        raise Unread(f"{p}: the path cannot be resolved")
    given = _scratch(os.path.abspath(p))
    scratch = _scratch(path)
    if given or scratch:
        own = f"claude-{os.geteuid()}"
        # On macOS /tmp names /private/tmp. Resolve only the parent so a linked scratch folder cannot escape.
        parent, folder = os.path.split(given)
        if os.path.basename(scratch) != own or (given and scratch != _dirpath(parent) + "/" + folder):
            raise Unread(f"{p}: refused: use a file inside your Claude scratch folder ({own})")
    if rc == 2 or not (scratch or path.startswith(tmp + "/") or (root and path.startswith(root + "/"))):
        raise Unread(f"{p}: refused: the file resolves to {path}, which is outside the temp folder {tmp}"
                     + (f" and the repository {root}" if root else "") + " and your Claude scratch folder")
    if rc == 3:
        raise Unread(f"{p}: refused: the folder {bad}, on the way from the file to an allowed folder, is "
                     "another user's or writable by another user, who could move it or put a file in it")
    changed = f"{p}: refused: the file changed while it was read (the path no longer names the file opened)"
    st = os.fstat(fd)
    if not stat.S_ISREG(st.st_mode) or ino is None or _devino(st) != ino:
        raise Unread(changed)
    try:
        data = _upto(fd, BODY_MAX + 1)
    except OSError:
        raise Unread(f"{p}: the file cannot be read") from None
    # The read stops one byte past the limit; the size it names is the open file's.
    if len(data) > BODY_MAX:
        size = os.fstat(fd).st_size
        raise Unread(f"{p}: refused: the file is {size if size > BODY_MAX else f'more than {BODY_MAX}'} bytes, over the "
                     f"limit of {BODY_MAX} bytes")
    # Checked last, by the path as given, opened as gh opens it again after the hook: a link in it changed during the
    # check, to point out of the allowed folders, is refused here, not sent to gh.
    if _opened_again(p) != ino:
        raise Unread(changed)
    return data.decode("utf-8", "surrogateescape").replace("\0", "").rstrip("\n").replace("\r\n", "\n")


def _opened_again(p):
    """The device and inode of the file the path p names now, opened as gh opens it (a FIFO is not opened: it waits for a
    writer); None when it is no regular file or cannot be opened."""
    if not os.path.isfile(p):
        return None
    try:
        fd = os.open(p, os.O_RDONLY | os.O_NOCTTY | os.O_NONBLOCK)
    except OSError:
        return None
    try:
        return _devino(os.fstat(fd))
    finally:
        os.close(fd)


class Filing:
    """What filing_read read: refuse (the refusal text of a command the hook does not read, of a body file it cannot
    read, or of a body the fence reader refuses), dw (the issue's body as gh is given it), text (dw with its fenced
    blocks out), ti, bug, title and repo (filing_shape), card (an `ask <project> card`, which only the plan gate reads)
    and hi (the hook input)."""

    def __init__(self):
        self.refuse = self.dw = self.text = self.title = self.repo = ""
        self.ti = self.bug = self.card = False
        self.hi = {}


def card_words(cmd):
    """The body of `[bash] [<path>/]foreman.sh ask <project> card [--release <version>] <title> <body>`, read word for
    word (strict_words); raises Refused naming what was refused."""
    sw = strict_words(cmd)
    i = 1 if sw[:1] == ["bash"] else 0
    at = sw[i:i + 4] + [""] * 4
    if not ((at[0] == "foreman.sh" or at[0].endswith("/foreman.sh")) and at[1] == "ask" and at[3] == "card"):
        raise Refused(f"a command that is not foreman.sh ask <project> card ({' '.join(sw[:i + 4])})"[:240])
    rest = sw[i + 4:]
    if len(rest) != (4 if rest[:1] == ["--release"] else 2):
        raise Refused(f"a card with {len(rest)} words after it, not its title and body (after --release <version>)")
    return rest[-1]


def _is_card(cmd):
    """Whether card_words reads the command cmd."""
    try:
        card_words(cmd)
    except Refused:
        return False
    return True


def _command_parts(cmd, seps=None):
    """The commands of cmd, cut at each `;`, `&&`, `||`, `|` and line break outside a quote (dropping an unquoted `\\`
    before a line break, as Bash drops a line continuation); None when a part is blank, a quote has no end, or an
    unsupported backslash appears outside single quotes. When seps is a list, each delimiter is appended to it."""
    parts, cur, q, i, n = [], "", "", 0, len(cmd)
    while i < n:
        c = cmd[i]
        if q:
            if q == '"' and c == "\\":
                return None
            q = "" if c == q else q
        elif c in "'\"":
            q = c
        elif c == "\\":
            if cmd[i + 1:i + 2] != "\n":
                return None
            i += 2
            continue
        elif c in ";\n|" or cmd[i:i + 2] == "&&":
            sep = cmd[i:i + 2] if cmd[i:i + 2] in ("&&", "||") else c
            if seps is not None:
                seps.append(sep)
            parts.append(cur)
            cur, i = "", i + len(sep)
            continue
        cur, i = cur + c, i + 1
    parts.append(cur)
    return None if q or not all(p.strip() for p in parts) else parts


# SEARCH_REDIR: the stream redirections a search command (SEARCH_TOOLS) may end with in card_text, each after a blank:
# `2>/dev/null`, `>/dev/null`, `2>&1` (a digit or none, `>` or `>>`). They send its output somewhere and run nothing.
SEARCH_REDIR = re.compile(r"(?:[ \t]+[0-9]?>>?(?:&[0-9]|[ \t]*/dev/null))+[ \t]*\Z")


def _part_words(p):
    """strict_words of the command p; a search command (SEARCH_TOOLS) is read without the SEARCH_REDIR it ends with,
    and with its globs (a file glob, `docs/*.md`) as plain characters. Raises Refused for any other shape strict_words
    refuses."""
    try:
        return strict_words(p)
    except Refused:
        ws = strict_words(SEARCH_REDIR.sub("", p), glob=True)
        if ws[:1] and ws[0] in SEARCH_TOOLS:
            return ws
        raise


def card_text(cmd):
    """The text of cmd that FILING_CARD and FILING_TI search: the words of its commands with each search command (SEARCH_TOOLS)
    left out, when each command reads word for word (strict_words; a search may end with SEARCH_REDIR and name a file
    glob: _part_words), as a search's
    words are text it looks for, never a command. In any other shape (a comment, an expansion, a heredoc, a backslash), cmd with its quote marks taken out,
    so every word is still searched. files.jq's searches is not used: it finds a search by a pattern over the text, so
    it takes a `grep` in a comment or in a quote for a command and hides the words after it."""
    parts = _command_parts(cmd.strip())
    try:
        words = [_part_words(p) for p in parts] if parts else None
    except Refused:
        words = None
    if words is None:
        return re.sub("[\"']", "", cmd)
    return " ".join(w for ws in words if ws[0] not in SEARCH_TOOLS for w in ws)


def _card_read(hi, cmd):
    """The Filing of an `ask <project> card` command, for the plan gate alone."""
    f = Filing()
    f.card, f.hi = True, hi
    try:
        f.dw = card_words(cmd)
    except Refused as e:
        f.refuse = FS_REFUSAL % e
        return f
    try:
        f.text = common.unfenced(f.dw)
    except fences.Unparsed as e:
        f.refuse = common.UNFENCED_WHY % e
    return f


def hook_command(raw):
    """The hook input raw as a JSON object ({} for another value), and its command (`.tool_input.command // ""`); None
    when it does not read, or its command is no string."""
    try:
        hi = json.loads(raw)
    except ValueError:
        return None
    hi = hi if isinstance(hi, dict) else {}
    cmd = hi.get("tool_input")
    cmd = cmd.get("command") if isinstance(cmd, dict) else None
    if cmd is None or cmd is False:
        cmd = ""
    return (hi, cmd) if isinstance(cmd, str) else None


def files(raw, strict=False):
    """Whether the hook input files an issue, by files.jq (foreman.sh filing and filed, the plugin's filing-hook.sh);
    with strict, by its strict read, which keeps only what shows a filing (filed, for an output that links none)."""
    try:
        r = subprocess.run(["jq", "-e", *(["--arg", "strict", "1"] if strict else []), "-f", os.path.join(common.FHERE, "files.jq")],
                           input=(raw + "\n").encode("utf-8", "surrogateescape"), stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, check=False)
    except OSError:
        return False
    return r.returncode == 0


def files_why(raw):
    """(part, why) from files.jq --arg why 1 when the command stayed a possible filing for a non-gh reason (such as a
    curl with a computed address or -K config), else None (a gh filing keeps FS_REFUSAL as today)."""
    try:
        r = subprocess.run(["jq", "-c", "--arg", "why", "1", "-f", os.path.join(common.FHERE, "files.jq")],
                           input=(raw + "\n").encode("utf-8", "surrogateescape"), stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, check=False)
    except OSError:
        return None
    if r.returncode != 0:
        return None
    try:
        got = json.loads(r.stdout.decode("utf-8", "surrogateescape"))
    except ValueError:
        return None
    if isinstance(got, dict) and got.get("kind") == "other" and got.get("part") and got.get("why"):
        return str(got["part"])[:240], str(got["why"])
    return None


def filing_read(raw):
    """The Filing of the hook input raw; None when its command files no issue (files(), and no FILING_TI) and orders no
    card (FILING_CARD, outside a search's quoted pattern: _card_read). A relative
    body file is read from the hook input's cwd (this one's folder when it gives none). The repository body_read allows
    is CONVEYOR_MAIN, the main checkout, as in check_issue (only temp and Claude scratch when unset), never the
    checkout or folder the command runs in: a linked worktree, or a folder outside git, is not the project's
    repository."""
    got = hook_command(raw)
    if got is None:
        return None
    hi, cmd = got
    bare = re.sub("[\"']", "", cmd)
    # A command that reads word for word as a card (card_words) runs that one ask and nothing else, so it is a card
    # whatever its quoted body says: a body that quotes `ask <project> testissue` or `gh issue create` files no issue.
    if FILING_CARD.search(bare) and _is_card(cmd):
        return _card_read(hi, cmd)
    # A search's words (card_text) file no test issue either: `rg 'conveyor.sh testissue' f` is no filing.
    if not FILING_TI.search(card_text(cmd)) and not files(raw):
        # A search's words (card_text) order no card: `grep -F 'ask alpha card' f` is no filing.
        return _card_read(hi, cmd) if FILING_CARD.search(card_text(cmd)) else None
    f = Filing()
    f.hi = hi
    try:
        sh = filing_shape(cmd)
    except Refused as e:
        found = files_why(raw)
        if found is not None:
            part, why = found
            q = f'"{part}"' if "`" in part else f"`{part}`"
            f.refuse = FS_WHY.format(why=why, part=q)
        else:
            f.refuse = FS_REFUSAL % e
        return f
    f.ti, f.bug, f.title, f.repo = sh.ti, sh.bug, sh.title, sh.repo
    if sh.kind == "testissue":
        f.dw = sh.words[-1]
    else:
        d = hi.get("cwd")
        d = d if isinstance(d, str) and d else os.getcwd()
        try:
            f.dw = body_read(sh.file if sh.file.startswith("/") else d + "/" + sh.file, os.environ.get("CONVEYOR_MAIN", ""))
        except Unread as e:
            f.refuse = FS_UNREAD % e
            return f
    # A body the fence reader refuses is refused whole, with the line it names: its sections cannot be read.
    try:
        f.text = common.unfenced(f.dw)
    except fences.Unparsed as e:
        f.refuse = common.UNFENCED_WHY % e
    return f


def _section_chars(lines):
    """Non-whitespace characters in lines, excluding filing metadata lines and placeholder lines."""
    total = 0
    for ln in lines:
        s = ln.strip()
        if not s or META_LINE.match(s):
            continue
        body = LIST_MARK.sub("", s).strip("*_`~")
        if not body or STUB_LINE.match(body):
            continue
        total += len(re.sub(r"\s+", "", ln))
    return total


def _has_section_content(secs, title):
    """Whether secs (from common.sections) has a section named title holding at least SECTION_MIN real characters."""
    return any(_section_chars(ls) >= SECTION_MIN for n, ls in secs if n == title)


def issue_no_cause(text, fix):
    """Whether text (a body with its fences out) is a fix issue (fix: a testissue or a `bug` label; or a `## What
    happens now` section) with no `## Cause` section holding at least SECTION_MIN real characters."""
    secs = common.sections(text)
    if not (fix or any(n == "What happens now" for n, _ in secs)):
        return False
    return not _has_section_content(secs, "Cause")


def issue_no_design(text):
    """Whether text has a `## What to build` section and no `## Design` section holding at least SECTION_MIN real
    characters."""
    secs = common.sections(text)
    if not any(n == "What to build" for n, _ in secs):
        return False
    return not _has_section_content(secs, "Design")


def issue_no_benefit(text):
    """Whether text has no line that starts (after blanks) with `Benefit:` or `Guards:` and some text."""
    return not BENEFIT.search(text)


def verdict(f):
    """The refusal text of the Filing f, the first check that fails giving it; "" when the issue passes."""
    if f.refuse:
        return f.refuse
    if PLAN.search(f.text):
        return PLAN_LINE
    if issue_no_cause(f.text, f.ti or f.bug):
        return NO_CAUSE
    if issue_no_design(f.text):
        return NO_DESIGN
    why = filing_exceptions.issue_no_exceptions(f.text)
    if why:
        return why
    if issue_no_benefit(f.text):
        return NO_BENEFIT
    return filing_donewhen.issue_no_donewhen(f.dw) or filing_actions.issue_no_actions(f.text) or ""


def decision(hook_input):
    """(exit, refusal) of the filing checks on the hook's input, for main and foreman.sh filing (filing._cause): exit 3
    with "" for a command that files no issue (filing_read), else 0 with the refusal text or "" when the issue passes."""
    f = filing_read(hook_input)
    if f is None:
        return 3, ""
    # A card gets no check here: its checks are the ask's own (lib.sh ask). The plan gate is off (owner 2026-12-04).
    return 0, "" if f.card else verdict(f)


def main(argv):
    if argv:
        print("usage: filing-cause.sh < <hook input>", file=sys.stderr)
        return 2
    rc, why = decision(sys.stdin.buffer.read().decode("utf-8", "surrogateescape"))
    if why:
        sys.stdout.buffer.write(why.encode("utf-8", "surrogateescape") + b"\n")
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
