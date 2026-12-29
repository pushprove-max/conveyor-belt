# SPDX-License-Identifier: Apache-2.0
"""Fast lane PreToolUse scoping and ruling logging for `gh`, `gh-write`, and `conveyor.sh control release`.

Only single plain commands targeting the Fast lane's own project are allowed. Any other invocation shape
(wrapper, path prefix, quoted command name, shell pipe, or heredoc command substitution) is refused. Commands
that only pass text as data (search tools without --pre, git add/commit/log/show/diff/tag/notes, lane fast tell,
single echo/printf, plain file-read/metadata/check commands, sed address-range print scripts, and sh/bash/dash
`-n` syntax checks with no env overrides), or allowlisted plain `gh` subcommands with no inline env overrides,
including `"$(cat <<[-]<delim>\\n...\\n<delim>\\n)"` bodies whose unquoted heredocs contain no command substitutions,
are allowed through untouched."""
import json
import os
import re
import subprocess

from ..snapshot.jqv import opt
from . import common, filing_heredoc, run
from .filing_cause import (
    GLOB,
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
_FAST_DATA_GIT = {"add", "commit", "log", "show", "diff", "tag", "notes"}
_FAST_DATA_CMDS = frozenset({
    "cat", "head", "tail", "nl", "wc", "ls", "stat", "file", "cmp", "diff", "chmod", "shellcheck",
})
_FAST_NOEXEC_SHELLS = frozenset({"sh", "bash", "dash"})
_FAST_SED_SHORT = frozenset("nEruz")
_FAST_SED_LONG = frozenset({"--quiet", "--silent", "--regexp-extended", "--unbuffered", "--null-data"})
_FAST_SED_ADDR = r"(?:[0-9]+|\$)"
_FAST_SED_PRINT = re.compile(
    rf"{_FAST_SED_ADDR}(?:,{_FAST_SED_ADDR})?p(?:[ \t]*;[ \t]*{_FAST_SED_ADDR}(?:,{_FAST_SED_ADDR})?p)*"
)
_FAST_DATA_GH = {("issue", "create"), ("pr", "create"), ("issue", "comment"), ("pr", "comment"), ("pr", "edit")}
_FAST_READ_GH = {
    ("issue", "view"), ("issue", "list"), ("issue", "status"),
    ("pr", "view"), ("pr", "list"), ("pr", "status"), ("pr", "diff"), ("pr", "checks"),
    ("repo", "view"),
}
_FAST_ALLOW_GH = _FAST_DATA_GH | _FAST_READ_GH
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


def _fast_has_target(text):
    """True when quote/backslash/continuation-stripped text mentions gh, gh-write, or control+release."""
    norm = _FAST_STRIP_QUOTES.sub("", text)
    return bool(
        _FAST_GH_RE.search(norm)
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


def _fast_is_allowed_gh(pr):
    """True when pr is a plain gh command on the allowlist of non-issue-edit subcommands."""
    return len(pr) >= 3 and pr[0] == "gh" and (pr[1], pr[2]) in _FAST_ALLOW_GH


def _fast_is_safe_sed(rest):
    """True when sed only runs address-range print scripts (e.g. `sed -n 1,40p file`), never e/f/w/r commands."""
    if len(rest) < 2 or rest[0] != "sed":
        return False
    i, after_dd = 1, False
    while i < len(rest) and rest[i].startswith("-") and rest[i] != "-":
        w = rest[i]
        if w == "--":
            after_dd = True
            i += 1
            break
        if w in _FAST_SED_LONG or (len(w) > 1 and not w.startswith("--") and all(c in _FAST_SED_SHORT for c in w[1:])):
            i += 1
            continue
        return False
    if i >= len(rest) or not _FAST_SED_PRINT.fullmatch(rest[i]):
        return False
    tail = rest[i + 1:]
    if not after_dd and tail:
        if tail[0] == "--":
            tail = tail[1:]
        elif any(a.startswith("-") and a != "-" for a in tail):
            return False
    return True


def _fast_is_safe_noexec(rest, envs):
    """True when sh/bash/dash runs strictly in syntax-check mode (`-n`) with no env overrides or extra flags."""
    if envs or len(rest) < 3 or rest[0] not in _FAST_NOEXEC_SHELLS or rest[1] != "-n":
        return False
    if rest[2] == "--":
        return len(rest) >= 4
    return not any(w.startswith(("-", "+")) for w in rest[2:])


def _fast_is_data_cmd(rest, *, single, envs=None):
    """True when rest (env-stripped words of one plain command) only reads/checks data, never running gh."""
    if not rest:
        return False
    head = rest[0]
    if head in SEARCH_TOOLS:
        return head != "rg" or not any(w == "--pre" or w.startswith("--pre=") for w in rest[1:])
    if head in ("echo", "printf"):
        return single
    if head in _FAST_DATA_CMDS:
        return True
    if _fast_is_safe_sed(rest) or _fast_is_safe_noexec(rest, envs):
        return True
    if head == "git" and len(rest) >= 2 and rest[1] in _FAST_DATA_GIT:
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
    """True when parsed env/words of one shell part may invoke control release, gh-write, or an unallowed gh command,
    or wrap one."""
    env_text = " ".join(f"{k}={v}" for k, v in envs.items())
    env_unsafe = bool(envs) and (_fast_has_target(env_text) or any(_FAST_HEREDOC in v for v in envs.values()))
    if not pr:
        return env_unsafe
    if _is_shell_exec(pr, piped=piped):
        return True
    exe, args = _is_fast_release_cmd(pr)
    if exe is not None:
        if args[:2] == ["control", "release"] or args[:1] == ["gh-write"]:
            return True
        if args[:3] == ["lane", "fast", "tell"]:
            return env_unsafe
        return "release" in args or any(_FAST_HEREDOC in w for w in pr) or env_unsafe
    head = os.path.basename(pr[0])
    if head in ("gh", "gh-write"):
        return bool(envs) or not _fast_is_allowed_gh(pr)
    if _fast_is_data_cmd(pr, single=single, envs=envs):
        return env_unsafe
    joined = f"{env_text} {' '.join(pr)}" if env_text else " ".join(pr)
    return _fast_has_target(joined) or _FAST_HEREDOC in joined


_FAST_VAR_SENTINEL = "\x00FAST_VAR\x00"
_FAST_SAFE_VAR_RE = re.compile(r"\$(?:[A-Za-z_][A-Za-z0-9_]*|\{[A-Za-z_][A-Za-z0-9_]*\})")
_FAST_PLAIN_PATH_RE = re.compile(r"[A-Za-z0-9_./+:-]+")
_FAST_VAR_CMDS = _FAST_DATA_CMDS | frozenset({"echo", "printf"}) | frozenset(SEARCH_TOOLS)


def _fast_skip_redir(s, i):
    """If s[i:] starts a plain stream redirection (e.g. `2>&1`, `>/tmp/out`, `<in`), return its end index, else None.
    Never accepts `<<`, `<<<`, `<(`, `>(`, `>|`, or redirection targets containing shell metacharacters."""
    n, j = len(s), i
    if s[j].isdigit() and j + 1 < n and s[j + 1] in "<>":
        j += 1
    if j >= n or s[j] not in "<>":
        return None
    op = s[j]
    j += 1
    if op == ">" and j < n and s[j] == ">":
        j += 1
    if j < n and s[j] in "<>(|":
        return None
    if op == ">" and j < n and s[j] == "&":
        if j + 1 < n and s[j + 1].isdigit() and (j + 2 == n or s[j + 2] in " \t"):
            return j + 2
        return None
    while j < n and s[j] in " \t":
        j += 1
    m = _FAST_PLAIN_PATH_RE.match(s, j)
    if not m:
        return None
    end = m.end()
    if end < n and s[end] not in " \t":
        return None
    return end


def _fast_strip_redirs(part):
    """Strip plain stream redirections outside quotes from part; None on any unsupported redirection or unclosed quote."""
    out, i, n = [], 0, len(part)
    while i < n:
        c = part[i]
        if c in "'\"":
            end = part.find(c, i + 1)
            if end < 0 or (c == '"' and any(x in part[i + 1:end] for x in "`\\")):
                return None
            out.append(part[i:end + 1])
            i = end + 1
            continue
        if c in "<>" or (c.isdigit() and (i == 0 or part[i - 1] in " \t") and i + 1 < n and part[i + 1] in "<>"):
            end = _fast_skip_redir(part, i)
            if end is None:
                return None
            out.append(" ")
            i = end
            continue
        out.append(c)
        i += 1
    return "".join(out)


def _fast_replace_safe_vars(part):
    """Replace plain $VAR / ${VAR} outside single quotes with _FAST_VAR_SENTINEL; None on any other $, `, or \\."""
    out, i, n = [], 0, len(part)
    while i < n:
        c = part[i]
        if c == "'":
            end = part.find("'", i + 1)
            if end < 0:
                return None
            out.append(part[i:end + 1])
            i = end + 1
        elif c == '"':
            end = part.find('"', i + 1)
            if end < 0:
                return None
            body = part[i + 1:end]
            if "`" in body or "\\" in body:
                return None
            scrubbed = _FAST_SAFE_VAR_RE.sub(_FAST_VAR_SENTINEL, body)
            if "$" in scrubbed:
                return None
            out.append(f'"{scrubbed}"')
            i = end + 1
        elif c == "$":
            m = _FAST_SAFE_VAR_RE.match(part, i)
            if not m:
                return None
            out.append(_FAST_VAR_SENTINEL)
            i = m.end()
        else:
            out.append(c)
            i += 1
    return "".join(out)


def _fast_part_words(part):
    """Parse one Fast lane shell part with an allowlist: plain words, else plain redirections, else non-head globs
    and plain $VAR/${VAR} expansions inside _FAST_VAR_CMDS. Raises Refused otherwise."""
    try:
        return _part_words(part)
    except Refused:
        pass
    no_redir = _fast_strip_redirs(part)
    if no_redir is None:
        raise Refused("an unsupported redirection")
    try:
        return strict_words(no_redir)
    except Refused:
        pass
    safe = _fast_replace_safe_vars(no_redir)
    if safe is None:
        raise Refused("an unsupported expansion")
    ws = strict_words(safe, glob=True)
    envs, pr = _split_env(ws)
    if (envs or not pr or _FAST_VAR_SENTINEL in pr[0] or any(c in GLOB for c in pr[0])
            or pr[0] not in _FAST_VAR_CMDS):
        raise Refused("a glob or expansion in a command outside the allowlist")
    return ws


def _fast_part_unsafe(part, *, single, piped=False):
    """True when a single shell part cannot be parsed cleanly or may invoke or wrap gh, gh-write, or control release."""
    try:
        pw = _fast_part_words(part)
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
    deny(f"Not run: in the fast lane, gh commands and control release must be a single plain command ({err}).")
    return False


def _fast_deny_reason(rest):
    """Clear refusal message distinguishing direct gh/gh-write/conveyor.sh calls from other commands naming gh."""
    exe, _ = _is_fast_release_cmd(rest)
    if exe is not None or (rest and os.path.basename(rest[0]) in ("gh", "gh-write")):
        return (
            "Not run: in the fast lane, run only gh issue edit <n>, an allowed gh issue/pr/repo subcommand, "
            "or conveyor.sh control release <n> directly, with no wrapper, env override, or flags before the subcommand."
        )
    target = rest[0][:40] if rest else "environment assignment"
    return (
        f"Not run: in the fast lane, {target} may invoke or wrap gh, gh-write, or control release. "
        "To inspect or check files named gh, use a plain read or check command (such as cat, head, tail, "
        "sed -n <range>p, chmod, bash -n, or shellcheck). To call gh or control release, run only gh issue edit <n>, "
        "an allowed gh issue/pr/repo subcommand, or conveyor.sh control release <n> directly."
    )


def fast_check(deny):
    """Scope gh, gh-write, and control release in a Fast lane session to its own project.
    Returns None when not a Fast lane edit/release, True when allowed, False when denied."""
    got = hook_command(run.IN)
    if got is None:
        return None
    event, cmd = got
    # Check the whole command, including heredoc bodies, before either parser can refuse it.
    if not _fast_has_target(cmd):
        return None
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
        deny(_fast_deny_reason(rest))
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
