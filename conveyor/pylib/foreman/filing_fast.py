# SPDX-License-Identifier: Apache-2.0
"""Fast lane PreToolUse scoping and ruling logging for `gh issue edit` and `conveyor.sh control release`.

Only single plain commands targeting the Fast lane's own project are allowed. Any other invocation shape
(wrapper, path prefix, quoted command name, shell pipe, or heredoc command substitution) is refused. Commands
that only pass text as data (search tools without --pre, git commit/log/show/diff/tag/notes, gh create/comment/pr
edit, lane fast tell, and single echo/printf), including `"$(cat <<[-]<delim>\\n...\\n<delim>\\n)"` bodies whose
unquoted heredocs contain no command substitutions, are allowed through untouched."""
import json
import os
import re
import subprocess

from ..snapshot.jqv import opt
from . import common, filing_heredoc, run
from .filing_cause import (
    REPO,
    SEARCH_TOOLS,
    Refused,
    _command_parts,
    _part_words,
    hook_command,
    strict_words,
)

_ENV_ASSIGN = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)", re.DOTALL)
_FAST_ISSUE_NUM = re.compile(r"[1-9][0-9]{0,8}")
_FAST_STRIP_QUOTES = re.compile(r"""\\\n|["'\\]+""")
_FAST_GH_RE = re.compile(r"\bgh\b")
_FAST_EDIT_RE = re.compile(r"\bedit\b")
_FAST_CONTROL_RE = re.compile(r"\bcontrol\b")
_FAST_RELEASE_RE = re.compile(r"\brelease\b")
_FAST_SHELLS = frozenset({"sh", "bash", "dash", "zsh", "ksh", "ash", "fish", "eval"})
_FAST_EDIT_OPTS = {
    "--title", "-t", "--body", "-b", "--body-file", "-F", "--repo", "-R",
    "--add-label", "--remove-label", "--add-assignee", "--remove-assignee",
    "--milestone", "-m", "--add-project", "--remove-project",
}
_FAST_EDIT_FLAGS = {"--remove-milestone"}
_FAST_BLOCKED_ENV = {"CONVEYOR_STATE_DIR", "XDG_CONFIG_HOME", "CONVEYOR_HOST", "GH_REPO"}
_FAST_PATH_ENV = {"CONVEYOR_MAIN", "CONVEYOR_PROJECT_DIR", "CLAUDE_PROJECT_DIR"}
_FAST_DATA_GIT = {"commit", "log", "show", "diff", "tag", "notes"}
_FAST_DATA_GH = {("issue", "create"), ("pr", "create"), ("issue", "comment"), ("pr", "comment"), ("pr", "edit")}
_FAST_PLAIN_EDIT_RE = re.compile(r"^\s*gh\s+issue\s+edit\s+")
_FAST_HEREDOC = "\x00FAST_HEREDOC\x00"
_FAST_CAT_HD = re.compile(
    r'"\$\([ \t]*cat[ \t]+<<(-?)[ \t]*(\'[A-Za-z_][A-Za-z0-9_]*\'|"[A-Za-z_][A-Za-z0-9_]*"|[A-Za-z_][A-Za-z0-9_]*)[ \t]*\n'
)


def _same_dir(a, b):
    try:
        return bool(a and b and os.path.samefile(a, b))
    except OSError:
        return bool(a and b and os.path.realpath(a) == os.path.realpath(b))


def _git_main(d):
    gc = common._out(["git", "-C", d, "rev-parse", "--path-format=absolute", "--git-common-dir"])
    return gc.removesuffix("/.git") if gc else ""


def fast_lane_context(event):
    """(main_dir, repo_slug) when the hook runs in a Fast lane worktree or with CONVEYOR_LANE=fast, else None."""
    d = event.get("cwd") if isinstance(event, dict) else None
    d = d if isinstance(d, str) and d else os.getcwd()
    gd = common._out(["git", "-C", d, "rev-parse", "--path-format=absolute", "--git-dir"])
    gc = common._out(["git", "-C", d, "rev-parse", "--path-format=absolute", "--git-common-dir"])
    linked_fast = bool(
        gd and gc and gd != gc
        and common._out(["git", "-C", d, "config", "--worktree", "--get", "protocol.allow"]) == "never"
    )
    if not linked_fast and os.environ.get("CONVEYOR_LANE") != "fast":
        return None
    if linked_fast:
        main = gc.removesuffix("/.git")
    else:
        main = os.environ.get("CONVEYOR_MAIN") or (gc.removesuffix("/.git") if gc else "")
    return main, (common.repo_slug(main) if main else None)


def _split_env(words):
    envs, i = {}, 0
    while i < len(words):
        m = _ENV_ASSIGN.fullmatch(words[i])
        if not m:
            break
        envs[m.group(1)] = m.group(2)
        i += 1
    return envs, words[i:]


def _is_fast_release_cmd(words):
    rest = words[1:] if words[:1] == ["bash"] else words
    if len(rest) >= 3 and (rest[0] == "conveyor.sh" or rest[0].endswith("/conveyor.sh")):
        return rest[0], rest[1:]
    if len(rest) >= 4 and (rest[0] == "shim.sh" or rest[0].endswith("/shim.sh")) and rest[1] == "conveyor/conveyor.sh":
        return rest[0], rest[2:]
    return None, []


def _fast_edit_opt(words, i):
    """Parse one option/value pair at words[i]; returns (opt, val, next_i, error)."""
    w = words[i]
    if w.startswith("--") and "=" in w[3:]:
        o, v, ni = *w.split("=", 1), i + 1
    elif w.startswith("-R") and len(w) > 2:
        o, v, ni = "-R", w[2:], i + 1
    elif w in _FAST_EDIT_OPTS:
        if i + 1 >= len(words):
            return "", "", i + 1, f"Not run: in the fast lane, gh issue edit option {w} is missing its value."
        o, v, ni = w, words[i + 1], i + 2
    else:
        return "", "", i + 1, f"Not run: in the fast lane, gh issue edit does not accept {w[:80]}."
    if o not in _FAST_EDIT_OPTS:
        return "", "", ni, f"Not run: in the fast lane, gh issue edit does not accept {o[:40]}."
    return o, v, ni, None


def _fast_mentions(text):
    """True when quote/backslash/continuation-stripped text mentions both gh+edit or both control+release."""
    norm = _FAST_STRIP_QUOTES.sub("", text)
    return bool(
        (_FAST_GH_RE.search(norm) and _FAST_EDIT_RE.search(norm))
        or (_FAST_CONTROL_RE.search(norm) and _FAST_RELEASE_RE.search(norm))
    )


def _skip_repo_opts(words, i):
    """Advance i past -R/--repo option pairs; returns None on malformed or invalid repo option."""
    while i < len(words) and words[i].startswith(("-R", "--repo")):
        o, v, ni, err = _fast_edit_opt(words, i)
        if err or o not in ("-R", "--repo") or not REPO.fullmatch(v):
            return None
        i = ni
    return i


def parse_gh_edit(words):
    """For `gh [-R r] issue [-R r] edit <n> [opts]`, return (number, rest_opts) or None."""
    if not words or words[0] != "gh":
        return None
    i = _skip_repo_opts(words, 1)
    if i is None or i >= len(words) or words[i] != "issue":
        return None
    i = _skip_repo_opts(words, i + 1)
    if i is None or i + 1 >= len(words) or words[i] != "edit":
        return None
    return words[i + 1], words[i + 2:]


def _fast_edit_repo(words):
    """(repo_val, error) for options of gh issue edit words[4:]."""
    repo_val, i = "", 4
    while i < len(words):
        if words[i] in _FAST_EDIT_FLAGS:
            i += 1
            continue
        o, v, i, err = _fast_edit_opt(words, i)
        if err:
            return "", err
        if o not in ("-R", "--repo"):
            continue
        if repo_val:
            return "", "Not run: in the fast lane, gh issue edit accepts at most one --repo/-R."
        if not REPO.fullmatch(v):
            return "", f"Not run: in the fast lane, gh issue edit repo must be owner/name, not {v[:80]}."
        repo_val = v
    return repo_val, None


def _fast_check_edit(words, envs, fast_slug):
    if envs:
        return f"Not run: in the fast lane, gh issue edit may not set environment overrides ({', '.join(sorted(envs))})."
    if len(words) < 4 or not _FAST_ISSUE_NUM.fullmatch(words[3]):
        return "Not run: in the fast lane, gh issue edit requires a single issue number."
    if not fast_slug:
        return "Not run: could not determine the fast lane's GitHub repository for gh issue edit."
    repo_val, err = _fast_edit_repo(words)
    if err:
        return err
    if repo_val and repo_val.lower() != fast_slug.lower():
        return f"Not run: in the fast lane, gh issue edit may only target this project ({fast_slug}), not {repo_val}."
    env_repo = os.environ.get("GH_REPO", "")
    if not repo_val and env_repo and env_repo.lower() != fast_slug.lower():
        return f"Not run: in the fast lane, GH_REPO ({env_repo}) does not match this project ({fast_slug})."
    return None


def _fast_check_release(exe, args, envs, fast_main):
    for k, v in envs.items():
        if k in _FAST_BLOCKED_ENV:
            return f"Not run: in the fast lane, control release may not set {k}."
        if k in _FAST_PATH_ENV:
            if not _same_dir(v, fast_main):
                return f"Not run: in the fast lane, control release may only target this project ({fast_main}), not {v}."
        else:
            return f"Not run: in the fast lane, control release may not set {k}."
    env_main = os.environ.get("CONVEYOR_MAIN", "")
    if env_main and not _same_dir(env_main, fast_main):
        return f"Not run: in the fast lane, control release may only target this project ({fast_main}), not {env_main}."
    if (not envs.get("CONVEYOR_MAIN") and not env_main and os.path.isabs(exe)
            and (exe == "conveyor.sh" or exe.endswith("/conveyor.sh")) and "/versions/" not in exe):
        exe_main = _git_main(os.path.dirname(exe))
        if exe_main and not _same_dir(exe_main, fast_main):
            return f"Not run: in the fast lane, control release may only target this project ({fast_main}), not {exe_main}."
    nums = args[2:]
    if not nums or not all(_FAST_ISSUE_NUM.fullmatch(n) for n in nums):
        return "Not run: in the fast lane, control release requires one or more issue numbers."
    return None


def _fast_match_cat_hd(cmd, i):
    """Return the index after a safe `"$(cat <<[-]<delim>\\n...\\n<delim>\\n)"` at cmd[i], or None."""
    m = _FAST_CAT_HD.match(cmd, i)
    if not m:
        return None
    tabs, raw_delim = bool(m.group(1)), m.group(2)
    quoted = raw_delim[0] in "'\""
    delim = raw_delim[1:-1] if quoted else raw_delim
    pos, n, body_start = m.end(), len(cmd), m.end()
    while pos < n:
        end = cmd.find("\n", pos)
        end = n if end < 0 else end
        line = cmd[pos:end]
        if (line.lstrip("\t") if tabs else line) == delim:
            if not quoted and filing_heredoc.subs(cmd[body_start:pos]):
                return None
            after = re.match(r"\n?[ \t]*\)\"", cmd[end:])
            return end + after.end() if after else None
        pos = end + 1
    return None


def _fast_strip_cat_heredocs(cmd):
    """Replace each `"$(cat <<[-]<delim>...)"` with _FAST_HEREDOC; None if any heredoc or quote is unsafe/unparsed."""
    out, i, n = [], 0, len(cmd)
    while i < n:
        c = cmd[i]
        if c == "'":
            end = cmd.find("'", i + 1)
            if end < 0:
                return None
            out.append(cmd[i:end + 1])
            i = end + 1
        elif c == '"':
            nxt = _fast_match_cat_hd(cmd, i)
            if nxt is not None:
                out.append(_FAST_HEREDOC)
                i = nxt
                continue
            if cmd.startswith('"$(', i):
                return None
            end = cmd.find('"', i + 1)
            if end < 0 or any(x in cmd[i + 1:end] for x in "$`\\"):
                return None
            out.append(cmd[i:end + 1])
            i = end + 1
        else:
            out.append(c)
            i += 1
    return "".join(out)


def _fast_is_data_cmd(rest, *, single):
    """True when rest (env-stripped words of one plain command) only passes text as data, never running it."""
    if not rest:
        return False
    head = rest[0]
    if head in SEARCH_TOOLS:
        return head != "rg" or not any(w == "--pre" or w.startswith("--pre=") for w in rest[1:])
    if head in ("echo", "printf"):
        return single
    if head == "git" and len(rest) >= 2 and rest[1] in _FAST_DATA_GIT:
        return True
    if head == "gh" and len(rest) >= 3 and (rest[1], rest[2]) in _FAST_DATA_GH:
        return True
    exe, args = _is_fast_release_cmd(rest)
    return exe is not None and args[:3] == ["lane", "fast", "tell"]


def _is_shell_exec(pr, *, piped):
    """True when pr runs a shell with -c (or a short flag cluster containing c), eval, or a shell reading a pipe."""
    if not pr:
        return False
    name = os.path.basename(pr[0])
    if name not in _FAST_SHELLS:
        return False
    if name == "eval" or piped:
        return True
    for w in pr[1:]:
        if w == "--":
            break
        if w == "--command" or (w.startswith("-") and not w.startswith("--") and "c" in w[1:]):
            return True
    return False


def _fast_words_unsafe(pr, envs, *, single, piped):
    """True when parsed env/words of one shell part may invoke or wrap gh issue edit or control release."""
    if not pr:
        return bool(envs) and (_fast_mentions(" ".join(f"{k}={v}" for k, v in envs.items()))
                               or any(_FAST_HEREDOC in v for v in envs.values()))
    if _is_shell_exec(pr, piped=piped):
        return True
    exe, args = _is_fast_release_cmd(pr)
    if exe is not None:
        if args[:2] == ["control", "release"]:
            return True
        if args[:3] == ["lane", "fast", "tell"]:
            return False
        return "release" in args or any(_FAST_HEREDOC in w for w in pr)
    if os.path.basename(pr[0]) in ("gh", "gh-write"):
        if pr[0] == "gh" and _fast_is_data_cmd(pr, single=single):
            return False
        return parse_gh_edit(pr) is not None or pr[:3] == ["gh", "issue", "edit"] or "edit" in pr
    if _fast_is_data_cmd(pr, single=single):
        return False
    joined = " ".join([*(f"{k}={v}" for k, v in envs.items()), *pr])
    return _fast_mentions(joined) or _FAST_HEREDOC in joined


def _fast_part_unsafe(part, *, single, piped=False):
    """True when a single shell part cannot be parsed cleanly or may invoke/wrap gh issue edit or control release."""
    try:
        pw = _part_words(part)
    except Refused:
        return True
    envs, pr = _split_env(pw)
    return _fast_words_unsafe(pr, envs, single=single, piped=piped)


def _fast_check_unparsed(cmd, err, deny):
    stripped = _fast_strip_cat_heredocs(cmd)
    scan = cmd if stripped is None else stripped
    seps = []
    parts = _command_parts(scan.strip(), seps=seps)
    if parts and not any(_fast_part_unsafe(p, single=len(parts) == 1, piped=i > 0 and seps[i - 1] == "|")
                         for i, p in enumerate(parts)):
        return None
    deny(f"Not run: in the fast lane, gh issue edit and control release must be a single plain command ({err}).")
    return False


def fast_check(deny):
    """Scope gh issue edit and control release in a Fast lane session to its own project.
    Returns None when not a Fast lane edit/release, True when allowed, False when denied."""
    got = hook_command(run.IN)
    if got is None:
        return None
    event, cmd = got
    fast = fast_lane_context(event)
    if fast is None:
        return None
    fast_main, fast_slug = fast
    try:
        words = strict_words(cmd)
    except Refused as e:
        return _fast_check_unparsed(cmd, e, deny)
    envs, rest = _split_env(words)
    exe, args = _is_fast_release_cmd(rest)
    is_edit = rest[:3] == ["gh", "issue", "edit"] and bool(_FAST_PLAIN_EDIT_RE.match(cmd))
    is_release = exe is not None and args[:2] == ["control", "release"]
    if not is_edit and not is_release:
        if not _fast_words_unsafe(rest, envs, single=True, piped=False):
            return None
        if not fast_main:
            deny("Not run: could not determine the fast lane's project checkout.")
            return False
        deny("Not run: in the fast lane, run gh issue edit <n> or conveyor.sh control release <n> directly, "
             "with no wrapper or flags before the subcommand.")
        return False
    if not fast_main:
        deny("Not run: could not determine the fast lane's project checkout.")
        return False
    ti = opt(event, "tool_input")
    workdir = opt(ti, "workdir") if isinstance(ti, dict) else None
    if isinstance(workdir, str) and workdir and not _same_dir(_git_main(workdir), fast_main):
        deny(f"Not run: in the fast lane, this command may only run in {fast_main}, not {workdir}.")
        return False
    why = _fast_check_edit(rest, envs, fast_slug) if is_edit else _fast_check_release(exe, args, envs, fast_main)
    if why:
        deny(why)
        return False
    return True


def log_fast_ruling(fast_main, action, answer, issues):
    """Log a Fast lane edit or release to the project Foreman's rulings.jsonl via standinglog; error string or ''."""
    if not fast_main:
        return "could not find main checkout for ruling log"
    env = {k: v for k, v in os.environ.items() if k != "CONVEYOR_FOREMAN_DIR"}
    env["MAIN"] = fast_main
    here = os.path.dirname(common.FHERE)
    env["HERE"] = here
    extra = json.dumps({"action": action, "issues": issues}, separators=(",", ":"))
    try:
        r = subprocess.run(
            ["bash", "-c", '. "$1/lib/standing.sh" && standinglog "$2" "$3" "" lane-fast lf "$4"',
             "_", here, action, answer, extra],
            env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, check=False,
        )
    except OSError as e:
        return str(e)
    if r.returncode != 0:
        return run.sub(r.stderr.decode("utf-8", "surrogateescape")) or f"standinglog exited {r.returncode}"
    return ""
