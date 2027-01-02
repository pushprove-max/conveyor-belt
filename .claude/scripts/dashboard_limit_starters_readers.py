# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_limit_starters.py: safe transcript openers, shared Antigravity/OpenCode
# conversation resolvers, and incremental shell-command extractors across all four CLIs.
import contextlib
import json
import os
import sqlite3
import sys
from pathlib import Path
from urllib.parse import unquote

import dashboard_limit_usage as _usage

_CLAUDE_BG_KEYS = ("backgroundTaskId", "background_task_id", "shellId", "shell_id", "taskId", "task_id")
_CHAT_MODS = None


def _chat_mods():
    """Lazy-import chat transcript parsers so codecache() bundles (no chat modules) still load dashboard_limit*.py."""
    global _CHAT_MODS
    if _CHAT_MODS is None:
        here = os.path.dirname(os.path.abspath(__file__))
        if here not in sys.path:
            sys.path.insert(0, here)
        import dashboard_server_term_chat_agy as agy_mod
        import dashboard_server_term_chat_codex as codex_mod
        import dashboard_server_term_chat_msg as msg_mod
        import dashboard_server_term_chat_opencode as oc_mod
        import dashboard_server_term_chat_step as step_mod
        import dashboard_server_term_chat_tasks as tasks_mod

        _CHAT_MODS = (step_mod, tasks_mod, agy_mod, msg_mod, codex_mod, oc_mod)
    return _CHAT_MODS


def _ts_sec(value):
    if value is None or value == "":
        return None
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return value / 1000.0 if value > 1e11 else float(value)
    if isinstance(value, str):
        return _usage.epoch(value)
    return None


def safe_agy_id(cid):
    """Validate an Antigravity conversation ID using the Board's canonical session-ID guard."""
    _, _, _, msg_mod, _, _ = _chat_mods()
    return msg_mod._safe_session_id(cid)


def open_validated_file(path, allowed_roots):
    """Open a regular transcript file safely under `allowed_roots` (dirfd walk, O_NOFOLLOW)."""
    _, _, _, msg_mod, _, _ = _chat_mods()
    return msg_mod.open_validated_regular(path, allowed_roots)


def agy_transcript_path(folder, cid, *, full_only=False):
    """Return validated transcript path for Antigravity `cid` under `folder`, or None if absent.

    Prefers `transcript_full.jsonl`; unless `full_only=True`, falls back to the Board's
    canonical `_find_agy_transcript()` (`transcript.jsonl`, `conversations/<cid>.jsonl`, `<cid>.jsonl`).
    Raises ValueError when a candidate violates root containment or symlink checks.
    """
    _, _, _, msg_mod, _, _ = _chat_mods()
    if not msg_mod._safe_session_id(cid):
        return None
    root = str(folder)
    full = os.path.join(root, "brain", cid, ".system_generated", "logs", "transcript_full.jsonl")
    found = msg_mod._first_in_roots([full], [root])
    if found is not None or full_only:
        return found
    return msg_mod._find_agy_transcript([root], cid)


def agy_all_conversations(folder, missed, *, fm_missed=None, record_lane_err=True, record_fm_err=False):
    """{conversation_id: (uris_raw, parent_id, db_created_ts)} for safe Antigravity conversations in `folder`."""
    db_path = Path(folder) / "conversation_summaries.db"
    if not db_path.exists():
        return {}
    _, _, _, msg_mod, _, _ = _chat_mods()
    rows = {}
    bad_ids = []
    try:
        with contextlib.closing(sqlite3.connect(db_path.absolute().as_uri() + "?mode=ro", uri=True, timeout=0)) as db:
            cols = {r[1] for r in db.execute("PRAGMA table_info(conversation_summaries)")}
            if "conversation_id" not in cols or "workspace_uris" not in cols:
                return {}
            parent_col = "parent_conversation_id" if "parent_conversation_id" in cols else "''"
            spawner_col = "spawner_conversation_id" if "spawner_conversation_id" in cols else "''"
            created_col = "created_at" if "created_at" in cols else ("creation_time" if "creation_time" in cols else "NULL")
            for cid, uris_raw, parent_id, spawner_id, created_raw in db.execute(
                f"SELECT conversation_id, workspace_uris, {parent_col}, {spawner_col}, {created_col} FROM conversation_summaries"
            ):
                if not isinstance(cid, str) or not cid:
                    continue
                if not msg_mod._safe_session_id(cid):
                    bad_ids.append(cid)
                    continue
                raw_parent = parent_id or spawner_id or ""
                safe_parent = raw_parent if isinstance(raw_parent, str) and msg_mod._safe_session_id(raw_parent) else ""
                c_ts = _ts_sec(created_raw) if created_raw is not None else None
                rows[cid] = (uris_raw, safe_parent, c_ts)
    except (sqlite3.Error, OSError) as exc:
        if record_lane_err:
            missed.append((str(db_path), None, str(exc)))
        if record_fm_err and fm_missed is not None:
            fm_missed.append((str(db_path), None, str(exc)))
        return {}
    if bad_ids:
        why = f"unsafe Antigravity conversation ID(s): {', '.join(repr(x[:80]) for x in bad_ids[:3])}"
        if record_lane_err:
            missed.append((str(db_path), None, why))
        if record_fm_err and fm_missed is not None:
            fm_missed.append((str(db_path), None, why))
    return rows


def agy_resolve_conv(cid, rows):
    """Follow parent/spawner chain -> (root_cid, workspace_paths, db_created_ts).

    The root ancestor's workspace paths win (falling back to nearest descendant with paths)
    so a child conversation is never charged to a different project than its parent run.
    """
    seen = set()
    cur = cid
    paths = []
    root_cid = cid
    root_ts = None
    while cur and cur not in seen and cur in rows:
        seen.add(cur)
        root_cid = cur
        raw, parent, c_ts = rows[cur]
        if c_ts is not None:
            root_ts = c_ts
        try:
            parsed = json.loads(raw) if isinstance(raw, str) and raw else []
        except ValueError:
            parsed = []
        if isinstance(parsed, list):
            found = [unquote(u[7:]) for u in parsed if isinstance(u, str) and u.startswith("file://")]
            if found:
                paths = found
        cur = parent if isinstance(parent, str) else ""
    return root_cid, paths, root_ts


def oc_all_sessions(db):
    """{session_id: (parent_id, directory, time_created_sec)} from OpenCode `session_v2`."""
    s_cols = {r[1] for r in db.execute("PRAGMA table_info(session_v2)")}
    tc_col = "time_created" if "time_created" in s_cols else "NULL"
    all_sess = {}
    for sid, parent_id, directory, tc_raw in db.execute(f"SELECT id, parent_id, directory, {tc_col} FROM session_v2"):
        if isinstance(sid, str) and sid:
            tc_sec = _ts_sec(tc_raw) if tc_raw is not None else None
            all_sess[sid] = (parent_id or "", directory if isinstance(directory, str) else "", tc_sec)
    return all_sess


def oc_resolve_session(sid, all_sess):
    """Follow parent chain in OpenCode `session_v2` -> (root_sid, directory, root_tc_sec).

    The root ancestor's directory wins (falling back to nearest descendant with a directory)
    so a child session is never charged to a different project than its parent run.
    """
    visited = set()
    cur = sid
    directory = ""
    root_sid = sid
    root_tc = None
    while cur and cur not in visited and cur in all_sess:
        visited.add(cur)
        root_sid = cur
        parent, d, tc = all_sess[cur]
        if d:
            directory = d
        if tc is not None:
            root_tc = tc
        cur = parent if isinstance(parent, str) else ""
    return root_sid, directory, root_tc


def _extract_cmd_text(step_mod, name, args):
    low = str(name or "").strip().lower()
    if low not in step_mod._RUN_TOOLS:
        return None
    cmd = step_mod._step_command(low, args)
    if not cmd and low == "exec":
        _, _, code = step_mod.parse_codex_exec_code(args)
        cmd = code.strip() if isinstance(code, str) else ""
    return cmd


def _close_cmd_entry(cmds, cid, sec):
    entry = cmds.get(cid)
    if entry is not None and entry[1] is None and sec is not None:
        entry[1] = sec if entry[0] is None or sec >= entry[0] else entry[0]


def _close_open_foreground_cmds(cmds, started_cids, turn_ts, live_until=None):
    for cid, entry in cmds.items():
        if entry[1] is None and cid not in started_cids:
            end_sec = turn_ts if turn_ts is not None else entry[0]
            prev_lu = live_until.get(cid) if isinstance(live_until, dict) else None
            if isinstance(prev_lu, (int, float)) and not isinstance(prev_lu, bool):
                end_sec = max(end_sec, prev_lu) if end_sec is not None else prev_lu
            _close_cmd_entry(cmds, cid, end_sec)


def _make_command_tasks(step_mod, tasks_mod, agy_mod, msg_mod, codex_mod):
    class _CommandTasks(tasks_mod.Tasks):
        """Reuse Tasks state machine to track exact shell command text and [start, end] windows."""

        def __init__(self, state=None):
            super().__init__()
            self.cmds = {}
            self.task_to_cid = {}
            self.started_cids = set()
            self.first_ts = None
            self.last_ts = None
            self.turn_ts = None
            self._claude_bg_cids = set()
            self._agy_running_cid = None
            self._agy_hdr = None
            self.live_until = {}
            if isinstance(state, dict):
                raw_cmds = state.get("cmds")
                if isinstance(raw_cmds, dict):
                    self.cmds = {
                        k: [v[0], v[1], v[2]]
                        for k, v in raw_cmds.items()
                        if isinstance(k, str) and isinstance(v, list) and len(v) == 3
                    }
                raw_t2c = state.get("taskToCid")
                if isinstance(raw_t2c, dict):
                    self.task_to_cid = {
                        k: v for k, v in raw_t2c.items() if isinstance(k, str) and isinstance(v, str)
                    }
                raw_sc = state.get("startedCids")
                if isinstance(raw_sc, list):
                    self.started_cids = {x for x in raw_sc if isinstance(x, str)}
                raw_pend = state.get("pending")
                if isinstance(raw_pend, list):
                    self.pending.extend(x for x in raw_pend if isinstance(x, str))
                raw_calls = state.get("calls")
                if isinstance(raw_calls, dict):
                    for k, v in raw_calls.items():
                        if isinstance(k, str) and isinstance(v, str):
                            self.calls[k] = (v, "", None)
                ft, lt, tt = state.get("firstTs"), state.get("lastTs"), state.get("turnTs")
                self.first_ts = ft if isinstance(ft, (int, float)) else None
                self.last_ts = lt if isinstance(lt, (int, float)) else None
                self.turn_ts = tt if isinstance(tt, (int, float)) else None
                raw_lu = state.get("liveUntil")
                if isinstance(raw_lu, dict):
                    self.live_until = {
                        k: v for k, v in raw_lu.items()
                        if isinstance(k, str) and isinstance(v, (int, float)) and not isinstance(v, bool)
                    }

        def note_ts(self, ts_val):
            sec = _ts_sec(ts_val)
            if sec is None:
                return None
            if self.first_ts is None or sec < self.first_ts:
                self.first_ts = sec
            if self.last_ts is None or sec > self.last_ts:
                self.last_ts = sec
            return sec

        def note_turn_ts(self, sec):
            if sec is not None and (self.turn_ts is None or sec > self.turn_ts):
                self.turn_ts = sec

        def _close_cmd(self, cid, sec):
            _close_cmd_entry(self.cmds, cid, sec)

        def _close_open_foreground(self):
            _close_open_foreground_cmds(self.cmds, self.started_cids, self.turn_ts, self.live_until)

        def _close_task(self, tid, sec):
            if not isinstance(tid, str) or not tid:
                return
            cid = self.task_to_cid.get(tid)
            if cid is None and "/" in tid:
                cid = self.task_to_cid.get(tid.rsplit("/", 1)[-1])
            if cid is None:
                for k, v in self.task_to_cid.items():
                    if k.endswith("/" + tid):
                        cid = v
                        break
            if cid is not None:
                self._close_cmd(cid, sec)

        def call(self, cid, name, args, ts):
            sec = _ts_sec(ts)
            self.note_turn_ts(sec)
            super().call(cid, name, args, ts)
            if not isinstance(cid, str) or not isinstance(name, str):
                return
            stop = step_mod.extract_stopped_task_id(name, args)
            if stop:
                self._close_task(stop, sec)
            cmd_text = _extract_cmd_text(step_mod, name, args)
            if cmd_text is not None:
                self.cmds[cid] = [sec, None, cmd_text]

        def start(self, tid, cid, ts, title="", kind="agent"):
            self.note_turn_ts(_ts_sec(ts))
            super().start(tid, cid, ts, title, kind)
            if isinstance(cid, str) and cid in self.cmds:
                self.started_cids.add(cid)
                if isinstance(tid, str) and tid:
                    self.task_to_cid[tid] = cid

        def end(self, tid, status, ts):
            sec = _ts_sec(ts)
            self.note_turn_ts(sec)
            super().end(tid, status, ts)
            self._close_task(tid, sec)

        def command(self, cid, text, ts):
            sec = _ts_sec(ts)
            self.note_turn_ts(sec)
            if cid in self._claude_bg_cids:
                self._claude_bg_cids.discard(cid)
                self.started_cids.add(cid)
                return
            if cid == self._agy_running_cid:
                self._agy_running_cid = None
                self.started_cids.add(cid)
                for tid in step_mod.extract_bg_task_ids(None, text):
                    self.task_to_cid[tid] = cid
                return
            if step_mod.is_bg_launch(text):
                self.started_cids.add(cid)
                ids = step_mod.extract_bg_task_ids(None, text)
                for tid in ids:
                    if cid in self.cmds:
                        self.task_to_cid[tid] = cid
                super().command(cid, text, ts)
                return
            if cid in self.cmds and cid not in self.started_cids:
                end_sec = sec
                if self._agy_hdr and self._agy_hdr[0] == cid:
                    _, hdr_start, hdr_end = self._agy_hdr
                    if hdr_start is not None and self.cmds[cid][0] is None:
                        self.cmds[cid][0] = hdr_start
                    if hdr_end is not None:
                        end_sec = hdr_end
                        self.note_turn_ts(hdr_end)
                    self._agy_hdr = None
                self._close_cmd(cid, end_sec)
            super().command(cid, text, ts)

        def notification(self, text, ts, *, origin_kind=None, search_embedded=False):
            info = tasks_mod.match_task_notification(text, origin_kind=origin_kind, search_embedded=search_embedded)
            if info:
                self.end(info["task_id"], step_mod.bg_status(info["exit_code"], info["raw_status"], info["raw_text"]), ts)
                if info.get("tool_use_id"):
                    self._close_cmd(info["tool_use_id"], _ts_sec(ts))

        def claude(self, rec, ts):
            sec = _ts_sec(ts)
            rtype = rec.get("type")
            content = None
            errored_cids = []
            if rtype == "assistant":
                self.note_turn_ts(sec)
            elif rtype == "user":
                msg = rec.get("message")
                content = msg.get("content", rec.get("content")) if isinstance(msg, dict) else rec.get("content")
                tur = rec.get("toolUseResult")
                has_tool_result = False
                if isinstance(content, list):
                    for block in content:
                        if not isinstance(block, dict) or block.get("type") != "tool_result":
                            continue
                        has_tool_result = True
                        cid = block.get("tool_use_id")
                        if not isinstance(cid, str):
                            continue
                        if block.get("is_error"):
                            errored_cids.append(cid)
                            continue
                        if isinstance(tur, dict):
                            for key in _CLAUDE_BG_KEYS:
                                val = tur.get(key)
                                if isinstance(val, str) and val.strip():
                                    self._claude_bg_cids.add(cid)
                                    self.task_to_cid[val.strip()] = cid
                if has_tool_result:
                    self.note_turn_ts(sec)
                elif not rec.get("isMeta"):
                    user_text = (
                        content
                        if isinstance(content, str)
                        else "\n".join(
                            msg_mod._text_from_blocks(b.get("text"))
                            for b in content
                            if isinstance(b, dict) and b.get("type") == "text"
                        )
                        if isinstance(content, list)
                        else ""
                    )
                    okind = msg_mod._origin_kind(rec)
                    if (
                        user_text.strip()
                        and okind != "task-notification"
                        and tasks_mod.match_task_notification(user_text, origin_kind=okind) is None
                    ):
                        self._close_open_foreground()
            super().claude(rec, ts)
            for cid in errored_cids:
                self._close_cmd(cid, sec)
            self._claude_bg_cids.clear()

        def codex(self, rec, ts):
            p = rec.get("payload") if isinstance(rec.get("payload"), dict) else rec
            ptype = p.get("type")
            if ptype == "message" and p.get("role") == "user":
                okind = msg_mod._origin_kind(rec, p)
                text = msg_mod._text_from_blocks(p.get("content"))
                if (
                    okind != "task-notification"
                    and text.strip()
                    and tasks_mod.match_task_notification(text, origin_kind=okind, search_embedded=False) is None
                ):
                    self._close_open_foreground()
            elif ptype in ("function_call", "custom_tool_call", "function_call_output", "custom_tool_call_output", "agent_message"):
                self.note_turn_ts(_ts_sec(ts))
            super().codex(rec, ts)

        def agy(self, meta, ts):
            _, data, sid, _, kind = meta
            self._agy_running_cid = None
            self._agy_hdr = None
            if kind in ("user", "user_input"):
                self._close_open_foreground()
            elif kind in ("generic", "tool_result", "assistant", "agent_response", "planner_response"):
                self.note_turn_ts(_ts_sec(ts))
            if kind in ("generic", "tool_result") or (
                kind not in ("user", "user_input", "checkpoint", "system", "system_message",
                             "assistant", "agent_response", "planner_response")
                and ("toolResponse" in data or "toolError" in data)
            ):
                cid = data.get("tool_use_id") or data.get("call_id") or (self.pending[0] if self.pending else f"agy:{sid}")
                if isinstance(cid, str):
                    text = msg_mod._text_from_blocks(data.get("content") or data.get("output") or data.get("toolResponse"))
                    body, _, status, hdr_start, hdr_end, has_hdr = step_mod.parse_agy_generic(data, text)
                    if status == "running":
                        self._agy_running_cid = cid
                        for tid in step_mod.extract_bg_task_ids(data, body):
                            self.task_to_cid[tid] = cid
                    elif has_hdr:
                        self._agy_hdr = (cid, _ts_sec(hdr_start), _ts_sec(hdr_end))
            super().agy(meta, ts)
            self._agy_running_cid = None
            self._agy_hdr = None

        def export(self, cutoff):
            keep_cmds = {}
            for cid, entry in self.cmds.items():
                start, end, _text = entry
                ref = end if end is not None else (self.last_ts if self.last_ts is not None else start)
                if ref is None or ref >= cutoff or end is None:
                    keep_cmds[cid] = entry
            keep_t2c = {tid: cid for tid, cid in self.task_to_cid.items() if cid in keep_cmds}
            keep_sc = sorted(cid for cid in self.started_cids if cid in keep_cmds)
            open_calls = {
                cid: info[0]
                for cid, info in self.calls.items()
                if cid in keep_cmds or info[0] in codex_mod._CODEX_EXEC_TOOLS
            }
            return {
                "cmds": keep_cmds,
                "taskToCid": keep_t2c,
                "startedCids": keep_sc,
                "pending": list(self.pending),
                "calls": open_calls,
                "firstTs": self.first_ts,
                "lastTs": self.last_ts,
                "turnTs": self.turn_ts,
            }

    return _CommandTasks


def scan_jsonl_commands(path, cli, old_entry, cutoff, *, missed_cb=None, allowed_roots=None):
    """Incrementally read shell commands from one JSONL starter transcript.

    When `allowed_roots` is given, opens via `open_validated_regular()` so symlinks and
    path traversal outside the root are rejected. Malformed non-empty JSONL lines mark
    the entry `bad` and invoke `missed_cb` on both initial read and subsequent cache hits.
    """
    step_mod, tasks_mod, agy_mod, msg_mod, codex_mod, _ = _chat_mods()
    try:
        with contextlib.ExitStack() as stack:
            if allowed_roots is not None:
                fd, st = msg_mod.open_validated_regular(path, allowed_roots)
                fh = stack.enter_context(os.fdopen(fd, "rb"))
            else:
                fh = stack.enter_context(open(path, "rb"))
                st = os.fstat(fh.fileno())
            if (
                isinstance(old_entry, dict)
                and old_entry.get("mtimeNs") == st.st_mtime_ns
                and old_entry.get("size") == st.st_size
            ):
                if old_entry.get("bad") and missed_cb is not None:
                    missed_cb(path, old_entry.get("badWhy") or "malformed command record")
                return old_entry, False
            off = old_entry.get("off", 0) if isinstance(old_entry, dict) and isinstance(old_entry.get("off"), int) else 0
            bad = bool(old_entry.get("bad")) if isinstance(old_entry, dict) else False
            bad_why = old_entry.get("badWhy") if isinstance(old_entry, dict) else None
            if st.st_size < off:
                off = 0
                old_entry = None
                bad = False
                bad_why = None
            cls = _make_command_tasks(step_mod, tasks_mod, agy_mod, msg_mod, codex_mod)
            tasks = cls(old_entry)
            fh.seek(off)
            for raw in fh:
                if not raw.endswith(b"\n"):
                    break
                start_off = off
                off += len(raw)
                if not raw.strip():
                    continue
                meta = agy_mod._agy_rec_meta(start_off, raw)
                if not meta:
                    bad = True
                    if not bad_why:
                        bad_why = f"malformed JSONL record at byte {start_off}"
                    continue
                rec = meta[0]
                ts_val = rec.get("timestamp") or rec.get("created_at") or rec.get("ts")
                tasks.note_ts(ts_val)
                ts = step_mod._iso_ts(ts_val)
                if cli == "claude":
                    tasks.claude(rec, ts)
                elif cli == "codex":
                    tasks.codex(rec, ts)
                else:
                    tasks.agy(meta, ts)
    except FileNotFoundError:
        return None, False
    except (OSError, ValueError) as exc:
        if missed_cb is not None:
            missed_cb(path, str(exc))
        return old_entry, False
    if bad and missed_cb is not None:
        missed_cb(path, bad_why or "malformed command record")
    exported = tasks.export(cutoff)
    exported.update(mtimeNs=st.st_mtime_ns, size=st.st_size, off=off, bad=bad)
    if bad_why:
        exported["badWhy"] = bad_why
    return exported, True


def extract_opencode_commands(db, session_id, cutoff, *, old_entry=None, db_ino=None, covers_cutoff=False, missed_cb=None):
    """Incrementally extract command state dict from an OpenCode session in `opencode.db`."""
    step_mod, tasks_mod, _, msg_mod, _, oc_mod = _chat_mods()
    tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    if "session_message" not in tables:
        return {"cmds": {}, "taskToCid": {}, "startedCids": [], "firstTs": None, "lastTs": None, "turnTs": None,
                "cursor": None, "dbIno": db_ino, "bad": False}
    reuse = isinstance(old_entry, dict) and old_entry.get("dbIno") == db_ino and covers_cutoff
    cmds = {}
    task_to_cid = {}
    started_cids = set()
    first_ts = None
    last_ts = None
    turn_ts = None
    sess_cur = None
    bad = False
    bad_why = None
    live_until = None
    if reuse:
        raw_cmds = old_entry.get("cmds")
        if isinstance(raw_cmds, dict):
            cmds = {
                k: [v[0], v[1], v[2]]
                for k, v in raw_cmds.items()
                if isinstance(k, str) and isinstance(v, list) and len(v) == 3
            }
        raw_t2c = old_entry.get("taskToCid")
        if isinstance(raw_t2c, dict):
            task_to_cid = {k: v for k, v in raw_t2c.items() if isinstance(k, str) and isinstance(v, str)}
        raw_sc = old_entry.get("startedCids")
        if isinstance(raw_sc, list):
            started_cids = {x for x in raw_sc if isinstance(x, str)}
        ft, lt, tt = old_entry.get("firstTs"), old_entry.get("lastTs"), old_entry.get("turnTs")
        first_ts = ft if isinstance(ft, (int, float)) else None
        last_ts = lt if isinstance(lt, (int, float)) else None
        turn_ts = tt if isinstance(tt, (int, float)) else None
        cur_val = old_entry.get("cursor")
        sess_cur = cur_val if isinstance(cur_val, (int, float)) and not isinstance(cur_val, bool) else None
        bad = bool(old_entry.get("bad"))
        bad_why = old_entry.get("badWhy")
        raw_lu = old_entry.get("liveUntil")
        if isinstance(raw_lu, dict):
            live_until = raw_lu

    def _note(sec):
        nonlocal first_ts, last_ts
        if sec is None:
            return
        if first_ts is None or sec < first_ts:
            first_ts = sec
        if last_ts is None or sec > last_ts:
            last_ts = sec

    def _note_turn(sec):
        nonlocal turn_ts
        if sec is not None and (turn_ts is None or sec > turn_ts):
            turn_ts = sec

    def _close_task(tid, sec):
        cid = task_to_cid.get(tid)
        if cid:
            _close_cmd_entry(cmds, cid, sec)

    def _close_open_foreground():
        _close_open_foreground_cmds(cmds, started_cids, turn_ts, live_until)

    msg_cols = {r[1] for r in db.execute("PRAGMA table_info(session_message)")}
    seq_col = "m.seq" if "seq" in msg_cols else "m.time_created"
    cutoff_ms = int(cutoff * 1000)
    if "session_part" in tables:
        part_cols = {r[1] for r in db.execute("PRAGMA table_info(session_part)")}
        data_col = "m.data" if "data" in msg_cols else "''"
        p_ord = "p.ordinal" if "ordinal" in part_cols else "0"
        p_call = "p.call_id" if "call_id" in part_cols else "''"
        p_upd = "p.time_updated" if "time_updated" in part_cols else "m.time_updated"
        p_data = f"coalesce(p.data, {data_col})" if "data" in part_cols else data_col
        m_type = "m.type" if "type" in msg_cols else "''"
        ev_expr = f"coalesce({p_upd}, m.time_updated, m.time_created)"
        if sess_cur is not None:
            where = f"m.session_id = ? AND {ev_expr} >= ?"
            params = (session_id, sess_cur)
        else:
            where = f"m.session_id = ? AND (m.time_created >= ? OR {ev_expr} >= ?)"
            params = (session_id, cutoff_ms, cutoff_ms)
        query = (
            f"SELECT m.id, {m_type}, m.time_created, m.time_updated, {p_ord}, p.type, {p_call}, "
            f"{ev_expr}, {p_data} "
            "FROM session_message m LEFT JOIN session_part p ON p.session_id = m.session_id AND p.message_id = m.id "
            f"WHERE {where} ORDER BY {seq_col}, {p_ord}"
        )
        for msg_id, msg_type, msg_created, msg_updated, ordinal, part_type, call_id, ev_updated, raw_data in db.execute(query, params):
            if isinstance(ev_updated, (int, float)) and not isinstance(ev_updated, bool) and (
                sess_cur is None or ev_updated > sess_cur
            ):
                sess_cur = ev_updated
            ev_sec = _ts_sec(ev_updated or msg_updated or msg_created)
            _note(ev_sec)
            parsed = step_mod._as_input_obj(raw_data)
            if parsed is None:
                if isinstance(raw_data, str) and raw_data.strip():
                    bad = True
                    if not bad_why:
                        bad_why = f"malformed OpenCode record in session {session_id} message {msg_id}"
                continue
            data = parsed
            if part_type in ("text", None) and msg_type == "user":
                text = step_mod._first_str(data, ("text",))
                okind = msg_mod._origin_kind(data)
                info = tasks_mod.match_task_notification(text, origin_kind=okind)
                if info:
                    if info.get("task_id"):
                        _close_task(info["task_id"], ev_sec)
                    if info.get("tool_use_id"):
                        _close_cmd_entry(cmds, info["tool_use_id"], ev_sec)
                    _note_turn(ev_sec)
                elif text.strip() and not (data.get("isMeta") or data.get("synthetic")) and okind != "task-notification":
                    _close_open_foreground()
                continue
            if part_type not in ("tool", "tool-invocation"):
                continue
            ev = oc_mod._normalize_opencode_row(
                msg_id, msg_type, msg_updated, ordinal, part_type, call_id, ev_updated, data,
                file_id=session_id,
            )
            if not ev or ev.get("kind") != "tool":
                continue
            name = ev.get("tool") or ""
            tin = ev.get("input")
            stopped = step_mod.extract_stopped_task_id(name, tin)
            if stopped:
                _close_task(stopped, ev_sec)
            cmd_text = _extract_cmd_text(step_mod, name, tin)
            if cmd_text is None:
                continue
            state = data.get("state") if isinstance(data.get("state"), dict) else {}
            tinfo = state.get("time") if isinstance(state.get("time"), dict) else {}
            start_sec = _ts_sec(tinfo.get("start")) or _ts_sec(msg_created) or ev_sec
            end_sec = _ts_sec(tinfo.get("end"))
            _note(start_sec)
            cid = ev["callId"]
            norm_st = ev.get("status")
            out = ev.get("output")
            if norm_st == "running":
                started_cids.add(cid)
                for tid in step_mod.extract_bg_task_ids(None, out):
                    task_to_cid[tid] = cid
                final_end = None
            elif norm_st in ("ok", "error"):
                final_end = end_sec if end_sec is not None else ev_sec
            else:
                final_end = None
            _note_turn(final_end if final_end is not None else start_sec)
            cmds[cid] = [start_sec, final_end, cmd_text]
    if bad and missed_cb is not None:
        missed_cb(session_id, bad_why or "malformed OpenCode command record")
    keep_cmds = {}
    for cid, entry in cmds.items():
        ref = entry[1] if entry[1] is not None else (last_ts if last_ts is not None else entry[0])
        if ref is None or ref >= cutoff or entry[1] is None:
            keep_cmds[cid] = entry
    keep_t2c = {tid: cid for tid, cid in task_to_cid.items() if cid in keep_cmds}
    keep_sc = sorted(cid for cid in started_cids if cid in keep_cmds)
    out_entry = {
        "cmds": keep_cmds,
        "taskToCid": keep_t2c,
        "startedCids": keep_sc,
        "firstTs": first_ts,
        "lastTs": last_ts,
        "turnTs": turn_ts,
        "cursor": sess_cur,
        "dbIno": db_ino,
        "bad": bad,
    }
    if bad_why:
        out_entry["badWhy"] = bad_why
    return out_entry
