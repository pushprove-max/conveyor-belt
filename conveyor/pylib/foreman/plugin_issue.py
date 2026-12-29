# SPDX-License-Identifier: Apache-2.0
"""Whether an issue to file in a host project is about Conveyor itself (issue 2803): the one check both filers use, the
Foreman's (filing.py, for a `gh issue create` the filing hook reads; common_filing.ask, for its `ask <project> card`,
`testissue`, `parts <parent> --new` and `planissues`) and the engine's (gh_write, lib/issues.sh, through pluginissue
in lib/issueform.sh). Such an issue goes to the plugin's repository as a Plugin problem line (stop.FORM), never into the
host project's issue list, where a card of that project would build it in that project's code.

A host project is a repository that is not the plugin's own (common.plugin_repo: the one plugin.json names); nothing
filed in the plugin's own repository is refused. In a host project:
- path_check: an issue whose text (title and body) names a file of the plugin that the host checkout does not have is
  refused. A file of the plugin is a tracked file of the engine install (engine_files: `git ls-files` of it, read
  once a filing; the one this runs from, or the one gh_write names, as a card's copy of the engine has no .git), its
  .conveyor/ (the plugin repository's own pack) left out, written as a whole repository-relative path (PATH), as
  conveyor/lib/push.sh and shim.sh are, with or without :<line> after it; a name with no slash counts only with a dot
  in it, so a plain word such as LICENSE is not read as one. A path the host checkout has too is the host's own file;
  the checkout is read where the record is: on the host file's ssh target when it names one, else here (_has).
- judge (the Foreman's filings alone, after path_check passes): one call of the Judge seat's model, where the record
  is (`conveyor.sh plugin-issue --judge`, JUDGE_LIMIT seconds), answers `conveyor: <reason>` (about Conveyor itself:
  its engine, Foreman, hooks, Board or lane commands) or `project: <reason>` (the host's own code, pack or scripts).
  On `conveyor` the filing is refused with that reason. A call that fails, times out or answers in any other shape
  lets the filing go, with a note that the check did not run.
No word in a body, and no flag, lets a refused filing through.

`plugin_issue <owner/name | -> <host checkout> <engine install>`, the text on stdin (gh_write): exit 1 with the path
named on stdout when path_check refuses it, else 0; - is the repository of the host checkout's remote. Exit 2: usage,
or the engine install's files could not be read (the check was not made)."""
import os
import re
import shlex
import sys
import tempfile

from . import common
from .stop import FORM

# PATH: a repository-relative path, not inside a longer one (a URL's path, ./x or $VAR/x is none); named() keeps one
# with no slash only when it has a dot in it.
PATH = re.compile(r"(?<![A-Za-z0-9._/$~-])[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)*")
# JUDGE_LIMIT: the seconds the Judge seat's model has (commands/plugin-issue.sh); the ask has JUDGE_START more, for the
# engine to start where the record is.
JUDGE_LIMIT = 30
JUDGE_START = 15
# ANSWER: the one shape of the judge's answer read: one whole line of its output, the verdict, a colon and the reason.
ANSWER = re.compile(r"(conveyor|project):[ \t]*(\S[^\n]*)")
REFUSED = ("Not run: {repo} is a project that runs Conveyor, not the plugin's repository, and this issue is about "
           "Conveyor itself ({why}). A card of {repo} would build it in that project's code, where the engine's files "
           "are not. File nothing there: say the problem on its own line of your reply, " + FORM + ", and the owner "
           "files it in the plugin's repository from the Board's Plugin problems pane.")
UNJUDGED = ("The check whether this issue is about Conveyor itself did not run ({why}), so its filing in {repo} goes "
            "on unchecked. If it is about Conveyor itself (its engine, Foreman, hooks, Board or lane commands), close it "
            "once filed and say it as a Plugin problem line.")


class Unlisted(Exception):
    """The engine install's files could not be read; its text says why."""


def engine_files(root=None):
    """The tracked files of the engine install root (the plugin folder this runs from by default), .conveyor/ left out;
    raises Unlisted when root is no git checkout of its own (a copy with no .git inside another repository would list
    that repository's files) or git ls-files fails."""
    root = os.path.realpath(root or os.path.dirname(common.CODE))
    top = common._out(["git", "-C", root, "rev-parse", "--show-toplevel"])
    if top is None or os.path.realpath(top) != root:
        raise Unlisted(f"the engine install {root} is no git checkout of its own")
    out = common._out(["git", "-C", root, "-c", "core.quotePath=false", "ls-files", "-z"])
    if out is None:
        raise Unlisted(f"git ls-files failed in the engine install {root}")
    return {p for p in out.split("\0") if p and not p.startswith(".conveyor/")}


def _has(host, paths):
    """The paths of the list paths that the checkout host has, read where the record is (common.askrun): on the host
    file's ssh target when it names one, even when a folder of that path is on this machine too, else here. Raises
    Unlisted when the checkout is not there, or the ssh target does not answer within 10 s."""
    if not paths:
        return set()
    t = common.host_ssh()
    if not t:
        if not os.path.isdir(host):
            raise Unlisted(f"the checkout {host} is not on this machine, and the host file names no ssh target to read it on")
        return {p for p in paths if os.path.lexists(os.path.join(host, p))}
    c = (f"cd {shlex.quote(host)} || exit 1; for p in {' '.join(shlex.quote(p) for p in paths)}; do "
         'if [ -e "$p" ] || [ -L "$p" ]; then printf "%s\\n" "$p"; fi; done')
    rc, out = common.askrun(c, 10)
    if rc != 0:
        raise Unlisted(f"the checkout {host} on {t} could not be read (ssh ended {rc})")
    return set(out.split("\n"))


def named(text, files, host):
    """The first path text names (PATH, a sentence's last dot cut; one with no slash only with a dot in it) that is in
    files and that the checkout host does not have (_has); "" when none is. Raises Unlisted (_has)."""
    ps = []
    for m in PATH.finditer(text):
        p = m.group(0).rstrip(".")
        if p in files and ("/" in p or "." in p) and p not in ps:
            ps.append(p)
    have = _has(host, ps)
    return next((p for p in ps if p not in have), "")


def _slug(repo):
    """owner/name in lower case of a gh --repo value (owner/name or host/owner/name); "" for any other."""
    parts = repo.lower().split("/")
    return "/".join(parts[-2:]) if len(parts) in (2, 3) and all(parts) else ""


def is_plugin(repo, host, root=None):
    """Whether the issue files in the plugin's own repository: repo (a gh --repo value; "" or - for the one of the host
    checkout's remote, read on the host file's ssh target when it names one, else here) is the one the plugin.json of
    the engine install root (this one's by default) names."""
    want = common.plugin_repo(root)
    if repo not in ("", "-"):
        got = _slug(repo)
    else:
        got = (common.host_slug(host) if common.host_ssh() else common.repo_slug(host)) or ""
    return bool(want) and got == want


def path_check(repo, host, text, root=None):
    """The file of the plugin that text names and the checkout host lacks (named), for an issue filed in repo (as
    is_plugin reads it, with the engine install root); "" when none is, or repo is the plugin's own. Raises Unlisted
    (engine_files, named)."""
    if is_plugin(repo, host, root):
        return ""
    return named(text, engine_files(root), host)


def judge(record, main, text):
    """The Judge seat's verdict on the issue text, filed in the record (record, main): ("conveyor" or "project", its
    reason); (None, why the check did not run) when the call fails, or its output (stderr too) has no ANSWER line or
    more than one. Its other lines are ignored."""
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", errors="surrogateescape", suffix=".md") as f:
        f.write(text)
        f.flush()
        rc, out = common.ask(record, main, "plugin-issue", "--judge", limit=JUDGE_LIMIT + JUDGE_START, merge=True,
                             infile=f.name)
    out = out.strip()
    if rc != 0:
        last = out.rsplit("\n", 1)[-1][:300]
        return None, f"the judge call ended {rc}" + (f": {last}" if last else "")
    found = [m for m in (ANSWER.fullmatch(line.strip()) for line in out.split("\n")) if m]
    if len(found) != 1:
        return None, f"the judge's answer is not one line `conveyor: <reason>` or `project: <reason>`: {out[:200]!r}"
    return found[0].group(1), found[0].group(2).strip()[:300]


def refusal(record, main, repo, text, *, preview=False):
    """The Foreman's check of an issue to file in the record (record, main checkout), repo its gh --repo ("" for the
    checkout's own): (the refusal text, "") when it is about Conveyor itself (path_check, then judge); ("", a note)
    when a check did not run and the filing goes on (a preview only checks paths); ("", "") when it
    passes. Not refused in the plugin's own repository."""
    if is_plugin(repo, main):
        return "", ""
    unmade = ""
    try:
        p = path_check(repo, main, text)
    except Unlisted as e:
        p, unmade = "", f"the path check: {e}"
    if p:
        return REFUSED.format(repo=record, why=f"it names {p}, a file of the plugin that {record}'s checkout does not "
                                               "have"), ""
    # A plan preview checks paths. Only the filing pays for the model's verdict.
    if preview:
        return "", UNJUDGED.format(why=unmade, repo=record) if unmade else ""
    v, why = judge(record, main, text)
    if v == "conveyor":
        return REFUSED.format(repo=record, why=f"the Judge seat's model says so: {why}"), ""
    why = "; ".join(x for x in (unmade, "" if v == "project" else why) if x)
    return "", UNJUDGED.format(why=why, repo=record) if why else ""


def main(argv):
    if len(argv) != 3 or not argv[1] or not argv[2]:
        print("usage: plugin_issue <owner/name | -> <host checkout> <engine install> < <text>", file=sys.stderr)
        return 2
    text = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
    try:
        p = path_check(argv[0], argv[1], text, argv[2])
    except Unlisted as e:
        print(f"plugin_issue: {e}", file=sys.stderr)
        return 2
    if p:
        print(p)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
