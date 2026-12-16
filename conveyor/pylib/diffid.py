# SPDX-License-Identifier: Apache-2.0
"""The one implementation of diffid(): the id of a `git diff -U0` without its line-number headers (@@) and blob lines
(index ), hashed by `git hash-object --stdin` so the same change at other line numbers or on another commit has the same
id and a whitespace change has another. Imported by pylib/claim/settle.py (cardpatch()) and run by diffid() in
conveyor/lib/portable.sh."""
import subprocess
import sys


def _filter(data: bytes) -> bytes:
    ls = data.split(b"\n")
    if ls[-1] == b"":
        ls.pop()
    return b"".join(x + b"\n" for x in ls if not x.startswith((b"@@", b"index ")))


def _hash(kept: bytes, wt: str | None = None) -> str:
    cmd = ["git", "-C", wt, "hash-object", "--stdin"] if wt else ["git", "hash-object", "--stdin"]
    r = subprocess.run(cmd, input=kept, capture_output=True, check=False)
    return r.stdout.decode().strip() if r.returncode == 0 else ""


def diffid(data: bytes, wt: str | None = None) -> str:
    """Hash of the `git diff -U0` bytes data without its @@ and index lines, via `git hash-object --stdin`.
    Returns "" when the filtered diff is empty or git fails."""
    kept = _filter(data)
    return _hash(kept, wt) if kept else ""


def main(argv: list[str]) -> int:
    if argv:
        print("usage: python3 -S diffid.py < diff", file=sys.stderr)
        return 2
    kept = _filter(sys.stdin.buffer.read())
    if not kept:
        return 0
    out = _hash(kept)
    if not out:
        return 1
    print(out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
