# SPDX-License-Identifier: Apache-2.0
"""Project pack validation, test-links checking, and field lookup (conveyor/lib/pack.sh).

Orchestrates validation and lookup in stdlib-only Python while delegating regex and schema matching
to jq (conveyor/jq/packcheck.jq, packget.jq, linkbad.jq) so jq regex semantics (\\A/\\z) are kept verbatim.
"""
from __future__ import annotations

import functools
import json
import os
import re
import subprocess
import sys
import tempfile

CONVEYOR = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
PACKSH = os.path.join(CONVEYOR, "lib", "pack.sh")
SCHEMA = os.path.join(CONVEYOR, "schema", "pack.schema.json")
JQDIR = os.path.join(CONVEYOR, "jq")
USAGE = "usage: pack.sh check [<pack>] | get <field> [<pack>]"

KNOWN = {"$schema", "$id", "$comment", "title", "description", "default", "type", "required", "properties",
         "additionalProperties", "items", "enum", "minimum", "maximum", "minLength", "minItems", "maxItems", "pattern", "if", "then"}
MOVED = {".judge": "the pack holds the review judge no more: it is set in the control record, with conveyor.sh control "
         "judge <on|off> and conveyor.sh control judge always [<kind>...], or on the Board"}
TRACKER_SECRETS = {
    f".tracker.{k}": (
        f"secret key {k!r} is not allowed in .conveyor/project.json: "
        "store credentials outside the repository and reference them with tracker.authRef"
    )
    for k in ("token", "apiKey", "pat", "password")
}


class PackError(ValueError):
    """A pack or PACKGONE definition that cannot be read or fails validation."""


@functools.cache
def packgone(path=PACKSH):
    """lib/pack.sh's PACKGONE: the top-level fields a pack may still hold that no Conveyor reads now, taken and ignored;
    read from that file, so the Board's check keeps no copy of it. PackError, with the file and line, unless the file
    sets it once (PACKGONE=, not a "$PACKGONE" read of it), to a JSON list of names in single quotes."""
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except OSError as e:
        raise PackError(f"conveyor pack: {path} does not read: {e}") from None
    sets = [(i, m.group(1)) for i, x in enumerate(text.split("\n"), 1) for m in re.finditer(r"(?<![\w$])PACKGONE=('[^']*'|\S*)", x)]
    if len(sets) != 1:
        raise PackError(f"conveyor pack: {path}: PACKGONE= is set {len(sets)} times, not once (lines {[i for i, _ in sets]})")
    i, v = sets[0]
    try:
        names = json.loads(v[1:-1]) if len(v) > 1 and v[0] == v[-1] == "'" else None
    except ValueError:
        names = None
    if not isinstance(names, list) or not all(isinstance(x, str) for x in names):
        raise PackError(f"conveyor pack: {path}:{i}: PACKGONE={v} is not a JSON list of field names in single quotes")
    return frozenset(names)


@functools.cache
def _jq_text(name):
    with open(os.path.join(JQDIR, name), encoding="utf-8") as f:
        return f.read()


def _check_expr(gone=None):
    names = sorted(packgone() if gone is None else gone)
    return f"def GONE: {json.dumps(names)};\ndef SECRETS: {json.dumps(TRACKER_SECRETS)};\n{_jq_text('packcheck.jq')}"


def _emit_errors(label, out):
    for line in out.split("\n"):
        sys.stderr.write(f"conveyor pack: {label}: {line}\n")


def _run_jq(args, stdin_bytes=None):
    try:
        return subprocess.run(["jq", *args], input=stdin_bytes, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
    except OSError as e:
        sys.stderr.write(f"conveyor pack: jq could not run: {e}\n")
        return None


def check_pack(pack_path, schema_path=SCHEMA, gone=None):
    """Validate a pack file against schema_path using jq. Returns 0 when valid, 1 on mismatch or read error."""
    if not os.path.isfile(pack_path):
        sys.stderr.write(f"conveyor pack: {pack_path}: no such file\n")
        return 1
    try:
        expr = _check_expr(gone)
    except (OSError, PackError) as e:
        sys.stderr.write(f"{e}\n")
        return 1
    proc = _run_jq(["-rs", "--slurpfile", "schema", schema_path, expr, pack_path])
    if proc is None:
        return 1
    out = proc.stdout.decode("utf-8", "replace").rstrip("\n")
    if proc.returncode != 0:
        sys.stderr.write(f"conveyor pack: {pack_path}: not readable JSON: {out}\n")
        return 1
    if out:
        _emit_errors(pack_path, out)
        return 1
    return 0


def check_pack_text(label, pack_bytes, schema_bytes, gone=None):
    """Validate raw pack JSON bytes against raw schema JSON bytes, labeling diagnostics with label."""
    try:
        expr = _check_expr(gone)
    except (OSError, PackError) as e:
        sys.stderr.write(f"{e}\n")
        return 1
    with tempfile.TemporaryDirectory() as d:
        sp = os.path.join(d, "schema.json")
        with open(sp, "wb") as f:
            f.write(schema_bytes)
        proc = _run_jq(["-rs", "--slurpfile", "schema", sp, expr], stdin_bytes=pack_bytes)
    if proc is None:
        return 1
    out = proc.stdout.decode("utf-8", "replace").rstrip("\n")
    if proc.returncode != 0:
        sys.stderr.write(f"conveyor pack: {label}: not readable JSON: {out}\n")
        return 1
    if out:
        _emit_errors(label, out)
        return 1
    return 0


def check_links(pack_path):
    """The test links beside pack_path (test-links.json in its folder), when there: refused (each line on stderr,
    exit 1) when they are not one JSON object, and for each key with ** inside a path part, which it names."""
    d = os.path.dirname(pack_path) or "."
    f = os.path.join(d, "test-links.json")
    if not os.path.isfile(f):
        return 0
    try:
        prog = (_jq_text("linkbad.jq") +
                'if length != 1 or (.[0] | type) != "object" then "not one JSON object" '
                'else .[0] | keys[] | select(linkbad) | '
                '"the key \\(tojson) has ** inside a path part: ** stands only as a whole part, as in a/** or a/**/b.ts" end')
    except OSError as e:
        sys.stderr.write(f"conveyor pack: {f}: {e}\n")
        return 1
    proc = _run_jq(["-rs", prog, f])
    if proc is None:
        return 1
    out = proc.stdout.decode("utf-8", "replace").rstrip("\n")
    if proc.returncode != 0:
        out = f"not readable JSON: {out}"
    if out:
        _emit_errors(f, out)
        return 1
    return 0


def get_field(field, pack_path, schema_path=SCHEMA):
    """Print one dotted field from a checked pack using jq GET semantics. Returns jq's exit code."""
    try:
        prog = ". as $v | $s[0] as $s | " + _jq_text("packget.jq")
    except OSError as e:
        sys.stderr.write(f"conveyor pack: {pack_path}: {e}\n")
        return 1
    try:
        proc = subprocess.run(
            ["jq", "-r", "--arg", "f", field, "--slurpfile", "s", schema_path, prog, pack_path],
            capture_output=True, check=False,
        )
    except OSError as e:
        sys.stderr.write(f"conveyor pack: jq could not run: {e}\n")
        return 1
    if proc.stdout:
        sys.stdout.write(proc.stdout.decode("utf-8", "replace"))
    if proc.stderr:
        sys.stderr.write(proc.stderr.decode("utf-8", "replace"))
    return proc.returncode


def _default_pack():
    try:
        proc = subprocess.run(["git", "rev-parse", "--show-toplevel"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
        top = proc.stdout.decode("utf-8", "replace").rstrip("\n") if proc.returncode == 0 else ""
    except OSError:
        top = ""
    return f"{top}/.conveyor/project.json"


def _usage():
    sys.stderr.write(f"{USAGE}\n")
    return 2


def _cmd_check_file(rest):
    schema = SCHEMA
    if len(rest) == 3 and rest[0] == "--schema":
        schema, rest = rest[1], rest[2:]
    return check_pack(rest[0], schema_path=schema) if len(rest) == 1 else _usage()


def _cmd_check_text(rest):
    if len(rest) != 1:
        return _usage()
    raw = sys.stdin.buffer.read()
    if b"\0" not in raw:
        sys.stderr.write(f"conveyor pack: {rest[0]}: missing text separator\n")
        return 2
    pack_bytes, schema_bytes = raw.split(b"\0", 1)
    return check_pack_text(rest[0], pack_bytes, schema_bytes)


def main(argv=None):
    args = list(sys.argv[1:] if argv is None else argv)
    if not args:
        return _usage()
    cmd, rest = args[0], args[1:]
    # Internal subcommands invoked only by packcheck() in lib/pack.sh; pack.sh CLI admits only check and get.
    if cmd == "check-file":
        return _cmd_check_file(rest)
    if cmd == "check-text":
        return _cmd_check_text(rest)
    if cmd == "check":
        if len(rest) > 1:
            return _usage()
        pack = rest[0] if rest else _default_pack()
        return check_links(pack) if check_pack(pack) == 0 else 1
    if cmd == "get":
        if not 1 <= len(rest) <= 2:
            return _usage()
        pack = rest[1] if len(rest) == 2 else _default_pack()
        return get_field(rest[0], pack) if check_pack(pack) == 0 else 1
    return _usage()


if __name__ == "__main__":
    sys.exit(main())
