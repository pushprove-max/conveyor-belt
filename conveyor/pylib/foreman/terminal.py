# SPDX-License-Identifier: Apache-2.0
"""A terminal owns a mark for its lifetime and a native conversation until clear or off."""
import json
import select
import sys

from . import client, common, common_claim, context, history, picker, run, start, step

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
    return context.stale() + tools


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
    return _conversation(driver, reader, record, checks, parts, resume)


def _conversation(driver, reader, record, checks, parts, resume):
    sid = record["mark"]
    message = None
    while common.holds(sid):
        if not resume and not message and sys.stdin.isatty() and not select.select([sys.stdin], [], [], 1)[0]:
            continue
        line = None if resume else message or input().strip()
        message = None
        if not common.holds(sid):
            break
        if line == "/foreman off":
            return start.off(sid)
        if line == "/clear":
            if common.locked(_save, record, None):
                return 1
            context.terminal_text(checks)
            continue
        if line == "":
            continue
        native = record["nativeId"]
        if not resume:
            parts = context.terminal_text(checks)
        prompt = parts["state"] + "\n" + (line or "")
        try:
            step.turn(driver, prompt, reader, native, None if native else lambda value: _save(record, value),
                      rules=parts["start"] + "\n" + parts["rules"], owner=line, resume=resume)
        except picker.Message as exc:
            message = str(exc)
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
