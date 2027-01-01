# SPDX-License-Identifier: Apache-2.0
"""The clone that a Foreman starts in: at the newest main of its project (update), and with the engine that its hooks run
from on this machine (check, take). Used by the Foreman's launcher (foreman/main.py) and by the Board's Copy to this
machine step.

The hooks find the engine as shim.sh does: the commit that the pack pins, or the one that .git/conveyor-engine.json
names for a pack that follows releases or main. With none they do nothing and say nothing. That file can be there with no
commit: a take that fails after it read the plugin's remote has written only what it read."""
import json
import os
import subprocess

from .foreman import common

ENGINE_SH = os.path.join(common.CODE, "conveyor.sh")
FETCH_LIMIT = 15  # seconds for the fetch of a start
# Prints nothing when the engine of the checkout $2 is here or its pack names none. Else two lines: the arguments of
# conveyor.sh that put it here, and why it is missing. $1 is lib/pluginpin.sh, which reads the pack and the record.
# A checkout with no pack names none: the launcher refuses it by itself (_pin_error).
MISSING_SH = r'''. "$1" || exit 1
pack=$2/.conveyor/project.json record=$2/.git/conveyor-engine.json
[ -e "$pack" ] || [ -L "$pack" ] || exit 0
pluginpin "$pack" mode commit '' err || { printf '%s\n' "$err" >&2; exit 1; }
case $mode in
  none) exit 0 ;;
  commit) args="install $commit" ;;
  follow) args='take wait'; commit=$(enginecommit "$record") || commit='' ;;
esac
if [ -n "$commit" ]; then
  [ ! -f "${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/$commit/conveyor/conveyor.sh" ] || exit 0
  why="Conveyor commit $commit is not installed on this machine"
else
  why=$(jq -r '.refused | objects | "Conveyor commit \(.commit) was refused: \(.reason)"' "$record" 2>/dev/null)
fi
printf '%s\n%s\n' "$args" "${why:-no Conveyor commit was taken for it on this machine}"'''


class NoEngine(ValueError):
    """The project's engine is not on this machine, with the reason."""


def git_reason(stderr, url):
    """git's own reason from its error output, in one line with credentials redacted."""
    from . import project
    lines = [ln.strip() for ln in (stderr or "").splitlines() if ln.strip()]
    at = next((i for i, ln in enumerate(lines) if ln.startswith("fatal:")), len(lines) - 1)
    if at < 0:
        return "git gave no reason"
    # On a failed connection git's line says only that it could not read. The line above it is ssh's reason.
    if at > 0 and "Could not read from remote repository" in lines[at]:
        at -= 1
    return project._redact_text(lines[at].removeprefix("fatal: "), url)[:300]


# --- the newest main ----------------------------------------------------------------------------------------------

def _fetch(git, main, remote, branch, ref):
    """Fetch branch into ref. Why it failed, or None. It has no terminal, so ssh cannot ask there and take the keys that
    the user types for the Foreman."""
    env = {**os.environ, "GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "", "SSH_ASKPASS_REQUIRE": "never", "LC_ALL": "C"}
    rc, out = common._limited([*git, "fetch", "-q", remote, f"+refs/heads/{branch}:{ref}"], FETCH_LIMIT, merge=True, env=env)
    if rc in (124, 137):
        return f"git fetch took more than {FETCH_LIMIT} s"
    return f"git fetch failed: {git_reason(out, common._remote_url(main))}" if rc else None


def update(main):
    """Move the clone at main to the newest commit of its project's default branch, by a fast-forward only. None when it
    is there, else one line that says why it was not moved and how many commits it is behind."""
    path = os.path.join(main, ".conveyor", "project.json")
    try:
        with open(path, encoding="utf-8") as f:
            pack = json.load(f)
    except (OSError, ValueError) as e:
        return f"{main} was not updated: {path} does not read: {e}"
    remote, branch = (pack.get("remote"), pack.get("defaultBranch")) if isinstance(pack, dict) else (None, None)
    if not all(isinstance(x, str) and x and not x.startswith("-") for x in (remote, branch)):
        return f"{main} was not updated: its .conveyor/project.json names no remote and defaultBranch"
    git = ["git", "-C", main, "-c", "core.fsmonitor=false"]
    ref = f"refs/remotes/{remote}/{branch}"
    fault = _fetch(git, main, remote, branch, ref)
    why = [fault] if fault else []
    head = common._out([*git, "symbolic-ref", "-q", "--short", "HEAD"])
    if head != branch:
        why.append(f"it is on the branch {head}, not {branch}" if head else f"it is on no branch, not on {branch}")
    changed = common._out([*git, "status", "--porcelain", "--untracked-files=no"])
    if changed is None:
        why.append("git status failed")
    elif changed:
        why.append("it has changed files that git tracks")
    counts = (common._out([*git, "rev-list", "--left-right", "--count", f"HEAD...{ref}"]) or "").split()
    own, behind = map(int, counts) if len(counts) == 2 else (0, None)
    if own and head == branch:
        why.append(f"it has {own} commit{'' if own == 1 else 's'} of its own")
    if behind is None:
        why.append("git could not compare it with the project's main")
    if not why:
        if not behind:
            return None
        # git by default replaces an ignored file, such as .claude/settings.local.json, when main starts to track its path.
        rc, out = common._limited([*git, "merge", "-q", "--ff-only", "--no-autostash", "--no-overwrite-ignore", ref], merge=True)
        if rc == 0:
            return None
        why.append(f"git merge failed: {' '.join(out.split())[:300]}")
    count = ("It is an unknown number of commits" if behind is None else f"It is {behind} commit{'' if behind == 1 else 's'}")
    return (f"{main} was not updated: {'; '.join(why)}. {count} behind {remote}/{branch}"
            + (" as of the last fetch that worked" if fault else ""))


# --- the engine -----------------------------------------------------------------------------------------------------

def _bash(main, env, *args):
    """(exit, stdout, stderr in one line with credentials redacted) of bash for the project at main."""
    from . import project
    try:
        run = subprocess.run(["bash", *args], env={**env, "CONVEYOR_MAIN": main}, stdin=subprocess.DEVNULL,
                             capture_output=True, text=True, errors="replace", check=False)
    except OSError as e:
        raise NoEngine(f"{main} has no Conveyor engine: bash could not run: {e.strerror}") from None
    said = project._redact_text("; ".join(ln.strip() for ln in run.stderr.splitlines() if ln.strip()))
    return run.returncode, run.stdout, said or f"exit {run.returncode}"


def _missing(main, env):
    """None when the hooks of the project at main have their engine here, or its pack names none. Else (the arguments of
    conveyor.sh that put it here, why it is missing)."""
    rc, out, said = _bash(main, env, "-c", MISSING_SH, "_", os.path.join(common.CODE, "lib", "pluginpin.sh"), main)
    if rc:
        raise NoEngine(f"{main} has no Conveyor engine: {said}")
    args, _, why = out.strip().partition("\n")
    return (args.split(), why) if args else None


def check(main, env=None):
    """NoEngine when the engine of the project at main is not on this machine. env: the environment of the session that
    starts in main, whose data folder holds the engines. That of this process when it is not given."""
    if missing := _missing(main, os.environ if env is None else env):
        raise NoEngine(f"{main} has no Conveyor engine: {missing[1]}")


def take(main, env=None):
    """Put the engine of the project at main on this machine when it is not there. NoEngine gives the reason when a step
    of that fails, also one after the install. env: as in check()."""
    env = os.environ if env is None else env
    missing = _missing(main, env)
    if not missing:
        return
    rc, _, said = _bash(main, env, ENGINE_SH, *missing[0])
    if rc:
        raise NoEngine(f"conveyor.sh {' '.join(missing[0])} failed in {main}: {said}")
    check(main, env)
