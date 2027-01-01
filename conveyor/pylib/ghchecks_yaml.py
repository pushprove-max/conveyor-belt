# SPDX-License-Identifier: Apache-2.0
"""Pure Python 3 stdlib YAML parser, workflow inspector, comment-preserving patcher, and untrusted deploy workflow
validator for `conveyor.sh github-checks`.
"""
from __future__ import annotations

import difflib
import json
import re
import sys
from dataclasses import dataclass
from typing import Any

SHA40_RE = re.compile(r"^[0-9a-f]{40}$")
ACTION_PIN_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[^\s@]+)?@[0-9a-f]{40}$")
SECRET_NAME_RE = re.compile(r"^[A-Z_][A-Z0-9_]*$")
# A run-name with the input conveyor_run as it is: the title of each run then holds the id that the run was started with.
RUN_IN_NAME_RE = re.compile(r"\$\{\{\s*(?:github\.event\.)?inputs\.conveyor_run\s*\}\}")
EXPR_RE = re.compile(r"\$\{\{(.*?)\}\}", re.DOTALL)
# Matches any reference to `secrets` inside a GitHub Actions expression.
SECRETS_TOKEN_RE = re.compile(r"\bsecrets\b")
SECRET_DOT_RE = re.compile(r"^\s*secrets\.([A-Za-z0-9_]+)")
VALID_SCOPES = frozenset({
    "actions",
    "attestations",
    "checks",
    "contents",
    "deployments",
    "discussions",
    "id-token",
    "issues",
    "models",
    "packages",
    "pages",
    "pull-requests",
    "repository-projects",
    "security-events",
    "statuses",
})
# Write permission scopes allowed when the workflow's steps/uses actually show need for them.
WRITE_SCOPE_HINTS: dict[str, re.Pattern[str]] = {
    "id-token": re.compile(r"(configure-aws-credentials|google-github-actions/auth|azure/login|oidc|id-token)", re.IGNORECASE),
    "deployments": re.compile(r"(deployments|deploy|preview|staging)", re.IGNORECASE),
    "statuses": re.compile(r"(statuses|commit[-_ ]status|gh api.*statuses)", re.IGNORECASE),
    "contents": re.compile(r"(git\s+push|releases/upload|create-release|softprops/action-gh-release)", re.IGNORECASE),
    "pull-requests": re.compile(r"(gh\s+pr\s+(comment|edit|review)|pulls/.*/comments)", re.IGNORECASE),
    "issues": re.compile(r"(gh\s+issue\s+(comment|edit|create)|issues/.*/comments)", re.IGNORECASE),
    "checks": re.compile(r"(check-runs|checks\s+api)", re.IGNORECASE),
    "pages": re.compile(r"(deploy-pages|upload-pages-artifact)", re.IGNORECASE),
    "packages": re.compile(r"(ghcr\.io|docker/build-push|npm\s+publish|twine\s+upload)", re.IGNORECASE),
}
READ_SCOPE_HINTS: dict[str, re.Pattern[str]] = {
    "contents": re.compile(r"(actions/checkout|\bgit\b)", re.IGNORECASE),
    "actions": re.compile(r"(actions/|gh\s+(run|workflow)|/actions/)", re.IGNORECASE),
    "deployments": re.compile(r"(deploy|preview|staging)", re.IGNORECASE),
    "pull-requests": re.compile(r"(pull_request|gh\s+pr\b|pulls/)", re.IGNORECASE),
    "issues": re.compile(r"(gh\s+issue\b|issues/)", re.IGNORECASE),
    "checks": re.compile(r"(check-runs|checks)", re.IGNORECASE),
    "statuses": re.compile(r"(status|statuses)", re.IGNORECASE),
    "packages": re.compile(r"(ghcr\.io|docker|npm|pip|package)", re.IGNORECASE),
    "pages": re.compile(r"(pages)", re.IGNORECASE),
    "security-events": re.compile(r"(codeql|sarif|security)", re.IGNORECASE),
    "attestations": re.compile(r"(attest)", re.IGNORECASE),
    "discussions": re.compile(r"(discussion)", re.IGNORECASE),
    "models": re.compile(r"(models\.github|inference)", re.IGNORECASE),
}


class YamlError(ValueError):
    """Raised when a workflow file cannot be parsed or fails validation."""


@dataclass
class _Line:
    lineno: int
    raw: str
    indent: int
    content: str  # stripped of leading indent, trailing comment removed


def _strip_comment(text: str, lineno: int) -> str:
    """Strip an unquoted YAML `# ...` comment while preserving `#` inside quotes."""
    in_sq = False
    in_dq = False
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if in_sq:
            if ch == "'":
                if i + 1 < n and text[i + 1] == "'":
                    i += 2
                    continue
                in_sq = False
        elif in_dq:
            if ch == "\\":
                if i + 1 >= n:
                    raise YamlError(f"line {lineno}: trailing backslash in double-quoted string")
                i += 2
                continue
            if ch == '"':
                in_dq = False
        else:
            if ch == "'":
                in_sq = True
            elif ch == '"':
                in_dq = True
            elif ch == "#" and (i == 0 or text[i - 1] in (" ", "\t")):
                return text[:i].rstrip(" ")
        i += 1
    if in_sq:
        raise YamlError(f"line {lineno}: unclosed single-quoted string")
    if in_dq:
        raise YamlError(f"line {lineno}: unclosed double-quoted string")
    return text.rstrip(" ")


def _find_colon(text: str) -> int:
    """Return index of first mapping separator `:` outside quotes and flow brackets, or -1."""
    in_sq = False
    in_dq = False
    depth = 0
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if in_sq:
            if ch == "'":
                if i + 1 < n and text[i + 1] == "'":
                    i += 2
                    continue
                in_sq = False
        elif in_dq:
            if ch == "\\":
                i += 2
                continue
            if ch == '"':
                in_dq = False
        else:
            if ch == "'":
                in_sq = True
            elif ch == '"':
                in_dq = True
            elif ch in ("[", "{"):
                depth += 1
            elif ch in ("]", "}"):
                depth = max(0, depth - 1)
            elif ch == ":" and depth == 0 and (i + 1 == n or text[i + 1] in (" ", "\t")):
                return i
        i += 1
    return -1


def _split_flow(text: str, lineno: int) -> list[str]:
    """Split top-level comma-separated items inside `[...]` or `{...}`."""
    parts: list[str] = []
    buf: list[str] = []
    in_sq = False
    in_dq = False
    depth = 0
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if in_sq:
            buf.append(ch)
            if ch == "'":
                if i + 1 < n and text[i + 1] == "'":
                    buf.append(text[i + 1])
                    i += 2
                    continue
                in_sq = False
        elif in_dq:
            buf.append(ch)
            if ch == "\\":
                if i + 1 >= n:
                    raise YamlError(f"line {lineno}: trailing backslash in double-quoted string")
                buf.append(text[i + 1])
                i += 2
                continue
            if ch == '"':
                in_dq = False
        else:
            if ch == "'":
                in_sq = True
                buf.append(ch)
            elif ch == '"':
                in_dq = True
                buf.append(ch)
            elif ch in ("[", "{"):
                depth += 1
                buf.append(ch)
            elif ch in ("]", "}"):
                depth -= 1
                if depth < 0:
                    raise YamlError(f"line {lineno}: unmatched closing bracket '{ch}'")
                buf.append(ch)
            elif ch == "," and depth == 0:
                parts.append("".join(buf).strip())
                buf = []
                i += 1
                continue
            else:
                buf.append(ch)
        i += 1
    if in_sq or in_dq:
        raise YamlError(f"line {lineno}: unclosed quote in flow collection")
    if depth != 0:
        raise YamlError(f"line {lineno}: unclosed bracket in flow collection")
    tail = "".join(buf).strip()
    if tail:
        parts.append(tail)
    return parts


def _parse_scalar(raw: str, lineno: int) -> Any:
    s = raw.strip()
    if s == "" or s in ("null", "Null", "NULL", "~"):
        return None
    if s in ("true", "True", "TRUE"):
        return True
    if s in ("false", "False", "FALSE"):
        return False
    if s.startswith("'") and s.endswith("'") and len(s) >= 2:
        return s[1:-1].replace("''", "'")
    if s.startswith('"') and s.endswith('"') and len(s) >= 2:
        try:
            return json.loads(s)
        except json.JSONDecodeError as e:
            raise YamlError(f"line {lineno}: invalid double-quoted string: {e.msg}") from e
    if s.startswith("["):
        if not s.endswith("]"):
            raise YamlError(f"line {lineno}: unclosed flow sequence")
        inner = s[1:-1].strip()
        if not inner:
            return []
        return [_parse_scalar(item, lineno) for item in _split_flow(inner, lineno)]
    if s.startswith("{"):
        if not s.endswith("}"):
            raise YamlError(f"line {lineno}: unclosed flow mapping")
        inner = s[1:-1].strip()
        if not inner:
            return {}
        out: dict[str, Any] = {}
        for item in _split_flow(inner, lineno):
            ci = _find_colon(item)
            if ci < 0:
                raise YamlError(f"line {lineno}: expected key: value in flow mapping entry {item!r}")
            k = _parse_key(item[:ci], lineno)
            if k in out:
                raise YamlError(f"line {lineno}: duplicate key {k!r}")
            out[k] = _parse_scalar(item[ci + 1:], lineno)
        return out
    if re.fullmatch(r"-?[0-9]+", s):
        return int(s)
    if re.fullmatch(r"-?[0-9]+\.[0-9]+", s):
        return float(s)
    return s


def _parse_key(raw: str, lineno: int) -> str:
    s = raw.strip()
    if not s:
        raise YamlError(f"line {lineno}: empty mapping key")
    val = _parse_scalar(s, lineno)
    if val is True:
        return "true"
    if val is False:
        return "false"
    if val is None:
        return "null"
    return str(val)


def _is_block_scalar_header(val: str) -> bool:
    return re.fullmatch(r"[|>][+-]?[1-9]?|[|>][1-9]?[+-]?", val) is not None


def _tokenize_lines(text: str) -> tuple[list[_Line], list[str]]:
    raw_lines = text.splitlines()
    # Skip leading/trailing document markers if cleanly standalone.
    tokens: list[_Line] = []
    i = 0
    while i < len(raw_lines):
        raw = raw_lines[i]
        lineno = i + 1
        raw = raw.removeprefix("\ufeff")
        stripped_ws = raw.lstrip(" ")
        if stripped_ws.startswith("\t"):
            raise YamlError(f"line {lineno}: tab indentation is not valid YAML")
        if stripped_ws == "" or stripped_ws.startswith("#"):
            i += 1
            continue
        if stripped_ws.strip() in ("---", "...") and (i == 0 or stripped_ws.strip() == "..."):
            i += 1
            continue
        indent = len(raw) - len(stripped_ws)
        content = _strip_comment(stripped_ws, lineno)
        if not content:
            i += 1
            continue
        tokens.append(_Line(lineno=lineno, raw=raw, indent=indent, content=content))
        # Check for block scalar (`|`, `>`, `|-`, `>-`, etc.) and consume indented lines raw.
        # Note: parser skips raw lines by checking lineno ranges via _collect_block_scalar.
        ci = _find_colon(content)
        rhs = content[ci + 1:].strip() if ci >= 0 else ""
        if content.startswith("- ") and _is_block_scalar_header(content[2:].strip()):
            hdr_indent, rhs = indent, content[2:].strip()
        elif ci >= 0 and _is_block_scalar_header(rhs):
            # In `- name: >-` the text ends at the item's next key, which stands under `name`, not under the dash.
            hdr_indent = indent + len(content) - len(re.sub(r"^(?:- +)+", "", content))
        else:
            i += 1
            continue
        # Advance past raw block scalar lines (don't run comment/quote stripping on script bodies).
        block_lines: list[str] = []
        i += 1
        first = i
        given = re.search(r"[1-9]", rhs)  # the indent that a header such as `>2` states
        block_indent = hdr_indent + int(given[0]) if given else None
        while i < len(raw_lines):
            braw = raw_lines[i]
            if braw.strip(" ") == "":
                block_lines.append(braw[block_indent:] if block_indent is not None else "")
                i += 1
                continue
            bind = len(braw) - len(braw.lstrip(" "))
            if block_indent is None:
                # YAML takes the deepest of the first line and the blank lines before it.
                block_indent = max(hdr_indent + 1, bind, *(len(blank) for blank in raw_lines[first:i]))
            # The text ends at the first line less deep than it: a comment there is no part of it.
            if bind < block_indent:
                break
            block_lines.append(braw[block_indent:])
            i += 1
        body = "\n".join(block_lines)
        if rhs[0] == ">":
            # YAML folds: one break between two lines is a space, and of more the first goes. Beside a line with a
            # deeper indent each break stays.
            body = re.sub(r"^([^ \t\n].*)\n(\n*)(?=[^ \t\n])", lambda m: m[1] + (m[2] or " "), body, flags=re.MULTILINE)
        tokens[-1].content = content + "\x00" + body
    return tokens, raw_lines


def _split_block_payload(content: str) -> tuple[str, str | None]:
    if "\x00" in content:
        head, body = content.split("\x00", 1)
        return head, body
    return content, None


def _parse_block(tokens: list[_Line], idx: int, min_indent: int) -> tuple[Any, int]:
    if idx >= len(tokens):
        return None, idx
    tok = tokens[idx]
    if tok.indent < min_indent:
        return None, idx
    head, _ = _split_block_payload(tok.content)
    if head == "-" or head.startswith("- "):
        return _parse_seq(tokens, idx, tok.indent)
    return _parse_map(tokens, idx, tok.indent)


def _parse_seq(tokens: list[_Line], idx: int, seq_indent: int) -> tuple[list[Any], int]:
    items: list[Any] = []
    while idx < len(tokens):
        tok = tokens[idx]
        if tok.indent < seq_indent:
            break
        if tok.indent > seq_indent:
            raise YamlError(f"line {tok.lineno}: unexpected indentation in sequence")
        head, block_body = _split_block_payload(tok.content)
        if head != "-" and not head.startswith("- "):
            break
        if head == "-":
            idx += 1
            if idx < len(tokens) and tokens[idx].indent > seq_indent:
                val, idx = _parse_block(tokens, idx, tokens[idx].indent)
            else:
                val = None
            items.append(val)
            continue
        rest = head[2:]
        rest_indent = seq_indent + 2
        if block_body is not None and _is_block_scalar_header(rest.strip()):
            items.append(block_body)
            idx += 1
            continue
        ci = _find_colon(rest)
        if ci >= 0:
            # Inline mapping entry starting on the `- ` line (e.g. `- name: foo`).
            key = _parse_key(rest[:ci], tok.lineno)
            rhs = rest[ci + 1:].strip()
            entry: dict[str, Any] = {}
            idx += 1
            if block_body is not None:
                entry[key] = block_body
            elif rhs == "":
                if idx < len(tokens) and tokens[idx].indent > rest_indent:
                    entry[key], idx = _parse_block(tokens, idx, tokens[idx].indent)
                else:
                    entry[key] = None
            elif rhs.startswith("[") and not rhs.endswith("]") or rhs.startswith("{") and not rhs.endswith("}"):
                joined = rhs
                start_ln = tok.lineno
                while idx < len(tokens) and tokens[idx].indent > seq_indent:
                    jhead, jbody = _split_block_payload(tokens[idx].content)
                    if jbody is not None:
                        raise YamlError(f"line {tokens[idx].lineno}: unexpected block scalar inside flow value")
                    joined += " " + jhead
                    idx += 1
                    if joined.rstrip().endswith("]") or joined.rstrip().endswith("}"):
                        break
                entry[key] = _parse_scalar(joined, start_ln)
            else:
                entry[key] = _parse_scalar(rhs, tok.lineno)
            if idx < len(tokens) and tokens[idx].indent >= rest_indent:
                if tokens[idx].indent > rest_indent:
                    raise YamlError(f"line {tokens[idx].lineno}: inconsistent indentation in sequence mapping")
                extra, idx = _parse_map(tokens, idx, rest_indent)
                for k, v in extra.items():
                    if k in entry:
                        raise YamlError(f"line {tok.lineno}: duplicate key {k!r}")
                    entry[k] = v
            items.append(entry)
            continue
        # Plain scalar or flow item in sequence.
        val = _parse_scalar(rest, tok.lineno)
        items.append(val)
        idx += 1
    return items, idx


def _parse_map(tokens: list[_Line], idx: int, map_indent: int) -> tuple[dict[str, Any], int]:
    mapping: dict[str, Any] = {}
    while idx < len(tokens):
        tok = tokens[idx]
        if tok.indent < map_indent:
            break
        if tok.indent > map_indent:
            raise YamlError(f"line {tok.lineno}: unexpected indentation")
        head, block_body = _split_block_payload(tok.content)
        if head == "-" or head.startswith("- "):
            raise YamlError(f"line {tok.lineno}: unexpected sequence item inside mapping")
        ci = _find_colon(head)
        if ci < 0:
            raise YamlError(f"line {tok.lineno}: expected 'key: value' mapping entry, got {head!r}")
        key = _parse_key(head[:ci], tok.lineno)
        if key in mapping:
            raise YamlError(f"line {tok.lineno}: duplicate key {key!r}")
        rhs = head[ci + 1:].strip()
        idx += 1
        if block_body is not None:
            mapping[key] = block_body
            continue
        if rhs == "":
            if idx < len(tokens) and tokens[idx].indent > map_indent:
                mapping[key], idx = _parse_block(tokens, idx, tokens[idx].indent)
            else:
                mapping[key] = None
            continue
        if (rhs.startswith("[") and not rhs.endswith("]")) or (rhs.startswith("{") and not rhs.endswith("}")):
            joined = rhs
            start_ln = tok.lineno
            while idx < len(tokens) and tokens[idx].indent > map_indent:
                jhead, jbody = _split_block_payload(tokens[idx].content)
                if jbody is not None:
                    raise YamlError(f"line {tokens[idx].lineno}: unexpected block scalar inside flow value")
                joined += " " + jhead
                idx += 1
                if joined.rstrip().endswith("]") or joined.rstrip().endswith("}"):
                    break
            mapping[key] = _parse_scalar(joined, start_ln)
            continue
        mapping[key] = _parse_scalar(rhs, tok.lineno)
    return mapping, idx


def parse_workflow(text: str) -> dict[str, Any]:
    """Parse a GitHub Actions workflow file into a Python dict, raising YamlError on invalid YAML."""
    if not isinstance(text, str) or not text.strip():
        raise YamlError("workflow YAML is empty")
    tokens, _ = _tokenize_lines(text)
    if not tokens:
        raise YamlError("workflow YAML is empty")
    doc, idx = _parse_block(tokens, 0, 0)
    if idx != len(tokens):
        raise YamlError(f"line {tokens[idx].lineno}: unexpected trailing content")
    if not isinstance(doc, dict):
        raise YamlError("workflow YAML top level must be a mapping")
    return doc


def _get_on(doc: dict[str, Any]) -> Any:
    if "on" in doc:
        return doc["on"]
    if "true" in doc:
        return doc["true"]
    return None


def _has_dispatch(on_val: Any) -> tuple[bool, Any]:
    """Return `(has_workflow_dispatch, workflow_dispatch_value)`."""
    if isinstance(on_val, str):
        return on_val == "workflow_dispatch", None
    if isinstance(on_val, list):
        return "workflow_dispatch" in on_val, None
    if isinstance(on_val, dict) and "workflow_dispatch" in on_val:
        return True, on_val["workflow_dispatch"]
    return False, None


def _extract_declared_inputs(doc: dict[str, Any]) -> list[str]:
    has_disp, disp_val = _has_dispatch(_get_on(doc))
    if not has_disp or not isinstance(disp_val, dict):
        return []
    inputs = disp_val.get("inputs")
    if not isinstance(inputs, dict):
        return []
    return sorted(str(k) for k in inputs)


def inspect_workflow(text: str, fallback_name: str = "") -> dict[str, Any]:
    """Inspect workflow YAML and return summary metadata."""
    doc = parse_workflow(text)
    raw_name = doc.get("name")
    name = raw_name.strip() if isinstance(raw_name, str) and raw_name.strip() else fallback_name
    on_val = _get_on(doc)
    has_disp, disp_val = _has_dispatch(on_val)
    has_conveyor_run = False
    if has_disp and isinstance(disp_val, dict):
        inputs = disp_val.get("inputs")
        if isinstance(inputs, dict) and "conveyor_run" in inputs:
            has_conveyor_run = True
    has_run_name = "run-name" in doc and isinstance(doc.get("run-name"), str) and bool(doc["run-name"].strip())
    needs_change = not (has_disp and has_conveyor_run and has_run_name)
    return {
        "name": name,
        "dispatch": has_disp,
        "conveyorRun": has_conveyor_run,
        "runName": has_run_name,
        "runNameShowsRun": has_run_name and RUN_IN_NAME_RE.search(doc["run-name"]) is not None,
        "canStart": has_disp,
        "needsChange": needs_change,
        "inputs": _extract_declared_inputs(doc),
    }


def _top_level_key_line(lines: list[str], key: str) -> int | None:
    """Return 0-based index of a top-level mapping key (respecting block scalars and comments)."""
    i = 0
    in_block = False
    block_indent = 0
    while i < len(lines):
        raw = lines[i]
        stripped = raw.lstrip(" ")
        if stripped == "" or stripped.startswith("#"):
            i += 1
            continue
        indent = len(raw) - len(stripped)
        if in_block:
            if indent > block_indent:
                i += 1
                continue
            in_block = False
        if indent == 0:
            if stripped.strip() in ("---", "..."):
                i += 1
                continue
            clean = _strip_comment(stripped, i + 1)
            ci = _find_colon(clean)
            if ci >= 0:
                k = _parse_key(clean[:ci], i + 1)
                if k == key:
                    return i
                rhs = clean[ci + 1:].strip()
                if _is_block_scalar_header(rhs):
                    in_block = True
                    block_indent = 0
        i += 1
    return None


def _block_end(lines: list[str], start_idx: int, parent_indent: int) -> tuple[int, int | None]:
    """Return `(insert_idx_after_last_content_line, child_indent)` for the YAML block starting at start_idx."""
    last = start_idx
    child_indent: int | None = None
    i = start_idx + 1
    while i < len(lines):
        raw = lines[i]
        stripped = raw.lstrip(" ")
        if stripped == "":
            i += 1
            continue
        if stripped.startswith("#"):
            # Comments indented deeper than parent belong inside the block; don't push past trailing blank lines.
            ind = len(raw) - len(stripped)
            if ind <= parent_indent:
                break
            i += 1
            continue
        ind = len(raw) - len(stripped)
        if ind <= parent_indent:
            break
        if child_indent is None:
            child_indent = ind
        last = i
        i += 1
    return last + 1, child_indent


def _find_child_key(lines: list[str], parent_idx: int, parent_indent: int, key: str) -> tuple[int | None, int]:
    """Return `(0-based line index of child key or None, child_indent)` inside parent block."""
    end_idx, child_indent = _block_end(lines, parent_idx, parent_indent)
    if child_indent is None:
        return None, parent_indent + 2
    i = parent_idx + 1
    while i < end_idx:
        raw = lines[i]
        stripped = raw.lstrip(" ")
        if stripped == "" or stripped.startswith("#"):
            i += 1
            continue
        ind = len(raw) - len(stripped)
        if ind == child_indent:
            clean = _strip_comment(stripped, i + 1)
            ci = _find_colon(clean)
            if ci >= 0 and _parse_key(clean[:ci], i + 1) == key:
                return i, child_indent
        i += 1
    return None, child_indent


def _conveyor_run_lines(indent: int) -> list[str]:
    p = " " * indent
    s = p + "  "
    return [
        f"{p}conveyor_run:",
        f"{s}description: Conveyor run id",
        f"{s}required: false",
        f"{s}type: string",
    ]


def _eol_of(text: str) -> str:
    return "\r\n" if "\r\n" in text else "\n"


def patch_use(text: str, purpose: str = "card") -> tuple[str, bool, dict[str, Any]]:
    """Surgically add `on.workflow_dispatch.inputs.conveyor_run` and `run-name` (when missing).

    Preserves every other line, comment, quote, blank line, line ending, and key order.
    Returns `(new_text, changed, info)`.
    """
    info = inspect_workflow(text)
    if not info["needsChange"]:
        return text, False, info

    eol = _eol_of(text)
    had_trailing_nl = text.endswith(("\n", "\r\n"))
    lines = text.splitlines()
    run_prefix = "conveyor-deploy" if purpose == "deploy" else "conveyor-card"

    # 1. Patch `on:` trigger block first (does not disturb line indices before `on:` for run-name insertion).
    if not (info["dispatch"] and info["conveyorRun"]):
        on_idx = _top_level_key_line(lines, "on")
        if on_idx is None:
            on_idx = _top_level_key_line(lines, "true")
        if on_idx is None:
            raise YamlError("workflow YAML has no top-level 'on:' trigger")
        on_raw = lines[on_idx]
        comment_part = ""
        clean_on = _strip_comment(on_raw, on_idx + 1)
        if len(clean_on) < len(on_raw):
            comment_part = on_raw[len(clean_on):]
        ci = _find_colon(clean_on)
        rhs = clean_on[ci + 1:].strip()

        if rhs != "":
            parsed_on = _parse_scalar(rhs, on_idx + 1)
            new_on = [f"{clean_on[:ci + 1]}{comment_part}"]
            existing_triggers: list[str] = []
            if isinstance(parsed_on, str):
                existing_triggers = [parsed_on]
            elif isinstance(parsed_on, list):
                existing_triggers = [str(x) for x in parsed_on]
            elif isinstance(parsed_on, dict):
                # Flow mapping: convert only to add workflow_dispatch safely.
                for k, v in parsed_on.items():
                    if k == "workflow_dispatch":
                        continue
                    new_on.append(f"  {k}: {json.dumps(v) if v is not None else ''}".rstrip())
            for trig in existing_triggers:
                if trig != "workflow_dispatch":
                    new_on.append(f"  {trig}:")
            new_on.append("  workflow_dispatch:")
            new_on.append("    inputs:")
            new_on.extend(_conveyor_run_lines(6))
            lines[on_idx:on_idx + 1] = new_on
        else:
            on_end, trig_indent = _block_end(lines, on_idx, 0)
            if trig_indent is None:
                trig_indent = 2
            wd_idx, trig_indent = _find_child_key(lines, on_idx, 0, "workflow_dispatch")
            if wd_idx is None:
                tp = " " * trig_indent
                ip = " " * (trig_indent + 2)
                insert = [
                    f"{tp}workflow_dispatch:",
                    f"{ip}inputs:",
                    *_conveyor_run_lines(trig_indent + 4),
                ]
                lines[on_end:on_end] = insert
            else:
                wd_raw = lines[wd_idx]
                wd_clean = _strip_comment(wd_raw, wd_idx + 1)
                wd_comment = wd_raw[len(wd_clean):] if len(wd_clean) < len(wd_raw) else ""
                wd_ci = _find_colon(wd_clean)
                wd_rhs = wd_clean[wd_ci + 1:].strip()
                if wd_rhs in ("{}", "null", "~"):
                    ip = " " * (trig_indent + 2)
                    lines[wd_idx:wd_idx + 1] = [
                        f"{wd_clean[:wd_ci + 1]}{wd_comment}",
                        f"{ip}inputs:",
                        *_conveyor_run_lines(trig_indent + 4),
                    ]
                elif wd_rhs != "":
                    raise YamlError(f"line {wd_idx + 1}: unsupported inline workflow_dispatch value {wd_rhs!r}")
                else:
                    inp_idx, inp_indent = _find_child_key(lines, wd_idx, trig_indent, "inputs")
                    if inp_idx is None:
                        wd_end, _ = _block_end(lines, wd_idx, trig_indent)
                        ip = " " * inp_indent
                        lines[wd_end:wd_end] = [
                            f"{ip}inputs:",
                            *_conveyor_run_lines(inp_indent + 2),
                        ]
                    else:
                        inp_end, item_indent = _block_end(lines, inp_idx, inp_indent)
                        if item_indent is None:
                            item_indent = inp_indent + 2
                        lines[inp_end:inp_end] = _conveyor_run_lines(item_indent)

    # 2. Insert `run-name:` only when the file has no top-level `run-name:`.
    if not info["runName"]:
        rn_line = f"run-name: {run_prefix} ${{{{ inputs.conveyor_run }}}}"
        name_idx = _top_level_key_line(lines, "name")
        if name_idx is not None:
            lines.insert(name_idx + 1, rn_line)
        else:
            on_idx = _top_level_key_line(lines, "on")
            if on_idx is None:
                on_idx = _top_level_key_line(lines, "true")
            lines.insert(on_idx if on_idx is not None else 0, rn_line)

    out = eol.join(lines) + (eol if had_trailing_nl else "")
    # Sanity-check our patched output still parses as valid YAML and needs no further change.
    after = inspect_workflow(out)
    if after["needsChange"]:
        raise YamlError("internal error: patched workflow still lacks workflow_dispatch.inputs.conveyor_run or run-name")
    return out, (out != text), after


def _walk_uses(node: Any, path: str = "") -> list[tuple[str, str]]:
    found: list[tuple[str, str]] = []
    if isinstance(node, dict):
        for k, v in node.items():
            sub = f"{path}.{k}" if path else k
            if k == "uses" and isinstance(v, str):
                found.append((sub, v.strip()))
            else:
                found.extend(_walk_uses(v, sub))
    elif isinstance(node, list):
        for i, item in enumerate(node):
            found.extend(_walk_uses(item, f"{path}[{i}]"))
    return found


def _walk_secrets(node: Any, path: str = "") -> tuple[set[str], list[str]]:
    """Return `(valid_secret_names, violations)` across the parsed workflow tree."""
    names: set[str] = set()
    errors: list[str] = []
    if isinstance(node, dict):
        for k, v in node.items():
            sub = f"{path}.{k}" if path else k
            if k == "secrets" and isinstance(v, str) and v.strip() == "inherit":
                errors.append(f"{sub}: 'secrets: inherit' is refused; name each secret as secrets.<NAME>")
                continue
            n2, e2 = _walk_secrets(v, sub)
            names.update(n2)
            errors.extend(e2)
    elif isinstance(node, list):
        for i, item in enumerate(node):
            n2, e2 = _walk_secrets(item, f"{path}[{i}]")
            names.update(n2)
            errors.extend(e2)
    elif isinstance(node, str):
        for m in EXPR_RE.finditer(node):
            expr = m.group(1)
            for sm in SECRETS_TOKEN_RE.finditer(expr):
                # Reject property access on an outer object like foo.secrets.
                before = expr[:sm.start()].rstrip()
                if before.endswith("."):
                    continue
                tail = expr[sm.start():]
                dm = SECRET_DOT_RE.match(tail)
                if not dm:
                    errors.append(f"{path}: secret reference must use secrets.<NAME>, got {expr.strip()!r}")
                    continue
                sname = dm.group(1)
                if not SECRET_NAME_RE.match(sname):
                    errors.append(f"{path}: secret name {sname!r} must match [A-Z_][A-Z0-9_]*")
                    continue
                if sname != "GITHUB_TOKEN":
                    names.add(sname)
    return names, errors


def _steps_text(job: dict[str, Any]) -> str:
    parts: list[str] = []
    for step in job.get("steps") or []:
        if isinstance(step, dict):
            for key in ("uses", "run", "name"):
                val = step.get(key)
                if isinstance(val, str):
                    parts.append(val)
            with_map = step.get("with")
            if isinstance(with_map, dict):
                for val in with_map.values():
                    if isinstance(val, str):
                        parts.append(val)
    return "\n".join(parts)


def _check_permissions(doc: dict[str, Any]) -> list[str]:
    errors: list[str] = []
    jobs = doc.get("jobs")
    if not isinstance(jobs, dict) or not jobs:
        return ["workflow has no jobs"]

    top_perms = doc.get("permissions")
    all_steps_text = "\n".join(_steps_text(j) for j in jobs.values() if isinstance(j, dict))

    def check_perm_map(perms: Any, where: str, ctx_text: str) -> None:
        if isinstance(perms, str):
            if perms in ("write-all", "read-all"):
                errors.append(f"{where}: '{perms}' is refused; list only the permissions used")
            else:
                errors.append(f"{where}: invalid permissions value {perms!r}")
            return
        if not isinstance(perms, dict):
            errors.append(f"{where}: permissions must be a mapping")
            return
        for scope, level in perms.items():
            if scope not in VALID_SCOPES:
                errors.append(f"{where}: unknown permission scope {scope!r}")
                continue
            if level not in ("read", "write", "none"):
                errors.append(f"{where}: invalid permission level {level!r} for {scope}")
                continue
            if level == "none":
                continue
            if level == "write":
                pat = WRITE_SCOPE_HINTS.get(scope)
                if pat is None or not pat.search(ctx_text):
                    errors.append(f"{where}: unused write permission '{scope}: write'")
            elif level == "read":
                pat = READ_SCOPE_HINTS.get(scope)
                if pat is not None and not pat.search(ctx_text):
                    errors.append(f"{where}: unused read permission '{scope}: read'")

    if top_perms is not None:
        check_perm_map(top_perms, "permissions", all_steps_text)
    for jname, jval in jobs.items():
        if not isinstance(jval, dict):
            errors.append(f"jobs.{jname}: job definition must be a mapping")
            continue
        if "permissions" in jval:
            check_perm_map(jval["permissions"], f"jobs.{jname}.permissions", _steps_text(jval))
        elif top_perms is None:
            errors.append(f"jobs.{jname}: missing permissions declaration")
    return errors


def validate_workflow_security(text: str) -> dict[str, Any]:
    """Validate an untrusted deploy workflow YAML against all Conveyor safety rules."""
    doc = parse_workflow(text)
    errors: list[str] = []
    has_disp, _ = _has_dispatch(_get_on(doc))
    if not has_disp:
        errors.append("missing workflow_dispatch trigger")
    errors.extend(_check_permissions(doc))
    for where, ref in _walk_uses(doc):
        if ref.startswith("./"):
            continue
        if not ACTION_PIN_RE.match(ref):
            errors.append(f"{where}: action {ref!r} is not pinned to a full 40-character commit SHA")
    secret_names, secret_errors = _walk_secrets(doc)
    errors.extend(secret_errors)
    if errors:
        raise YamlError("; ".join(errors))
    return {"ok": True, "secrets": sorted(secret_names)}


def validate_deploy_output(raw_text: str) -> dict[str, Any]:
    """Validate the JSON output of the deploy-workflow writer agent session."""
    text = raw_text.strip()
    # Accept one fenced ```json ... ``` wrapper if the CLI returned Markdown prose around it.
    if not text.startswith("{"):
        m = re.search(r"```(?:json)?\s*(\{.*?\})\s*```", text, re.DOTALL)
        if m:
            text = m.group(1)
    try:
        obj = json.loads(text)
    except json.JSONDecodeError as e:
        raise YamlError(f"agent output is not valid JSON: {e.msg}") from e
    if not isinstance(obj, dict):
        raise YamlError("agent output must be a JSON object")
    status = obj.get("status")
    summary = obj.get("summary")
    if status not in ("ok", "no_target"):
        raise YamlError(f"agent output status must be 'ok' or 'no_target', got {status!r}")
    if not isinstance(summary, str) or not summary.strip():
        raise YamlError("agent output summary is missing or empty")
    raw_secrets = obj.get("secrets", [])
    if not isinstance(raw_secrets, list) or not all(isinstance(s, str) and SECRET_NAME_RE.match(s) for s in raw_secrets):
        raise YamlError("agent output secrets must be an array of UPPER_SNAKE_CASE names")
    workflow = obj.get("workflow", "")
    if status == "no_target":
        if isinstance(workflow, str) and workflow.strip():
            raise YamlError("agent reported no_target but still returned a workflow")
        return {"status": "no_target", "summary": summary.strip(), "secrets": [], "workflow": ""}
    if not isinstance(workflow, str) or not workflow.strip():
        raise YamlError("agent output workflow YAML is missing or empty")
    checked = validate_workflow_security(workflow)
    # Authoritative secret list comes from the YAML itself; refuse if agent claims a bad/different list?
    # Include union of valid extracted secrets so no secret referenced in YAML can ever be omitted.
    all_secrets = sorted((set(checked["secrets"]) | set(raw_secrets)) - {"GITHUB_TOKEN"})
    return {
        "status": "ok",
        "summary": summary.strip(),
        "secrets": all_secrets,
        "workflow": workflow if workflow.endswith("\n") else workflow + "\n",
    }


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print("usage: ghchecks_yaml.py <inspect|patch-use|validate-deploy|validate-file> [args]", file=sys.stderr)
        return 2
    cmd = argv[1]
    raw = sys.stdin.read()
    try:
        if cmd == "inspect":
            fallback = argv[2] if len(argv) > 2 else ""
            print(json.dumps(inspect_workflow(raw, fallback)))
        elif cmd == "patch-use":
            wf_path = argv[2] if len(argv) > 2 else "workflow.yml"
            purpose = argv[3] if len(argv) > 3 else "card"
            patched, changed, info = patch_use(raw, purpose)
            diff = ""
            if changed:
                diff = "".join(
                    difflib.unified_diff(
                        raw.splitlines(keepends=True),
                        patched.splitlines(keepends=True),
                        fromfile=f"a/{wf_path}",
                        tofile=f"b/{wf_path}",
                    )
                )
            print(json.dumps({"changed": changed, "info": info, "diff": diff, "content": patched}))
        elif cmd == "validate-deploy":
            print(json.dumps(validate_deploy_output(raw)))
        elif cmd == "validate-file":
            print(json.dumps(validate_workflow_security(raw)))
        elif cmd == "secrets":
            doc = parse_workflow(raw)
            names, errs = _walk_secrets(doc)
            if errs:
                raise YamlError("; ".join(errs))
            print(json.dumps(sorted(names)))
        else:
            print(f"unknown subcommand: {cmd}", file=sys.stderr)
            return 2
    except YamlError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
