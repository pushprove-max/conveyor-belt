# SPDX-License-Identifier: Apache-2.0
"""The Conveyor plugin of a Claude Code session: on in a project's folder before a Foreman or a lane starts there, as
both get their role, their rules and their guards from the plugin's hooks. Used by the Foreman's launcher
(foreman/main.py), the lanes (laneplugin(), lanes/check.sh) and the Board's Add a project wizard.

`claude plugin list --json` starts no session. It gives one entry for each install record, also a record of another
project, and for each plugin that --plugin-dir or --plugin-url before `plugin` loads. Its `enabled` is what the folder's
settings, and the --setting-sources and --settings before `plugin`, say of the plugin's id. Its `errors` say why the
plugin does not load. A session loads an enabled plugin with no errors: the first one in a folder makes the folder's own
record before its SessionStart hooks run (Claude Code 2.1.358). The
settings.local.json of a main checkout holds for its worktrees too. The list does not say which hooks run, so
_hooks_limit() reads that from the settings: with --bare, --safe-mode, allowManagedHooksOnly, or disableAllHooks outside the
organization's settings, only the hooks of plugins that those settings turn on run."""
import contextlib
import fcntl
import glob
import json
import os
import platform
import plistlib
import pwd
import stat
import subprocess
import sys
from xml.parsers.expat import ExpatError

from . import local_checkout, nofollow
from .foreman.run import cc
from .tables import flushed

PLUGIN = "conveyor-belt@"  # with any marketplace: a machine can follow a release or main
INSTALL = "/plugin install conveyor-belt@conveyor-belt"
SETTINGS = ".claude/settings.local.json"
# The folder of an organization's managed settings.
MANAGED = "/Library/Application Support/ClaudeCode" if platform.system() == "Darwin" else "/etc/claude-code"
# Where macOS keeps the settings of a configuration profile: the user's own, then the machine's.
PROFILES = tuple(f"/Library/Managed Preferences/{who}com.anthropic.claudecode.plist"
                 for who in (f"{pwd.getpwuid(os.getuid()).pw_name}/", "")) if platform.system() == "Darwin" else ()
SESSION_PLUGINS = ("--plugin-dir", "--plugin-dir-no-mcp", "--plugin-url")
LIST_LIMIT = 60


class PluginOff(ValueError):
    """The Conveyor plugin is not on, with the reason."""


def _launch_flags(args):
    """(flags, bare) of the arguments of a claude start. flags: those that choose its settings and load plugins for that
    session alone, for `claude plugin list` to use the same ones. bare: --bare or --safe-mode when it is given, else ""."""
    flags, bare, rest = [], "", iter(args)
    for arg in rest:
        if arg == "--":
            break
        if arg in ("--bare", "--safe-mode"):
            bare = arg
        name, eq, value = arg.partition("=")
        if name in ("--setting-sources", "--settings", *SESSION_PLUGINS):
            value = value if eq else next(rest, None)
            if value is None:
                raise PluginOff(f"{name} needs a value")
            flags += [name, value]
    return flags, bare


def _last(flags, name):
    """The value of the last flag name, which is the one that Claude Code uses, or None."""
    return next((flags[i + 1] for i in range(len(flags) - 2, -1, -2) if flags[i] == name), None)


def _sources(flags):
    value = _last(flags, "--setting-sources")
    return {"user", "project", "local"} if value is None else {s.strip() for s in value.split(",")}


def _enabled(folder, flags=(), env=None):
    """The Conveyor plugins that a session in folder has on, as Claude Code lists them."""
    what = "claude plugin list --json"
    try:
        r = subprocess.run(["claude", *flags, "plugin", "list", "--json"], cwd=folder, env=env, stdin=subprocess.DEVNULL,
                           capture_output=True, text=True, timeout=LIST_LIMIT, check=False)
    except subprocess.TimeoutExpired:
        raise PluginOff(f"{what} did not end in {LIST_LIMIT} seconds in {folder}") from None
    except OSError as e:
        if isinstance(e, FileNotFoundError) and os.path.isdir(folder):
            raise PluginOff("the Conveyor plugin cannot be turned on, because Claude Code (claude) is not installed on this "
                            "machine. Install it, then try again") from None
        raise PluginOff(f"{what} could not run in {folder}: {e.strerror}") from None
    if r.returncode:
        said = (r.stderr.strip() or r.stdout.strip() or "it gave no reason").splitlines()[-1]
        raise PluginOff(f"{what} failed in {folder} (exit {r.returncode}): {said}")
    try:
        return [p for p in json.loads(r.stdout) if p["id"].startswith(PLUGIN) and p["enabled"] is True]
    except (ValueError, TypeError, KeyError, AttributeError):
        raise PluginOff(f"{what} gave an answer that Conveyor cannot read in {folder}") from None


def _loaded(found):
    return [p for p in found if not p.get("errors")]


def _errors(found):
    said = "; ".join(dict.fromkeys(str(e) for p in found for e in p.get("errors") or []))
    return f" ({said})" if said else ""


def _settings(path, load=json.load):
    """The settings file at path; {} when it is not there or does not read, as Claude Code passes over such a file. With
    managed settings that do not read, Claude Code itself does not start, and says so."""
    try:
        with open(path, "rb") as f:
            got = load(f)
    except (OSError, ValueError, ExpatError):
        return {}
    return got if isinstance(got, dict) else {}


def _given_settings(value, folder):
    """The settings of a --settings value: JSON text, or a file. {} when it does not read: _enabled() runs Claude Code
    with the same value, which then says what is wrong with it."""
    if not value.lstrip().startswith("{"):
        return _settings(os.path.join(folder, value))
    try:
        return json.loads(value)
    except ValueError:
        return {}


def _merged(docs):
    """Settings files as one: a later one is over an earlier one, and enabledPlugins combine by plugin."""
    policy, plugins = {}, {}
    for doc in docs:
        policy.update(doc)
        if isinstance(doc.get("enabledPlugins"), dict):
            plugins.update(doc["enabledPlugins"])
    return {**policy, "enabledPlugins": plugins} if plugins else policy


def _policy(env):
    """(where, settings) of the organization's settings, as Claude Code combines them: its copy of those from a server,
    then a macOS configuration profile, then the files in MANAGED. The first that has a setting is the only one, unless
    its managedSourcesBehavior is "merge". What a policyHelper program computes is in no file that this reads."""
    server = os.path.join(cc(env), "remote-settings.json")
    profile = next(filter(os.path.exists, PROFILES), "")
    files = (f"{MANAGED}/managed-settings.json", *sorted(glob.glob(f"{glob.escape(MANAGED)}/managed-settings.d/*.json")))
    ranked = [(server, _settings(server)), (profile, _settings(profile, plistlib.load)), (MANAGED, _merged(map(_settings, files)))]
    controls = {"managedSourcesBehavior", "wslInheritsWindowsSettings"}
    merge = next((doc.get("managedSourcesBehavior") for _, doc in ranked if doc.keys() - {"wslInheritsWindowsSettings"}), None)
    used = [(where, doc) for where, doc in ranked if doc.keys() - controls]
    if merge != "merge":
        used = used[:1]
    policy = _merged(doc for _, doc in reversed(used))
    # The strictest value of this one holds.
    policy["allowManagedHooksOnly"] = any(doc.get("allowManagedHooksOnly") is True for _, doc in used)
    return " and ".join(where for where, _ in used), policy


def _hooks_limit(folder, main, flags, bare, env):
    """What keeps the hooks of a user's plugin from running in folder, main or a worktree of it: (why, the ids of the
    plugins that the organization's settings turn on, whose hooks still run). None when nothing does. PluginOff when no
    plugin's hooks run. The first settings that set disableAllHooks decide, in Claude Code's order."""
    managed, policy = _policy(env)
    ids = {k for k, v in policy.get("enabledPlugins", {}).items() if v is True}
    if bare:
        limit = f"the hooks of the Conveyor plugin do not run with {bare}. Start again without {bare}", ids
    elif policy["allowManagedHooksOnly"]:
        limit = (f"the hooks of the Conveyor plugin do not run in {folder}, because allowManagedHooksOnly is true in your "
                 f"organization's settings in {managed}. Ask your administrator to turn on the plugin there"), ids
    else:
        limit = None
    given, sources = _last(flags, "--settings"), _sources(flags)
    files = [path for source, path in (
        ("local", os.path.join(main, SETTINGS)), ("local", os.path.join(folder, SETTINGS)),
        ("project", os.path.join(folder, ".claude/settings.json")), ("user", os.path.join(cc(env), "settings.json")),
    ) if source in sources]
    for where, doc in ((f"your organization's settings in {managed}", policy),
                       ("the --settings of this start", _given_settings(given, folder) if given else {}),
                       *((p, _settings(p)) for p in files)):
        off = doc.get("disableAllHooks")
        if off is True:
            why = (f"the hooks of the Conveyor plugin do not run in {folder}, because disableAllHooks is true in {where}. "
                   "Set it to false there, then try again")
            if doc is policy:
                raise PluginOff(why)
            return limit or (why, ids)
        if off is False:
            break
    return limit


def _running(folder, main, flags=(), bare="", env=None):
    """The Conveyor plugins that a session in folder has on. PluginOff when one is on or could be, but its hooks would
    not run."""
    limit = _hooks_limit(folder, main, flags, bare, env)
    found = _enabled(folder, flags, env)
    if limit:
        why, ids = limit
        found = [p for p in found if p["id"] in ids]
        if not _loaded(found):
            raise PluginOff(f"{why}{_errors(found)}")
    return found


def check(folder, env=None):
    """PluginOff when a Claude Code session in the main checkout folder would not have the Conveyor plugin. Changes
    nothing. env: the environment of that session, when it is not this one."""
    found = _running(folder, folder, env=env)
    if not _loaded(found):
        raise PluginOff(f"the Conveyor plugin is not on in {folder}{_errors(found)}")


def board_main():
    """The Board's own project on this machine: CONVEYOR_BOARD_MAIN, which the Board gives the sessions it starts, else
    the one that the Board wrote when it last started (write_board_main(), .claude/scripts/dashboard_service.sh). "" with
    neither. The file is not in $XDG_DATA_HOME, which the Board and this shell can set to different folders."""
    given = os.environ.get("CONVEYOR_BOARD_MAIN")
    if given:
        return given
    path = os.path.expanduser("~/.local/share/conveyor/board-main")
    try:
        with open(path, encoding="utf-8") as f:
            return f.read().removesuffix("\n")
    except FileNotFoundError:
        return ""
    except (OSError, ValueError) as e:
        raise PluginOff(f"{path}, which names the Board's own project, could not be read: {e}") from None


@contextlib.contextmanager
def settings_lock(main):
    """Held from the read to the write of main's settings.local.json. The lock is on the folder: no file is added."""
    fd = os.open(main, os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def _write(main, plugin):
    """Turn plugin on in main's settings.local.json, every other key kept, and keep that file out of git. A file that git
    tracks is not changed: no exclude line could keep the change out of the next commit."""
    folder, name = os.path.split(SETTINGS)
    with settings_lock(main):
        tracked = subprocess.run(["git", "-C", main, "ls-files", "--", SETTINGS], stdin=subprocess.DEVNULL,
                                 capture_output=True, text=True, check=False)
        if tracked.returncode:
            raise OSError(f"git ls-files failed: {tracked.stderr.strip()}")
        if tracked.stdout:
            raise ValueError("git tracks it, so the change could go into a commit. Take it out of git with "
                             f"`git rm --cached {SETTINGS}`, then try again")
        os.makedirs(os.path.join(main, folder), exist_ok=True)
        fd = os.open(os.path.join(main, folder), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            cur, mode = {}, 0o600
            with contextlib.suppress(FileNotFoundError), open(os.open(name, nofollow.NO, dir_fd=fd), encoding="utf-8") as f:
                mode = stat.S_IMODE(os.fstat(f.fileno()).st_mode)
                cur = json.load(f)
            on = cur.setdefault("enabledPlugins", {}) if isinstance(cur, dict) else None
            if not isinstance(on, dict):
                raise TypeError("it is not a JSON object, or its enabledPlugins is not one")
            on[plugin] = True
            ignored = subprocess.run(["git", "-C", main, "check-ignore", "-q", "--", SETTINGS], check=False)
            if ignored.returncode:
                local_checkout.exclude(main, "/" + SETTINGS)
            nofollow.replace_atomic(fd, name, (json.dumps(cur, indent=2, ensure_ascii=False) + "\n").encode(), sync=flushed,
                                    prefix=".settings-", mode=mode, check_existing=True, label=SETTINGS)
        finally:
            os.close(fd)


def turn_on(folder, main=None, board=None, args=(), env=None):
    """Have the Conveyor plugin on for a Claude Code session in folder, which is the checkout main or a worktree of it.
    Where it is on, nothing changes. Else main gets the plugin that the Board's project, board, uses on this machine,
    also beside one that does not load. It is never installed from here: that would put a fixed copy in place of a linked
    folder. No session starts here. PluginOff when it cannot be on, or its hooks would not run. args: the arguments that
    the session starts with. env: its environment, when it is not this one."""
    main = main or folder
    flags, bare = _launch_flags(args)
    found = _running(folder, main, flags, bare, env)
    if _loaded(found):
        return
    off = f"the Conveyor plugin is not on in {folder}{_errors(found)}"
    if "local" not in _sources(flags):
        raise PluginOff(f"{off}, and --setting-sources leaves out the project's local settings, where Conveyor turns it on. "
                        "Add local to it, then try again")
    board = board or board_main()
    if not board:
        raise PluginOff(f"{off}, and no Board has run on this machine to name a project to take the setting from. "
                        f"Run {INSTALL} in Claude Code in {main}, then try again")
    theirs = _enabled(board, env=env)
    # The one that the Board's project has a record of, before one that only another project does.
    usable = sorted(_loaded(theirs),
                    key=lambda p: "projectPath" in p and os.path.realpath(p["projectPath"]) != os.path.realpath(board))
    if not usable:
        raise PluginOff(f"{off}, and the Board's own project {board} has no Conveyor plugin on either{_errors(theirs)}. "
                        f"Run {INSTALL} in Claude Code in {board}, then try again")
    try:
        _write(main, usable[0]["id"])
    except (OSError, ValueError, TypeError) as e:
        raise PluginOff(f"{off}, and {main}/{SETTINGS} could not be written: {e}") from None
    found = _enabled(folder, flags, env)
    if not _loaded(found):
        raise PluginOff(f"the Conveyor plugin is not on in {folder}, but {main}/{SETTINGS} turns it on. Other settings of "
                        f"Claude Code turn it off, or it does not load{_errors(found)}")


def main(argv):
    try:
        turn_on(*argv)
    except PluginOff as e:
        print(f"conveyor: Claude Code did not start: {e}", file=sys.stderr)
        return 1
    return 0
