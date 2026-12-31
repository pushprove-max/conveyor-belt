#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Whether ./node_modules holds each package at the version ./package-lock.json pins: exit 0 when it does; else it names
# the first package that differs, or why it cannot tell, and exits 1. The worktree's setup (worktree.setup in
# .conveyor/project.json) runs it first: the node_modules linked from the main checkout can be older than this
# checkout's lock file, and then the setup installs this checkout's own. A checkout of an older commit has no copy of
# this script, so the setup runs the main checkout's copy, found through the link, in that checkout.
set -u
# Check every applicable lockfile entry directly in one isolated Python pass (no stamp or cache).
exec python3 -IS - <<'PY'
import json
import os
import sys


def fail(msg):
    print(f"deps-fresh: {msg}", file=sys.stderr)
    return 1


def fmt(val):
    if val is None:
        return "null"
    if isinstance(val, bool):
        return "true" if val else "false"
    return str(val)


def main():
    if not (os.path.isdir("node_modules") and os.path.isfile("package-lock.json")):
        return fail("node_modules or package-lock.json is missing")
    try:
        with open("package-lock.json", encoding="utf-8") as fh:
            lock = json.load(fh)
    except (OSError, ValueError):
        return fail("package-lock.json cannot be read")
    packages = lock.get("packages") if isinstance(lock, dict) else None
    if not isinstance(packages, dict):
        return fail("package-lock.json cannot be read")

    # Validate every lockfile entry before reading any manifest so lockfile errors keep precedence.
    entries = []
    for key, meta in packages.items():
        if not isinstance(meta, dict):
            return fail("package-lock.json cannot be read")
        if key.startswith("node_modules/") and meta.get("link") is not True:
            entries.append((key, meta.get("version"), meta.get("optional") is True))

    # Read every existing manifest before reporting the first mismatch so unreadable-manifest errors keep precedence.
    first_bad = None
    for key, want, optional in entries:
        manifest = f"{key}/package.json"
        if os.path.isfile(manifest):
            try:
                with open(manifest, encoding="utf-8") as fh:
                    pkg = json.load(fh)
            except (OSError, ValueError):
                return fail("a package.json under node_modules cannot be read")
            if not isinstance(pkg, dict):
                return fail("a package.json under node_modules cannot be read")
            have = pkg.get("version")
        else:
            have = None
        if first_bad is None:
            same = type(have) is type(want) and have == want
            if not same and not (optional and have is None):
                have_text = "missing" if (have is None or have is False) else fmt(have)
                first_bad = f"{key} is {have_text}, and package-lock.json pins {fmt(want)}"

    if first_bad is not None:
        return fail(first_bad)
    return 0


raise SystemExit(main())
PY
