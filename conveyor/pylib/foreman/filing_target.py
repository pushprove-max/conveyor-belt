# SPDX-License-Identifier: Apache-2.0
"""filing-target.sh targets <records> | left <records> <left>, with the hook's input on stdin: the records a filing
command files in, for foreman.sh filing and filed. <records> is "<repo> TAB <main>" a line, as lib.sh records prints
them.

`targets` prints the records the command files in (filing_targets), a line each, so foreman.sh filing marks and holds
only those, and no other project's record. The command is read by filing_cause.filing_shape, which reads only one plain
command: `gh issue create`, with or without a body file (the research lane's filer sends a bare one), files in the
record of the repository its -R or --repo names (common.record_of), or with neither in the record of the checkout the
hook input's cwd is in (this one's folder when it gives none: filing_checkout); `foreman.sh ask <project> testissue`
files in the record of that name. A repository with no record prints nothing for it: no record builds its issues.
Exit 1, with what was not read on stdout, for a command filing_shape refuses, a folder that is in no record's
checkout, a repository no record is found for while a record's main could not be read here or on the build host (that
record may be the repository's under another name), or a command that names GH_REPO (gh files where its value says).

`left` reads <left>, the records queue_again left held (space-separated), and prints two lines: those this filing files
in (targets), which the Foreman sets back by hand, then the rest, another filing's: they stay listed in the filing
folder's held list and the next filing's end sets them back, so the Foreman is never asked to change another project's
start mode."""
import os
import sys

from . import common, filing_cause


class Unknown(Exception):
    """Where the command files could not be read; its text says why."""


def _records(text):
    """[(repo, main)] of records as lib.sh records prints them."""
    return [tuple((ln.split("\t", 1) + [""])[:2]) for ln in text.split("\n") if ln]


def _record(slug, recs):
    """common.record_of of the repository slug; raises Unknown when no record is found and a record's main could not
    be read on the build host: that record, named apart from the repository, may be the one it files in."""
    r, unread = common.record_find(slug, recs)
    if r is None and unread:
        raise Unknown(f"the main of {', '.join(unread)} was read neither here nor on the build machine, so whether "
                      f"{slug} is its repository is not known; file the issue again when the build machine answers")
    return r


def filing_checkout(d, recs):
    """The record of the checkout the folder d is in: the record of its remote's repository (None when no record has
    it), else the record whose main is that checkout (a worktree of it too); raises Unknown, saying why, when neither,
    or when no record has its remote's repository and a record's main could not be read on the build host (_record)."""
    top = common._out(["git", "-C", d, "rev-parse", "--show-toplevel"])
    if top is None:
        raise Unknown(f"the folder {d} is no git checkout")
    v = common.repo_slug(top)
    if v:
        return _record(v, recs)
    m = (common._out(["git", "-C", top, "rev-parse", "--path-format=absolute", "--git-common-dir"]) or "").removesuffix("/.git")
    for rec, main in recs:
        try:
            if main and m and os.path.samefile(main, m):
                return rec, main
        except OSError:
            continue
    raise Unknown(f"the checkout {top} has no remote and is no record's main")


def filing_targets(raw, recs):
    """The records, [(repo, main)] of recs, the command of the hook input raw files in; raises Unknown when that cannot
    be read."""
    got = filing_cause.hook_command(raw)
    if got is None:
        raise Unknown("the hook input was not read")
    hi, cmd = got
    if "GH_REPO" in cmd:
        raise Unknown("the command names GH_REPO")
    try:
        sh = filing_cause.filing_shape(cmd, body=False)
    except filing_cause.Refused as e:
        raise Unknown(f"{e}, in: {cmd[:200]}") from None
    if sh.kind == "testissue":
        return [r for r in recs if r[0] == sh.project]
    if sh.repo:
        r = _record(sh.repo, recs)
    else:
        d = hi.get("cwd")
        r = filing_checkout(d if isinstance(d, str) and d else os.getcwd(), recs)
    return [r] if r else []


def filing_left(raw, recs, left):
    """(this filing's records of left, the rest), each space-separated: a command whose records cannot be read files
    in none of them."""
    try:
        own = {r for r, _ in filing_targets(raw, recs)}
    except Unknown:
        own = set()
    return " ".join(r for r in left if r in own), " ".join(r for r in left if r not in own)


def main(argv):
    if not ((len(argv) == 2 and argv[0] == "targets") or (len(argv) == 3 and argv[0] == "left")):
        print("usage: filing-target.sh targets <records> | left <records> <left> < <hook input>", file=sys.stderr)
        return 2
    common.HOSTF = common.host_file()  # host_slug's ssh target, for a record whose main is not on this machine
    raw, recs = sys.stdin.buffer.read().decode("utf-8", "surrogateescape"), _records(argv[1])
    if argv[0] == "left":
        own, other = filing_left(raw, recs, argv[2].split())
        sys.stdout.write(f"{own}\n{other}\n")
        return 0
    try:
        sys.stdout.write("".join(f"{r}\t{m}\n" for r, m in filing_targets(raw, recs)))
    except Unknown as e:
        sys.stdout.write(str(e))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
