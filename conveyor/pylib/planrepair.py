# SPDX-License-Identifier: Apache-2.0
"""Repair unescaped quote marks, line breaks, and tabs inside a draft's issues JSON block.

Invoked by plandraftsave() (conveyor/lib/plandraft.sh) only when jq's fromjson refuses a closed
issues block. Reads the block on stdin (no argv limit), prints {"issues": [...], "quotes": n,
"controls": m} with exit 0 on success, or a single-line reason starting with "its issues block "
with exit 3 on refusal.
"""
import json
import sys

MAX_QUOTES = 500
_CTRL_ESCAPES = {"\n": r"\n", "\t": r"\t", "\r": r"\r"}
_REPAIRABLE_MSGS = (
    "Expecting ',' delimiter",
    "Expecting ':' delimiter",
    "Expecting property name enclosed in double quotes",
)


class RepairError(ValueError):
    """Raised when the issues block cannot be repaired into a valid list of issues."""


def _is_unescaped_quote(text: str, index: int) -> bool:
    if text[index] != '"':
        return False
    slashes = 0
    j = index - 1
    while j >= 0 and text[j] == "\\":
        slashes += 1
        j -= 1
    return slashes % 2 == 0


def _last_unescaped_quote(text: str, before: int) -> int:
    pos = text.rfind('"', 0, before)
    while pos >= 0:
        if _is_unescaped_quote(text, pos):
            return pos
        pos = text.rfind('"', 0, pos)
    return -1


def _to_orig_pos(pos: int, insertions: list[int]) -> int:
    idx = pos
    for ins in reversed(insertions):
        if idx > ins:
            idx -= 1
    return max(0, idx)


def _snippet(text: str, pos: int) -> str:
    start = max(0, pos - 30)
    end = min(len(text), pos + 30)
    raw = text[start:end]
    flat = raw.replace("\r", " ").replace("\n", " ").replace("\t", " ")
    if len(flat) > 60:
        flat = flat[:60]
    return flat


def _added_escapes_only(orig: str, cur: str) -> bool:
    i = 0
    j = 0
    n = len(orig)
    m = len(cur)
    while i < n and j < m:
        oc = orig[i]
        cc = cur[j]
        if oc == cc:
            i += 1
            j += 1
        elif cc == "\\" and j + 1 < m and (
            (oc == '"' and cur[j + 1] == '"')
            or (oc in _CTRL_ESCAPES and cur[j + 1] == _CTRL_ESCAPES[oc][1])
        ):
            i += 1
            j += 2
        else:
            return False
    return i == n and j == m


def _skip_ws(text: str, pos: int, end: int) -> int:
    while pos < end and text[pos] in " \t\r\n":
        pos += 1
    return pos


def _object_key_spans(text: str, start: int, end: int) -> tuple[dict[str, tuple[int, int]], tuple[str, int] | None]:
    spans: dict[str, tuple[int, int]] = {}
    decoder = json.JSONDecoder()
    i = _skip_ws(text, start, end)
    if i >= end or text[i] != "{":
        return spans, None
    i += 1
    while i < end:
        i = _skip_ws(text, i, end)
        if i >= end or text[i] == "}":
            break
        if text[i] != '"':
            break
        key_start = i
        key, key_end = decoder.raw_decode(text, i)
        i = _skip_ws(text, key_end, end)
        if i >= end or text[i] != ":":
            break
        val_start = _skip_ws(text, i + 1, end)
        if isinstance(key, str):
            if key in spans:
                return spans, (key, key_start)
            spans[key] = (key_start, val_start)
        _, val_end = decoder.raw_decode(text, val_start)
        i = _skip_ws(text, val_end, end)
        if i < end and text[i] == ",":
            i += 1
        else:
            break
    return spans, None


def _array_spans(text: str) -> list[tuple[int, int]]:
    spans: list[tuple[int, int]] = []
    decoder = json.JSONDecoder()
    end = len(text)
    i = _skip_ws(text, 0, end)
    if i >= end or text[i] != "[":
        return spans
    i += 1
    while i < end:
        i = _skip_ws(text, i, end)
        if i >= end or text[i] == "]":
            break
        elem_start = i
        _, elem_end = decoder.raw_decode(text, i)
        spans.append((elem_start, elem_end))
        i = _skip_ws(text, elem_end, end)
        if i < end and text[i] == ",":
            i += 1
        else:
            break
    return spans


def _error_place(orig: str, cur: str, cur_pos: int, insertions: list[int]) -> tuple[int, int, str]:
    decoder = json.JSONDecoder()
    end = len(cur)
    i = _skip_ws(cur, 0, end)
    orig_pos = min(_to_orig_pos(cur_pos, insertions), len(orig))
    if i >= end or cur[i] != "[":
        line = 1 + orig.count("\n", 0, orig_pos)
        return 0, line, _snippet(orig, orig_pos)
    i += 1
    issue_num = 0
    while i < end:
        i = _skip_ws(cur, i, end)
        if i >= end:
            break
        if cur[i] == "]":
            break
        if issue_num > 0:
            if cur[i] == ",":
                i = _skip_ws(cur, i + 1, end)
            if i >= end:
                break
        elem_start = i
        issue_num += 1
        try:
            _, elem_end = decoder.raw_decode(cur, i)
        except json.JSONDecodeError:
            elem_orig = min(_to_orig_pos(elem_start, insertions), orig_pos)
            line = 1 + orig.count("\n", elem_orig, orig_pos)
            return issue_num, line, _snippet(orig, orig_pos)
        if elem_end > cur_pos:
            elem_orig = min(_to_orig_pos(elem_start, insertions), orig_pos)
            line = 1 + orig.count("\n", elem_orig, orig_pos)
            return issue_num, line, _snippet(orig, orig_pos)
        i = elem_end
    line = 1 + orig.count("\n", 0, orig_pos)
    return issue_num, line, _snippet(orig, orig_pos)


def _fmt_place(issue_num: int, line: int, snippet: str) -> str:
    where = f"issue {issue_num}, line {line}" if issue_num > 0 else f"line {line}"
    return f'{where} ("{snippet}")'


def _validate_issues(data: object, orig: str, cur: str, insertions: list[int]) -> list[dict[str, str]]:
    if not isinstance(data, list):
        raise RepairError(f"its issues block is not a list of issues with title and body at {_fmt_place(0, 1, _snippet(orig, 0))}")
    spans = _array_spans(cur)
    issues: list[dict[str, str]] = []
    for idx, item in enumerate(data):
        issue_num = idx + 1
        elem_start, elem_end = spans[idx] if idx < len(spans) else (0, len(cur))
        elem_orig = min(_to_orig_pos(elem_start, insertions), len(orig))
        if not isinstance(item, dict):
            raise RepairError(
                f"its issues block has a non-object item at {_fmt_place(issue_num, 1, _snippet(orig, elem_orig))}"
            )
        key_spans, dup_key = _object_key_spans(cur, elem_start, elem_end)
        if dup_key is not None:
            key, kpos = dup_key
            korig = min(_to_orig_pos(kpos, insertions), len(orig))
            line = 1 + orig.count("\n", elem_orig, korig)
            raise RepairError(
                f'its issues block has a repeated key ("{key}") at {_fmt_place(issue_num, line, _snippet(orig, korig))}'
            )
        for key in item:
            if key not in ("title", "body"):
                kpos = key_spans[key][0] if key in key_spans else elem_start
                korig = min(_to_orig_pos(kpos, insertions), len(orig))
                line = 1 + orig.count("\n", elem_orig, korig)
                raise RepairError(
                    f'its issues block has a key other than title and body ("{key}") at {_fmt_place(issue_num, line, _snippet(orig, korig))}'
                )
        for req in ("title", "body"):
            if req not in item:
                raise RepairError(
                    f'its issues block is missing "{req}" at {_fmt_place(issue_num, 1, _snippet(orig, elem_orig))}'
                )
            if not isinstance(item[req], str):
                vpos = key_spans[req][1] if req in key_spans else elem_start
                vorig = min(_to_orig_pos(vpos, insertions), len(orig))
                line = 1 + orig.count("\n", elem_orig, vorig)
                raise RepairError(
                    f'its issues block has non-text "{req}" at {_fmt_place(issue_num, line, _snippet(orig, vorig))}'
                )
        issues.append({"title": item["title"], "body": item["body"]})
    return issues


def _fail_parse(orig: str, cur: str, err: json.JSONDecodeError, insertions: list[int], prefix: str = "") -> RepairError:
    is_cutoff = err.msg.startswith("Unterminated string") or err.pos >= len(cur) or not cur[err.pos:].strip()
    issue_num, line, snippet = _error_place(orig, cur, err.pos, insertions)
    if prefix:
        head = prefix
    elif is_cutoff:
        head = "its issues block is cut off"
    else:
        head = "its issues block is not JSON"
    return RepairError(f"{head} at {_fmt_place(issue_num, line, snippet)}: {err.msg}")


def _reject_constant(value: str) -> None:
    raise json.JSONDecodeError(f"Invalid constant {value}", value, 0)


def repair_issues(orig: str) -> tuple[list[dict[str, str]], int, int]:
    """Repair unescaped quotes and raw newlines/tabs inside JSON strings of an issues block."""
    cur = orig
    insertions: list[int] = []
    quotes = 0
    controls = 0
    while True:
        try:
            data = json.loads(cur, parse_constant=_reject_constant)
        except json.JSONDecodeError as err:
            if err.msg.startswith("Invalid control character at") and err.pos < len(cur) and cur[err.pos] in _CTRL_ESCAPES:
                esc = _CTRL_ESCAPES[cur[err.pos]]
                cur = cur[:err.pos] + esc + cur[err.pos + 1:]
                insertions.append(err.pos)
                controls += 1
                continue
            is_cutoff = err.msg.startswith("Unterminated string") or err.pos >= len(cur) or not cur[err.pos:].strip()
            if not is_cutoff and err.msg.startswith(_REPAIRABLE_MSGS):
                if quotes >= MAX_QUOTES:
                    raise _fail_parse(
                        orig, cur, err, insertions,
                        f"its issues block is not JSON after {MAX_QUOTES} quote marks repaired",
                    ) from err
                qpos = _last_unescaped_quote(cur, err.pos)
                if qpos < 0:
                    raise _fail_parse(orig, cur, err, insertions) from err
                cur = cur[:qpos] + "\\" + cur[qpos:]
                insertions.append(qpos)
                quotes += 1
                continue
            raise _fail_parse(orig, cur, err, insertions) from err
        if not _added_escapes_only(orig, cur):
            raise RepairError("its issues block repair altered text outside added backslashes")
        issues = _validate_issues(data, orig, cur, insertions)
        return issues, quotes, controls


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if args:
        sys.stderr.write("planrepair.py takes no arguments and reads the issues block on stdin\n")
        return 64
    text = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
    try:
        issues, quotes, controls = repair_issues(text)
    except RepairError as err:
        sys.stdout.buffer.write((str(err) + "\n").encode("utf-8", "surrogateescape"))
        return 3
    out = json.dumps({"issues": issues, "quotes": quotes, "controls": controls}, ensure_ascii=False)
    sys.stdout.buffer.write((out + "\n").encode("utf-8", "surrogateescape"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
