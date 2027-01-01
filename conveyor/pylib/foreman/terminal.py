# SPDX-License-Identifier: Apache-2.0
"""A terminal owns a mark for its lifetime and a native conversation until clear or off."""
import json
import os
import re
import select
import subprocess
import sys
from contextlib import contextmanager
from pathlib import Path

from . import (
    antigravity,
    client,
    codex,
    common,
    common_claim,
    common_wake,
    context,
    delivery,
    history,
    opencode,
    picker,
    procedures,
    run,
    start,
    step,
)

# Each supported CLI supplies a driver and an action reader for its executable.
DRIVERS = {"codex": codex.connect, "opencode": opencode.connect, "antigravity": antigravity.connect}


def _previous(cli, root, new):
    mark = common.marked()
    reload = os.environ.get("CONVEYOR_FOREMAN_RELOAD_FD")
    if not reload and mark and start.running(mark):
        return mark, True, None
    if new or not common.terminal(mark) or not mark.startswith(f"fm-{cli}-"):
        return mark, False, None
    try:
        with open(common.FD + "/client.json", encoding="utf-8") as f:
            record = json.load(f, object_pairs_hook=step._unique)
    except (FileNotFoundError, ValueError, RecursionError, step.Pause):
        record = None
    if isinstance(record, dict) and record.keys() == {"mark", "cli", "nativeId", "root"}:
        if (record["mark"], record["cli"], record["root"]) != (mark, cli, root):
            return mark, False, None
        if step.valid_id(record["nativeId"]) or record["nativeId"] is None:
            return mark, False, record["nativeId"]
    raise step.Pause("No verified conversation ID. Start again with --new.")


def _save(record, native):
    if not common.holds(record["mark"]):
        return 1
    # The Cost panel still needs the thread after /clear, takeover or off replaces client.json.
    if record["cli"] == "codex" and native and native != record["nativeId"]:
        try:
            with open(common.FD + "/threads", "a", encoding="utf-8") as f:
                f.write(native + "\n")
        except OSError as exc:
            raise step.Pause(f"Could not record the Foreman thread for Cost: {exc}") from exc
    record["nativeId"] = native
    if not common_claim._rewrite(common.FD + "/client.json", [json.dumps(record)]):
        raise step.Pause("Could not save the Foreman conversation.")
    return 0


def _checks():
    root = start.plugin_root()
    _, tools = context._sh(["env", f"CLAUDE_PROJECT_DIR={run.MAIN}", "bash", root + "/hooks/ast-grep.sh"])
    _, notice = context._sh(["env", f"CLAUDE_PLUGIN_ROOT={root}", "bash", root + "/hooks/stale.sh"])
    if notice:
        try:
            print(json.loads(notice)["systemMessage"], flush=True)
        except (ValueError, TypeError, KeyError):
            pass
    instructions = [common._read(f"{root}/commands/{name}.md").partition("\n## Terminal\n")[2]
                    for name in ("auto", "away")]
    return context.stale() + tools + "".join(instructions)


def _session(driver, reader, record):
    if common.locked(_save, record, record["nativeId"]):
        return 1
    print(start.title() + start.named(), flush=True)
    if not record["nativeId"] and (message := start.board_open()):
        print(message, flush=True)
    checks = _checks()
    parts = context.terminal_text(checks)
    resume = common.locked(picker.pending, history.History(record["mark"]))
    if resume == 1:
        return 1
    with delivery.listen(record["mark"]) as ready:
        common.locked(procedures.weekly, record["mark"])
        return _conversation(driver, reader, record, checks, parts, resume, ready)


def _auto(command):
    rc, text = context._sh(["bash", common.ENGINE, "auto", command], merge=True)
    return rc, text.replace("/conveyor-belt:auto", "/auto")


def _band():
    rc, text = _auto("band")
    try:
        band = json.loads(text)
        if not rc and band["scope"] in ("off", "full", "narrow") and type(band["count"]) is int:
            noun = "decision" if band["count"] == 1 else "decisions"
            print(f"Auto {band['scope']} · {band['count']} {noun}", flush=True)
            return
    except (KeyError, TypeError, ValueError):
        pass
    print("Auto status unavailable.", flush=True)


def _mode(sid, args):
    if not common.holds(sid):
        return 1
    if args and args not in (["on"], ["narrow"], ["off"]):
        print("Use /auto [on|narrow|off].")
        return
    command = args[0] if args else "status"
    rc, text = _auto(command)
    print(text.rstrip(), flush=True)
    if not rc and command in ("on", "narrow"):
        rc, text = _auto("rules")
        if rc or not text.strip():
            print("Could not read auto rules. Check /auto.")
            return
        rc, text = _auto("decide")
        print(text.rstrip() or "Could not run auto decide.", flush=True)


def _away():
    try:
        name = common._field(common._field(common._hostjson(), "foreman"), "away")
        if isinstance(name, str) and name:
            path = Path(common._home(), name[2:]) if name.startswith("~/") else Path(name)
            if path.is_file() and (rules := path.read_text(encoding="utf-8").strip()):
                print(f"Away rules from {path}.")
                return rules
    except (OSError, ValueError):
        pass
    print("No away rules. Set foreman.away to a readable file in host.json.")
    return ""


def _health(sid):
    fetch = Path(common.CODE).parent / "hooks/units-fetch.sh"
    text = common._out(["bash", str(fetch), "foreman"], env=delivery._env()) or ""
    row = next((line.split("\t") for line in text.splitlines() if line.startswith("foreman\t")), [])
    if len(row) >= 10 and row[1] == sid:
        print(f"{sid.split('-')[1]} · {row[7]}")
        if "down" in row[7] and row[5] == "1":
            print("WATCHER DOWN · Four failures in an hour. Waiting to restart.")
        if len(row) > 10 and row[10]:
            print(row[10])
    else:
        print("Listener status unavailable.")
    common_wake.status_tail()


class _Reload(Exception):
    away = False


def _signal(ready):
    line = ready.readline()
    if line == b"ready\n":
        return True
    if line == b"pitfalls\n":
        common.locked(procedures.weekly, common_claim.terminal_sid)
        return False
    if match := re.fullmatch(rb"reload ([0-9a-f]{40})\n", line):
        raise _Reload(match[1].decode())
    raise step.Pause("The Foreman waiter stopped. Check waiter.log.")


@contextmanager
def _term_state(state, detail=""):
    common.report_term_state(state, detail)
    try:
        yield
    finally:
        common.report_term_state("clear")


def _bind_term(sid, cli=None, foreman_dir=None):
    """Record or clear pane-scoped Foreman identity on conveyor-term tmux."""
    if not (os.environ.get("TMUX") and os.environ.get("TMUX_PANE")):
        return
    script = os.path.join(os.path.dirname(common.CODE), "hooks", "term-state.sh")
    if cli and foreman_dir:
        argv = ["bash", script, "bind", "--session", sid, "--cli", cli, "--foreman-dir", foreman_dir]
    else:
        argv = ["bash", script, "unbind", "--session", sid]
    try:
        subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       timeout=2, check=False)
    except (OSError, subprocess.TimeoutExpired):
        pass


_PASTE_START = "\x1b[200~"
_PASTE_END = "\x1b[201~"
_BRACKET_PASTE_ON = "\x1b[?2004h"
_BRACKET_PASTE_OFF = "\x1b[?2004l"


def _is_tty(stream):
    fn = getattr(stream, "isatty", None)
    return bool(callable(fn) and fn())


def _consume_paste_line(text, in_paste):
    """Strip bracketed-paste markers while tracking whether a paste continues past this line."""
    out = []
    pos = 0
    while pos < len(text):
        if in_paste:
            end = text.find(_PASTE_END, pos)
            if end == -1:
                out.append(text[pos:])
                break
            out.append(text[pos:end])
            pos = end + len(_PASTE_END)
            in_paste = False
        else:
            start = text.find(_PASTE_START, pos)
            if start == -1:
                out.append(text[pos:])
                break
            out.append(text[pos:start])
            pos = start + len(_PASTE_START)
            in_paste = True
    return "".join(out), in_paste


def _read_owner_input():
    """Read one owner turn, keeping bracketed multiline pastes together as a single string."""
    lines = []
    in_paste = False
    while True:
        try:
            raw = input()
        except EOFError:
            if not lines:
                raise
            break
        cleaned, in_paste = _consume_paste_line(raw.replace("\r\n", "\n").replace("\r", "\n"), in_paste)
        lines.append(cleaned)
        if not in_paste:
            break
    return "\n".join(lines).strip()


def _prompt(sid, ready):
    try:
        if ready:
            _health(sid)
        _band()
        is_tty = _is_tty(sys.stdin) and _is_tty(sys.stdout)
        with _term_state("idle"):
            if is_tty:
                sys.stdout.write(_BRACKET_PASTE_ON)
                sys.stdout.flush()
            try:
                while ready:
                    inputs = select.select([sys.stdin, ready], [], [], 1)[0]
                    if not common.holds(sid):
                        return ""
                    if ready in inputs and _signal(ready):
                        return None
                    if sys.stdin in inputs:
                        break
                return _read_owner_input()
            finally:
                if is_tty:
                    sys.stdout.write(_BRACKET_PASTE_OFF)
                    sys.stdout.flush()
    except KeyboardInterrupt:
        print("\nCancelled.", flush=True)
        return ""


class _Modes:
    away = False
    rules = ""

    def command(self, sid, line):
        if line == "/away":
            if rules := _away():
                self.rules = rules
                self.away = True
        elif line == "/back":
            self.away = False
            print("Away mode is off.")
        elif (words := line.split()) and words[0] == "/auto":
            args = words[1:]
            if args == ["off"]:
                self.away = False
            if common.locked(_mode, sid, args) == 1:
                raise step.Pause("Could not confirm the Foreman role.")
        else:
            return False
        return True


class _Wakes:
    deferred = notified = False

    def __init__(self, ready):
        self.ready = ready

    def batch(self):
        self.deferred = False
        return delivery.batch()

    def check(self):
        while self.ready and select.select([self.ready], [], [], 0)[0]:
            self.notified = _signal(self.ready) or self.notified


def _conversation(driver, reader, record, checks, parts, resume, ready):
    modes = _Modes()
    if os.environ.pop("CONVEYOR_FOREMAN_RELOAD_AWAY", ""):
        modes.command(record["mark"], "/away")
    try:
        return _turns(driver, reader, record, checks, parts, resume, ready, modes)
    except _Reload as move:
        move.away = modes.away
        raise


def _turns(driver, reader, record, checks, parts, resume, ready, modes):
    sid = record["mark"]
    message = None
    retry = False
    wakes = _Wakes(ready)
    while common.holds(sid):
        try:
            line = None if resume or retry or (wakes.notified and not message) else message or _prompt(sid, ready)
            message = None
            if not common.holds(sid):
                break
            if line == "/foreman off":
                return start.off(sid)
            if line == "" or (line and modes.command(sid, line)):
                continue
            if line == "/clear":
                if common.locked(_save, record, None):
                    return 1
                context.terminal_text(checks)
                continue
            native = record["nativeId"]
            if not resume:
                parts = context.terminal_text(checks)
            prompt = parts["state"] + "\n" + (line or "")
            mode = "Away rules for this turn:\n" + modes.rules if modes.away else "Away mode is off."
            # A paused turn can refuse the signal before history.begin calls batch. Retry after owner input.
            wake = line is None and not resume
            if wake:
                wakes.notified = False
                wakes.deferred = True
            with _term_state("working"):
                try:
                    step.turn(driver, prompt, reader, native, None if native else lambda value: _save(record, value),
                              rules=parts["start"] + "\n" + parts["rules"] + "\n" + mode, owner=line, resume=resume,
                              wake=wakes.batch if wake else None, check=wakes.check)
                except picker.Message as exc:
                    message = str(exc)
            retry = wakes.deferred and not wake and not message
            resume = None
        except KeyboardInterrupt:
            print("\nTurn cancelled.", flush=True)
            message = None
            resume = None
            retry = False
            wakes.deferred = False
            continue
    common.locked(common_claim.told, sid)
    print("This terminal no longer holds the Foreman role.", file=sys.stderr)
    return 1


def _reload(cli, sid, move, model=None, effort=None):
    folder = Path(common_claim.launcher_path()).parent / "versions" / str(move) / "conveyor/foreman"
    fd = common_claim._terminal_fd
    if fd is None or not common.holds(sid):
        raise step.Pause("The Foreman holder changed during reload.") from move
    if not (folder / "waiter.sh").is_file() or not (folder / "foreman.sh").is_file():
        raise step.Pause(f"Install {move} is missing. Pending work is saved.") from move
    print(f"Reloading {cli} from {move}.", flush=True)
    os.set_inheritable(fd, True)
    argv = ["bash", str(folder / "foreman.sh"), "launch", "--cli", cli]
    if model:
        argv.extend(["--model", model])
    if effort:
        argv.extend(["--effort", effort])
    os.execvpe("bash", argv,
               dict(os.environ, CONVEYOR_FOREMAN_RELOAD_FD=str(fd),
                    CONVEYOR_FOREMAN_RELOAD_AWAY="1" if move.away else ""))


def _connect(cli, path, model=None, effort=None, tokens=None):
    def _open():
        kw = {}
        if model:
            kw["model"] = model
        if effort:
            kw["effort"] = effort
        if tokens is not None:
            kw["tokens"] = tokens
        return DRIVERS[cli](path, **kw)

    try:
        return _open()
    except step.LoginRequired as exc:
        if not (sys.stdin.isatty() and sys.stdout.isatty()):
            raise
        print(f"{cli} needs a one-time sign-in for Conveyor's private Foreman profile.", flush=True)
        if cli == "antigravity":
            print("Interactive agy sign-in needs a local browser callback; on a remote host, set GEMINI_API_KEY "
                  'and modelProvider: "gemini" instead.', flush=True)
        with _term_state("waiting", "auth"):
            try:
                answer = input("Sign in now? [Y/n] ").strip().lower()
            except EOFError as eof:
                raise exc from eof
            if answer not in ("", "y", "yes"):
                raise
            rc = client.run_login(cli, path)
        if rc != 0:
            raise step.Pause(f"{cli} sign-in exited with status {rc}.\n{exc}")
        return _open()


def launch(cli, path, new, model=None, effort=None, tokens=None):
    root = common._real(run.MAIN)
    try:
        driver, reader = _connect(cli, path, model=model, effort=effort, tokens=tokens)
        if driver.cli != cli:
            raise step.Pause("The driver does not match the selected CLI.")
        takeover = os.environ.pop("CONVEYOR_FOREMAN_TAKEOVER", "") == "1"
        previous = common.locked(_previous, cli, root, new)
        if previous == 1:
            return 1
        mark, live, native = previous
        if live and not takeover:
            with _term_state("waiting", "question"):
                answer = input("Take over / Leave it [Leave it] ").strip().lower()
            if answer != "take over":
                return 0
        if native and driver.exists(native, client.profile(cli)) is not True:
            raise step.Pause("Conversation missing from this profile. Start again with --new.")
        with common_claim.terminal_claim(cli, mark) as sid:
            _bind_term(sid, cli, common.FD)
            if native:
                print("Resume", flush=True)
            try:
                return _session(driver, reader, {"mark": sid, "cli": cli, "root": root, "nativeId": native})
            except _Reload as move:
                _reload(cli, sid, move, model=model, effort=effort)
            finally:
                _bind_term(sid)
    except (EOFError, KeyboardInterrupt):
        return 0
    except (OSError, RuntimeError, ValueError, step.Pause) as exc:
        print(f"foreman: {exc}", file=sys.stderr)
        return 1
