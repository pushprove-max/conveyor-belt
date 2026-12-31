# SPDX-License-Identifier: Apache-2.0
"""Bidirectional Atlassian Document Format (ADF v1) <-> Markdown codec for Jira Cloud."""
from __future__ import annotations

import re
from collections.abc import Mapping
from typing import Any

_HEADING_RE = re.compile(r"^(#{1,6})\s+(.+?)\s*$")
_FENCE_RE = re.compile(r"^(`{3,}|~{3,})([^\s`~]*)\s*$")
_BULLET_RE = re.compile(r"^([ \t]*)[-*+]\s+(.*)$")
_ORDERED_RE = re.compile(r"^([ \t]*)(\d+)[.)]\s+(.*)$")
_QUOTE_RE = re.compile(r"^>\s?(.*)$")
_RULE_RE = re.compile(r"^(?:---+|\*\*\*+|___+)\s*$")

_INLINE_RE = re.compile(
    r"(?P<code>`[^`]+`)"
    r"|(?P<link>\[(?P<ltext>[^\]]+)\]\((?P<lurl>[^)\s]+)\))"
    r"|(?P<bold>\*\*(?P<btext>.+?)\*\*)"
    r"|(?P<strike>~~(?P<stext>.+?)~~)"
    r"|(?P<em_star>\*(?P<etext>[^*]+)\*)"
)
_SAFE_LINK_PREFIXES = ("http://", "https://", "mailto:")


def _is_safe_url(url: str) -> bool:
    low = url.strip().lower()
    return low.startswith(_SAFE_LINK_PREFIXES)


def _text_node(text: str, marks: list[dict[str, Any]] | None = None) -> dict[str, Any]:
    node: dict[str, Any] = {"type": "text", "text": text}
    if marks:
        node["marks"] = marks
    return node


def _parse_inline(text: str) -> list[dict[str, Any]]:
    if not text:
        return []
    nodes: list[dict[str, Any]] = []
    pos = 0
    for match in _INLINE_RE.finditer(text):
        if match.start() > pos:
            nodes.append(_text_node(text[pos:match.start()]))
        if match.group("code") is not None:
            nodes.append(_text_node(match.group("code")[1:-1], [{"type": "code"}]))
        elif match.group("link") is not None:
            ltext, lurl = match.group("ltext"), match.group("lurl")
            if _is_safe_url(lurl):
                nodes.append(_text_node(ltext, [{"type": "link", "attrs": {"href": lurl}}]))
            else:
                nodes.append(_text_node(match.group("link")))
        elif match.group("bold") is not None:
            nodes.append(_text_node(match.group("btext"), [{"type": "strong"}]))
        elif match.group("strike") is not None:
            nodes.append(_text_node(match.group("stext"), [{"type": "strike"}]))
        elif match.group("em_star") is not None:
            nodes.append(_text_node(match.group("etext"), [{"type": "em"}]))
        pos = match.end()
    if pos < len(text):
        nodes.append(_text_node(text[pos:]))
    return nodes


def _paragraph_from_lines(lines: list[str]) -> dict[str, Any]:
    content: list[dict[str, Any]] = []
    for idx, line in enumerate(lines):
        if idx > 0:
            content.append({"type": "hardBreak"})
        content.extend(_parse_inline(line))
    return {"type": "paragraph", "content": content}


def _consume_code_block(lines: list[str], start: int, fence: str, lang: str) -> tuple[dict[str, Any], int]:
    marker = fence[0]
    min_len = len(fence)
    close_re = re.compile(rf"^{re.escape(marker)}{{{min_len},}}\s*$")
    body_lines: list[str] = []
    idx = start + 1
    while idx < len(lines):
        if close_re.match(lines[idx]):
            idx += 1
            break
        body_lines.append(lines[idx])
        idx += 1
    node: dict[str, Any] = {"type": "codeBlock"}
    if lang:
        node["attrs"] = {"language": lang}
    code_text = "\n".join(body_lines)
    if code_text:
        node["content"] = [{"type": "text", "text": code_text}]
    return node, idx


def _indent_width(prefix: str) -> int:
    return len(prefix.expandtabs(2))


def _consume_list(lines: list[str], start: int, *, ordered: bool, base_indent: int) -> tuple[dict[str, Any], int]:
    pattern = _ORDERED_RE if ordered else _BULLET_RE
    items: list[dict[str, Any]] = []
    idx = start
    first_order: int | None = None
    while idx < len(lines):
        match = pattern.match(lines[idx])
        if not match:
            break
        indent = _indent_width(match.group(1))
        if indent < base_indent:
            break
        if indent > base_indent:
            break
        if ordered and first_order is None:
            first_order = int(match.group(2))
        text = match.group(3) if ordered else match.group(2)
        item_content: list[dict[str, Any]] = [_paragraph_from_lines([text])]
        idx += 1
        while idx < len(lines):
            b_sub = _BULLET_RE.match(lines[idx])
            o_sub = _ORDERED_RE.match(lines[idx])
            if b_sub and _indent_width(b_sub.group(1)) > base_indent:
                sub_node, idx = _consume_list(lines, idx, ordered=False, base_indent=_indent_width(b_sub.group(1)))
                item_content.append(sub_node)
                continue
            if o_sub and _indent_width(o_sub.group(1)) > base_indent:
                sub_node, idx = _consume_list(lines, idx, ordered=True, base_indent=_indent_width(o_sub.group(1)))
                item_content.append(sub_node)
                continue
            break
        items.append({"type": "listItem", "content": item_content})
    node: dict[str, Any] = {"type": "orderedList" if ordered else "bulletList", "content": items}
    if ordered and first_order is not None and first_order != 1:
        node["attrs"] = {"order": first_order}
    return node, idx


def markdown_to_adf(text: str) -> dict[str, Any]:
    """Convert Markdown text into an ADF v1 document preserving structure and Conveyor control lines."""
    if not text:
        return {"type": "doc", "version": 1, "content": []}
    lines = text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    content: list[dict[str, Any]] = []
    idx = 0
    while idx < len(lines):
        line = lines[idx]
        if not line.strip():
            idx += 1
            continue
        fence_match = _FENCE_RE.match(line)
        if fence_match:
            node, idx = _consume_code_block(lines, idx, fence_match.group(1), fence_match.group(2))
            content.append(node)
            continue
        heading_match = _HEADING_RE.match(line)
        if heading_match:
            level = len(heading_match.group(1))
            content.append({
                "type": "heading",
                "attrs": {"level": level},
                "content": _parse_inline(heading_match.group(2)),
            })
            idx += 1
            continue
        if _RULE_RE.match(line):
            content.append({"type": "rule"})
            idx += 1
            continue
        quote_match = _QUOTE_RE.match(line)
        if quote_match:
            qlines: list[str] = []
            while idx < len(lines):
                qm = _QUOTE_RE.match(lines[idx])
                if not qm:
                    break
                qlines.append(qm.group(1))
                idx += 1
            content.append({"type": "blockquote", "content": markdown_to_adf("\n".join(qlines))["content"]})
            continue
        bullet_match = _BULLET_RE.match(line)
        if bullet_match:
            node, idx = _consume_list(lines, idx, ordered=False, base_indent=_indent_width(bullet_match.group(1)))
            content.append(node)
            continue
        ordered_match = _ORDERED_RE.match(line)
        if ordered_match:
            node, idx = _consume_list(lines, idx, ordered=True, base_indent=_indent_width(ordered_match.group(1)))
            content.append(node)
            continue
        para_lines: list[str] = []
        while idx < len(lines):
            cur = lines[idx]
            if (
                not cur.strip()
                or _FENCE_RE.match(cur)
                or _HEADING_RE.match(cur)
                or _RULE_RE.match(cur)
                or _QUOTE_RE.match(cur)
                or _BULLET_RE.match(cur)
                or _ORDERED_RE.match(cur)
            ):
                break
            para_lines.append(cur)
            idx += 1
        if para_lines:
            content.append(_paragraph_from_lines(para_lines))
    return {"type": "doc", "version": 1, "content": content}


def _apply_marks(text: str, marks: object) -> str:
    if not isinstance(marks, list) or not marks:
        return text
    out = text
    link_href: str | None = None
    for mark in marks:
        if not isinstance(mark, Mapping):
            continue
        mtype = mark.get("type")
        if mtype == "code":
            out = f"`{out}`"
        elif mtype == "strong":
            out = f"**{out}**"
        elif mtype == "em":
            out = f"*{out}*"
        elif mtype == "strike":
            out = f"~~{out}~~"
        elif mtype == "link":
            attrs = mark.get("attrs")
            href = attrs.get("href") if isinstance(attrs, Mapping) else None
            if isinstance(href, str) and href:
                link_href = href
    if link_href is not None:
        out = f"[{out}]({link_href})"
    return out


def _render_inline(nodes: object) -> str:
    if not isinstance(nodes, list):
        return ""
    parts: list[str] = []
    for node in nodes:
        if not isinstance(node, Mapping):
            continue
        ntype = node.get("type")
        if ntype == "text":
            raw = node.get("text")
            if isinstance(raw, str):
                parts.append(_apply_marks(raw, node.get("marks")))
        elif ntype == "hardBreak":
            parts.append("\n")
        elif ntype == "inlineCard":
            attrs = node.get("attrs")
            url = attrs.get("url") if isinstance(attrs, Mapping) else None
            if isinstance(url, str) and url:
                parts.append(url)
        elif ntype == "mention":
            attrs = node.get("attrs")
            label = (attrs.get("text") if isinstance(attrs, Mapping) else None) or ""
            if isinstance(label, str) and label:
                parts.append(label if label.startswith("@") else f"@{label}")
        elif "content" in node:
            parts.append(_render_inline(node.get("content")))
    return "".join(parts)


def _render_list(node: Mapping[str, Any], *, ordered: bool, depth: int) -> str:
    attrs = node.get("attrs")
    start_num = attrs.get("order") if isinstance(attrs, Mapping) and isinstance(attrs.get("order"), int) else 1
    indent = "  " * depth
    lines: list[str] = []
    items = node.get("content")
    if not isinstance(items, list):
        return ""
    for offset, item in enumerate(items):
        if not isinstance(item, Mapping):
            continue
        marker = f"{start_num + offset}." if ordered else "-"
        children = item.get("content")
        if not isinstance(children, list) or not children:
            lines.append(f"{indent}{marker} ")
            continue
        first_written = False
        for child in children:
            if not isinstance(child, Mapping):
                continue
            ctype = child.get("type")
            if ctype in ("bulletList", "orderedList"):
                sub = _render_list(child, ordered=(ctype == "orderedList"), depth=depth + 1)
                if sub:
                    lines.append(sub)
            else:
                rendered = _render_block(child, depth=depth)
                if not first_written:
                    lines.append(f"{indent}{marker} {rendered}")
                    first_written = True
                elif rendered:
                    lines.append(f"{indent}  {rendered}")
    return "\n".join(lines)


def _code_fence(text: str) -> str:
    longest = 0
    for match in re.finditer(r"`+", text):
        longest = max(longest, len(match.group(0)))
    return "`" * max(3, longest + 1)


def _render_block(node: Mapping[str, Any], *, depth: int = 0) -> str:
    ntype = node.get("type")
    if ntype == "heading":
        attrs = node.get("attrs")
        raw_lvl = attrs.get("level") if isinstance(attrs, Mapping) else 1
        lvl = raw_lvl if isinstance(raw_lvl, int) and 1 <= raw_lvl <= 6 else 1
        return f"{'#' * lvl} {_render_inline(node.get('content'))}"
    if ntype == "paragraph":
        return _render_inline(node.get("content"))
    if ntype == "codeBlock":
        attrs = node.get("attrs")
        lang = attrs.get("language") if isinstance(attrs, Mapping) and isinstance(attrs.get("language"), str) else ""
        text = _render_inline(node.get("content"))
        fence = _code_fence(text)
        return f"{fence}{lang}\n{text}\n{fence}"
    if ntype == "bulletList":
        return _render_list(node, ordered=False, depth=depth)
    if ntype == "orderedList":
        return _render_list(node, ordered=True, depth=depth)
    if ntype == "blockquote":
        inner = _render_blocks(node.get("content"))
        return "\n".join(f"> {line}" if line else ">" for line in inner.split("\n"))
    if ntype == "rule":
        return "---"
    if isinstance(node.get("content"), list):
        return _render_blocks(node["content"])
    if isinstance(node.get("text"), str):
        return node["text"]
    return ""


def _render_blocks(nodes: object) -> str:
    if not isinstance(nodes, list):
        return ""
    blocks = [_render_block(node) for node in nodes if isinstance(node, Mapping)]
    return "\n\n".join(b for b in blocks if b != "")


def adf_to_markdown(doc: object) -> str:
    """Convert an ADF document dict (or plain v2 string) into Markdown."""
    if doc is None:
        return ""
    if isinstance(doc, str):
        return doc
    if isinstance(doc, Mapping):
        if doc.get("type") == "doc":
            return _render_blocks(doc.get("content"))
        return _render_block(doc)
    if isinstance(doc, list):
        return _render_blocks(doc)
    return ""
