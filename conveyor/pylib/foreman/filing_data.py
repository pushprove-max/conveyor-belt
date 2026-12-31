# SPDX-License-Identifier: Apache-2.0
"""issue_no_data: the Data check of an issue that draws data. The engine runs it in issueform() (lib/issueform.sh), so
gh_write() checks each issue it files and heldcheck() (commands/parts.sh) each body of `parts` and `planissues` (plan
preflight and plan file too), read in MAIN. The Foreman runs it after the mockup Controls check (filing_actions):
the filing hook (filing.py _data) in the main checkout of the record the command files in, check_issue.check for
`foreman check-issue` in the target checkout (both on the build host when the host file names an ssh target: _on_host), and
common_filing._bodies for an ask's bodies in the record's main checkout (the engine on the build host, here).

It applies to a body that, with its fenced code out, has a line that starts `Mockup lines:` or a `## Controls` section.
Such a body must have one `## Data` section with at least one bullet, each in one of these forms: `- <data name>: written by <writer>` (where `<writer>` is `<path>:<function>`, `#<issue number>`,
or in a `parts` or `planissues` filing `part <k>`, k another part of the same filing from 1 to the number of parts; a
writer may be in backticks, and a bullet may name more than one writer separated by commas or `and`; a data name may
hold a colon inside single-backtick inline code), or, alone in its section, `- none: this part draws no data`. A <path> is a regular file that git tracks in the
main checkout (the path from its top folder, read by one rule, _kind, on the machine the checkout is on; a path with a
symlink in it, an empty, `.` or `..` part or a leading `/` is none, nor is a file of `.git`, an ignored or a new one, nor
a folder git tracks files below), not a test (a name with `.test.` in it, or under a folder named `tests` or `__tests__`), and holds <function> as a fixed string. A bullet in
any other form is refused, not skipped (a `*`, `+` or numbered marker, or an indent, too).
A body with a `Mockup lines:` line also says, on each bullet but the none bullet, the mockup lines that show the data and
what makes the live page read it again (_refresh): `- <data name> (M<a>-M<b>): written by <writer>; read again:
<trigger>`, the range inside one range of the body's one `Mockup lines:` line (read as mockupranges() in
lib/issueform.sh reads it, _ranges, and read with the none bullet too), <trigger> one of `timer <n> s` (n from 1 to 60), `end of <event>`,
`click "<label>"` (a label of the `## Controls` section) or `page load only`; and for each `timer` or `end of` bullet a
top-level `## Done when` bullet holds the data name and the word "again" (_no_again). Each refusal of such a body gives
the bullet forms in that shape (_form). It reads the sections by the filing checks' one reader, common.sections(), reads the checkout at the filing and keeps no data. Each text of the body
a refusal shows goes through _shown, so no caller that reads a filed issue's link from gh_write's output (cardnew(),
testissue(), lib/testaction.sh) reads one from a refusal.
Run on its own as `filing_data <main> [<part> <parts>] [--project <name>]` with a body on stdin (issueform()), it prints that body's
refusal and exits 1, or exits 0 when it passes; 2 on a usage error or a body the fence reader refuses."""
import inspect
import os
import re
import shlex
import sys

from .. import fences, nofollow
from . import common, filing_actions, filing_donewhen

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
NO_FILE = ('Not run: the `## Data` bullet "<bullet>" names `<path>`, which is not a file of the main checkout '
           '`<main>` (<project>): name it by its path from the checkout\'s top folder, in the form '
           '`- <data name>: written by <file>:<function>`.')
NO_FUNC = ('Not run: the `## Data` bullet "<bullet>" names `<function>`, which is not in `<path>` of the main '
           'checkout `<main>` (<project>): name the function of that file that writes the data, in the form '
           '`- <data name>: written by <file>:<function>`.')
NO_MAIN = ('Not run: the `## Data` bullet "<bullet>" names a file, and the main checkout is not known (CONVEYOR_MAIN '
           'is not set): run the check as `conveyor.sh foreman check-issue` or through foreman.sh.')
NOT_HERE = ('Not run: the `## Data` bullet "<bullet>" names a file, and the main checkout <main> is not on this '
            'machine, so the file cannot be read: name the writer in the form '
            '`- <data name>: written by #<issue number>`, or file the issue where that checkout is.')
HOST_UNREAD = ('Not run: the `## Data` bullet "<bullet>" names a file, and the main checkout <main> could not be read on '
               'the build host <host> (ssh ended <rc>): file the issue again when that host answers, or name the writer '
               'in the form `- <data name>: written by #<issue number>`.')
REFORM = '`- <data name> (M<a>-M<b>): written by <writer>; read again: <trigger>`'
TRIGGERS = '`timer <n> s` (n a whole number from 1 to 60), `end of <event>`, `click "<label>"` or `page load only`'
NO_RANGE = ('Not run: the `## Data` bullet "<bullet>" names no mockup lines: this issue builds mockup lines, so write '
            'each bullet as ' + REFORM + '. Then file it again.')
NO_AGAIN = ('Not run: <name> does not say when the page reads it again: add `; read again:` with a timer, an end of an '
            'event, a click or `page load only`')
BAD_TRIGGER = ('Not run: the `## Data` bullet "<bullet>" has a `read again:` that is not one of ' + TRIGGERS
               + ': write one of them. Then file it again.')
BAD_LINES = ('Not run: the line "<line>" is not a comma-separated list of `M<a>-<b>` or `M<a>`, each line 1 or later '
             'and the first line first: write it so. Then file it again.')
TWO_LINES = ('Not run: the issue has more than one `Mockup lines:` line (<lines>): keep one, with each range of the '
             'mockup it builds. Then file it again.')
OUTSIDE = ('Not run: the `## Data` bullet "<bullet>" names mockup lines that are not inside one range of the issue\'s '
           '`Mockup lines:` line: name the lines of the mockup that show the data. Then file it again.')
NO_LABEL = ('Not run: the `## Data` bullet "<bullet>" names the click of "<label>", which is not a label of the '
            '`## Controls` section: name a control of that section. Then file it again.')
NO_DW = ('Not run: the `## Data` bullet of <name> reads it again on a timer or at the end of an event, and no '
         '`## Done when` bullet holds "<name>" and the word again: add one whose test sees the page show <name> again. '
         'Then file it again.')
_NAME = r"(?:`[^`]+`|[^ \t:`])(?:`[^`]+`|[^:`])*?"  # a data name; colons inside inline code stay in it
_BULLET = re.compile(rf"-[ \t]+({_NAME}):[ \t]+written by[ \t]+(.*[^ \t])[ \t]*")  # - <name>: written by <ref>
_NONE = re.compile(r"-[ \t]+none:[ \t]+this part draws no data[ \t]*")
_ISSUE = re.compile(r"#[1-9][0-9]*")
_PART = re.compile(r"part[ \t]+([1-9][0-9]{0,5})")
_FILE = re.compile(r"([^\s:`]+):([^\s:`]+)")
_WRITER_SEP = re.compile(r"[ \t]*,[ \t]*(?:and[ \t]+)?|[ \t]+and[ \t]+")
_RANGED = re.compile(r"(.*[^ \t])[ \t]+\(M([0-9]{1,9})(?:-|–)M([0-9]{1,9})\)")  # <data name> (M<a>-M<b>)
_AGAIN = re.compile(r"(.*?[^ \t])[ \t]*;[ \t]*read again:[ \t]*(.*)")  # <writer>; read again: <trigger>
_TRIGGER = re.compile(r'timer ([1-9][0-9]?) s|end of [^ \t].*|click "([^"]+)"|page load only')
_LINES = re.compile(r"[ \t\r\f\v]*M([0-9]{1,9})(?:(?:-|–)([0-9]{1,9}))?[ \t\r\f\v]*")  # M<a> or M<a>-<b>
_PLAIN = re.compile(r"`- <data name>: written by ([^`]*)`")  # a writer form a refusal gives
_AGAINWORD = re.compile(r"\bagain\b", re.IGNORECASE)


def _why(text, **vals):
    """The refusal text with each <key> set to its value, shown by _shown."""
    for k, v in vals.items():
        text = text.replace(f"<{k}>", _shown(v))
    return text


def _form(text, mock):
    """The refusal text, before _why fills it, with each bullet form it gives in the form of a mockup issue (REFORM)
    when mock. Bug: a mockup issue was told to write a plain `written by` bullet, which _refresh then refused."""
    if not mock:
        return text
    return _PLAIN.sub(lambda m: f"`- <data name> (M<a>-M<b>): written by {m.group(1)}; read again: <trigger>`", text)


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
    return "\n".join(["import os, subprocess, sys", "_NF = {'__name__': 'nofollow'}",
                      f"exec({inspect.getsource(nofollow)!r}, _NF)", "_read = _NF['read']", f"_LS = {_LS!r}",
                      inspect.getsource(_kind), "p, f = sys.argv[1:]",
                      "ls = subprocess.run(_LS + [':(literal)' + p], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)",
                      "ls = ls.stdout.decode('utf-8', 'surrogateescape') if ls.returncode == 0 else None",
                      "sys.exit(_kind(os.open('.', os.O_RDONLY | os.O_DIRECTORY), p, f, ls))", ""])


def _on_host(t, main, b, path, func, mock=False, proj=""):
    """_writer's refusal of the bullet b's writer <path>:<function>, read in main on the build host t (common.askrun,
    10 s), its forms those of a mockup issue when mock (_form); None when it is one. A host that does not answer, or
    has no such folder, refuses (HOST_UNREAD)."""
    c = (f"cd -- {shlex.quote(main)} 2>/dev/null || exit 3; "
         f"python3 -I -c {shlex.quote(_host_read())} {shlex.quote(path)} {shlex.quote(func)}")
    rc, _ = common.askrun(c, 10)
    if rc == 1:
        return _why(_form(NO_FILE, mock), path=path, main=main, project=proj, bullet=b)
    if rc == 2:
        return _why(_form(NO_FUNC, mock), function=func, path=path, main=main, project=proj, bullet=b)
    return None if rc == 0 else _why(_form(HOST_UNREAD, mock), bullet=b, main=main, host=t, rc=rc)


def draws(text):
    """Whether text (a body with its fenced code out) draws data: a line that starts `Mockup lines:`, or a `## Controls`
    section."""
    return filing_actions.mockup_lined(text) or common.has_heading(text, "Controls")


def _test(path):
    """Whether the path names a test: `.test.` in its name, or a folder named `tests` or `__tests__` above it."""
    return ".test." in os.path.basename(path) or bool({"tests", "__tests__"} & set(path.split("/")[:-1]))


def _writer(main, b, path, func, mock=False, project=""):
    """The refusal of the bullet b's writer <path>:<function>, read in the checkout main, its forms those of a mockup
    issue when mock (_form); None when it is one. With main None (an ask, here()) only the test rule is checked here,
    and the engine on the build host checks the rest when it files (issueform()). With the host file's ssh target, main
    is read on that host (_on_host)."""
    if _test(path):
        return _why(_form(TEST, mock), path=path, bullet=b)
    if main is None:
        return None
    if not main:
        return _why(NO_MAIN, bullet=b)
    proj = project or os.path.basename(main.rstrip("/"))
    t = common.host_ssh()
    if t:
        return _on_host(t, main, b, path, func, mock, proj)
    try:
        top = os.open(main, os.O_RDONLY | os.O_DIRECTORY)
    except OSError:
        return _why(_form(NOT_HERE, mock), main=main, bullet=b)
    try:
        k = _kind(top, path, func, common._out(["git", "-C", main] + _LS[1:] + [":(literal)" + path]))
    finally:
        os.close(top)
    if k == 1:
        return _why(_form(NO_FILE, mock), path=path, main=main, project=proj, bullet=b)
    if k == 2:
        return _why(_form(NO_FUNC, mock), function=func, path=path, main=main, project=proj, bullet=b)
    return None


def _part(b, k, part, parts, mock=False):
    """The refusal of the bullet b that names part k, for the body at place part of parts, its forms those of a mockup
    issue when mock (_form); None when k is another part of the filing."""
    if not parts:
        return _why(_form(NO_PARTS, mock), bullet=b)
    if k > parts or k == part:
        return _why(_form(PART, mock), bullet=b, k=k, n=parts)
    return None


def _ranges(text):
    """The (a, b) ranges of the one `Mockup lines:` line of text, and None; or None and the refusal of a second such
    line, or of one that is not a comma-separated list of M<a> or M<a>-<b> (`-` or `–`), a from 1 and b not below a:
    the forms mockupranges() (lib/issueform.sh) reads, so planissues --mockup reads the same ranges."""
    got = [ln for ln in text.split("\n") if ln.startswith("Mockup lines:")]
    if len(got) > 1:
        return None, _why(TWO_LINES, lines=", ".join(f'"{ln.rstrip()}"' for ln in got))
    out = []
    for r in got[0][len("Mockup lines:"):].split(","):
        m = _LINES.fullmatch(r)
        a, b = (int(m.group(1)), int(m.group(2) or m.group(1))) if m else (0, 0)
        if a < 1 or b < a:
            return None, _why(BAD_LINES, line=got[0].rstrip())
        out.append((a, b))
    return out, None


def _refresh(text, b, name, ref, again):
    """The refusal of the bullet b (data name with its range name, writer and trigger ref) of a mockup issue, and the
    writer alone; the data name goes on again when its trigger is a timer or the end of an event. A bullet with no
    trigger gets NO_AGAIN, with or without a range. Bug: a plain `- <name>: written by <writer>` bullet was told only
    that it named no mockup lines, not that it never said when the page reads the data again."""
    r, t = _RANGED.fullmatch(name), _AGAIN.fullmatch(ref)
    if not t:
        return _why(NO_AGAIN, name=r.group(1) if r else name), ref
    if not r:
        return _why(NO_RANGE, bullet=b), ref
    k = _TRIGGER.fullmatch(t.group(2))
    if not k or k.group(1) and int(k.group(1)) > 60:
        return _why(BAD_TRIGGER, bullet=b), ref
    ranges, why = _ranges(text)
    if why:
        return why, ref
    a, z = int(r.group(2)), int(r.group(3))
    if not any(lo <= a <= z <= hi for lo, hi in ranges):
        return _why(OUTSIDE, bullet=b), ref
    labels = {m.group(1) for m in filing_actions._controls(text) or []}
    if k.group(2) is not None and k.group(2) not in labels:
        return _why(NO_LABEL, label=k.group(2), bullet=b), ref
    if t.group(2).startswith(("timer ", "end of ")):
        again.append(r.group(1))
    return None, t.group(1)


def _no_again(text, again):
    """The refusal of the first data name of again that no top-level `## Done when` bullet (filing_donewhen._dwbullets,
    as the card gets them) holds with the word "again" outside it; None when each has one."""
    dw = filing_donewhen._dwbullets(text)
    for name in again:
        if not any(_holds(d, name) for d in dw):
            return _why(NO_DW, name=name)
    return None


def _holds(d, name):
    """Whether the bullet d holds name and, in a place no copy of name covers, the word "again": the spans are compared
    in d as written. Bug: the name was cut out of d before the word was looked for, so the name `gain` cut `again`
    to `a ` and a bullet that holds both was refused."""
    names = [(m.start(), m.start() + len(name)) for m in re.finditer("(?=" + re.escape(name) + ")", d)]
    return any(w.end() <= a or w.start() >= z for w in _AGAINWORD.finditer(d) for a, z in names)


def issue_no_data(text, main, part=0, parts=0, project=""):
    """The refusal text of text (a body with its fenced code out, common.unfenced), read against the main checkout
    main (None: on the build host, _writer); part is its place (from 1) in a parts or planissues filing of parts bodies,
    0 and 0 for one issue; project is the checkout's record name (else main's folder name). None when it passes, or draws no data."""
    if not draws(text):
        return None
    got = [ls for n, ls in common.sections(text) if n == "Data"]
    if len(got) > 1:
        return TWO
    items = [ln.rstrip() for ln in got[0] if filing_actions.ITEM.match(ln)] if got else []
    mock, again = filing_actions.mockup_lined(text), []
    if not items:
        return _form(NO_DATA, mock) + (", with <trigger> one of " + TRIGGERS if mock else "")
    if any(_NONE.fullmatch(b) for b in items):
        # Bug: a lone none bullet passed a body whose `Mockup lines: M3-M9` line planissues --mockup refuses, as only
        # _refresh read the line. Every other bullet is refused, or reaches _refresh, which reads it.
        return (_ranges(text)[1] if mock else None) if len(items) == 1 else NONE_ALONE
    for b in items:
        m = _BULLET.fullmatch(b)
        ref = m.group(2) if m else ""
        if m and mock:
            why, ref = _refresh(text, b, m.group(1), ref, again)
            if why:
                return why
        if not m:
            return _why(_form(FORM, mock), bullet=b)
        for one in _refs(ref):
            why = _ref(b, one, main, part, parts, mock, project)
            if why:
                return why
    return _no_again(text, again)


def _uncode(w):
    """w without one balanced pair of outer backticks when the text inside holds no backtick."""
    return w[1:-1] if len(w) >= 2 and w[0] == "`" and w[-1] == "`" and "`" not in w[1:-1] else w


def _refs(ref):
    """The individual writer refs of ref, split on commas or `and` (Oxford `, and` too), each passed through _uncode."""
    return [_uncode(w) for w in _WRITER_SEP.split(ref)]


def _ref(b, ref, main, part, parts, mock=False, project=""):
    """The refusal of one writer ref of the bullet b: an issue, a part or a <path>:<function>; FORM when it is none;
    None when it is one. Its forms are those of a mockup issue when mock (_form)."""
    if _ISSUE.fullmatch(ref):
        return None
    k, f = _PART.fullmatch(ref), _FILE.fullmatch(ref)
    if k:
        return _part(b, int(k.group(1)), part, parts, mock)
    return _writer(main, b, *f.groups(), mock, project) if f else _why(_form(FORM, mock), bullet=b)


def main(argv, data=None):
    project = ""
    if len(argv) >= 2 and argv[-2] == "--project":
        project, argv = argv[-1], argv[:-2]
    n = [a for a in argv[1:] if re.fullmatch(r"0|[1-9][0-9]{0,5}", a)]
    if len(argv) not in (1, 3) or len(n) != len(argv) - 1 or len(n) == 2 and int(n[0]) > int(n[1]):
        print("usage: filing_data <main> [<part> <parts>] [--project <name>] < <body>", file=sys.stderr)
        return 2
    try:
        raw = sys.stdin.buffer.read() if data is None else data
        text = common.unfenced(raw.decode("utf-8", "surrogateescape"))
    except fences.Unparsed as e:
        print(f"the fence reader cannot read the body ({e})", file=sys.stderr)
        return 2
    why = issue_no_data(text, argv[0], *map(int, n), project=project)
    if why:
        print(why)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
