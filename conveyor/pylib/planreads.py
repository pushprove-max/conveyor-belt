# SPDX-License-Identifier: Apache-2.0
"""Project reads and live activity shared by mockup checks and plan list."""
import itertools
import json
import os
import pathlib
import re
import select
import shlex
import stat
import sys
import tempfile
import time

from .snapshot.facts import writeatomic

_WS = re.compile(r"[\r\n\t]+")
_SPACES = re.compile(r"  +")
_REDACT = (
    (re.compile(r"(?i)\bbearer[ \t]+\S+"), "Bearer [redacted]"),
    (re.compile(r"(?i)\b[A-Za-z0-9_]*(?:token|api[_-]?key|secret|password|passwd|authorization)[ \t]*[:=][ \t]*\S+"), "[redacted]"),
    (re.compile(r"(?i)--(?:token|api-key|secret|password)[ \t]+\S+"), "--[redacted]"),
    (re.compile(r"\b(?:gh[psou]_[A-Za-z0-9_]+|sk-[A-Za-z0-9_-]{8,}|AKIA[0-9A-Z]{16})\b"), "[redacted]"),
)
_LEAD_SKIP = re.compile(r"^(?:\{|\[|<|---)")
_DOC_STOP = re.compile(r"(?:^|-->\s*)(?:<!doctype\s+html\b|<html(?=[\s>])|<style(?=[\s>]))", re.IGNORECASE)
_LEAD_TRIM = re.compile(r"^[#*>\s-]+")


_MAX_RECENT = 15


def _unwrap_shell(cmd):
    if not isinstance(cmd, str):
        return ""
    try:
        args = shlex.split(cmd)
    except ValueError:
        return cmd
    if len(args) >= 3 and pathlib.Path(args[0]).name in ("bash", "sh", "zsh") and args[1] in ("-c", "-lc"):
        return args[2]
    return cmd


def _step_params(step):
    info = step.get("tool_info")
    if isinstance(info, dict):
        params = info.get("parameters")
        if isinstance(params, dict) and params:
            return params
    args = step.get("args")
    return args if isinstance(args, dict) and args else None


class Reads:
    def __init__(self, checkout):
        self.root = pathlib.Path(checkout).resolve()
        self.pending = {}
        self.step_args = {}

    def inside(self, name, search=False):
        if not isinstance(name, str) or not name or "\0" in name:
            return None
        try:
            root = self.root
            path = (root / name).resolve()
            if (path == root or root in path.parents) and (path.is_file() or search and path.is_dir()):
                return path
        except (OSError, RuntimeError):
            return None

    @staticmethod
    def words(cmd):
        cmd = _unwrap_shell(cmd)
        lex = shlex.shlex(cmd, posix=True, punctuation_chars=";&|\n")
        lex.whitespace = " \t\r"
        lex.whitespace_split = True
        return list(lex)

    def shell(self, cmd):
        # One command line can hold several simple commands (cd dir; sed ... file; rg ...): each is judged, and a path
        # is read from the folder the last cd went to. Bug: only the first word of the whole line was judged, so
        # `cd .claude/dashboard && sed -n 1,9p parts/page.js` counted as no read and the turn was refused.
        words = self.words(cmd)
        here = self.root
        paths = []

        def at(a):
            if not a or a.startswith("/"):
                return a
            return str(here / a) if here is not None else None

        for separator, group in itertools.groupby(words, lambda w: bool(w) and not w.strip(";&|\n")):
            if separator:
                continue
            args = list(group)
            tool = pathlib.Path(args[0]).name
            if tool == "cd":
                dest = at(args[1]) if len(args) == 2 and not args[1].startswith(("-", "~")) else None
                folder = self.inside(dest, True)
                here = folder if folder and folder.is_dir() else None
                continue
            search = tool in ("rg", "grep") or args[:2] == ["git", "grep"]
            if search:
                if here is None or len(args) < 2 or any(
                    (a.startswith("/") or ".." in pathlib.Path(a).parts) and not self.inside(at(a), True)
                    for a in args[1:]
                ):
                    continue
            elif tool not in ("cat", "head", "tail", "sed", "awk", "nl", "less", "more", "cut", "wc"):
                continue
            files = [p for a in args[1:] if (p := self.inside(at(a)))]
            if search and not files and here is not None:
                files = [here]
            paths.extend(files)
        return paths or None

    def _step_tool(self, step):
        if not isinstance(step, dict) or step.get("step_type") != "tool":
            return None
        idx = step.get("step_index")
        args = _step_params(step)
        if step.get("state") != "DONE":
            if step.get("state") in ("RUNNING", "ACTIVE") and idx is not None and args:
                self.step_args[idx] = args
            return None
        saved = self.step_args.pop(idx, None) if idx is not None else None
        return {"name": step["tool_name"], "args": args if args else saved}

    def tool(self, event):
        kind = event.get("type")
        if kind == "item.completed":
            item = event.get("item") or {}
            if item.get("type") == "command_execution" and item.get("exit_code", 0) == 0 and item.get("status") != "failed":
                return self.shell(item.get("command") or "")
            return None
        if event.get("event") == "step_update":
            event = self._step_tool(event["step_update"])
            if event is None:
                return None
        elif kind != "tool_use":
            return None
        part = event.get("part") or event
        if (part.get("state") or {}).get("status") not in (None, "completed"):
            return None
        name = (part.get("tool") or part.get("name") or "").lower()
        data = (part.get("state") or part).get("input") or part.get("args") or {}
        if name in ("read", "view_file", "read_file"):
            path = self.inside(data.get("file_path") or data.get("filePath") or data.get("AbsolutePath")
                               or data.get("Path") or data.get("path"))
        elif name in ("grep", "glob", "grep_search", "find_by_name"):
            path = self.inside(data.get("path") or data.get("SearchPath") or data.get("SearchDirectory") or ".", True)
        elif name in ("bash", "shell", "run_command"):
            return self.shell(data.get("command") or data.get("CommandLine") or "")
        else:
            return None
        return [path] if path else None

    def completed(self, event):
        try:
            if event.get("type") in ("assistant", "user"):
                for block in (b for b in event["message"]["content"] if isinstance(b, dict)):
                    if block.get("type") == "tool_use":
                        paths = self.tool(block)
                        if paths and block.get("id"):
                            self.pending[block["id"]] = paths
                        elif paths:
                            yield paths
                    elif block.get("type") == "tool_result":
                        paths = self.pending.pop(block.get("tool_use_id"), None)
                        if paths and not block.get("is_error"):
                            yield paths
            elif paths := self.tool(event):
                yield paths
        except (ValueError, AttributeError, KeyError, TypeError):
            return

    def files(self, event):
        for paths in self.completed(event):
            yield [str(p.relative_to(self.root)) for p in paths if p.is_file()]

    def reads(self, output):
        with open(output, "rb") as events:
            for line in events:
                try:
                    if any(self.completed(json.loads(line))):
                        return True
                except ValueError:
                    continue
        return False


def _clean(text, prefixes):
    s = _SPACES.sub(" ", _WS.sub(" ", str(text))).strip()
    for wt in prefixes:
        if s == wt:
            s = "."
        else:
            s = s.replace(wt + "/", "")
    s = s.removeprefix("./")
    for pat, repl in _REDACT:
        s = pat.sub(repl, s)
    return s[:79] + "…" if len(s) > 80 else s


def _pick(inp, keys):
    if not isinstance(inp, dict):
        return ""
    for k in keys:
        v = inp.get(k)
        if isinstance(v, str) and v:
            return v
        if isinstance(v, (int, float)) and not isinstance(v, bool):
            return str(v)
    return ""


def _toollabel(name, inp, prefixes):
    n = str(name).lower()
    if n in ("read", "read_file", "view_file"):
        t = _clean(_pick(inp, ("file_path", "filePath", "AbsolutePath", "Path", "path")), prefixes)
        label = "Reading " + t if t else "Reading files"
    elif n in ("grep", "grep_search", "glob", "find_by_name"):
        t = _clean(_pick(inp, ("pattern", "Pattern", "Query", "path", "SearchPath", "SearchDirectory")), prefixes)
        label = "Searching " + t if t else "Searching files"
    elif n == "web_search":
        t = _clean(_pick(inp, ("query", "Query")), prefixes)
        label = "Searching " + t if t else "Searching web"
    elif n in ("bash", "shell", "run_command"):
        t = _clean(_unwrap_shell(_pick(inp, ("command", "CommandLine"))), prefixes)
        label = "Running " + t if t else "Running command"
    elif n in ("list_dir", "list", "ls"):
        t = _clean(_pick(inp, ("DirectoryPath", "path", "Path")), prefixes)
        label = "Listing " + t if t else "Listing files"
    elif n == "file_change":
        t = _clean(_pick(inp, ("path", "Path", "file_path")), prefixes)
        label = "Editing " + t if t else "Editing files"
    else:
        t = _clean(_pick(inp, ("file_path", "filePath", "AbsolutePath", "Path", "path", "pattern", "query", "url")), prefixes)
        base = _clean(name, prefixes)
        label = f"{base}: {t}" if t else base
    return label[:79] + "…" if len(label) > 80 else label


def _status_scan(txt, prefixes):
    if not isinstance(txt, str) or not txt:
        return "", False
    fence = "```" in txt
    in_comment = False
    for raw in txt.split("```", 1)[0].splitlines():
        line = raw.strip()
        if not line:
            continue
        if in_comment:
            if "-->" not in line:
                continue
            line = line.split("-->", 1)[1].strip()
            in_comment = False
            if not line:
                continue
        if _DOC_STOP.search(line):
            return "", True
        if line.startswith("<!--") and "-->" not in line:
            in_comment = True
            continue
        if not _LEAD_SKIP.match(line):
            return _clean(_LEAD_TRIM.sub("", line), prefixes), False
    return "", fence


def _statusline(txt, prefixes):
    return _status_scan(txt, prefixes)[0]


def _wt_prefixes(checkout):
    prefixes = []
    if not checkout:
        return prefixes
    raw = checkout.rstrip("/")
    if raw:
        prefixes.append(raw)
    try:
        resolved = str(pathlib.Path(checkout).resolve()).rstrip("/")
        if resolved and resolved not in prefixes:
            prefixes.append(resolved)
    except (OSError, RuntimeError):
        pass
    prefixes.sort(key=len, reverse=True)
    return prefixes


class _Activity:
    def __init__(self, checkout, blind=False):
        self.prefixes = _wt_prefixes(checkout)
        self.reader = Reads(checkout) if checkout and os.path.isdir(checkout) else None
        self.blind = blind
        self.phase = "starting"
        self.reads = 0
        self.recent = []
        self.recent_tids = []
        self.seen = {}
        self.agent_buf = {}
        self.agent_done = set()

    def push(self, item, tid=""):
        if not item or (self.recent and self.recent[-1] == item):
            return
        self.recent.append(item)
        self.recent_tids.append(tid)
        if len(self.recent) > _MAX_RECENT:
            del self.recent[:-_MAX_RECENT]
            del self.recent_tids[:-_MAX_RECENT]

    def _thinkingline(self, txt):
        line = _statusline(txt, self.prefixes)
        if not line:
            return ""
        line = line.rstrip("*").strip()
        if not line:
            return ""
        return line if line.startswith("Thinking") else _clean(f"Thinking: {line}", self.prefixes)

    def _delta(self, key, delta, done, persist=True):
        if persist and key in self.agent_done:
            return
        buf = self.agent_buf.get(key, "")
        if isinstance(delta, str) and delta:
            buf += delta
        if done or "\n" in buf:
            # Inspect only newline-terminated lines while streaming so an unfinished fragment is not published.
            text = buf if done else buf.rsplit("\n", 1)[0]
            line, stop = _status_scan(text, self.prefixes)
            if line:
                self.push(line)
                if persist:
                    self.agent_done.add(key)
                self.agent_buf.pop(key, None)
                return
            if done or stop:
                if persist and stop:
                    self.agent_done.add(key)
                self.agent_buf.pop(key, None)
                return
        if buf:
            self.agent_buf[key] = buf

    def addtool(self, tid, name, inp):
        self.phase = "reading"
        label = _toollabel(name, inp, self.prefixes)
        if isinstance(tid, str) and tid:
            if tid in self.seen:
                prev = self.seen[tid]
                if label == prev or prev != _toollabel(name, None, self.prefixes):
                    return
                self.seen[tid] = label
                if tid in self.recent_tids:
                    self.recent[self.recent_tids.index(tid)] = label
                else:
                    self.push(label, tid)
                return
            self.seen[tid] = label
            self.push(label, tid)
            return
        self.push(label)

    def _assistant(self, msg):
        content = msg.get("content") if isinstance(msg, dict) else None
        if not isinstance(content, list):
            return
        for b in content:
            if not isinstance(b, dict):
                continue
            bt = b.get("type")
            if bt == "tool_use":
                self.addtool(b.get("id"), b.get("name") or "tool", b.get("input"))
            elif bt == "thinking":
                self.phase = "thinking"
                if self.blind:
                    self.push("Thinking")
            elif bt == "text":
                self.phase = "writing"
                self.push("Writing answer" if self.blind else _statusline(b.get("text"), self.prefixes))

    def _block_start(self, key, cb):
        if not isinstance(cb, dict):
            return
        self.agent_done.discard(key)
        self.agent_buf.pop(key, None)
        ct = cb.get("type")
        if ct == "tool_use":
            self.addtool(cb.get("id"), cb.get("name") or "tool", cb.get("input"))
        elif ct == "thinking":
            self.phase = "thinking"
            if self.blind:
                self.push("Thinking")
        elif ct == "text":
            self.phase = "writing"
            if self.blind:
                self.push("Writing answer")

    def _stream(self, ev):
        if not isinstance(ev, dict):
            return
        et = ev.get("type")
        idx = ev.get("index")
        key = f"cs:{idx}" if idx is not None else "cs"
        if et == "content_block_start":
            self._block_start(key, ev.get("content_block"))
        elif et == "content_block_delta":
            delta = ev.get("delta")
            dt = delta.get("type") if isinstance(delta, dict) else None
            if dt == "thinking_delta":
                self.phase = "thinking"
                if self.blind:
                    self.push("Thinking")
            elif dt == "text_delta":
                self.phase = "writing"
                if self.blind:
                    self.push("Writing answer")
                else:
                    self._delta(key, delta.get("text"), False, idx is not None)
        elif et == "content_block_stop" and not self.blind and key in self.agent_buf:
            self._delta(key, None, True, idx is not None)

    def _codex(self, item):
        if not isinstance(item, dict):
            return
        it = item.get("type")
        if it == "command_execution":
            self.addtool(item.get("id"), "bash", {"command": item.get("command") or ""})
        elif it == "mcp_tool_call":
            server = item.get("server") if isinstance(item.get("server"), str) else ""
            tool = item.get("tool") if isinstance(item.get("tool"), str) else item.get("name")
            tool = tool if isinstance(tool, str) and tool else "mcp"
            name = f"{server}.{tool}" if server else tool
            args = item.get("arguments") if isinstance(item.get("arguments"), dict) else item.get("args")
            self.addtool(item.get("id"), name, args)
        elif it == "web_search":
            query = item.get("query")
            if not isinstance(query, str) or not query:
                action = item.get("action")
                query = action.get("query") if isinstance(action, dict) else ""
            self.addtool(item.get("id"), "web_search", {"query": query} if isinstance(query, str) and query else None)
        elif it == "file_change":
            changes = item.get("changes")
            paths = [c["path"] for c in changes if isinstance(c, dict) and isinstance(c.get("path"), str) and c["path"]] if isinstance(changes, list) else []
            self.addtool(item.get("id"), "file_change", {"path": ", ".join(paths)} if paths else None)
        elif it == "reasoning":
            self.phase = "thinking"
            self.push("Thinking" if self.blind else self._thinkingline(item.get("text")))
        elif it == "agent_message":
            self.phase = "writing"
            self.push("Writing answer" if self.blind else _statusline(item.get("text"), self.prefixes))

    def _step(self, step):
        if not isinstance(step, dict):
            return
        st = step.get("step_type")
        if st == "tool":
            idx = step.get("step_index")
            sid = f"agy:{idx}" if idx is not None else ""
            self.addtool(sid, step.get("tool_name") or "tool", _step_params(step))
        elif st == "thinking":
            self.phase = "thinking"
            if self.blind:
                self.push("Thinking")
        elif st == "agent_response":
            self.phase = "writing"
            if self.blind:
                self.push("Writing answer")
            else:
                idx = step.get("step_index")
                key = f"agy:{idx}" if idx is not None else "agy"
                self._delta(key, step.get("text_delta"), step.get("state") == "DONE", idx is not None)

    def _opencode(self, kind, part):
        if not isinstance(part, dict):
            return
        if kind == "tool_use":
            st = part.get("state") if isinstance(part.get("state"), dict) else {}
            inp = st["input"] if "input" in st else part.get("input")
            self.addtool(part.get("id"), part.get("tool") or "tool", inp)
        else:
            self.phase = "writing"
            self.push("Writing answer" if self.blind else _statusline(part.get("text"), self.prefixes))

    def _reasoning(self, part):
        self.phase = "thinking"
        if self.blind:
            self.push("Thinking")
        elif isinstance(part, dict):
            self.push(self._thinkingline(part.get("text")))

    def feed(self, event):
        if self.reader is not None:
            for _ in self.reader.completed(event):
                self.reads += 1
        kind = event.get("type")
        if kind == "assistant":
            self._assistant(event.get("message"))
        elif kind == "stream_event":
            self._stream(event.get("event"))
        elif kind in ("item.started", "item.completed"):
            self._codex(event.get("item"))
        elif kind in ("tool_use", "text"):
            self._opencode(kind, event.get("part"))
        elif kind == "reasoning":
            self._reasoning(event.get("part"))
        elif event.get("event") == "step_update":
            self._step(event.get("step_update"))


def activity(output, checkout=""):
    """Bounded live activity {phase, reads, recent} from runs/<n>.out using Reads as the single read counter."""
    default = {"phase": "starting", "reads": 0, "recent": []}
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    try:
        fd = os.open(output, flags)
    except OSError:
        return default
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            os.close(fd)
            return default
    except OSError:
        os.close(fd)
        return default

    state = _Activity(checkout)
    try:
        with os.fdopen(fd, "rb") as stream:
            for raw_line in stream:
                if not raw_line.strip():
                    continue
                try:
                    event = json.loads(raw_line)
                except ValueError:
                    continue
                if isinstance(event, dict):
                    state.feed(event)
    except OSError:
        return default
    return {"phase": state.phase, "reads": state.reads, "recent": state.recent}


def _claude_usage_event(ev):
    kind = ev.get("type")
    if kind == "result":
        return {"type": "result", "usage": ev.get("usage")}
    msg = ev.get("message") if kind == "assistant" else None
    if isinstance(msg, dict) and "usage" in msg:
        return {"type": "assistant", "message": {k: msg[k] for k in ("id", "model", "usage") if k in msg}}
    return None


def _codex_usage_event(ev):
    kind = ev.get("type")
    if kind == "thread.started":
        return {"type": "thread.started", "thread_id": ev.get("thread_id")}
    if kind == "turn.completed":
        return {"type": "turn.completed", "usage": ev.get("usage")}
    return None


def _opencode_usage_event(ev):
    kind = ev.get("type")
    if kind == "step_start":
        return {"type": "step_start"}
    part = ev.get("part") if kind == "step_finish" else None
    if isinstance(part, dict):
        return {"type": "step_finish", "part": {k: part[k] for k in ("tokens", "cost") if k in part}}
    return None


def _agy_usage_event(ev):
    kind = ev.get("event")
    if kind == "init":
        init = ev.get("init")
        if isinstance(init, dict) and isinstance(init.get("model"), str):
            return {"event": "init", "init": {"model": init["model"]}}
    elif kind == "result":
        res = ev.get("result")
        if isinstance(res, dict):
            return {"event": "result", "result": {"usage": res.get("usage")}}
    elif kind == "step_update":
        su = ev.get("step_update")
        if isinstance(su, dict) and su.get("state") == "DONE":
            return {"event": "step_update", "step_update": {"state": "DONE", "usage": su.get("usage")}}
    return None


_USAGE_FILTERS = {
    "claude": _claude_usage_event,
    "codex": _codex_usage_event,
    "opencode": _opencode_usage_event,
    "antigravity": _agy_usage_event,
}


def _usage_event(cli, ev):
    """Keep only fields planuse() reads from an event, dropping prose, reasoning, and tool payloads."""
    fn = _USAGE_FILTERS.get(cli)
    return fn(ev) if fn is not None else None


class _Watcher:
    def __init__(self, live_path, seat, role, cli, model, effort, checkout="", blind=False, throttle=0.5,
                 usage_req_fd=None, usage_res_fd=None):
        self.live_path = live_path
        self.meta = {"seat": seat, "role": role, "cli": cli, "model": model, "effort": effort}
        self.writable = os.path.isdir(os.path.dirname(os.path.abspath(live_path)))
        self.act = _Activity(checkout, blind=blind)
        self.usage = None
        self.usage_events = []
        self.usage_dirty = False
        self.usage_req_fd = usage_req_fd
        self.usage_res_fd = usage_res_fd
        self.usage_buf = bytearray()
        self.has_thread = False
        self.turn_done = False
        self.throttle = throttle
        self.last_output_at = None
        self.last_write = 0.0
        self.last_usage_poll = 0.0
        self.dirty = False

    def _read_usage_line(self):
        if self.usage_res_fd is None:
            return None
        while True:
            nl = self.usage_buf.find(b"\n")
            if nl >= 0:
                line = bytes(self.usage_buf[:nl])
                del self.usage_buf[:nl + 1]
                return line
            chunk = os.read(self.usage_res_fd, 65536)
            if not chunk:
                return None
            self.usage_buf.extend(chunk)

    def _refresh_usage(self, now):
        """Ask the caller's planuse() loop to price the sanitized usage events seen so far."""
        if not self.writable or self.usage_req_fd is None or self.usage_res_fd is None or not self.usage_events:
            self.usage_dirty = False
            return
        self.last_usage_poll = now
        fd, path = tempfile.mkstemp(prefix="conveyor-use-")
        try:
            with os.fdopen(fd, "wb") as tf:
                for ev in self.usage_events:
                    tf.write(json.dumps(ev, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n")
            req = (path + "\n").encode("utf-8")
            sent = 0
            while sent < len(req):
                sent += os.write(self.usage_req_fd, req[sent:])
            line = self._read_usage_line()
            if line is None:
                self.usage_req_fd = None
                self.usage_res_fd = None
                return
            try:
                res = json.loads(line)
            except ValueError:
                res = None
            u = res.get("usage") if isinstance(res, dict) else None
            self.usage = u if isinstance(u, dict) else None
        except OSError:
            self.usage_req_fd = None
            self.usage_res_fd = None
        finally:
            try:
                os.unlink(path)
            except OSError:
                pass
        self.usage_dirty = False

    def publish(self, now):
        if not self.writable:
            return
        if self.usage_dirty:
            self._refresh_usage(now)
        payload = {
            **self.meta,
            "phase": self.act.phase,
            "reads": self.act.reads,
            "recent": self.act.recent,
            "lastOutputAt": self.last_output_at,
            "usage": self.usage,
        }
        writeatomic(self.live_path, json.dumps(payload, ensure_ascii=False, separators=(",", ":")), mode=0o600)
        self.last_write = now
        self.dirty = False

    def handle_line(self, raw, iso_fn):
        if not raw.strip():
            return
        self.last_output_at = iso_fn()
        prev = (self.act.phase, list(self.act.recent), self.act.reads)
        try:
            event = json.loads(raw.decode("utf-8", errors="ignore"))
        except ValueError:
            event = None
        if isinstance(event, dict):
            self.act.feed(event)
            ue = _usage_event(self.meta["cli"], event)
            if ue is not None:
                self.usage_events.append(ue)
                if ue.get("type") == "thread.started":
                    self.has_thread = True
                elif ue.get("type") == "turn.completed":
                    self.turn_done = True
                if ue.get("type") != "step_start":
                    self.usage_dirty = True
        now = time.monotonic()
        if (self.act.phase, self.act.recent, self.act.reads) != prev or self.usage_dirty or (now - self.last_write >= self.throttle):
            self.publish(now)
        else:
            self.dirty = True

    def poll_codex(self):
        return (self.writable and self.meta["cli"] == "codex" and self.has_thread
                and not self.turn_done and self.usage_req_fd is not None)


    def wait_input(self, in_fd):
        """Return True when in_fd is readable, flushing dirty state or polling Codex rollout on timeout."""
        while self.dirty or self.poll_codex():
            poll_wait = max(self.throttle, 2.0)
            wait = max(0.0, self.throttle - (time.monotonic() - self.last_write)) if self.dirty else poll_wait
            ready, _, _ = select.select([in_fd], [], [], wait)
            if ready:
                return True
            now = time.monotonic()
            if self.poll_codex() and now - self.last_usage_poll >= poll_wait:
                prev_u = self.usage
                self._refresh_usage(now)
                if self.usage != prev_u:
                    self.dirty = True
            if self.dirty:
                self.publish(now)
        return True


def watch_stream(live_path, seat, role, cli, model, effort, checkout="", blind=False,
                 in_fd=0, out_stream=None, throttle=0.5, usage_req_fd=None, usage_res_fd=None):
    """Forward raw stdin bytes to stdout unchanged while writing mode-0600 live progress JSON."""
    from .watch import iso

    out = sys.stdout.buffer if out_stream is None else out_stream
    watcher = _Watcher(live_path, seat, role, cli, model, effort, checkout, blind=blind,
                       throttle=throttle, usage_req_fd=usage_req_fd, usage_res_fd=usage_res_fd)
    watcher.publish(time.monotonic())

    buf = bytearray()
    while watcher.wait_input(in_fd):
        chunk = os.read(in_fd, 65536)
        if not chunk:
            if buf:
                out.write(buf)
                out.flush()
                watcher.handle_line(bytes(buf), iso)
            if watcher.dirty or watcher.usage_dirty:
                watcher.publish(time.monotonic())
            return
        buf.extend(chunk)
        lines = buf.split(b"\n")
        buf = lines.pop()
        for line in lines:
            out.write(line + b"\n")
            out.flush()
            watcher.handle_line(line, iso)


def _parse_watch_args(argv):
    opts: dict = {"live_path": None, "seat": None, "role": None, "cli": None, "model": None,
                  "effort": "", "checkout": "", "blind": False, "usage_req_fd": None, "usage_res_fd": None}
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--blind":
            opts["blind"] = True
            i += 1
        elif a in ("--watch", "--seat", "--role", "--cli", "--model", "--effort", "--checkout",
                   "--usage-req-fd", "--usage-res-fd") and i + 1 < len(argv):
            key = "live_path" if a == "--watch" else a[2:].replace("-", "_")
            opts[key] = argv[i + 1]
            i += 2
        else:
            raise ValueError(f"unexpected argument: {a}")
    for req in ("live_path", "seat", "role", "cli", "model"):
        if not isinstance(opts[req], str) or opts[req] == "":
            raise ValueError(f"missing --{req.replace('_', '-')}")
    opts["seat"] = int(str(opts["seat"]))
    if (opts["usage_req_fd"] is None) != (opts["usage_res_fd"] is None):
        raise ValueError("pass both --usage-req-fd and --usage-res-fd")
    if opts["usage_req_fd"] is not None:
        opts["usage_req_fd"] = int(str(opts["usage_req_fd"]))
        opts["usage_res_fd"] = int(str(opts["usage_res_fd"]))
    return opts


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "--watch":
        try:
            watch_stream(**_parse_watch_args(sys.argv[1:]))
        except ValueError as err:
            print(f"planreads: {err}", file=sys.stderr)
            sys.exit(2)
    elif len(sys.argv) >= 3 and sys.argv[1] == "--activity":
        print(json.dumps(activity(sys.argv[2], sys.argv[3] if len(sys.argv) > 3 else ""), ensure_ascii=False, separators=(",", ":")))
    else:
        check = Reads(sys.argv[1])
        text = sys.stdin.read()
        flags = re.IGNORECASE | re.DOTALL
        if not re.search(r"(?:<!doctype html|<html).*</html>", text, flags):
            print("[]")  # planfinish reports the missing document
        elif not check.reads(sys.argv[2]):
            print("the mockup turn read no file of the project")
        else:
            match = re.match(r"\s*<!--\s*From:\s*((?:(?!-->).)*)-->\s*(?=<!doctype html|<html)", text, flags)
            names = [s.strip() for s in match[1].split(",")] if match else []
            paths = list(dict.fromkeys(s for s in names if s != "nearest page" and not s.startswith("/") and check.inside(s)))
            print(json.dumps(paths) if paths else "the mockup names no file it started from")
