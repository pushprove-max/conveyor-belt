# SPDX-License-Identifier: Apache-2.0
"""Translate the shared compact policy for the card launchers and control compact."""
import json
import os
import sys
from pathlib import Path

from pylib import compact, nofollow
from pylib.tables import flushed


def change(cli, value):
    if cli not in compact.DEFAULTS:
        raise ValueError(f"unsupported CLI for control compact: {cli}")
    if value != "default":
        if value.isascii() and value.isdecimal():
            value = int(value)
        compact.limit({"compact": {cli: value}}, cli)
    return json.dumps({"cli": cli, "value": value})


def settings(doc, tokens):
    if not isinstance(doc, dict) or not isinstance(doc.get("env", {}), dict):
        raise TypeError("Claude settings and env must be objects")
    if tokens:
        doc.setdefault("env", {})[compact.CLAUDE] = tokens
    elif "env" in doc:
        doc["env"].pop(compact.CLAUDE, None)
    return json.dumps(doc, separators=(",", ":"))


def launch(path, cli, *args):
    try:
        with open(path, encoding="utf-8") as f:
            host = json.load(f)
    except FileNotFoundError:
        print(f"conveyor: no {path}. Using the default compact limit for {cli}.", file=sys.stderr)
        host = {}
    tokens = compact.limit(host, cli)
    if cli == "codex":
        print(*compact.codex_args(tokens), sep="\n")
    elif cli == "antigravity":
        print(tokens)
    elif args and args[0] == "file":
        # A fix or rebase can reuse the build's file after the host setting changed.
        file = Path(args[1])
        with nofollow.directory(file.parent) as folder:
            with os.fdopen(nofollow.open_regular(folder, file.name), encoding="utf-8") as f:
                data = settings(json.load(f), tokens)
            nofollow.replace_atomic(folder, file.name, data.encode(), sync=flushed)
    else:
        print(settings(json.loads(args[0]) if args else {}, tokens))


if __name__ == "__main__":
    try:
        if sys.argv[1] == "change":
            print(change(*sys.argv[2:]))
        else:
            launch(*sys.argv[1:])
    except (ValueError, TypeError, OSError) as error:
        sys.exit(f"conveyor: compact settings ({sys.argv[1]}): {error}")
