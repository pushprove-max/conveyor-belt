# SPDX-License-Identifier: Apache-2.0
"""Bind code loads to the bodies reached by a traced test."""

import ast
import hashlib
import itertools
import os
import re
import stat
import subprocess
import sys


def calls(manifest, end):
    loaded, ran, printed = {}, {}, set()
    try:
        with open(manifest + ".calls", "rb") as stream:
            data = stream.read()
    except FileNotFoundError:
        data = b""
    if not end or len(data) != end or not data.endswith(b"\n"):
        print(f"{manifest}: incomplete function record, counting whole files", file=sys.stderr)
        return loaded, ran, printed
    for number, row in enumerate(data.split(b"\n")[:-1], 1):
        kind, _, value = row.partition(b" ")
        path, *names = value.split(b"\t")
        if kind == b"B" and path.endswith(b".sh"):
            loaded.setdefault(path, set(names)).intersection_update(names)
        elif kind == b"P" and path.endswith(b".py") and not names:
            loaded[path] = None
        elif kind == b"C" and path.endswith((b".sh", b".py")) and len(names) == 1 and names[0]:
            ran.setdefault(path, set()).add(names[0])
        elif kind == b"I" and path.endswith(b".sh") and len(names) == 1 and names[0]:
            printed.add(path)
        else:
            raise ValueError(f"{manifest}.calls line {number}: invalid function mark")
    return loaded, ran, printed


def shell(files, parser):
    """One Bash process parses the batch. Never execute a project's top-level code."""
    if not files or not parser:
        return {}
    result = subprocess.run(
        ["bash", "-O", "extglob", "-c", 'enable -f "$1" tcparse && tcparse', "bash", parser],
        input=b"".join(data + b"\n\0" for data in files.values()), stdout=subprocess.PIPE,
        env={"PATH": os.environ["PATH"], "LC_ALL": "C"}, check=False)
    records = result.stdout.split(b".\n")
    if result.returncode or len(records) != len(files) + 1 or records[-1]:
        print("tc: Bash could not split the sources, counting whole files", file=sys.stderr)
        return {}
    parts = {}
    for (path, data), record in zip(files.items(), records):
        lines = data.split(b"\n")
        offsets = [0]
        for line in lines:
            offsets.append(offsets[-1] + len(line) + 1)
        spans = {}
        for row in record.splitlines():
            # A command after a definition could have called it before source returned.
            if row == b"-":
                spans.clear()
                continue
            match = re.fullmatch(rb"(\d+) (\d+) ([A-Za-z_]\w*)", row)
            if not match:
                break
            first, last, name = match.groups()
            i, j = int(first) - 1, int(last) - 1
            if name in spans or not 0 <= i <= j < len(lines):
                break
            start = re.match(rb"\s*(?:function\s+)?" + name + rb"\s*\(\)\s*[{(]", lines[i])
            close = re.search(rb"[})]\s*(?:#.*)?$", lines[j])
            if not start or not close:
                break
            spans[name] = offsets[i] + start.end(), offsets[j] + close.start()
        else:
            parts[path] = spans
    return parts


def python(data):
    try:
        module = ast.parse(data.decode("utf-8"))
    except (SyntaxError, UnicodeError, ValueError):
        return {}
    offsets = [0]
    for line in data.split(b"\n"):
        offsets.append(offsets[-1] + len(line) + 1)
    spans = {}
    # Method defaults and decorators execute in the class body. Keep them,
    # just as for top-level definitions. Nested functions stay with their caller.
    definitions = (top.body if isinstance(top, ast.ClassDef) else [top] for top in module.body)
    for node in itertools.chain.from_iterable(definitions):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            name = node.name.encode()
            if name in spans or not re.fullmatch(rb"[A-Za-z_]\w*", name):
                return {}
            first = node.body[0]
            spans[name] = (offsets[first.lineno - 1] + first.col_offset,
                           offsets[node.end_lineno - 1] + node.end_col_offset)
    return spans


def bind(lines, code, root, parser, manifest, end):
    if manifest:
        loaded, ran, printed = calls(manifest, end)
    files = {}
    for path, (number, expected) in code.items():
        if manifest and (path not in loaded or b"F " + path in lines):
            lines.add(b"F " + path)
            continue
        full = os.path.join(root, path)
        try:
            mode = os.lstat(full).st_mode
            if stat.S_ISREG(mode):
                with open(full, "rb") as source:
                    data = source.read()
                if b"\0" not in data and b"\r" not in data:
                    files[path] = data, mode
                    continue
        except OSError as exc:
            raise ValueError(f"line {number}, {os.fsdecode(path)}: {exc}") from exc
        if not manifest:
            raise ValueError(f"line {number}: source changed")
        lines.add(b"F " + path)
    parsed = shell({p: data for p, (data, _) in files.items() if p.endswith(b".sh")}, parser)
    for path, (data, mode) in files.items():
        number, expected = code[path]
        spans = python(data) if path.endswith(b".py") else parsed.get(path, {})
        if manifest:
            if not spans or path in printed or loaded[path] is not None and not spans.keys() <= loaded[path]:
                lines.add(b"F " + path)
                continue
            names = b"".join(n + b"," for n in sorted(spans.keys() & ran.get(path, set())))
        else:
            names = expected.partition(b":")[0]
        used = set(names.split(b","))
        digest = hashlib.sha256(str(mode).encode() + b"\0")
        pos = 0
        for name, (start, stop) in spans.items():
            if name not in used:
                digest.update(data[pos:start] + b"\0" + name + b"\0")
                pos = stop
        digest.update(data[pos:])
        value = names + b":" + digest.hexdigest().encode()
        if not manifest and (not spans or value != expected):
            raise ValueError(f"line {number}, {os.fsdecode(path)}: code changed since the pass")
        lines.add(b"R " + path + b"\t" + value)
