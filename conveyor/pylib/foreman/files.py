# SPDX-License-Identifier: Apache-2.0
"""Terminal evidence and notes, dispatched under claim.lock."""
import json
import os
import re
import secrets
import stat
import subprocess
import time
from contextlib import contextmanager
from pathlib import Path

from ..tables import flushed
from . import client, common, picker, step

NOTES = {"state.md", "rules.md", "owner-way.md"}
IMAGES = {".png": b"\x89PNG\r\n\x1a\n", ".jpg": b"\xff\xd8\xff", ".jpeg": b"\xff\xd8\xff", ".gif": b"GIF8"}
LIMIT = 32768
PRIVATE = re.compile(r"(?i)(?:password|credential|api[_-]?key|token|secret)['\"]?\s*[:=]|private[_ -]?key|"
                     r"\b(?:bearer\s+\S+|gh[pousr]_|github_pat_|sk-[\w-]{12,})|://[^/ ]+@")


@contextmanager
def _directory(path):
    if not os.path.isabs(path) or ".." in Path(path).parts:
        raise ValueError
    fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
    try:
        for part in Path(path).parts[1:]:
            child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = child
        yield fd
    finally:
        os.close(fd)


def _open(fd, name):
    f = os.fdopen(os.open(name, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW, dir_fd=fd), "rb")
    info = os.fstat(f.fileno())
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        f.close()
        raise ValueError
    return f


def _wait(path):
    return path in {f"await-{repo}.txt" for repo, _ in common.mine(quiet=True) or []}


def _source(root, path, owner):
    if root == "procedures":
        return common.FHERE, "procedures.md"
    if root == "D":
        if path in NOTES | {"rulings.jsonl", "start-rest.md"} or _wait(path):
            return common.FD, path
        raise ValueError
    if root == "manual":
        if path in {"README.md", "conveyor/README.md", "conveyor/foreman/owner-rules.md"} or (
                path.startswith("docs/") and path.endswith(".md")):
            return os.path.dirname(common.CODE), path
        raise ValueError
    return _project(root, path, owner)


def _project(root, path, owner):
    checkout = dict(common.mine(quiet=True) or []).get(root)
    words = re.findall(r"""(?<!\S)(?:"[^"]*"|'[^']*'|\S+)(?!\S)""", owner)
    if not checkout or not any(word in (path, f'"{path}"', f"'{path}'") for word in words):
        raise ValueError
    path = path.removeprefix(checkout + "/")
    ext = Path(path).suffix.lower()
    selected = (ext in IMAGES or ext in {".html", ".htm"} or
                ext in {".md", ".txt", ".log", ".csv", ".json"} and re.search(r"\b(plan|report)\b", owner, re.IGNORECASE))
    if os.path.isabs(path) or ext in {".pem", ".p12", ".pfx", ".key", ".env", ".kdbx"}:
        raise ValueError
    if (not selected or ".claude" in path.lower().split("/")) and subprocess.run(
            ["git", "-C", checkout, "--literal-pathspecs", "ls-files", "--error-unmatch", "--", path],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False).returncode:
        raise ValueError
    return checkout, path


def read(history, value):
    from .history import SECRET
    from .main import procedure_section

    if not isinstance(value, dict) or value.keys() != {"root", "path", "offset", "length"}:
        return "Use root, path, offset and length for one read."
    root, path, offset, length = (value[k] for k in ("root", "path", "offset", "length"))
    if (not all(isinstance(x, str) and x and not SECRET.search(x) for x in (root, path))
            or type(offset) is not int or offset < 0 or type(length) is not int or not 1 <= length <= LIMIT
            or any(not p or p in (".", "..") or root != "manual" and (
                   p.lower().startswith(".env") or p.lower() in {
                       ".git", ".ssh", ".aws", ".config", ".netrc", ".npmrc", ".gnupg", ".conveyor", ".foreman",
                       ".codex", ".opencode", ".antigravity", ".claude.json", "control", "host.json",
                       "control.json", "auth.json", "settings.json", "id_rsa", "id_ed25519"})
                   for p in path.lstrip("/").split("/"))):
        return "Check the evidence path and byte range."
    try:
        owner = history.active[0]
        folder, relative = _source(root, path, owner["data"].get("text", "") if owner["kind"] == "owner" else "")
        directory, name = os.path.split(relative)
        with _directory(os.path.join(folder, directory)) as fd, _open(fd, name) as f:
            size = os.fstat(f.fileno()).st_size
            history._put("read", {"root": root, "path": path, "size": size, "utc": int(time.time())})
            if root == "procedures":
                body = procedure_section(f.read(), path)[offset:offset + length]
            else:
                body = os.pread(f.fileno(), length, offset)
        suffix = Path(name).suffix.lower()
        if suffix in IMAGES:
            if offset or len(body) != size or not body.startswith(IMAGES[suffix]):
                return "Cannot attach this image in one range. It was not inspected."
            return suffix, body
        text = body.decode("utf-8", "replace")
        if "\0" not in text and not PRIVATE.search(text):
            return json.dumps({"evidence": text}, ensure_ascii=False)
    except (OSError, ValueError, OverflowError):
        pass
    return "Cannot read this evidence. Check the project and the path the owner named."


def valid_edit(value):
    return (isinstance(value, dict) and value.keys() == {"path", "old", "new"}
            and all(isinstance(x, str) and "\0" not in x for x in value.values())
            and value["path"] and "/" not in value["path"])


def _ruling(rows, line):
    text, _, rid = line.rpartition("ruling:")
    rid = rid.strip()
    if not re.fullmatch(r"[A-Za-z0-9._-]+", rid) or "ruling:" in text:
        raise ValueError
    row, = [r for r in rows if isinstance(r, dict) and r.get("id") == rid]
    if row.get("void") or row.get("source") not in ("ask", "prompt"):
        raise ValueError
    answer = row.get("answer")
    if not isinstance(answer, str) or not answer.strip():
        raise ValueError
    return rid, text.strip(), answer, row.get("question") if row["source"] == "ask" else None


def _citations(fd, path, before, changed, current):
    if path == "state.md" and "ruling:" not in changed:
        return
    with _open(fd, "rulings.jsonl") as f:
        rows = [json.loads(line) for line in f]
    prior = [] if path == "state.md" else [line for line in before.splitlines() if line.strip()]
    after = [line for line in changed.splitlines() if line.strip()]
    if path != "state.md" and not after:
        raise ValueError
    replacements = []
    used = set(re.findall(r"ruling:\s*([\w.-]+)", current))
    for line in after:
        if path == "state.md" and "ruling:" not in line:
            continue
        rid, text, answer, question = _ruling(rows, line)
        if path != "state.md":
            if text not in (answer, "- " + answer):
                raise ValueError
            if line in prior:
                prior.remove(line)
            elif rid in used:
                raise ValueError
            else:
                replacements.append(question)
            used.add(rid)
    for line in prior:
        replacements.remove(f"What should replace this line in {path}? {line}")


def _replace(fd, path, body):
    tmp = ".edit-" + secrets.token_hex(12)
    out = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=fd)
    try:
        with os.fdopen(out, "wb") as f:
            f.write(body.encode())
            f.flush()
            flushed(out)
        os.replace(tmp, path, src_dir_fd=fd, dst_dir_fd=fd)
        flushed(fd)
    finally:
        try:
            os.unlink(tmp, dir_fd=fd)
        except FileNotFoundError:
            pass


def edit(value):
    path, old, new = (value[k] for k in ("path", "old", "new"))
    try:
        client._outside_checkout(common.FD)
        wait = path not in NOTES
        if wait and (not _wait(path) or old or not re.fullmatch(r"-?[1-9][0-9]*\n?", new)):
            return "Use a Foreman note or append one issue number to its project's wait file."
        with _directory(common.FD) as fd:
            for hook in ("dependency-addition-guard", "ruling-cite-gate"):
                picker._call(f"hooks/{hook}.sh", hook_event_name="PreToolUse", tool_name="Edit",
                             tool_input={"file_path": os.path.join(common.FD, path), "old_string": old, "new_string": new})
            try:
                with _open(fd, path) as f:
                    current = f.read().decode()
            except FileNotFoundError:
                current = ""
            if wait:
                body = current + ("\n" if current and not current.endswith("\n") else "") + new.rstrip() + "\n"
            else:
                pos = current.find(old)
                if pos < 0 or current.find(old, pos + 1) >= 0:
                    return "Read the note again. The old text must match exactly once."
                body = current.replace(old, new, 1)
                start = body.rfind("\n", 0, pos) + 1
                tail = current[pos + len(old):].partition("\n")[0]
                prefix = current[start:pos]
                _citations(fd, path, prefix + old + tail, prefix + new + tail, current)
            _replace(fd, path, body)
    except (OSError, ValueError, step.Pause):
        return "Cannot edit this note. Check the file and cite a matching owner ruling."
    return "Foreman file updated."
