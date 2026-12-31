# SPDX-License-Identifier: Apache-2.0
"""Bind outside tracer lines at store and check the saved observations on reuse."""

import hashlib
import json
import os
import re
import stat
import subprocess
import sys

_RUNTIME_PREFIXES = (b"/sys/", b"/run/", b"/var/run/")
_CARD_NAME_RE = re.compile(r"^([0-9a-f]{16})-([0-9a-f]{40}|[0-9a-f]{64})-([0-9a-f]{64})$")


def version(kind: bytes, path: bytes, info: os.stat_result) -> bytes:
    if kind == b"f" and path.startswith(_RUNTIME_PREFIXES):
        return str(info.st_mode).encode()
    sec, ns = divmod(info.st_ctime_ns, 1_000_000_000)
    return f"{info.st_mode}:{info.st_dev}:{info.st_ino}:{info.st_size}:{sec}:{ns}".encode()


def fingerprint(kind: bytes, path: bytes, observed: bytes) -> bytes:
    try:
        info = os.lstat(path)
    except (FileNotFoundError, NotADirectoryError):
        if kind in (b"m", b"M"):
            return b"-"
        raise
    if kind in (b"m", b"M"):
        raise ValueError("the missing path now exists")
    mode = info.st_mode
    if observed and observed != version(kind, path, info):
        raise ValueError("the input changed after the test read it")
    if kind in (b"d", b"D"):
        if not stat.S_ISDIR(mode):
            raise ValueError("expected a folder")
        names = os.listdir(path)
        if (kind == b"D" and b"__pycache__" in names
                and stat.S_ISDIR(os.lstat(os.path.join(path, b"__pycache__")).st_mode)):
            names.remove(b"__pycache__")
        return hashlib.sha256(b"".join(name + b"\0" for name in sorted(names))).hexdigest().encode()
    return file_digest(path, mode)


def file_digest(path: bytes, mode: int) -> bytes:
    digest = hashlib.sha256(str(mode).encode() + b"\0")
    if not path.startswith(_RUNTIME_PREFIXES):
        if stat.S_ISLNK(mode):
            digest.update(os.readlink(path))
        elif stat.S_ISREG(mode):
            with open(path, "rb") as stream:
                for block in iter(lambda: stream.read(131072), b""):
                    digest.update(block)
        else:
            raise ValueError("expected a regular file or link")
    return digest.hexdigest().encode()


def _digest_marks(data: bytes) -> tuple[list[bytes], list[bytes]]:
    rows = data.split(b"\n")[:-1]
    marks = [b"H " + hashlib.sha256(row).hexdigest().encode() + b"\n" for row in rows]
    return rows, marks


def _miss_reason(manifest: str, rows: list[bytes], marks: list[bytes]) -> str:
    with open(manifest, "rb") as source:
        old = {line for line in source if line.startswith(b"H ")}
    reason = "earlier manifest has no input fingerprints" if not old else "input removed or reordered"
    for row, mark in zip(rows, marks):
        if old and mark not in old:
            kind, _, rest = row.partition(b"\t")
            name = rest.partition(b"\t")[0] if kind in (b"env", b"tool", b"test", b"F", b"M", b"D") else b""
            reason = os.fsdecode(kind + b" " + name).rstrip()
            break
    return reason


def digest(manifest: str, test: str, store: bool):
    """Keep only fingerprints of the digest rows. Commands and environment values can be private."""
    data = sys.stdin.buffer.read()
    value = hashlib.sha256(data).hexdigest()
    if store or not manifest.endswith("-" + value):
        rows, marks = _digest_marks(data)
        if store:
            with open(manifest, "ab") as out:
                out.writelines(marks)
        else:
            print(f"tc: {test}: digest differs: {_miss_reason(manifest, rows, marks)}", file=sys.stderr)
    print(value)


def parse(manifest: str, store: bool, root: bytes, parser: str, reads: bool = False) -> tuple[set[bytes], dict[bytes, tuple[int, bytes]]]:
    lines: set[bytes] = set()
    outside: dict[bytes, tuple[int, bytes]] = {}
    code = {}
    launches = {}
    end = 0
    with open(manifest, "rb") as source:
        for number, row in enumerate(source, 1):
            line = row.removesuffix(b"\n")
            if not store and line.startswith(b"H ") and re.fullmatch(rb"H [0-9a-f]{64}", line):
                continue
            key, sep, expected = line.partition(b"\t")
            kind, space, path = key.partition(b" ")
            if store and re.fullmatch(rb"[BA] [1-9][0-9]*\n", row):
                if kind == b"B" and path not in launches:
                    launches[path] = number
                elif kind == b"A" and path in launches:
                    del launches[path]
                else:
                    raise ValueError(f"line {number}: unexpected sandbox trace event")
                continue
            if store and re.fullmatch(rb"N [1-9][0-9]*", line):
                end = max(end, int(path))
                continue
            loaded = store and kind in (b"L", b"S") or not store and kind == b"R"
            absolute = kind in (b"f", b"m", b"d")
            parts = path[1:] if absolute else path
            at_root = (kind, path) in ((b"D", b"."), (b"d", b"/"))
            generated = not store and key == b"g gitconfig"
            escaped = b"\\" in path
            bound = absolute or escaped or generated
            if (not space or b"\0" in path or (absolute and not path.startswith(b"/"))
                    or (escaped and not re.fullmatch(rb"(?:[^\\]|\\[\\n])+", path))
                    or (loaded and (escaped or not path.endswith((b".sh", b".py")) or not row.endswith(b"\n")))
                    or (not absolute and not generated and not loaded and kind not in (b"F", b"M", b"D"))
                    or (not at_root and any(p in (b"", b".", b"..") for p in parts.split(b"/")))
                    or bool(sep) != (absolute and kind != b"m" if store else bound or loaded)
                    or (kind == b"R" and not re.fullmatch(rb"(?:[a-zA-Z_]\w*,)*:[0-9a-f]{64}", expected))
                    or (sep and (not expected or b"\t" in expected))):
                raise ValueError(f"line {number}, {os.fsdecode(line)}: invalid read manifest line")
            # Cold imports probe the cache before creating it. Warm ones can read only bytecode.
            if kind in (b"D", b"M") and os.path.basename(path) == b"__pycache__":
                continue
            if kind in (b"F", b"M") and path.endswith(b".pyc"):
                match = re.fullmatch(rb"(.*/)?__pycache__/([^./]+)\.[\w-]+(?:\.opt-[a-zA-Z0-9]+)?\.pyc", path)
                if match:
                    if kind == b"M":
                        continue
                    path = (match[1] or b"") + match[2] + b".py"
                    key = b"F " + path
            if loaded:
                if kind == b"S":
                    lines.add(key)
                elif path in code and not store:
                    raise ValueError(f"line {number}: duplicate function record")
                else:
                    code[path] = (number, expected)
            elif bound:
                if key in outside and expected != outside[key][1]:
                    raise ValueError(f"line {number}, {os.fsdecode(path)}: conflicting observations")
                outside.setdefault(key, (number, expected))
            else:
                lines.add(key)

    if launches:
        raise ValueError(f"line {next(iter(launches.values()))}: sandbox did not confirm tracing")
    for key in list(lines):
        if key.startswith(b"S "):
            lines.remove(key)
            if key[2:] not in code:
                lines.add(b"F " + key[2:])
    if reads:
        lines.update(b"F " + path for path in code)
    elif code:
        if __package__:
            from .testfunctions import bind
        else:
            parent = os.path.dirname(os.path.dirname(__file__))
            if parent not in sys.path:
                sys.path.insert(0, parent)
            from pylib.testfunctions import bind
        bind(lines, code, root, parser, manifest if store else None, end)
    if not lines and not outside:
        raise ValueError("the manifest holds no line: the tracer did not run")
    return lines, outside


def resolve(key: bytes, root: bytes, config: bytes) -> tuple[bytes, bytes]:
    if key == b"g gitconfig":
        if not config:
            raise ValueError("the run no longer uses a generated Git config")
        return key, config
    path = re.sub(rb"\\([\\n])", lambda m: b"\n" if m[1] == b"n" else b"\\", key[2:])
    # The shell hashes ordinary checkout paths one per line. Bind escaped ones here.
    if key[:1].isupper():
        if not root:
            raise ValueError("missing worktree")
        path = os.path.join(root, path)
    if key.startswith(b"f ") and path == config:
        return b"g gitconfig", path
    return key, path


def checked(manifest: str, store: bool, batch: str, root: bytes, config: bytes, parser: str,
            outside_cache: dict[bytes, bytes] | None = None) -> list[bytes]:
    lines, outside = parse(manifest, store, root, parser)
    seen: dict[bytes, bytes] = outside_cache if outside_cache is not None else {}
    if batch and outside and outside_cache is None:
        with open(batch, "rb") as saved:
            for row in saved:
                key, value = row.rstrip(b"\n").split(b"\t")
                seen[key] = value
    for key, (number, expected) in outside.items():
        try:
            key, path = resolve(key, root, config)
            kind = key[:1]
            if key not in seen:
                seen[key] = fingerprint(kind, path, expected if store else b"")
                if batch and outside_cache is None:
                    with open(batch, "ab") as saved:
                        saved.write(key + b"\t" + seen[key] + b"\n")
            if store and expected and expected != version(kind, path, os.lstat(path)):
                raise ValueError("the input changed while computing the digest")
            if not store and expected != seen[key]:
                raise ValueError("the input changed since the pass was kept")
        except (OSError, ValueError) as error:
            raise ValueError(f"line {number}, {os.fsdecode(key[2:])}: {error}") from error
        lines.add(key + b"\t" + seen[key])
    return sorted(lines)


def _git_blob_bytes(data: bytes) -> bytes:
    return hashlib.sha1(b"blob " + str(len(data)).encode("ascii") + b"\0" + data).hexdigest().encode("ascii")


def _git_blob_file(path: bytes, size: int) -> bytes:
    h = hashlib.sha1()
    h.update(b"blob " + str(size).encode("ascii") + b"\0")
    total = 0
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(131072), b""):
            total += len(chunk)
            h.update(chunk)
    if total != size:
        raise ValueError(f"file size changed while hashing: {os.fsdecode(path)}")
    return h.hexdigest().encode("ascii")


def _complete(manifest: str) -> None:
    failed = manifest + ".failed"
    status_file = manifest + ".status"
    if os.path.exists(failed):
        msg = ""
        if os.path.isfile(failed):
            try:
                with open(failed, "r", encoding="utf-8", errors="surrogateescape") as fh:
                    msg = fh.readline().strip()
            except OSError:
                msg = ""
        raise ValueError(f"tc: the tracer could not write the complete manifest {manifest}: {msg or 'invalid trace status'}")
    if os.path.exists(status_file):
        try:
            with open(status_file, "r", encoding="utf-8", errors="surrogateescape") as fh:
                status = fh.read().rstrip("\n")
        except OSError as exc:
            raise ValueError(f"tc: the manifest {status_file} cannot be read: {exc}") from exc
        if not re.fullmatch(r"[ \t]*0", status):
            msg = status.splitlines()[0].strip() if status.strip() else "invalid trace status"
            raise ValueError(f"tc: the tracer could not write the complete manifest {manifest}: {msg}")
    if not os.path.isfile(manifest) or not os.access(manifest, os.R_OK):
        raise ValueError(f"tc: the manifest {manifest} cannot be read")


class _BatchHasher:
    """In-memory caches for one batch-check pass across all tests and candidates."""

    def __init__(self, root: bytes):
        self.root = root
        self.file_cache: dict[bytes, bytes] = {}
        self.dir_cache: dict[bytes, bytes] = {}
        self.outside_cache: dict[bytes, bytes] = {}
        self._tracked_dirs: dict[bytes, bytes] | None = None

    def _tracked_dir_val(self, p: bytes) -> bytes:
        if self._tracked_dirs is None:
            res = subprocess.run(
                ["git", "-C", os.fsdecode(self.root), "-c", "core.quotePath=false", "ls-files"],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True)
            dirs: dict[bytes, list[bytes]] = {}
            seen: dict[bytes, set[bytes]] = {}
            for line in res.stdout.splitlines():
                parts = line.split(b"/")
                q = b"./"
                for j, part in enumerate(parts):
                    e = part + (b"/" if j < len(parts) - 1 else b"")
                    s = seen.setdefault(q, set())
                    if e not in s:
                        s.add(e)
                        dirs.setdefault(q, []).append(e)
                    q = (b"" if j == 0 else q) + part + b"/"
            self._tracked_dirs = {k: _git_blob_bytes(b"".join(e + b"\n" for e in v)) for k, v in dirs.items()}
        return self._tracked_dirs.get(p, b"-")

    def file_hash(self, p: bytes) -> bytes:
        cached = self.file_cache.get(p)
        if cached is not None:
            return cached
        if p.endswith(b"/"):
            val = self._tracked_dir_val(p)
        else:
            full = os.path.join(self.root, p)
            try:
                linfo = os.lstat(full)
            except (FileNotFoundError, NotADirectoryError):
                val = b"-"
            else:
                mode = linfo.st_mode
                if stat.S_ISLNK(mode):
                    # Bash command substitution in cachesums() strips trailing newlines from readlink.
                    val = b"link " + os.readlink(full).rstrip(b"\n")
                elif stat.S_ISREG(mode):
                    exec_mode = b"100755" if os.access(full, os.X_OK) else b"100644"
                    val = exec_mode + b" " + _git_blob_file(full, linfo.st_size)
                elif stat.S_ISDIR(mode):
                    val = b"folder"
                else:
                    val = b"-"
        entry = _git_blob_bytes(p + b"\t" + val + b"\n")
        self.file_cache[p] = entry
        return entry

    def dir_hash(self, p: bytes) -> bytes:
        cached = self.dir_cache.get(p)
        if cached is not None:
            return cached
        full = os.path.join(self.root, p)
        try:
            linfo = os.lstat(full)
        except (FileNotFoundError, NotADirectoryError):
            listing = b"missing\n"
        else:
            if stat.S_ISDIR(linfo.st_mode):
                entries: list[bytes] = []
                for name in os.listdir(full):
                    einfo = os.lstat(os.path.join(full, name))
                    if stat.S_ISDIR(einfo.st_mode):
                        if name != b"__pycache__":
                            entries.append(name + b"/")
                    else:
                        entries.append(name)
                entries.sort()
                # Empty list produces b"\n", matching bash `LC_ALL=C sort <<<""`.
                listing = b"\n".join(entries) + b"\n"
            else:
                listing = b"not a folder\n"
        val = _git_blob_bytes(listing)
        self.dir_cache[p] = val
        return val


def batch_check(cache_dir: str, worktree: str, mode: str, limit: int, parser: str, gitconfig: str,
                schema: str, cmd: str, tests: list[str]) -> None:
    if not tests or limit == 0 or not os.path.isdir(cache_dir):
        return
    schema_b = os.fsencode(schema)
    keys = {t: hashlib.sha256(schema_b + b"\t" + os.fsencode(t)).hexdigest()[:16] for t in tests}
    wanted = set(keys.values())
    buckets: dict[str, list[tuple[int, str, str]]] = {}
    with os.scandir(cache_dir) as entries:
        for entry in entries:
            name = entry.name
            if len(name) <= 17 or name[16] != "-" or name[:16] not in wanted:
                continue
            try:
                st = entry.stat(follow_symlinks=False)
            except OSError:
                continue
            buckets.setdefault(name[:16], []).append((st.st_mtime_ns, name, entry.path))
    for items in buckets.values():
        items.sort(key=lambda item: (-item[0], item[1]))
    root_b = os.fsencode(worktree)
    config_b = os.fsencode(gitconfig) if gitconfig else b""
    header_b = os.fsencode(cmd) + b"\n"
    hasher = _BatchHasher(root_b)
    for test in tests:
        key = keys[test]
        candidates = buckets.get(key)
        if not candidates:
            continue
        test_b = os.fsencode(test)
        for _, name, path in candidates[:limit]:
            source = "-"
            if mode == "card":
                match = _CARD_NAME_RE.fullmatch(name)
                if not match:
                    continue
                source = match.group(2)
            if not os.path.isfile(path):
                continue
            try:
                _complete(path)
                lines = checked(path, False, "", root_b, config_b, parser, outside_cache=hasher.outside_cache)
                parts = [header_b, b"test\t" + test_b + b"\t" + hasher.file_hash(test_b) + b"\n"]
                for line in lines:
                    kind = line[:1]
                    rest = line[2:]
                    if b"\t" in line:
                        # Match tc_digest() awk: tab-bearing lines keep a trailing tab.
                        parts.append(kind + b"\t" + rest + b"\t\n")
                    elif kind == b"D":
                        parts.append(b"D\t" + rest + b"\t" + hasher.dir_hash(rest) + b"\n")
                    else:
                        parts.append(kind + b"\t" + rest + b"\t" + hasher.file_hash(rest) + b"\n")
                data = b"".join(parts)
            except (OSError, ValueError, subprocess.CalledProcessError) as exc:
                msg = str(exc)
                print(msg if msg.startswith("tc: ") else f"{path}, {msg}", file=sys.stderr)
                continue
            value = hashlib.sha256(data).hexdigest()
            if not name.endswith("-" + value):
                try:
                    rows, marks = _digest_marks(data)
                    reason = _miss_reason(path, rows, marks)
                except OSError as exc:
                    reason = str(exc)
                print(f"tc: {test}: digest differs: {reason}", file=sys.stderr)
                continue
            try:
                os.utime(path, None)
            except OSError:
                pass
            sys.stdout.write(f"{test}\t{source}\t{name}\n")
            break


def main(cache_dir: str, args: list[str], data: bytes, mine=None) -> int:
    if len(args) != 6 or args[0] != "batch-check":
        print("usage: testdeps.py batch-check <cache_dir> <worktree> <plain|card> <limit> <parser> <gitconfig>", file=sys.stderr)
        return 2
    _, worktree, mode, limit_str, parser, gitconfig = args
    if mode not in ("plain", "card"):
        print(f"testdeps.py: invalid mode {mode!r} (expected plain or card)", file=sys.stderr)
        return 2
    try:
        limit = int(limit_str)
    except ValueError:
        print(f"testdeps.py: invalid candidates limit {limit_str!r}", file=sys.stderr)
        return 2
    if limit < 0:
        print(f"testdeps.py: invalid candidates limit {limit_str!r}", file=sys.stderr)
        return 2
    if mine is not None:
        mine(worktree)
        if parser:
            mine(parser)
        if gitconfig:
            mine(gitconfig)
    try:
        payload = json.loads(data.decode("utf-8", "surrogateescape"))
    except (ValueError, UnicodeError) as exc:
        print(f"testdeps.py: invalid JSON input: {exc}", file=sys.stderr)
        return 2
    if (not isinstance(payload, dict)
            or not isinstance(payload.get("schema"), str)
            or not isinstance(payload.get("cmd"), str)
            or not isinstance(payload.get("tests"), list)
            or not all(isinstance(t, str) for t in payload["tests"])):
        print("testdeps.py: invalid JSON input: expected {schema:str, cmd:str, tests:[str]}", file=sys.stderr)
        return 2
    batch_check(cache_dir, worktree, mode, limit, parser, gitconfig, payload["schema"], payload["cmd"], payload["tests"])
    return 0


def reads(folder: str):
    """Export the latest manifest per test in the coverage command's input format."""
    names = dict(line.rstrip(b"\n").split(b"\t", 1) for line in sys.stdin.buffer)
    latest = {}
    with os.scandir(folder) as entries:
        for entry in entries:
            match = re.fullmatch(r"([0-9a-f]{16})-(?:([0-9a-f]{40}|[0-9a-f]{64})-)?([0-9a-f]{64})", entry.name)
            if not match or match[1].encode() not in names or not entry.is_file(follow_symlinks=False):
                continue
            test = names[match[1].encode()]
            item = (entry.stat().st_mtime_ns, entry.path, match[3], match[2] or "-")
            if test not in latest or item > latest[test]:
                latest[test] = item
    for test, (_, path, digest, commit) in sorted(latest.items()):
        try:
            lines, _ = parse(path, False, b"", "", reads=True)
        except ValueError as error:
            raise ValueError(f"{path}: {error}") from error
        inputs = {p[2:] + (b"/" if p.startswith(b"D ") else b"") for p in lines}
        sys.stdout.buffer.write(b"\t".join([digest.encode(), commit.encode(), test, *sorted(inputs | {test})]) + b"\n")


if __name__ == "__main__":
    try:
        if sys.argv[1] == "digest" and len(sys.argv) == 5:
            digest(sys.argv[2], sys.argv[3], sys.argv[4] == "store")
            sys.exit(0)
        if sys.argv[1] == "reads" and len(sys.argv) == 3:
            reads(sys.argv[2])
            sys.exit(0)
        if sys.argv[1] == "batch-check" and len(sys.argv) == 8:
            sys.exit(main(sys.argv[2], [sys.argv[1], *sys.argv[3:]], sys.stdin.buffer.read()))
        result = checked(sys.argv[1], sys.argv[2] == "store", sys.argv[3], os.fsencode(sys.argv[4]), os.fsencode(sys.argv[5]), sys.argv[6])
    except (OSError, ValueError) as exc:
        sys.exit(f"{sys.argv[1]}, {exc}")
    sys.stdout.buffer.write(b"\n".join(result) + b"\n")
