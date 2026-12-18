# SPDX-License-Identifier: Apache-2.0
"""Copies or reads files of a checkout without following a link (testowners(), lib/testfiles.sh;
cardstatic(), lib/prompts.sh).

  nofollow.py <checkout> <folder>
  nofollow.py --rules <checkout> <max_bytes>

Copy mode: stdin holds NUL-separated paths relative to the checkout; each path part is opened from the folder
above it with O_NOFOLLOW and O_NONBLOCK, skipping links, missing files, non-regular files and paths with an
empty, . or .. part. stdout lists the copied paths, NUL-separated, in order.

Rules mode (--rules): stdin holds a JSON array of relative paths (pack ruleFiles). Validates each path,
deduplicates in order, reads each file descriptor-relatively with O_NOFOLLOW | O_NONBLOCK within <max_bytes>
total bytes, and writes the joined UTF-8 text to stdout. Fails loud on stderr naming path and reason.
"""
import errno
import json
import os
import secrets
import stat
import sys
from contextlib import contextmanager
from pathlib import Path

NO = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
# Secret file extensions and path components shared with foreman/files.py (which also blocks .conveyor/).
SECRET_EXTS = frozenset({".pem", ".p12", ".pfx", ".key", ".env", ".kdbx", ".p8", ".jks", ".keystore"})
SECRET_PARTS = frozenset({
    ".git", ".ssh", ".aws", ".config", ".gnupg", ".kube", ".docker", ".netrc", ".npmrc", ".pypirc", ".pgpass",
    ".htpasswd", ".foreman", ".codex", ".opencode", ".antigravity", ".claude.json",
    "control", "control.json", "host.json", "auth.json", "settings.json",
    "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa",
    "credentials", "credentials.json", "secrets.json", "secrets.yaml", "secrets.yml",
})


def read(top, path):
    """The text of path below the folder open as top, or None when a part is a link, is missing or is not a regular file."""
    parts, fds = path.split(b"/"), []
    if any(p in (b"", b".", b"..") for p in parts):
        return None
    try:
        for p in parts[:-1]:
            fds.append(os.open(p, NO | os.O_DIRECTORY, dir_fd=fds[-1] if fds else top))
        fds.append(os.open(parts[-1], NO, dir_fd=fds[-1] if fds else top))
        if not stat.S_ISREG(os.fstat(fds[-1]).st_mode):
            return None
        with os.fdopen(os.dup(fds[-1]), "rb") as f:
            return f.read()
    except OSError:
        return None
    finally:
        for fd in fds:
            os.close(fd)


def validate_rule_path(path):
    """Return an error string naming path and reason when invalid for ruleFiles, or None when valid."""
    if not isinstance(path, str) or not path:
        return f"ruleFiles path {path!r}: empty or non-string path"
    if any(ord(c) < 0x20 or 0x7F <= ord(c) <= 0x9F for c in path):
        return f"ruleFiles path {path!r}: contains control characters"
    if path.startswith("/"):
        return f"ruleFiles path {path!r}: absolute path (leading /)"
    if "\\" in path or (len(path) >= 2 and path[1] == ":" and path[0].isalpha()):
        return f"ruleFiles path {path!r}: invalid path separator or drive prefix"
    parts = path.split("/")
    if any(p == "" for p in parts):
        return f"ruleFiles path {path!r}: empty path component"
    if any(p in (".", "..") for p in parts):
        return f"ruleFiles path {path!r}: path traversal (.. or .)"
    for p in parts:
        low = p.lower()
        if low.startswith(".env") or low in SECRET_PARTS:
            return f"ruleFiles path {path!r}: local secret path"
    if os.path.splitext(parts[-1])[1].lower() in SECRET_EXTS:
        return f"ruleFiles path {path!r}: local secret path"
    return None


def _open_err(err, parent, name, path, is_dir, label="ruleFiles path"):
    if err.errno == errno.ENOENT:
        reason = "missing"
    elif err.errno == errno.ELOOP:
        reason = "symlink"
    elif err.errno == errno.EISDIR:
        reason = "not a regular file (directory)"
    elif err.errno == errno.ENXIO:
        reason = "FIFO (not a regular file)"
    elif err.errno == errno.ENOTDIR:
        try:
            is_link = stat.S_ISLNK(os.lstat(name, dir_fd=parent).st_mode)
        except OSError:
            is_link = False
        reason = "symlink" if is_link else ("not a directory" if is_dir else "not a regular file")
    else:
        reason = err.strerror or str(err)
    return ValueError(f"{label} {path!r}: {reason}")


def _check_regular(fd, path, limit, cap, label="ruleFiles path"):
    st = os.fstat(fd)
    if stat.S_ISFIFO(st.st_mode):
        raise ValueError(f"{label} {path!r}: FIFO (not a regular file)")
    if stat.S_ISLNK(st.st_mode):
        raise ValueError(f"{label} {path!r}: symlink")
    if stat.S_ISDIR(st.st_mode):
        raise ValueError(f"{label} {path!r}: not a regular file (directory)")
    if not stat.S_ISREG(st.st_mode):
        raise ValueError(f"{label} {path!r}: not a regular file")
    if limit is not None and st.st_size > limit:
        raise ValueError(f"{label} {path!r}: exceeds {cap}-byte total cap")


@contextmanager
def directory(path, rel=""):
    """Open absolute directory path (allowing symlinked ancestors such as macOS /var), then walk rel with O_NOFOLLOW."""
    if not os.path.isabs(path) or ".." in Path(path).parts:
        raise ValueError(f"directory {path!r}: unsafe path")
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        if rel:
            if rel.startswith("/"):
                raise ValueError(f"directory {rel!r}: unsafe path")
            parts = rel.split("/")
            if any(p in ("", ".", "..") for p in parts):
                raise ValueError(f"directory {rel!r}: unsafe path")
            for part in parts:
                try:
                    child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                except OSError as err:
                    if err.errno == errno.ENOENT:
                        raise
                    raise _open_err(err, fd, part, rel, True, label="directory") from None
                os.close(fd)
                fd = child
        yield fd
    finally:
        os.close(fd)


def open_regular(dir_fd, name, *, flags=NO, mode=0o600, max_bytes=None, single_link=True, label="path"):
    """Open name under dir_fd without following links or blocking; verify regular file (and single link)."""
    if not name or "/" in name or name in (".", ".."):
        raise ValueError(f"{label} {name!r}: invalid file name")
    try:
        fd = os.open(name, flags, mode, dir_fd=dir_fd)
    except OSError as err:
        if err.errno == errno.ENOENT:
            raise
        raise _open_err(err, dir_fd, name, name, False, label=label) from None
    try:
        _check_regular(fd, name, max_bytes, max_bytes, label=label)
        if single_link and os.fstat(fd).st_nlink != 1:
            raise ValueError(f"{label} {name!r}: hard link (not a single-link regular file)")
        return fd
    except BaseException:
        os.close(fd)
        raise


def read_regular_file(dir_fd, name, max_bytes, *, label="path"):
    """Read name under dir_fd as a single-link regular file bounded to max_bytes bytes."""
    fd = open_regular(dir_fd, name, max_bytes=max_bytes, label=label)
    with os.fdopen(fd, "rb") as f:
        data = f.read(max_bytes + 1)
    if len(data) > max_bytes:
        raise ValueError(f"{label} {name!r}: exceeds {max_bytes}-byte cap")
    return data


def replace_atomic(dir_fd, name, data, *, sync, prefix=".tmp-", mode=0o600, check_existing=False, label="path"):
    """Write data to an exclusive temp file under dir_fd, sync it with sync(fd), atomically replace name, and sync dir_fd."""
    if not name or "/" in name or name in (".", ".."):
        raise ValueError(f"{label} {name!r}: invalid file name")
    if check_existing:
        try:
            st = os.lstat(name, dir_fd=dir_fd)
        except FileNotFoundError:
            pass
        else:
            if stat.S_ISFIFO(st.st_mode):
                raise ValueError(f"{label} {name!r}: FIFO (not a regular file)")
            if stat.S_ISLNK(st.st_mode):
                raise ValueError(f"{label} {name!r}: symlink")
            if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
                raise ValueError(f"{label} {name!r}: not a single-link regular file")
    tmp = prefix + secrets.token_hex(12)
    out = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, mode, dir_fd=dir_fd)
    replaced = False
    try:
        with os.fdopen(out, "wb") as f:
            f.write(data)
            f.flush()
            sync(out)
        os.replace(tmp, name, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
        replaced = True
        sync(dir_fd)
    finally:
        if not replaced:
            try:
                os.unlink(tmp, dir_fd=dir_fd)
            except FileNotFoundError:
                pass


def _read_bounded(top, path, limit, cap):
    parts, fds = os.fsencode(path).split(b"/"), []
    try:
        for p in parts[:-1]:
            parent = fds[-1] if fds else top
            try:
                fds.append(os.open(p, NO | os.O_DIRECTORY, dir_fd=parent))
            except OSError as err:
                raise _open_err(err, parent, p, path, True) from None
        parent = fds[-1] if fds else top
        try:
            fds.append(os.open(parts[-1], NO, dir_fd=parent))
        except OSError as err:
            raise _open_err(err, parent, parts[-1], path, False) from None
        _check_regular(fds[-1], path, limit, cap)
        with os.fdopen(os.dup(fds[-1]), "rb") as f:
            data = f.read(limit + 1)
        if len(data) > limit:
            raise ValueError(f"ruleFiles path {path!r}: exceeds {cap}-byte total cap")
        if b"\x00" in data:
            raise ValueError(f"ruleFiles path {path!r}: contains NUL byte")
        return data
    finally:
        for fd in fds:
            os.close(fd)


def _parse_rule_paths(raw_json):
    try:
        items = json.loads(raw_json)
    except json.JSONDecodeError as err:
        raise ValueError(f"ruleFiles: invalid JSON list: {err}") from None
    if not isinstance(items, list):
        raise TypeError("ruleFiles: expected a JSON array of paths")
    if len(items) > 10:
        raise ValueError("ruleFiles: more than 10 entries")
    unique, seen = [], set()
    for p in items:
        bad = validate_rule_path(p)
        if bad is not None:
            raise ValueError(bad)
        if p not in seen:
            seen.add(p)
            unique.append(p)
    return unique


def read_rules(checkout, raw_json, max_bytes):
    """Validate, deduplicate and read pack ruleFiles under checkout within max_bytes total."""
    unique = _parse_rule_paths(raw_json)
    if not unique:
        return ""
    top = os.open(checkout, os.O_RDONLY | os.O_DIRECTORY)
    try:
        total, chunks = 0, []
        for p in unique:
            data = _read_bounded(top, p, max_bytes - total, max_bytes)
            try:
                text = data.decode("utf-8")
            except UnicodeDecodeError:
                raise ValueError(f"ruleFiles path {p!r}: not valid UTF-8") from None
            total += len(data)
            part = text.rstrip("\n")
            if part:
                chunks.append(part)
        return "\n\n".join(chunks)
    finally:
        os.close(top)


def main():
    if len(sys.argv) == 4 and sys.argv[1] == "--rules":
        try:
            max_bytes = int(sys.argv[3])
            if max_bytes < 0:
                raise ValueError("ruleFiles: max_bytes must be non-negative")
            sys.stdout.write(read_rules(sys.argv[2], sys.stdin.read(), max_bytes))
        except (OSError, TypeError, ValueError) as err:
            sys.stderr.write(f"{err}\n")
            sys.exit(1)
        return
    if len(sys.argv) != 3:
        sys.stderr.write("usage: nofollow.py <checkout> <folder> | --rules <checkout> <max_bytes>\n")
        sys.exit(2)
    top, out = os.open(sys.argv[1], os.O_RDONLY | os.O_DIRECTORY), os.fsencode(sys.argv[2])
    try:
        for path in sys.stdin.buffer.read().split(b"\0"):
            text = read(top, path)
            if text is None:
                continue
            to = os.path.join(out, path)
            os.makedirs(os.path.dirname(to), exist_ok=True)
            with open(to, "wb") as f:
                f.write(text)
            sys.stdout.buffer.write(path + b"\0")
    finally:
        os.close(top)


if __name__ == "__main__":  # the engine runs it as __main__ (PYMOD, lib/records.sh); tools/uncovered.py imports read()
    main()
