# SPDX-License-Identifier: Apache-2.0
"""Fallback check and launcher builder for Formula/conveyor.rb when ruby is absent.

Evaluates def install's preamble directly from the formula using a strict allowlist
so any changed clone/install flag reaches the end-to-end launcher test, and fails
with the line number on any unrecognized statement or interpolation.
Does not replace `ruby -c`; callers run real Ruby whenever `ruby` is available.
"""

import re
import shlex
import sys
from pathlib import Path

_BLOCK_OPEN = re.compile(r"^(class|module|def|if|unless|case|while|until|for|begin)\b|\bdo(\s*\|[^|]*\|)?$")


def _check_structure(text: str) -> None:
    heredoc = None
    depth = 0
    for idx, raw in enumerate(text.splitlines(), 1):
        s = raw.strip()
        if heredoc is not None:
            heredoc = None if s == heredoc else heredoc
            continue
        if not s or s.startswith("#"):
            continue
        if m := re.search(r"<<~?([A-Z_]+)$", s):
            heredoc = m.group(1)
        if _BLOCK_OPEN.search(s) and not re.search(r"\bend$", s):
            depth += 1
        if s == "end":
            depth -= 1
            if depth < 0:
                raise ValueError(f"Formula/conveyor.rb:{idx}: unmatched end")
    if heredoc is not None:
        raise ValueError(f"unterminated heredoc {heredoc}")
    if depth != 0:
        raise ValueError(f"unbalanced Ruby blocks (depth={depth})")


def _split_args(inner: str, lno: int) -> list[str]:
    items: list[str] = []
    cur: list[str] = []
    in_q = False
    esc = False
    for ch in inner:
        if esc:
            cur.append(ch)
            esc = False
        elif in_q and ch == "\\":
            cur.append(ch)
            esc = True
        elif ch == '"':
            cur.append(ch)
            in_q = not in_q
        elif ch == "," and not in_q:
            items.append("".join(cur).strip())
            cur = []
        else:
            cur.append(ch)
    if in_q or esc:
        raise ValueError(f"Formula/conveyor.rb:{lno}: unterminated quote in {inner!r}")
    if cur or items:
        items.append("".join(cur).strip())
    return items


def _eval_interp(inner: str, env: dict[str, str | list[str]], lno: int) -> str:
    mj = re.fullmatch(r"Shellwords\.join\((\w+)\)", inner)
    if mj:
        val = env.get(mj.group(1))
        if not isinstance(val, list):
            raise TypeError(f"Formula/conveyor.rb:{lno}: unknown list {mj.group(1)!r}")
        return shlex.join(val)
    val = env.get(inner)
    if isinstance(val, str):
        return val
    raise ValueError(f"Formula/conveyor.rb:{lno}: unsupported interpolation #{{{inner}}}")


def _read_quoted(expr: str, pos: int, env: dict[str, str | list[str]], lno: int) -> tuple[str, int]:
    pos += 1
    buf: list[str] = []
    while pos < len(expr) and expr[pos] != '"':
        if expr[pos] == "\\" and pos + 1 < len(expr):
            buf.append(expr[pos + 1])
            pos += 2
        elif expr.startswith("#{", pos):
            end = expr.find("}", pos + 2)
            if end == -1:
                raise ValueError(f"Formula/conveyor.rb:{lno}: unterminated interpolation in {expr!r}")
            buf.append(_eval_interp(expr[pos + 2 : end].strip(), env, lno))
            pos = end + 1
        else:
            buf.append(expr[pos])
            pos += 1
    if pos >= len(expr) or expr[pos] != '"':
        raise ValueError(f"Formula/conveyor.rb:{lno}: unterminated string {expr!r}")
    return "".join(buf), pos + 1


def _eval_str(expr: str, env: dict[str, str | list[str]], lno: int) -> str:
    expr = expr.strip()
    if not expr:
        raise ValueError(f"Formula/conveyor.rb:{lno}: empty string expression")
    pos = 0
    out: list[str] = []
    while pos < len(expr):
        if expr[pos].isspace():
            pos += 1
            continue
        if expr[pos] != '"':
            raise ValueError(f"Formula/conveyor.rb:{lno}: unsupported string expression {expr!r}")
        part, pos = _read_quoted(expr, pos, env, lno)
        out.append(part)
    return "".join(out)


def _eval_list(inner: str, env: dict[str, str | list[str]], lno: int) -> list[str]:
    inner = inner.strip()
    if not inner:
        return []
    out: list[str] = []
    for tok in _split_args(inner, lno):
        if not tok:
            raise ValueError(f"Formula/conveyor.rb:{lno}: empty list element in {inner!r}")
        if tok.startswith("*"):
            val = env.get(tok[1:])
            if not isinstance(val, list):
                raise TypeError(f"Formula/conveyor.rb:{lno}: unknown splat {tok[1:]!r}")
            out.extend(val)
        elif tok.startswith('"') and tok.endswith('"'):
            out.append(_eval_str(tok, env, lno))
        elif isinstance(env.get(tok), str):
            out.append(str(env[tok]))
        else:
            raise ValueError(f"Formula/conveyor.rb:{lno}: unsupported list element {tok!r}")
    return out


def _eval_val(expr: str, env: dict[str, str | list[str]], lno: int) -> str | list[str]:
    expr = expr.strip()
    if expr.startswith("[") and expr.endswith("]"):
        return _eval_list(expr[1:-1], env, lno)
    if expr.startswith('"'):
        return _eval_str(expr, env, lno)
    raise ValueError(f"Formula/conveyor.rb:{lno}: unsupported value {expr!r}")


def _join_continuations(pre_lines: list[str], pre_start: int) -> list[tuple[int, str]]:
    stmts: list[tuple[int, str]] = []
    i = 0
    while i < len(pre_lines):
        s = pre_lines[i].strip()
        if not s or s.startswith("#"):
            i += 1
            continue
        lno = pre_start + i
        parts = [s]
        while parts[-1].endswith("\\"):
            parts[-1] = parts[-1][:-1].rstrip()
            i += 1
            if i >= len(pre_lines):
                raise ValueError(f"Formula/conveyor.rb:{lno}: dangling line continuation")
            parts.append(pre_lines[i].strip())
        stmts.append((lno, " ".join(parts)))
        i += 1
    return stmts


def _eval_preamble(text: str) -> dict[str, str | list[str]]:
    repos = re.findall(r'^\s*REPO_URL\s*=\s*"([^"]+)"(?:\.freeze)?\s*$', text, re.MULTILINE)
    if len(repos) != 1:
        raise ValueError(f"expected one REPO_URL string assignment, got {len(repos)}")
    env: dict[str, str | list[str]] = {"REPO_URL": repos[0]}

    im = re.search(
        r'^  def install\n(.*?)\n    launcher = File\.read\("bin/conveyor"\)\n',
        text,
        re.DOTALL | re.MULTILINE,
    )
    if not im:
        raise ValueError('missing def install preamble before File.read("bin/conveyor")')
    pre_start = text[: im.start(1)].count("\n") + 1
    for lno, stmt in _join_continuations(im.group(1).splitlines(), pre_start):
        if m_tern := re.fullmatch(r"(\w+)\s*=\s*build\.head\?\s*\?\s*(.+?)\s*:\s*(.+)", stmt):
            env[m_tern.group(1)] = _eval_val(m_tern.group(2), env, lno)
        elif m_assign := re.fullmatch(r"(\w+)\s*=\s*(.+)", stmt):
            env[m_assign.group(1)] = _eval_val(m_assign.group(2), env, lno)
        elif m_push := re.fullmatch(r"(\w+)\.push\((.+)\)(?:\s+if\s+build\.head\?)?", stmt):
            val = env.get(m_push.group(1))
            if not isinstance(val, list):
                raise TypeError(f"Formula/conveyor.rb:{lno}: unknown list {m_push.group(1)!r}")
            val.extend(_eval_list(m_push.group(2), env, lno))
        else:
            raise ValueError(f"Formula/conveyor.rb:{lno}: unsupported statement {stmt!r}")
    return env


def _build_bootstrap(text: str, env: dict[str, str | list[str]]) -> str:
    bm = re.search(r"bootstrap = <<~SH\n(.*?)\n    SH\n", text, re.DOTALL)
    if not bm:
        raise ValueError("missing bootstrap heredoc in def install")
    raw_boot = "\n".join(line.removeprefix("      ") for line in bm.group(1).splitlines())
    boot = raw_boot.replace("\\\\", "\\")

    def sub_interp(m: re.Match[str]) -> str:
        if m.group(1) is not None:
            val = env.get(m.group(1))
            if not isinstance(val, str):
                raise TypeError(f"bootstrap: unknown string {m.group(1)!r} in Shellwords.escape")
            return shlex.quote("  " + val)
        if m.group(2) is not None:
            val = env.get(m.group(2))
            if not isinstance(val, list):
                raise TypeError(f"bootstrap: unknown list {m.group(2)!r} in Shellwords.join")
            return shlex.join(val)
        val = env.get(m.group(3))
        if not isinstance(val, str):
            raise TypeError(f"bootstrap: unknown string {m.group(3)!r}")
        return val

    boot = re.sub(
        r'#\{Shellwords\.escape\("  #\{(\w+)\}"\)\}|#\{Shellwords\.join\((\w+)\)\}|#\{(\w+)\}',
        sub_interp,
        boot,
    )
    if "#{" in boot:
        raise ValueError("unresolved interpolation left in bootstrap heredoc")
    return boot


def main(formula_path: str, launcher_path: str, out_path: str) -> None:
    text = Path(formula_path).read_text(encoding="utf-8")
    _check_structure(text)
    if re.search(r"^\s*def\s+post_install\b", text, re.MULTILINE):
        raise ValueError("formula must not define post_install (macOS sandbox + stripped XDG_DATA_HOME)")
    for dep in ("bash", "git", "jq", "coreutils", "findutils", "flock", "gnu-sed", "grep"):
        if f'depends_on "{dep}"' not in text:
            raise ValueError(f"missing depends_on {dep}")
    for forbidden in ("libexec.install", "pkgshare.install", "share.install", "prefix.install", "cp_r"):
        if forbidden in text:
            raise ValueError(f"formula must not copy files via {forbidden}")
    cm = re.search(r"def caveats\n(.*?)\n  end", text, re.DOTALL)
    if not (
        cm
        and "conveyor/versions/<sha>" in cm.group(1)
        and "install.sh --no-launcher" in cm.group(1)
        and "XDG_DATA_HOME" in cm.group(1)
    ):
        raise ValueError("caveats missing per-user bootstrap docs")

    env = _eval_preamble(text)
    boot = _build_bootstrap(text, env)
    shebang, body = Path(launcher_path).read_text(encoding="utf-8").split("\n", 1)
    if shebang != "#!/usr/bin/env bash":
        raise ValueError(f"unexpected launcher shebang: {shebang!r}")
    Path(out_path).write_text(f"{shebang}\n{boot}\n\n{body}", encoding="utf-8")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        raise SystemExit("usage: formula_check.py <formula> <bin/conveyor> <out-launcher>")
    main(sys.argv[1], sys.argv[2], sys.argv[3])
