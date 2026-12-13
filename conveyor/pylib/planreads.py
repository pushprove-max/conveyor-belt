# SPDX-License-Identifier: Apache-2.0
"""Project reads shared by the live mockup and the final source check."""
import itertools
import json
import pathlib
import re
import shlex
import sys


class Reads:
    def __init__(self, checkout):
        self.root = pathlib.Path(checkout).resolve()
        self.pending = {}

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
        args = shlex.split(cmd)
        if len(args) >= 3 and pathlib.Path(args[0]).name in ("bash", "sh", "zsh") and args[1] in ("-c", "-lc"):
            cmd = args[2]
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

    def tool(self, event):
        kind = event.get("type")
        if kind == "item.completed":
            item = event.get("item") or {}
            if item.get("type") == "command_execution" and item.get("exit_code", 0) == 0 and item.get("status") != "failed":
                return self.shell(item.get("command") or "")
            return None
        if event.get("event") == "step_update":
            step = event["step_update"]
            if step.get("step_type") != "tool" or step.get("state") != "DONE":
                return None
            event = {"name": step["tool_name"], "args": step.get("args")}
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
            path = self.inside(data.get("path") or data.get("SearchPath") or ".", True)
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


if __name__ == "__main__":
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
