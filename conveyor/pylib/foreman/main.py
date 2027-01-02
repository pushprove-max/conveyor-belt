# SPDX-License-Identifier: Apache-2.0
"""foreman.sh setup | launch [--cli <name>] [--new] [<claude argument>...] | login --cli <name> | claim <session id> | ask <repo> <command> [<argument>...]
| note <card> [--ask | --answer] <text> [--options <file>] | off [session id] | start | rules | state | words | live | filing | filed
| procedures ["<section>"] | plan-drop <plan file>
Foreman mode (plan docs/plans/conveyor-plugin-2026-11-10.md, section 11b), run by conveyor/foreman/foreman.sh, a
wrapper that execs this module with the same arguments, stdin, exit codes and output. The Foreman is a Claude session
in a project's main checkout that watches that project's Conveyor (or its group's: common.mine) and brings the owner
what needs them: it files issues, clears blocked cards the same turn and takes to the owner only what its still-ask
list and rules name; it builds nothing itself. Claude Code runs the plugin's hooks (hooks/hooks.json, run in every session
through the shim): start and waiter.sh --start (asyncRewake, run as CONVEYOR_WAITER_START=1) at SessionStart; stop.sh
state, stop.sh reply and waiter.sh (asyncRewake) at Stop; waiter.sh --check after each prompt and each tool call, which
starts the waiter again when none runs; filing before a Bash call and filed after it, failed or not (each through
filing-hook.sh, which ends at once, with no shim, for a command that files no issue). Filing checks apply in both
lanes and in every session that files in a Conveyor project.
setup (`conveyor.sh setup --foreman`, re-runnable; CONVEYOR_MAIN names the main checkout): checks the host file's
  records, makes this project's Foreman's folder ($FD: `foreman` in its state folder, a group's in its first
  project's) with an empty state.md when it has none, and writes $FD/settings.json, the launcher's settings: its
  environment (CONVEYOR_FOREMAN=1, the folder, the 1-hour prompt cache; the launcher sets the main checkout it runs
  in, as a group's Foreman may run in any of its projects). Each launch refreshes the compact window from
  compact.claude. Into the checkout it writes env.CLAUDE_CODE_PROMPT_CACHE_TTL=1h in .claude/settings.local.json (other keys
  kept; a file that is not a JSON object left as it is), so a claimed Foreman's session restarted there gets the
  1-hour cache; the claim says when its session runs with another. Another project's Foreman is set up by the same
  command there. Both files get env.CLAUDE_AUTOCOMPACT_PCT_OVERRIDE from foreman.compactAt, or neither has it when it
  is not set. For interactive Antigravity, when agy is on PATH or ~/.gemini/config exists, setup installs
  agy-hook.sh beside the foreman.sh launcher and registers the conveyor group in ~/.gemini/config/hooks.json.
  For interactive Codex it installs codex-hook.sh and merges the five events into CODEX_HOME/hooks.json.
  For interactive OpenCode it installs opencode-hook.sh and the Foreman plugin in OpenCode's plugins folder.
launch [--cli <name>] [--new] (`conveyor.sh foreman`): only Claude starts in the main checkout. First, for each CLI, the
  clone moves to the project's newest main and gets the engine that its hooks run from (foremanclone.py).
  Claude gets CONVEYOR_FOREMAN=1, uses those settings and resumes the marked
  session (`--resume <id>`) when its holder is gone and its transcript exists. With --new, Claude starts fresh.
  With --strict-mcp-config (when the claude's --help lists it), so no user MCP server loads, unless foreman.mcpConfig
  of the host file is "inherit" (none) or a file's path (with --mcp-config <its full path>; a relative path is read
  from the main checkout), or the claude arguments before
  a "--" name their own; a bad foreman.mcpConfig fails launch and setup, and setup then writes no file (_mcp_config).
claim <session id> [observed holder] (the picker checks its answer against that holder): makes the session Foreman, one per
  project or group (common_claim.claim), says so in one line, then gives the session what start gives it. off
  (/conveyor-belt:foreman off): ends the role unless a former holder tries to stop its successor.
words (UserPromptSubmit): the owner asks for the role in words, a prompt that is only "start your role" or "you are
  the Foreman" (any case, a closing . or !): in a session in a project's main checkout (one with a pack,
  .conveyor/project.json; never a worktree, as a card's), it claims the role as claim does, and tells the session to
  reply with the claim's first line (and its line on a prompt cache time other than 1h). Other prompts in the main
  checkout warn a displaced Foreman once about a live holder or reclaim after the holder and its waiter end.
  The first other prompt of a Foreman session that start did not name (one
  that took the role by claim, a Bash command) names it "<project> - foreman" (sessionTitle, see start.title), once.
start (SessionStart): in the launcher's session (CONVEYOR_FOREMAN=1), at its first start, fresh or resumed, first
  asks before replacing a live holder, otherwise marks it the Foreman. A resumed session given a new id whose
  transcript is the Claude Foreman's takes the mark over, unless it lost the role; so does a /clear in the Foreman's own
  Claude Code process (start.cleared_). Then, for the Foreman session only, the Foreman's rules (with auto's rules and
  the standing kinds of routine yes each record's pack turns on, asked of the record: `conveyor.sh auto standing`),
  then its saved state: the DONE items of state.md archived (archive.py), a warning line when the project runs an old
  engine here (`conveyor.sh take stale`), a live summary built fresh (never saved), then state.md, cut to its cap. The
  output is JSON: that text as additionalContext, and sessionTitle "<project> - foreman", the Foreman session's name
  (the first project mine names). A fast lane session gets how to send the Foreman a message, and where its code is
  except after a compaction (start.fastlane). A research lane session gets the research lane rules and updates to
  main except after a compaction (start.researchlane).
start --rules-apart: the start without rules.md (see rules); the plugin's hook passes it. An engine from before the
  rules hook ignores it and puts rules.md before the rest when the whole fits, or a Read line in its place when it
  does not; a start without it here puts rules.md after the rest, cut to what the limit leaves.
start --state-apart: the start without state.md (see state); the plugin's hook passes it. A start without it (a plugin
  from before the state hook) keeps state.md in the start, as above.
state (SessionStart, a hook of its own): in the Foreman session only, once start has ended (so after its archive),
  $FD/state.md under STATE_LIMIT, cut at a whole line with a Read line when it is longer, with the over-cap warning
  and a line "# Note: <k> open item(s) are older than 7 days: <their dates>" (context.state_old); any other session
  gets nothing.
rules (SessionStart, a hook of its own): in the Foreman session only, this project's $FD/rules.md, under RULES_LIMIT,
  cut at a whole line with a Read line when it is longer; any other session gets nothing. claim prints it in a session
  already running. A session that was the Foreman and no longer is gets one line saying so, once, shown to the owner
  (systemMessage). Any other new session (source startup) in a project's main checkout (start.inmain; never a
  worktree, as a card's, a lane's or a reviewer's, nor a session with CONVEYOR_CARD or CONVEYOR_LANE set) takes the
  role by itself (start.auto): when no session is marked, or the marked one is gone (start.running), it claims it and
  says so in one line; when a live session holds it, it claims nothing and is told to ask the owner by the picker, as
  its first act, whether to take it over ("Take over" runs the claim; "Leave it" leaves it a normal session, not
  asked again in it).
live: the live summary (live.py), at most 1500 bytes of whole lines, apart from unavailable lines, which always print.
filing (PreToolUse, Bash) and filed (PostToolUse and PostToolUseFailure, Bash): an issue the Foreman files (a command
  holding `issue create` or `issue new`: gh's, or the engine's gh-write) starts held, so nothing it files is built
  before the owner's yes; the Foreman releases it (conveyor.sh control release) once the owner says yes. The
  filing command is read by an allowlist (pylib/foreman/filing_cause.py filing_read): one plain `gh
  issue create ... --body-file <path>` or `foreman.sh ask <project> testissue ...`; any other (a pipe, a command list,
  a here-document, a substitution, a redirection, an inline `--body`) is refused first, naming what was refused. An
  unfenced `Plan:` line in the body is refused next (PLAN_LINE); a fix
  issue (a `## What happens now` section or a `bug` label) with no `## Cause` section holding at least 20 real
  characters is refused next (issue_no_cause); an issue with a `## What to build` section and no `## Design` section
  holding at least 20 real characters is refused next (issue_no_design), then an issue whose `## Done when` section names
  a doc or the brief outside quoted example text with a statement verb (say, state, tell, describe, explain, document,
  give the rule) and a flat word (no, never, only, every, all, nothing, none, always) with no `Exceptions:` line in its
  `## Design` section
  (issue_no_exceptions), and after that an issue with no line `Benefit: <text>` or `Guards: <text>`
  (issue_no_benefit), then an issue with no `## Done when` section that holds a `- <text>` bullet
  (issue_no_donewhen), and last an issue whose mockup `## Controls` or `## Data` checks fail (issue_no_actions).
  filing, before the command runs, marks the record the command files in and no other project's (filing-target.sh
  targets, pylib/foreman/filing_target.py: the record of its -R or --repo repository, else of the checkout the hook
  input's cwd is in; a command whose project cannot be read is refused, however many records the host file has)
  (conveyor.sh control filing on: its loop holds a follow-up too) and sets each whose new issues start in the queue to
  start them held (conveyor.sh control start held), so an issue is held from its first sight, however long the command
  runs on; when a record cannot be set, or the command is to run in the background, the command is refused, naming
  each record, its main and why (filing_bad). filed holds every issue the command's output links
  (github.com/<owner>/<name>/issues/<n>, but not one in an example line of gh's help text, which starts with "$ ") in
  the record whose main checkout's GitHub repository is <owner>/<name> (read on the host file's ssh host for a main
  not on this machine), else the record named <name> whose main's repository cannot be read, letter case aside
  (common.record_of, which filing-target.sh uses too), unless it was released or held already, or is an older issue
  opened in the queue (conveyor.sh control adopt; control hold in a record whose engine has no adopt), so a release
  given before filed runs stays, and tells the Foreman which it holds, which were released and which were older; then
  it sets back to the queue each record a filing set to held, and takes each mark off (common_filing.unmark), once no
  other filing, of any Foreman, is in flight (SF, below), which holds every open issue opened while it was held, a
  follow-up too (conveyor.sh control start queue filed), so an issue the output does not link (`gh issue create ... |
  grep -oE '[0-9]+$'`) is held too, and one released already stays released; of the records it could not set back,
  the Foreman is asked to set by hand only this filing's (filing-target.sh left). An output that links fewer issues
  than the command has `issue create` calls is told to the Foreman, who holds the issue it filed at once; in a record
  that started new issues held before the filing began, filed then holds every open issue opened since (conveyor.sh
  control adopt since). The research lane (lanes/research.sh) runs these two as well, with CONVEYOR_LANE=research and
  its own folder as $FD, so an issue it files starts held too.
note <card> [--ask | --answer] <text> [--options <file>] (the Foreman, by Bash, on a blocked card): note.sh, which says what it
  keeps and what shows it. `ask <repo> note ...` names it in one line (conveyor.sh has no note command).
ask <repo> <command> [<argument>...]: one engine command of that record of this Foreman's (common.mine), run where the
  record is (common_filing.ask: over ssh when the host file names a host); the standing kinds' rules name it
  (context.context_mid)."""
import functools
import glob
import io
import json
import os
import re
import shlex
import shutil
import string
import subprocess
import sys
import tempfile

from .. import claudeplugin, compact, foremanclone, local_checkout
from ..control import seats
from ..snapshot.facts import writeatomic
from ..snapshot.jqv import gsub
from . import (
    client,
    common,
    common_claim,
    common_filing,
    common_local,
    context,
    filing,
    filing_plan,
    live,
    run,
    start,
    step,
    terminal,
)

USAGE = ("usage: foreman.sh setup | launch [--cli <name>] [--model <name>] [--effort <name>] [--new] [<claude argument>...] | login --cli <name> | claim <session id> | ask <repo> <command> "
         "[<argument>...] | note <card> [--ask | --answer] <text> [--options <file>] | off [session id] | start | rules | rules-update <session id> [--defer <name>] [--stop <key>] [--rules-file <path>] [--if-tracked] [--wait] | --commit <name> [--wait] | state | words | live | "
         "filing | filed | procedures [\"<section>\"] | plan-drop <plan file>")
HOOKS = ("start", "rules", "state", "words", "filing", "filed")


def _err(text):
    print(text, file=sys.stderr)


def _pretty(v):
    """The value as jq writes it with no -c: two spaces an indent."""
    return json.dumps(v, indent=2, ensure_ascii=False) + "\n"


def setup(_args):
    """foreman.sh setup: the Foreman's folder, its state file and the launcher's settings (the module's text)."""
    m = common.mine()
    if not m:
        return 1
    n, main, fd = " ".join(r for r, _ in m), run.MAIN, common.FD
    if not _pinned(main):
        _err(f"foreman: the pack of {main} must set plugin.commit (40-char commit) or plugin.follow "
             '("releases" or "main"). Run /conveyor-belt:setup first')
        return 1
    # foreman.compactAt and foreman.subagentModel, read before any file is written: a bad value changes none.
    pct, sub = _compact(), _subagent_model()
    if pct is None or sub is None or _mcp_config() is None:
        return 1
    if not _settings(fd, pct, sub):
        return 1
    with claudeplugin.settings_lock(main):
        if _local(main, pct, sub) != 0:
            return 1
    if not _agy_hooks(common._home()) or not _codex_hooks() or not _opencode_plugin():
        return 1
    run.out(f"foreman: wrote the launcher's settings {fd}/settings.json, for {common.NAME}, watching {len(m)} record(s) "
            f"of {common.HOSTF}, this project's own or its group's ({n}), and no other; start it with /conveyor-belt:foreman "
            "in a Claude Code session in this checkout (or conveyor foreman); another project gets its own Foreman by "
            "this setup there\n")
    return 0


def _agy_hooks(home):
    folder = os.path.join(home, ".gemini", "config")
    override = os.environ.get("CONVEYOR_AGY_HOOKS")
    if not override and not os.path.isdir(folder) and not shutil.which("agy"):
        return True
    path = override or os.path.join(folder, "hooks.json")
    launcher, error = common_claim.agy_hook_launcher()
    return _install_hooks(path, launcher, error, _agy_entries)


def _agy_entries(groups, launcher):
    entries = {}
    for event in ("SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "Stop"):
        handler = {"type": "command", "timeout": 30, "command": f"{shlex.quote(launcher)} {event}"}
        if event in ("PreToolUse", "PostToolUse"):
            entries[event] = [{"matcher": "*", "hooks": [handler]}]
        else:
            entries[event] = [handler]
    groups["conveyor"] = entries
    return True


def install_opencode_plugin(plugins):
    _, error = common_claim.opencode_hook_launcher()
    if error:
        _err(error)
        return False
    path = os.path.join(plugins, "conveyor-foreman.js")
    try:
        with open(os.path.join(os.path.dirname(common.CODE), "hooks", "opencode-foreman.js"), encoding="utf-8") as f:
            content = f.read()
        try:
            with open(path, encoding="utf-8") as prev_f:
                previous = prev_f.read()
        except OSError:
            previous = None
        os.makedirs(plugins, exist_ok=True)
        if writeatomic(path, content):
            if previous is not None and previous != content:
                _err(f"foreman: updated {path}; restart already-open OpenCode sessions to load JS plugin changes (HTML mockup auto-watch runs immediately via pretool)")
            return True
    except OSError as exc:
        _err(str(exc))
    _err(f"foreman: could not write {path}")
    return False


def _opencode_plugin():
    folder = os.path.join(common._env("XDG_CONFIG_HOME", common._home() + "/.config"), "opencode")
    if not os.path.isdir(folder) and not shutil.which("opencode"):
        return True
    plugins = common._env("CONVEYOR_OPENCODE_PLUGINS", os.path.join(folder, "plugins"))
    return install_opencode_plugin(plugins)


def _codex_hooks():
    folder = common._env("CODEX_HOME", os.path.join(common._home(), ".codex"))
    if not os.path.isdir(folder) and not shutil.which("codex"):
        return True
    path = common._env("CONVEYOR_CODEX_HOOKS", os.path.join(folder, "hooks.json"))
    launcher, error = common_claim.codex_hook_launcher()
    return _install_hooks(path, launcher, error, _codex_entries)


def _codex_entries(config, launcher):
    hooks = config.setdefault("hooks", {})
    if not isinstance(hooks, dict):
        return False
    for event in ("SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"):
        entries = hooks.setdefault(event, [])
        if not isinstance(entries, list) or any(
            not isinstance(group, dict) or not isinstance(group.get("hooks"), list)
            or not all(isinstance(handler, dict) for handler in group["hooks"]) for group in entries
        ):
            return False
        command = f"{shlex.quote(launcher)} {event}"
        entry = {"hooks": [{"type": "command", "timeout": 30, "command": command}]}
        if event == "PreToolUse":
            entry["matcher"] = "^(Bash|Edit|Write|MultiEdit|apply_patch)$"
            legacy = {"matcher": "^Bash$", "hooks": entry["hooks"]}
            if entry in entries:
                entries[:] = [group for group in entries if group != legacy]
            elif legacy in entries:
                entries[entries.index(legacy)] = entry
                entries[:] = [group for group in entries if group != legacy]
            else:
                entries.append(entry)
        elif entry not in entries:
            entries.append(entry)
    return True


def _install_hooks(path, launcher, error, merge):
    if error:
        _err(error)
        return False
    try:
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        try:
            with open(path, encoding="utf-8") as f:
                groups = json.load(f, object_pairs_hook=step._unique, parse_constant=step._invalid_number)
        except FileNotFoundError:
            groups = {}
        except (ValueError, step.Pause):
            groups = None
        if not isinstance(groups, dict):
            _err(f"foreman: {path} is not a JSON object. Left it unchanged.")
            return True
        if not merge(groups, launcher):
            _err(f"foreman: {path} has invalid hook entries. Left it unchanged.")
            return True
        if writeatomic(path, _pretty(groups)):
            return True
    except OSError as exc:
        _err(str(exc))
    _err(f"foreman: could not write {path}")
    return False


def _fmt_pin(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def _valid_commit(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{40}", value) is not None


def _pin_plugin_error(pack, plug):
    """Validate the plugin object of a project pack; return None when valid, else an error message."""
    want = 'set plugin.commit (40-char commit) or plugin.follow ("releases" or "main")'
    if not isinstance(plug, dict):
        label = "is missing plugin" if plug is None else f"has invalid plugin ({_fmt_pin(plug)})"
        return f"{pack} {label}: {want}"
    commit, follow = plug.get("commit"), plug.get("follow")
    if commit is not None and commit is not False:
        return None if _valid_commit(commit) else f"{pack} has invalid plugin.commit ({_fmt_pin(commit)}): {want}"
    if follow in ("main", "releases"):
        return None
    if follow is not None:
        return f"{pack} has invalid plugin.follow ({_fmt_pin(follow)}): {want}"
    label = "has invalid plugin.commit (false)" if commit is False else "is missing plugin.commit or plugin.follow"
    return f"{pack} {label}: {want}"


def _pin_error(main):
    """Return None when main's pack pins a valid 40-char commit or follows releases/main, else the error text."""
    pack = f"{main}/.conveyor/project.json"
    try:
        with open(pack, encoding="utf-8") as f:
            data = json.load(f)
    except OSError as exc:
        return f"{pack} is unreadable ({exc.strerror or exc})"
    except ValueError:
        return f"{pack} is not valid JSON"
    if not isinstance(data, dict):
        return f"{pack} must be a JSON object with plugin.commit or plugin.follow"
    return _pin_plugin_error(pack, data.get("plugin"))


def _pinned(main):
    """Whether the pack of main pins a 40-char Conveyor commit or follows releases or main."""
    return _pin_error(main) is None


def _compact():
    """foreman.compactAt of the host file as text, "" with none; None, said, when it is not a whole number from 1 to
    100."""
    try:
        fm = common._hostjson().get("foreman")
    except (OSError, ValueError, AttributeError):
        fm = None
    if not isinstance(fm, dict) or fm.get("compactAt") is None:
        return ""
    v = fm["compactAt"]
    if isinstance(v, (int, float)) and not isinstance(v, bool) and v == int(v) and 1 <= v <= 100:
        return str(int(v)) if isinstance(v, int) else json.dumps(v)
    _err(f"foreman: foreman.compactAt in {common.HOSTF} is {json.dumps(v, ensure_ascii=False, separators=(',', ':'))}, "
         "not a whole number from 1 to 100")
    return None


@functools.lru_cache(maxsize=1)
def _subagent_default():
    with open(os.path.join(common.CODE, "lib", "control-defaults.json"), encoding="utf-8") as f:
        return json.load(f)["defaults"]["foremanSubagent"]


def _subagent_model():
    """foreman.subagentModel of the host file, the model of the Foreman's subagents: the checked default with none (or
    null), "" for "inherit" or a name outside the project's Claude list, else the model name; None, said, for any other
    value: one not a text, an empty text, or a text with a character outside A-Z a-z 0-9 . _ : -."""
    v = common.subagent_model()
    if v is None:
        try:
            model = _subagent_default()
            models = common.subagent_models()
            if not models:
                return model
            result = subprocess.run(
                ["jq", "-er", "--arg", "c", "claude", "--arg", "m", model,
                 "-f", os.path.join(common.CODE, "jq", "defaultmodel.jq")],
                input=json.dumps({"claude": models}), text=True, capture_output=True, check=True)
            sys.stderr.write(result.stderr)
            return result.stdout.rstrip("\n")
        except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as e:
            _err(f"foreman: cannot read the subagent model from control-defaults.json: {e}")
            return None
    if v == "inherit":
        return ""
    if isinstance(v, str) and common.MODEL_NAME.fullmatch(v):
        return "" if common.subagent_model_missing(v) else v
    _err(f"foreman: foreman.subagentModel in {common.HOSTF} is "
         f"{json.dumps(v, ensure_ascii=False, separators=(',', ':'))}, not \"inherit\", null or a model name of the "
         "characters A-Z a-z 0-9 . _ : -")
    return None


def _mcp_config():
    """The MCP arguments of foreman.mcpConfig of the host file: ["--strict-mcp-config"] with none (or null), so no user
    MCP server loads; [] for "inherit"; ["--strict-mcp-config", "--mcp-config", <full path>] for the path of a regular
    file that can be read: a leading ~ expanded, and a relative path read from the main checkout (run.MAIN), where
    conveyor.sh runs and launch goes. None, said, for any other value."""
    try:
        fm = common._hostjson().get("foreman")
    except (OSError, ValueError, AttributeError):
        fm = None
    if not isinstance(fm, dict) or fm.get("mcpConfig") is None:
        return ["--strict-mcp-config"]
    v = fm["mcpConfig"]
    if v == "inherit":
        return []
    if isinstance(v, str) and v:
        p = os.path.join(run.MAIN, os.path.expanduser(v))
        if os.path.isfile(p) and os.access(p, os.R_OK):
            return ["--strict-mcp-config", "--mcp-config", p]
    _err(f"foreman: foreman.mcpConfig in {common.HOSTF} is {json.dumps(v, ensure_ascii=False, separators=(',', ':'))}, "
         f'not "inherit", null or the path (full, from ~ or from {run.MAIN}) of a file that can be read')
    return None


def _mcp_args(mcp, args):
    """The MCP flags launch adds before the claude arguments <args>: <mcp> (_mcp_config()'s), none when <args> name
    their own before a "--" (after it, a word is the prompt), and without --strict-mcp-config when the claude does not
    take it (_strict_ok)."""
    opts = args[:args.index("--")] if "--" in args else args
    if any(a in ("--strict-mcp-config", "--mcp-config") or a.startswith("--mcp-config=") for a in opts):
        return []  # the caller's own MCP flags
    if mcp[:1] == ["--strict-mcp-config"] and not _strict_ok():
        return mcp[1:]
    return mcp


def _strict_ok():
    """Whether the claude on PATH lists --strict-mcp-config in its --help (an older one refuses a flag it does not
    know), read as claudedyn() of lib/control.sh reads it: in an empty scratch folder, at most 60 seconds."""
    try:
        with tempfile.TemporaryDirectory() as d:
            h = subprocess.run(["claude", "--help"], cwd=d, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.DEVNULL, timeout=60, check=False).stdout
    except (OSError, subprocess.SubprocessError):
        return False
    return re.search(r"(^|[\s,])--strict-mcp-config([\s,=]|$)", h.decode("utf-8", "replace"), re.MULTILINE) is not None


def _state(fd):
    try:
        os.makedirs(fd, exist_ok=True)
        try:
            with open(fd + "/state.md", "x", encoding="utf-8") as f:
                f.write(f"# {common.NAME}: saved state\n")
            run.out(f"foreman: wrote the state file {fd}/state.md\n")
        except FileExistsError:
            if not os.path.isfile(fd + "/state.md"):
                raise
    except OSError as e:
        _err(f"foreman: {e}")
        return False
    return True


def _settings(fd, pct=None, sub=None):
    """Refresh the token limit on each launch. Setup also sets the percentage and model."""
    path = fd + "/settings.json"
    try:
        tokens = compact.limit(common._hostjson(), "claude")
        # The lock needs the folder. Check first-launch values before creating it.
        defaults = None
        if not os.path.isdir(fd):
            if pct is None:
                defaults = _compact(), _subagent_model()
                if None in defaults:
                    return False
            os.makedirs(fd, exist_ok=True)
        with claudeplugin.settings_lock(fd):
            settings = {}
            if os.path.isfile(path):
                with open(path, encoding="utf-8") as f:
                    settings = json.load(f)
            elif defaults is not None:
                pct, sub = defaults
            elif pct is None:
                pct, sub = _compact(), _subagent_model()
                if pct is None or sub is None:
                    return False
            if not isinstance(settings, dict) or not isinstance(settings.setdefault("env", {}), dict):
                raise TypeError(f"Check the settings object and env in {path}.")
            if not _state(fd):
                return False
            env = settings["env"]
            env.update(CONVEYOR_FOREMAN="1", CONVEYOR_FOREMAN_DIR=fd, CLAUDE_CODE_PROMPT_CACHE_TTL="1h")
            for key, value in ((compact.CLAUDE, tokens), ("CLAUDE_AUTOCOMPACT_PCT_OVERRIDE", pct),
                               ("CLAUDE_CODE_SUBAGENT_MODEL", sub)):
                if value:
                    env[key] = value
                elif value == "":
                    env.pop(key, None)
            if not writeatomic(path, _pretty(settings)):
                raise OSError(f"Could not write {path}")
    except (OSError, TypeError, ValueError) as exc:
        _err(f"foreman: {exc}")
        return False
    return True


def _local(main, pct, sub):
    """A Foreman claimed in an ordinary session gets the 1-hour cache, the compact point <pct> and the subagent model
    <sub> from the main checkout's local settings (each of the last two taken out when empty), every other key kept; a
    file that is not a JSON object is not ours to rewrite. 1 when it could not be written."""
    sl = main + "/.claude/settings.local.json"
    if not shutil.which("claude") and not os.path.isdir(run.cc()) and not os.path.isdir(main + "/.claude"):
        run.out(f"foreman: skipped Claude local settings {sl}: Claude Code is not installed\n")
        return 0
    try:
        cur = json.loads(run.cat(sl)) if os.path.exists(sl) else {}
    except ValueError:
        cur = None
    if isinstance(cur, dict):
        e = cur.get("env")
        e = e if isinstance(e, dict) else {}
        e["CLAUDE_CODE_PROMPT_CACHE_TTL"] = "1h"
        if pct:
            e["CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"] = pct
        else:
            e.pop("CLAUDE_AUTOCOMPACT_PCT_OVERRIDE", None)
        if sub:
            e["CLAUDE_CODE_SUBAGENT_MODEL"] = sub
        else:
            e.pop("CLAUDE_CODE_SUBAGENT_MODEL", None)
        cur["env"] = e
        try:
            os.makedirs(main + "/.claude", exist_ok=True)
            with open(sl + ".new", "w", encoding="utf-8") as f:
                f.write(_pretty(cur))
            os.replace(sl + ".new", sl)
        except OSError:
            try:
                os.unlink(sl + ".new")
            except OSError:
                pass
            _err(f"foreman: the 1-hour prompt cache could not be set in {sl}")
            return 1
        run.out(f"foreman: set the 1-hour prompt cache (env.CLAUDE_CODE_PROMPT_CACHE_TTL) in {sl}\n")
    else:
        _err(f"foreman: {sl} is not a JSON object, so it is left as it is; a Foreman claimed in a session here keeps that "
             "session's prompt cache time")
    return 0


def _place_error(main):
    """Why no Foreman of main starts in this session or folder, else None."""
    cwd = os.getcwd()
    if os.environ.get("CONVEYOR_CARD") or os.environ.get("CONVEYOR_LANE"):
        return "start outside a card or lane"
    if cwd != common._real(main):
        return f"run from the main checkout root {main} (current directory is {cwd})"
    if common._real(common.git_main()) != cwd:
        return f"{cwd} is not the repository's main checkout (for example, a worktree)"
    return None


def _update_clone(main):
    """The clone at main at its project's newest main, or a line that says why not. With no remote build host main is the
    checkout that the loop uses, which stays as it is."""
    if local_checkout.is_remote_host(common_local._host_cfg()):
        line = foremanclone.update(main)
        if line:
            run.out(f"foreman: {line}\n")


def _launch_ok(binary, update=False):
    """The path of binary when a Foreman of run.MAIN can start here, else None with the reason on stderr. With update the
    clone moves to its newest main first: only that of a project with a record, and before its pack is read."""
    main = run.MAIN
    if place_err := _place_error(main):
        _err(f"foreman: {place_err}")
        return None
    if not common.mine(require_record=True):
        _err(f"foreman: check the record for {main} in {common.HOSTF}")
        return None
    if update:
        _update_clone(main)
    if pin_err := _pin_error(main):
        _err(f"foreman: {pin_err}. Run /conveyor-belt:setup")
    else:
        path = shutil.which(binary)
        if path:
            return os.path.abspath(path)
        _err(f"foreman: install {binary} or add it to PATH")
    return None


def _effort_ok(cli, effort):
    """True when effort is listed for cli in conveyor/lib/efforts.json."""
    try:
        with open(os.path.join(common.CODE, "lib", "efforts.json"), encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return False
    allowed = data.get(cli) if isinstance(data, dict) else None
    return isinstance(allowed, list) and effort in allowed


def _parse_launch(args):
    cli, new, model, effort, extra = None, False, None, None, []
    it = iter(args)
    for arg in it:
        if arg == "--":
            extra.extend([arg, *it])
        elif arg == "--cli" and cli is None:
            cli = next(it, "")
        elif arg == "--model" and model is None:
            model = next(it, "")
            if not model or not seats.MODEL.fullmatch(model):
                _err("foreman: --model needs a valid model name")
                return None
        elif arg == "--effort" and effort is None:
            effort = next(it, "")
            if not effort or not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,31}", effort):
                _err("foreman: --effort needs a valid effort name")
                return None
        elif arg == "--new" and not new:
            new = True
        elif arg in ("--cli", "--model", "--effort", "--new") or arg.startswith("--cli="):
            _err("foreman: use --cli <name>, --model <name>, --effort <name> and --new at most once each")
            return None
        else:
            extra.append(arg)
    return cli, new, model, effort, extra


def launch(args):
    parsed = _parse_launch(args)
    if parsed is None:
        return 2
    cli, new, model, effort, extra = parsed
    if cli is None:
        cli = "claude"
    run.out(f"foreman: {cli} in {run.MAIN}\n")
    if cli != "claude" and cli not in common.CLIENTS:
        _err("foreman: --cli needs claude, codex, opencode or antigravity")
        return 2
    if extra and cli != "claude":
        _err("foreman: only claude accepts extra arguments")
        return 2
    if effort is not None and not _effort_ok(cli, effort):
        _err(f"foreman: {cli} does not support effort {effort}")
        return 2
    return _launch_cli(cli, new, extra, model=model, effort=effort)


def login_cmd(args):
    cli = args[1]
    path = _launch_ok("agy" if cli == "antigravity" else cli)
    if not path or not _state(common.FD):
        return 1
    try:
        return client.run_login(cli, path)
    except (OSError, ValueError, step.Pause) as exc:
        _err(f"foreman: {exc}")
        return 1


def _launch_cli(cli, new, extra, model=None, effort=None):
    binary = "agy" if cli == "antigravity" else cli
    path = _launch_ok(binary, update=True)
    if not path:
        return 1
    try:
        # The hooks of each CLI's own sessions do nothing without it. In a Foreman that terminal.py runs, the CLI's hooks
        # are off: Conveyor itself runs the guards of hooks.json (actions.guard) and delivers the wakes (delivery.listen).
        foremanclone.take(run.MAIN)
    except foremanclone.NoEngine as e:
        _err(f"foreman: {cli} did not start: {e}")
        return 1
    if cli == "claude":
        head = (["--model", model] if model else []) + (["--effort", effort] if effort else [])
        return _claude([*head, *extra], new)
    kw = {"model": model}
    if cli in ("codex", "antigravity"):
        try:
            kw["tokens"] = compact.limit(common._hostjson(), cli)
        except (OSError, ValueError) as exc:
            _err(f"foreman: {exc}")
            return 1
    if not _state(common.FD):
        return 1
    if effort is not None:
        kw["effort"] = effort
    return terminal.launch(cli, path, new, **kw)


def _claude(args, new):
    """Claude in the main checkout, resuming the marked session when its holder is gone and
    its transcript (Claude Code's, under the main checkout's project folder) is still there; else, or with --new, a
    fresh session, which its start marks. Claude Code names the folder for the path, every other character a dash, cut
    past 200 characters to those and a dash and a hash."""
    fd, main = common.FD, run.MAIN
    # foreman.mcpConfig, read before the launch file is written, and before the setup test: setup refuses a bad value
    # too, so its instruction alone would not name what to fix.
    mcp = _mcp_config()
    if mcp is None or not _settings(fd):
        return 1
    mcp = _mcp_args(mcp, args)
    # The plugin's SessionStart hook makes the session a Foreman: without the plugin it would be a plain session.
    settings = ["--settings", fd + "/settings.json"]
    try:
        claudeplugin.turn_on(main, args=[*settings, *args])
    except claudeplugin.PluginOff as e:
        _err(f"foreman: Claude Code did not start: {e}")
        return 1
    try:
        os.chdir(main)
        os.makedirs(fd, exist_ok=True)
        # The launch file names this launch: the session's first start marks it, however it was opened (start).
        with open(fd + "/launch", "w", encoding="utf-8") as f:
            f.write(f"{os.getpid()}\n")
    except OSError:
        return 1
    os.environ.update(CONVEYOR_FOREMAN="1", CONVEYOR_FOREMAN_DIR=fd, CONVEYOR_MAIN=main, CLAUDE_CODE_PROMPT_CACHE_TTL="1h",
                      CONVEYOR_FOREMAN_LAUNCH=str(os.getpid()))
    try:
        env = json.loads(run.cat(fd + "/settings.json"))["env"]
        pct, sub = env.get("CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"), env.get("CLAUDE_CODE_SUBAGENT_MODEL")
    except (ValueError, KeyError, TypeError, AttributeError):
        pct, sub = None, None
    if pct:  # setup's, from foreman.compactAt
        os.environ["CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"] = pct if isinstance(pct, str) else json.dumps(pct)
    if sub and isinstance(sub, str):  # setup's, from foreman.subagentModel
        os.environ["CLAUDE_CODE_SUBAGENT_MODEL"] = sub
    sid, enc = common.marked(), re.sub(r"[^A-Za-z0-9]", "-", main)
    enc = enc if len(enc) <= 200 else enc[:200] + "-*"
    argv = ["claude", *settings, *mcp]
    if not new and sid and not common.terminal(sid) and not start.running(sid):
        pat = f"{glob.escape(run.cc())}/projects/{enc}/{glob.escape(sid)}.jsonl"
        if any(os.path.isfile(f) for f in glob.glob(pat)):
            argv += ["--resume", sid]
    sys.stdout.flush()
    try:
        os.execvp("claude", argv + args)
    except OSError as e:
        _err(f"foreman.sh: claude: {e.strerror}")
        return 127


def member(repo, *, require_record=False):
    records = common.mine(require_record=True) if require_record else common.mine()
    matches = [m for r, m in records or [] if r == repo]
    return matches[0] if len(matches) == 1 else ""


def ask_cmd(args):
    """foreman.sh ask <repo> <command> [<argument>...]: the command, by common_filing.ask, of this Foreman's record
    (`release-run skip` and `land-branch` run with no ask time limit, matching actions.py, so each waits to finish)."""
    repo, rest = args[0], args[1:]
    main = member(repo)
    if not main:
        _err(f"foreman: ask: {repo} is not a record of this Foreman")
        return 1
    # `foreman status` over ssh ends with the watcher and waiter of the host's Foreman folder, where no Foreman runs:
    # Replace its delivery, watcher and waiter lines with this Foreman's own.
    if rest[:2] == ["foreman", "status"]:
        rc, out = common_filing.ask(repo, main, *rest, capture=True)
        if rc != 0:
            if run.sub(out):
                run.out(run.sub(out) + "\n")
            return rc
        run.out("".join(x + "\n" for x in run.sub(out).split("\n") if not re.match(r"(delivery|watcher|waiter): ", x)))
        common.status_tail()
        return 0
    # `mockup <issue> <file>`: the file is on this machine, so it goes on stdin (ASK_IN) and the command reads `-`.
    if rest[0] == "mockup" and len(rest) == 3 and rest[2] != "-":
        if not (os.path.isfile(rest[2]) and os.access(rest[2], os.R_OK)):
            _err(f"foreman: ask: mockup: {rest[2]} is not a file that can be read: nothing stored")
            return 1
        return common_filing.ask(repo, main, "mockup", rest[1], "-", envs={"ASK_IN": rest[2]})[0]
    # `planissues <plan file> [--mockup <file>] ...`: the mockup goes on stdin (ASK_IN) and the command reads `-`;
    # over ssh, common_filing.ask copies the plan to a temp folder on the host after local checks pass.
    if rest[0] == "planissues" and len(rest) >= 2:
        host = "" if os.environ.get("CONVEYOR_FOREMAN_ASK") else common.host_ssh()
        if host and not (os.path.isfile(rest[1]) and os.access(rest[1], os.R_OK)):
            _err(f"foreman: ask: planissues: the plan {rest[1]} is not a file that can be read: nothing filed")
            return 1
        kw = {}
        if len(rest) >= 4 and rest[2] == "--mockup" and rest[3] != "-":
            if not (os.path.isfile(rest[3]) and os.access(rest[3], os.R_OK)):
                _err(f"foreman: ask: planissues: the mockup {rest[3]} is not a file that can be read: nothing filed")
                return 1
            rest, kw["envs"] = [*rest[:3], "-", *rest[4:]], {"ASK_IN": rest[3]}
        return common_filing.ask(repo, main, *rest, **kw, **({"copy_plan": True} if host else {}))[0]
    # `release-run skip` and `land-branch` wait for the host command to finish, so run them with no ask time limit
    # (matching actions.py) instead of stopping at the 45-second default ASK_LIMIT.
    if rest[:2] == ["release-run", "skip"] or rest[:1] == ["land-branch"]:
        return common.ask(repo, main, *rest, limit=None, err=common.INHERIT, inherit=True)[0]
    return common_filing.ask(repo, main, *rest)[0]


def procedures(args):
    """procedures.md, which the start names by this command (the launcher's path), not by the file's (a version
    folder). With no argument, the whole file. With one, the section whose `## ` heading text is the argument, case
    ignored: that heading line and each line up to the next `## ` heading or the file's end. An argument that names no
    heading prints nothing on stdout, and on stderr the headings there are, and exits 2."""
    if len(args) > 1:
        _err('usage: foreman.sh procedures ["<section>"]')
        return 2
    try:
        with open(common.FHERE + "/procedures.md", "rb") as f:
            raw = f.read()
    except OSError as e:
        _err(f"cat: {common.FHERE}/procedures.md: {e.strerror}")
        return 1
    if args:
        try:
            raw = procedure_section(raw, args[0])
        except ValueError as exc:
            _err(str(exc))
            return 2
    sys.stdout.flush()
    sys.stdout.buffer.write(raw)
    sys.stdout.flush()
    return 0


def procedure_section(raw, name):
    lines = raw.decode("utf-8", "replace").splitlines(keepends=True)
    heads = [i for i, x in enumerate(lines) if x.startswith("## ")]
    for i in heads:
        if lines[i][3:].rstrip("\r\n").casefold() == name.casefold():
            end = next((j for j in heads if j > i), len(lines))
            return "".join(lines[i:end]).encode("utf-8")
    raise ValueError(f'no section "{name}"; sections:\n' + "\n".join(lines[i][3:].rstrip("\r\n") for i in heads))


def _words(raw):
    """words: every prompt of every session comes here, so a session with no valid id ends before anything more is
    read, and so does an ordinary prompt from a folder with no .conveyor/project.json in its checkout (a worktree of a
    Conveyor project passes this, and start.words stops it, as it stops any session outside the main checkout); the
    rest runs in the session's own folder (the hook input's cwd), whose main checkout is the one claimed. False when
    the run ends here."""
    low = str.maketrans(string.ascii_uppercase, string.ascii_lowercase)
    said = []
    for v in run.VALS:
        if v is not None and not isinstance(v, dict):
            continue
        p = v.get("prompt") if isinstance(v, dict) else None
        p = p if p is not None and p is not False else ""
        if isinstance(p, str):
            said.append(gsub(gsub(p.translate(low), r"^\s+|[\s.!]+$", ""), r"\s+", " "))
    run.WORDS = "\n".join(said) not in ("start your role", "you are the foreman")
    if not step.valid_id(run.SID):
        return False
    wd = run.field("cwd")
    if wd:
        try:
            os.chdir(wd)
        except OSError:
            return False
    top = common._out(["git", "rev-parse", "--show-toplevel"]) or ""
    return not run.WORDS or os.path.isfile(top + "/.conveyor/project.json")


def _usage_flag(argv):
    """Validate fixed 3-argument commands (wait, native, login); return 2 on error, None if valid."""
    cmd = argv[0]
    if cmd == "login":
        ok = len(argv) == 3 and argv[1] == "--cli" and argv[2] in common.CLIENTS
        msg = f"usage: conveyor.sh foreman login --cli <{'|'.join(common.CLIENTS)}>"
    else:
        options = ("--session",) if cmd == "wait" else ("PreInvocation", "Stop", "PostToolUse", "tick")
        ok = len(argv) == 3 and step.valid_id(argv[2]) and argv[1] in options
        msg = ("usage: conveyor.sh foreman wait --session <id>" if cmd == "wait" else
               f"usage: foreman.sh native <{'|'.join(options)}> <id>")
    if ok:
        return None
    _err(msg)
    return 2


def _usage(argv):
    """The check of the command and its arguments: 2, said, when they are wrong; note runs note.sh in this process's
    place. None when the command goes on."""
    cmd = argv[0] if argv else ""
    if cmd in ("wait", "native", "login"):
        return _usage_flag(argv)
    if cmd == "off" and (len(argv) > 2 or len(argv) == 2 and not step.valid_id(argv[1])):
        _err("usage: foreman.sh off [session id]")
        return 2
    if cmd == "claim" and (len(argv) not in (2, 3) or any(not step.valid_id(s) for s in argv[1:])):
        _err("usage: foreman.sh claim <session id> [observed holder]")
        return 2
    if cmd == "ask" and (len(argv) < 3 or not re.fullmatch(r"[A-Za-z0-9._-]+", argv[1])):
        _err("usage: foreman.sh ask <repo> <command> [<argument>...]")
        return 2
    if cmd == "ask" and argv[2] == "note":
        _err("foreman: ask: conveyor.sh has no note command; run foreman.sh note <card> [--ask] <what you do about it>")
        return 2
    if cmd == "note":
        sys.stdout.flush()
        os.execvp("bash", ["bash", os.path.join(common.FHERE, "note.sh"), *argv[1:]])
    if cmd == "plan-drop" and len(argv) != 2:
        _err("usage: foreman.sh plan-drop <plan file>")
        return 2
    if cmd == "rules-update" and context.rules_update_args(argv[1:]) is None:
        _err("usage: foreman.sh rules-update <session id> [--defer <name>] [--stop <key>] [--rules-file <path>] [--if-tracked] [--wait] | --commit <name> [--wait]")
        return 2
    if cmd not in ("claim", "ask", "setup", "launch", "start", "rules", "rules-update", "state", "words", "live",
                   "filing", "filed", "off", "procedures", "plan-drop"):
        _err(USAGE)
        return 2
    return None


def _filing_hook(cmd):
    """Only the Foreman and research lane start holds. A filed hook still ends its hold after a role change."""
    hold = os.environ.get("CONVEYOR_LANE") == "research" or common.foreman(run.SID)
    if cmd == "filing":
        if hold:
            return filing.filing()
        filing.admit(check_only=True)
        return 0
    if hold:
        return filing.filed()
    k = f"{run.SID}\t{common.FD}\t{common_filing.TID}"
    rows = common._read(common_filing.SF + "/in").split("\n")
    if run.SID and any("\t".join(x.split("\t")[:3]) == k for x in rows):
        return filing.filed()
    return filing.fast_edited()


def main(argv):
    for s in (sys.stdout, sys.stderr):
        if isinstance(s, io.TextIOWrapper):
            s.reconfigure(encoding="utf-8", errors="surrogateescape")
    bad = _usage(argv)
    if bad is not None:
        return bad
    cmd = argv[0]
    # A hook's input, and the session it names.
    if cmd in HOOKS:
        run.read_input(sys.stdin.buffer.read().decode("utf-8", "surrogateescape"))
    if cmd == "words" and not _words(run.IN):
        return 0
    if cmd == "setup":
        os.environ.pop("CONVEYOR_FOREMAN_DIR", None)  # the state folder decides the folder setup writes, never a session's
    common.init()
    # The Bash call a filing or filed hook is for: a filing in flight is that call's, and only that call's filed ends it.
    common_filing.TID = run.field("tool_use_id") if cmd in ("filing", "filed") else ""
    common_filing.SF = os.path.dirname(common.HOSTF) + "/filing"
    run.MAIN = common.CONVEYOR_MAIN
    if cmd in ("filing", "filed"):
        return _filing_hook(cmd)
    if cmd == "start":
        run.RULES_APART = "--rules-apart" in argv[1:]
        run.STATE_APART = "--state-apart" in argv[1:]
    with_args = {"claim": lambda a: start.claim_cmd(a[0], observed=a[1] if len(a) > 1 else None),
                 "wait": _native, "native": _native,
                 "rules-update": context.rules_update_main,
                 "off": lambda a: start.off(*a), "ask": ask_cmd, "live": _live, "setup": setup,
                 "launch": launch, "login": login_cmd, "procedures": procedures, "plan-drop": filing_plan.drop}
    if cmd in with_args:
        return with_args[cmd](argv[1:])
    return {"start": start.start, "words": start.words, "rules": context.rules, "state": context.state}[cmd]()


def _native(args):
    from . import native
    return native.run(*args)


def _live(_args):
    run.out("".join(x + "\n" for x in live.live()))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
