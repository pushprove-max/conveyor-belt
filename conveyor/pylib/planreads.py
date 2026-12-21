# SPDX-License-Identifier: Apache-2.0
"""Project reads and live activity shared by mockup checks and plan list."""
import itertools
import json
import os
import pathlib
import re
import shlex
import stat
import sys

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
    def __init__(self, checkout):
        self.prefixes = _wt_prefixes(checkout)
        self.reader = Reads(checkout) if checkout and os.path.isdir(checkout) else None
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
            elif bt == "text":
                self.phase = "writing"
                self.push(_statusline(b.get("text"), self.prefixes))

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
        elif ct == "text":
            self.phase = "writing"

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
            elif dt == "text_delta":
                self.phase = "writing"
                self._delta(key, delta.get("text"), False, idx is not None)
        elif et == "content_block_stop" and key in self.agent_buf:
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
            self.push(self._thinkingline(item.get("text")))
        elif it == "agent_message":
            self.phase = "writing"
            self.push(_statusline(item.get("text"), self.prefixes))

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
        elif st == "agent_response":
            self.phase = "writing"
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
            self.push(_statusline(part.get("text"), self.prefixes))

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
            self.phase = "thinking"
            part = event.get("part")
            if isinstance(part, dict):
                self.push(self._thinkingline(part.get("text")))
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


if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] == "--activity":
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
