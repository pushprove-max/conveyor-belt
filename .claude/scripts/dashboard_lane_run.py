# SPDX-License-Identifier: Apache-2.0
"""Print the newest non-Claude session for each requested lane."""
import argparse
import json
import os
import sqlite3
import sys
from contextlib import closing
from datetime import datetime
from heapq import nlargest
from pathlib import Path
from urllib.parse import unquote

from dashboard_stream import iso


def rows(path, query):
    try:
        with closing(sqlite3.connect(path.absolute().as_uri() + "?mode=ro", uri=True, timeout=0)) as db:
            yield from db.execute(query)
    except (sqlite3.Error, OSError):
        return


def timestamp(value):
    if isinstance(value, (int, float)):
        return value
    return datetime.fromisoformat(value).timestamp()


def antigravity_folders(home, now):
    state = Path(os.getenv("XDG_STATE_HOME") or home / ".local/state")
    registry = state / "conveyor/agy-data-dirs.json"
    folders = [home / ".gemini/antigravity-cli", Path(os.getenv("ANTIGRAVITY_APP_DATA_DIR", ""))]
    try:
        entries = json.loads(registry.read_text())
        if not isinstance(entries, dict):
            raise TypeError("expected a directory to timestamp mapping")
        folders.extend(Path(path) for path, seen in entries.items()
                       if type(seen) is int and now - 30 * 86400 <= seen <= now)
    except FileNotFoundError:
        pass
    except (OSError, TypeError, ValueError) as error:
        print(f"{registry}: {error}", file=sys.stderr)
    for folder in dict.fromkeys(folders):
        try:
            if folder.is_absolute() and folder.is_dir():
                yield folder
        except (OSError, ValueError) as error:
            print(f"{folder}: {error}", file=sys.stderr)


def antigravity(home, now):
    for folder in antigravity_folders(home, now):
        for workspaces, modified, status, title, preview in rows(
            folder / "conversation_summaries.db",
            """SELECT workspace_uris, last_modified_time, status, title, preview
               FROM conversation_summaries WHERE coalesce(parent_conversation_id, '') = ''""",
        ):
            try:
                uris = json.loads(workspaces)
                last = timestamp(modified)
            except (TypeError, ValueError, AttributeError, OverflowError, OSError):
                continue
            topic = title or preview or ""
            if isinstance(uris, list) and isinstance(topic, str):
                for uri in uris:
                    if isinstance(uri, str) and uri.startswith("file://"):
                        # The summary has no separate creation time.
                        yield (unquote(uri[7:]), last, last, status == "CASCADE_RUN_STATUS_RUNNING",
                               topic[:160])


def opencode(data):
    yield from rows(data / "opencode/opencode.db", """
        SELECT directory, time_created / 1000.0, time_updated / 1000.0,
               time_busy > coalesce(time_idle, 0), title
        FROM session_v2 WHERE parent_id IS NULL AND typeof(title) IN ('text', 'null')
            AND typeof(time_created) IN ('integer', 'real')
            AND typeof(time_updated) IN ('integer', 'real')""")


def rollouts(root):
    for path in root.glob("sessions/*/*/*/rollout-*.jsonl"):
        try:
            yield path.stat().st_mtime, path
        except OSError:
            continue


def first_prompt(lines):
    for line in lines:
        try:
            record = json.loads(line)
        except ValueError:
            continue
        payload = record.get("payload") if isinstance(record, dict) else None
        if not isinstance(payload, dict):
            continue
        if record.get("type") == "event_msg" and payload.get("type") == "user_message":
            return payload.get("message", "")[:160]
        if record.get("type") == "response_item" and payload.get("role") == "user":
            for part in payload.get("content", []):
                if isinstance(part, dict) and part.get("type") == "input_text":
                    return part.get("text", "")[:160]
    return None


def codex(root, worktrees):
    pending = set(worktrees)
    for last, path in nlargest(200, rollouts(root)):
        try:
            with path.open("rb") as lines:
                meta = json.loads(lines.readline())
                if meta["type"] != "session_meta":
                    continue
                cwd = meta["payload"]["cwd"]
                if cwd in pending:
                    start = timestamp(meta.get("timestamp") or meta["payload"]["timestamp"])
                    yield cwd, start, last, False, first_prompt(lines)
                    pending.remove(cwd)
                    if not pending:
                        return
        except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError):
            continue


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--now", type=float, required=True)
    parser.add_argument("--active", type=float, required=True)
    parser.add_argument("worktrees", nargs="+")
    args = parser.parse_args(argv)
    home = Path.home()
    runs = dict.fromkeys(args.worktrees)
    latest = {}
    for cli, store in (
        ("antigravity", antigravity(home, args.now)),
        ("opencode", opencode(Path(os.getenv("XDG_DATA_HOME") or home / ".local/share"))),
        ("codex", codex(Path(os.getenv("CODEX_HOME") or home / ".codex"), runs)),
    ):
        for cwd, start, last, running, topic in store:
            if cwd not in runs or last is None or (cwd in latest and latest[cwd] >= last):
                continue
            try:
                runs[cwd] = {
                    "cli": cli, "startedAt": iso(start), "lastAt": iso(last),
                    "active": bool(running) or args.now - last < args.active, "topic": topic,
                }
            except (ValueError, OverflowError, OSError):
                continue
            latest[cwd] = last
    print(json.dumps(runs))


if __name__ == "__main__":
    main()
