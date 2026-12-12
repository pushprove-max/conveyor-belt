# SPDX-License-Identifier: Apache-2.0
"""A terminal owns a mark for its lifetime and a native conversation until clear or off."""
import json
import select
import sys
from pathlib import Path

from . import (
    client,
    common,
    common_claim,
    context,
    delivery,
    history,
    picker,
    run,
    start,
    step,
)

# Each supported CLI supplies a driver and an action reader for its executable.
DRIVERS = {}


def _previous(cli, root, new):
    mark = common.marked()
    if mark and start.running(mark):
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
        if step.valid_id(record["nativeId"]):
            return mark, False, record["nativeId"]
    raise step.Pause("No verified conversation ID. Start again with --new.")


def _save(record, native):
    if not common.holds(record["mark"]):
        return 1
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


def _prompt(sid, ready):
    _band()
    while ready:
        inputs = select.select([sys.stdin, ready], [], [], 1)[0]
        if not common.holds(sid):
            return ""
        if ready in inputs:
            signal = ready.readline()
            if not signal:
                raise step.Pause("The Foreman waiter stopped. Check waiter.log.")
            if signal == b"ready\n":
                return None
        if sys.stdin in inputs:
            break
    return input().strip()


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


def _conversation(driver, reader, record, checks, parts, resume, ready):
    sid = record["mark"]
    message = None
    modes = _Modes()
    deferred = retry = False

    def batch():
        nonlocal deferred
        deferred = False
        return delivery.batch()

    while common.holds(sid):
        line = None if resume or retry else message or _prompt(sid, ready)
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
        deferred = deferred or wake
        try:
            step.turn(driver, prompt, reader, native, None if native else lambda value: _save(record, value),
                      rules=parts["start"] + "\n" + parts["rules"] + "\n" + mode, owner=line, resume=resume,
                      wake=batch if wake else None)
        except picker.Message as exc:
            message = str(exc)
        retry = deferred and not wake and not message
        resume = None
    common.locked(common_claim.told, sid)
    print("This terminal no longer holds the Foreman role.", file=sys.stderr)
    return 1


def launch(cli, path, new):
    root = common._real(run.MAIN)
    try:
        previous = common.locked(_previous, cli, root, new)
        if previous == 1:
            return 1
        mark, live, native = previous
        if live and input("Take over / Leave it [Leave it] ").strip().lower() != "take over":
            return 0
        driver, reader = DRIVERS[cli](path)
        if driver.cli != cli:
            raise step.Pause("The driver does not match the selected CLI.")
        if native and driver.exists(native, client.profile(cli)) is not True:
            raise step.Pause("Conversation missing from this profile. Start again with --new.")
        with common_claim.terminal_claim(cli, mark) as sid:
            if native:
                print("Resume", flush=True)
            return _session(driver, reader, {"mark": sid, "cli": cli, "root": root, "nativeId": native})
    except EOFError:
        return 0
    except (OSError, RuntimeError, ValueError, step.Pause) as exc:
        print(f"foreman: {exc}", file=sys.stderr)
        return 1
