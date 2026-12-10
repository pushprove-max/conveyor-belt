# SPDX-License-Identifier: Apache-2.0
"""issue_no_data: the Data check of an issue that draws data. The engine runs it in issueform() (lib/issueform.sh), so
gh_write() checks each issue it files and heldcheck() (commands/parts.sh) each body of `parts` and `planissues` (plan
preflight and plan file too), read in MAIN. The Foreman runs it after the mockup Controls check (filing_actions):
the filing hook (filing.py _data) in the main checkout of the record the command files in, check_issue.check for
`foreman check-issue` in CONVEYOR_MAIN (both on the build host when the host file names an ssh target: _on_host), and
common_filing._bodies for an ask's bodies in the record's main checkout (the engine on the build host, here).

It applies to a body that, with its fenced code out, has a line that starts `Mockup lines:` or a `## Controls` section.
Such a body must have one `## Data` section with at least one bullet, each in one of these forms:
`- <data name>: written by <path>:<function>`, `- <data name>: written by #<issue number>`, in a `parts` or
`planissues` filing `- <data name>: written by part <k>` (k another part of the same filing, from 1 to the number of
parts), or, alone in its section, `- none: this part draws no data`. A <path> is a regular file that git tracks in the
main checkout (the path from its top folder, read by one rule, _kind, on the machine the checkout is on; a path with a
symlink in it, an empty, `.` or `..` part or a leading `/` is none, nor is a file of `.git`, an ignored or a new one, nor
a folder git tracks files below), not a test (a name with `.test.` in it, or under a folder named `tests` or `__tests__`), and holds <function> as a fixed string. A bullet in
any other form is refused, not skipped (a `*`, `+` or numbered marker, or an indent, too). It reads the sections by the
filing checks' one reader, common.sections(), reads the checkout at the filing and keeps no data. Each text of the body
a refusal shows goes through _shown, so no caller that reads a filed issue's link from gh_write's output (cardnew(),
testissue(), lib/testaction.sh) reads one from a refusal.
Run on its own as `filing_data <main> [<part> <parts>]` with a body on stdin (issueform()), it prints that body's
refusal and exits 1, or exits 0 when it passes; 2 on a usage error or a body the fence reader refuses."""
import inspect
import os
import re
import shlex
import sys

from .. import fences, nofollow
from . import common, filing_actions

NO_DATA = ('Not run: the issue draws data and names no writer: add a `## Data` section with '
           '`- <data name>: written by <file>:<function>` for each piece')
TWO = 'Not run: the issue has more than one `## Data` section: keep one, with a bullet for each piece of data.'
FORMS = ('`- <data name>: written by <file>:<function>`, `- <data name>: written by #<issue number>`, '
         '`- <data name>: written by part <k>` (in a parts or planissues filing) or `- none: this part draws no data`')
FORM = 'Not run: the `## Data` bullet "<bullet>" is not of the form ' + FORMS + '. Write it so and file it again.'
NONE_ALONE = ('Not run: the `## Data` bullet "- none: this part draws no data" must be the only bullet of its section: '
              'take it out, or take out the other bullets. Then file it again.')
PART = ('Not run: the `## Data` bullet "<bullet>" names part <k>, and this filing has no other part <k>: name a part '
        'from 1 to <n> that is not this one, or the writer in the form `- <data name>: written by <file>:<function>`.')
NO_PARTS = ('Not run: the `## Data` bullet "<bullet>" names a part, and only a parts or planissues filing has parts: '
            'name the writer in the form `- <data name>: written by <file>:<function>` or '
            '`- <data name>: written by #<issue number>`.')
TEST = ('Not run: a test is not a writer: `<path>`, in the `## Data` bullet "<bullet>". Name the file and function that '
        'write the data in a real run, in the form `- <data name>: written by <file>:<function>`.')
NO_FILE = ('Not run: the `## Data` bullet "<bullet>" names `<path>`, which is not a file of the main checkout: name it '
           'by its path from the checkout\'s top folder, in the form `- <data name>: written by <file>:<function>`.')
NO_FUNC = ('Not run: the `## Data` bullet "<bullet>" names `<function>`, which is not in `<path>`: name the function '
           'of that file that writes the data, in the form `- <data name>: written by <file>:<function>`.')
NO_MAIN = ('Not run: the `## Data` bullet "<bullet>" names a file, and the main checkout is not known (CONVEYOR_MAIN '
           'is not set): run the check as `conveyor.sh foreman check-issue` or through foreman.sh.')
NOT_HERE = ('Not run: the `## Data` bullet "<bullet>" names a file, and the main checkout <main> is not on this '
            'machine, so the file cannot be read: name the writer in the form '
            '`- <data name>: written by #<issue number>`, or file the issue where that checkout is.')
HOST_UNREAD = ('Not run: the `## Data` bullet "<bullet>" names a file, and the main checkout <main> could not be read on '
               'the build host <host> (ssh ended <rc>): file the issue again when that host answers, or name the writer '
               'in the form `- <data name>: written by #<issue number>`.')
_BULLET = re.compile(r"-[ \t]+([^ \t:][^:]*?):[ \t]+written by[ \t]+(.*[^ \t])[ \t]*")  # - <name>: written by <ref>
_NONE = re.compile(r"-[ \t]+none:[ \t]+this part draws no data[ \t]*")
_ISSUE = re.compile(r"#[1-9][0-9]*")
_PART = re.compile(r"part[ \t]+([1-9][0-9]{0,5})")
_FILE = re.compile(r"([^\s:]+):([^\s:]+)")


def _why(text, **vals):
    """The refusal text with each <key> set to its value, shown by _shown."""
    for k, v in vals.items():
        text = text.replace(f"<{k}>", _shown(v))
    return text


def _shown(v):
    """v as a refusal shows it: a `#` goes before the number of each `/issues/<n>` in it. Bug: gh_write prints the
    refusal, its callers take the last `/issues/<n>` of its output as the issue it filed, and a bullet that held an
    existing issue's link made cardnew() hold that issue and take its built label off."""
    return re.sub(r"/issues/(?=[0-9])", "/issues/#", str(v))


def here(main):
    """The main checkout an ask (common_filing._bodies) reads a writer's file in: None with the host file's ssh target,
    as the ask runs on the build host, whose engine checks the file and function when it files (issueform()); _writer
    then checks the test rule alone. Else main. The filing hook and `foreman check-issue` file or check with no engine
    run on the host, so they pass main itself, and _writer reads it on the build host (_on_host)."""
    return None if common.host_ssh() else main


_LS = ["git", "-c", "core.quotePath=false", "ls-files", "-z", "--"]  # + ":(literal)<path>", in the checkout


def _kind(top, path, func, listed):
    """0 when path, below the checkout folder open as top, is a regular file that git tracks and holds func as a fixed
    string; 1 when it is no such file, 2 when it does not hold func. listed is `git ls-files -z` of the path (_LS) in
    that checkout: only the path itself (no child of a folder of that name, no file of `.git`, an ignored or a new one)
    makes it tracked. The one rule of both machines: _writer runs it here, _on_host on the build host (_host_read)."""
    # Each part is opened under the folder above it with no follow (nofollow.read): a link, a FIFO, and a path with an
    # empty, `.` or `..` part (a leading `/` too) are no file of the checkout.
    text = _read(top, os.fsencode(path))
    if text is None or listed != path + "\0":
        return 1
    return 0 if func.encode("utf-8", "surrogateescape") in text else 2


_read = nofollow.read


def _host_read():
    """The program _on_host runs in main on the build host as `python3 -I -c <this> <path> <function>`: _kind, with
    nofollow.read, by their own source, so no copy of either is kept; exit 3 when main is not a folder there. It holds
    source alone, no value worked out on this machine: nofollow.py runs whole on the host (not as __main__), so its
    open flags (NO) are the host's own. A macOS Foreman's O_NOFOLLOW value does not stop a link on a Linux host."""
    return "\n".join(["import os, stat, subprocess, sys", "_NF = {'__name__': 'nofollow'}",
                      f"exec({inspect.getsource(nofollow)!r}, _NF)", "_read = _NF['read']", f"_LS = {_LS!r}",
                      inspect.getsource(_kind), "p, f = sys.argv[1:]",
                      "ls = subprocess.run(_LS + [':(literal)' + p], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)",
                      "ls = ls.stdout.decode('utf-8', 'surrogateescape') if ls.returncode == 0 else None",
                      "sys.exit(_kind(os.open('.', os.O_RDONLY | os.O_DIRECTORY), p, f, ls))", ""])


def _on_host(t, main, b, path, func):
    """_writer's refusal of the bullet b's writer <path>:<function>, read in main on the build host t (common.askrun,
    10 s); None when it is one. A host that does not answer, or has no such folder, refuses (HOST_UNREAD)."""
    c = (f"cd -- {shlex.quote(main)} 2>/dev/null || exit 3; "
         f"python3 -I -c {shlex.quote(_host_read())} {shlex.quote(path)} {shlex.quote(func)}")
    rc, _ = common.askrun(c, 10)
    if rc == 1:
        return _why(NO_FILE, path=path, bullet=b)
    if rc == 2:
        return _why(NO_FUNC, function=func, path=path, bullet=b)
    return None if rc == 0 else _why(HOST_UNREAD, bullet=b, main=main, host=t, rc=rc)


def draws(text):
    """Whether text (a body with its fenced code out) draws data: a line that starts `Mockup lines:`, or a `## Controls`
    section."""
    return filing_actions.mockup_lined(text) or common.has_heading(text, "Controls")


def _test(path):
    """Whether the path names a test: `.test.` in its name, or a folder named `tests` or `__tests__` above it."""
    return ".test." in os.path.basename(path) or bool({"tests", "__tests__"} & set(path.split("/")[:-1]))


def _writer(main, b, path, func):
    """The refusal of the bullet b's writer <path>:<function>, read in the checkout main; None when it is one. With
    main None (an ask, here()) only the test rule is checked here, and the engine on the build host checks the rest
    when it files (issueform()). With the host file's ssh target, main is read on that host (_on_host)."""
    if _test(path):
        return _why(TEST, path=path, bullet=b)
    if main is None:
        return None
    if not main:
        return _why(NO_MAIN, bullet=b)
    t = common.host_ssh()
    if t:
        return _on_host(t, main, b, path, func)
    try:
        top = os.open(main, os.O_RDONLY | os.O_DIRECTORY)
    except OSError:
        return _why(NOT_HERE, main=main, bullet=b)
    try:
        k = _kind(top, path, func, common._out(["git", "-C", main] + _LS[1:] + [":(literal)" + path]))
    finally:
        os.close(top)
    if k == 1:
        return _why(NO_FILE, path=path, bullet=b)
    if k == 2:
        return _why(NO_FUNC, function=func, path=path, bullet=b)
    return None


def _part(b, k, part, parts):
    """The refusal of the bullet b that names part k, for the body at place part of parts; None when k is another part
    of the filing."""
    if not parts:
        return _why(NO_PARTS, bullet=b)
    if k > parts or k == part:
        return _why(PART, bullet=b, k=k, n=parts)
    return None


def issue_no_data(text, main, part=0, parts=0):
    """The refusal text of text (a body with its fenced code out, common.unfenced), read against the main checkout
    main (None: on the build host, _writer); part is its place (from 1) in a parts or planissues filing of parts bodies,
    0 and 0 for one issue. None when it passes, or draws no data."""
    if not draws(text):
        return None
    got = [ls for n, ls in common.sections(text) if n == "Data"]
    if len(got) > 1:
        return TWO
    items = [ln.rstrip() for ln in got[0] if filing_actions.ITEM.match(ln)] if got else []
    if not items:
        return NO_DATA
    if any(_NONE.fullmatch(b) for b in items):
        return None if len(items) == 1 else NONE_ALONE
    for b in items:
        m = _BULLET.fullmatch(b)
        ref = m.group(2) if m else ""
        if m and _ISSUE.fullmatch(ref):
            continue
        k, f = _PART.fullmatch(ref), _FILE.fullmatch(ref)
        if k:
            why = _part(b, int(k.group(1)), part, parts)
        else:
            why = _writer(main, b, *f.groups()) if f else _why(FORM, bullet=b)
        if why:
            return why
    return None


def main(argv):
    n = [a for a in argv[1:] if re.fullmatch(r"0|[1-9][0-9]{0,5}", a)]
    if len(argv) not in (1, 3) or len(n) != len(argv) - 1 or len(n) == 2 and int(n[0]) > int(n[1]):
        print("usage: filing_data <main> [<part> <parts>] < <body>", file=sys.stderr)
        return 2
    try:
        text = common.unfenced(sys.stdin.buffer.read().decode("utf-8", "surrogateescape"))
    except fences.Unparsed as e:
        print(f"the fence reader cannot read the body ({e})", file=sys.stderr)
        return 2
    why = issue_no_data(text, argv[0], *map(int, n))
    if why:
        print(why)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
