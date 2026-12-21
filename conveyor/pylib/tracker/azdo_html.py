# SPDX-License-Identifier: Apache-2.0
"""Stdlib HTML-to-Markdown conversion for legacy Azure DevOps work item descriptions."""
from __future__ import annotations

import html.parser
import re
import urllib.parse
from collections.abc import Mapping
from typing import Any

_SAFE_LINK_SCHEMES = frozenset({"http", "https", "mailto"})
_FENCED_CODE_RE = re.compile(r"(^|\n)(`{3,}|~{3,})[^\n]*\n.*?\n\2[ \t]*(?=\n|$)", re.DOTALL)
_HTML_TAG_RE = re.compile(
    r"</?(?:html|body|div|p|br|h[1-6]|ul|ol|li|pre|code|a|strong|b|em|i|span|font|table|tr|td|th|blockquote)\b[^>]*>"
    r"|<!DOCTYPE\b|<!--",
    re.IGNORECASE,
)
_LANG_CLASS_RE = re.compile(r"(?:^|\s)(?:language|lang)-([A-Za-z0-9_+-]+)(?:\s|$)")
_HEADING_TAGS = frozenset({"h1", "h2", "h3", "h4", "h5", "h6"})
_BLOCK_TAGS = frozenset({"p", "div", "blockquote"})


def _norm_newlines(text: str) -> str:
    return text.replace("\r\n", "\n").replace("\r", "\n")


def _fence_for(code: str) -> str:
    longest = max((len(m.group(0)) for m in re.finditer(r"`+", code)), default=0)
    return "`" * max(3, longest + 1)


def _inline_code_md(text: str) -> str:
    if not text:
        return ""
    longest = max((len(m.group(0)) for m in re.finditer(r"`+", text)), default=0)
    delim = "`" * (longest + 1)
    pad = " " if text.startswith("`") or text.endswith("`") else ""
    return f"{delim}{pad}{text}{pad}{delim}"


class _HtmlToMarkdown(html.parser.HTMLParser):
    """Stdlib HTML-to-Markdown converter for legacy Azure DevOps HTML work item descriptions."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self._out: list[str] = []
        self._skip_depth = 0
        self._in_pre = False
        self._pre_buf: list[str] = []
        self._pre_lang = ""
        self._code_buf: list[str] | None = None
        self._link_stack: list[tuple[str | None, list[str]]] = []
        self._list_stack: list[list[Any]] = []
        self._at_line_start = True

    def _active_buf(self) -> list[str]:
        if self._code_buf is not None:
            return self._code_buf
        if self._link_stack:
            return self._link_stack[-1][1]
        return self._out

    def _emit(self, text: str) -> None:
        if not text:
            return
        buf = self._active_buf()
        buf.append(text)
        if buf is self._out:
            self._at_line_start = text.endswith("\n")

    def _ensure_newlines(self, count: int) -> None:
        joined = "".join(self._out)
        if not joined.strip():
            self._out.clear()
            self._at_line_start = True
            return
        stripped = joined.rstrip(" \t")
        trailing = len(stripped) - len(stripped.rstrip("\n"))
        if trailing < count:
            self._out.append("\n" * (count - trailing))
        self._at_line_start = True

    def _emit_block_break(self) -> None:
        if self._in_pre:
            self._pre_buf.append("\n")
        elif not self._link_stack and self._code_buf is None:
            self._ensure_newlines(1 if self._list_stack else 2)

    def _flush_pre(self) -> None:
        code = _norm_newlines("".join(self._pre_buf)).strip("\n")
        lang = self._pre_lang
        self._pre_buf.clear()
        self._pre_lang = ""
        self._in_pre = False
        fence = _fence_for(code)
        self._ensure_newlines(2)
        body = f"{fence}{lang}\n{code}\n{fence}" if code else f"{fence}{lang}\n{fence}"
        self._emit(body)
        self._ensure_newlines(2)

    def _flush_inline_code(self) -> None:
        if self._code_buf is None:
            return
        code_text = _norm_newlines("".join(self._code_buf)).replace("\xa0", " ")
        self._code_buf = None
        self._emit(_inline_code_md(code_text))

    def _flush_link(self) -> None:
        href, label_parts = self._link_stack.pop()
        label = "".join(label_parts).strip()
        if href:
            self._emit(f"[{label or href}]({href})")
        elif label:
            self._emit(label)

    def _start_list_item(self) -> None:
        if not self._list_stack:
            self._list_stack.append(["ul", 0])
        self._ensure_newlines(1)
        kind, idx = self._list_stack[-1]
        idx += 1
        self._list_stack[-1][1] = idx
        indent = "  " * (len(self._list_stack) - 1)
        self._emit(f"{indent}{idx}. " if kind == "ol" else f"{indent}- ")

    def _start_link(self, href_raw: str) -> None:
        href = href_raw.strip()
        parsed = urllib.parse.urlsplit(href) if href else None
        safe_href = href if parsed is not None and (not parsed.scheme or parsed.scheme.lower() in _SAFE_LINK_SCHEMES) else None
        self._link_stack.append((safe_href, []))

    def _start_code(self, class_attr: str) -> None:
        if self._in_pre:
            match = _LANG_CLASS_RE.search(class_attr)
            if match and not self._pre_lang:
                self._pre_lang = match.group(1)
        elif self._code_buf is None:
            self._code_buf = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        t = tag.lower()
        if t in ("script", "style"):
            self._skip_depth += 1
            return
        if self._skip_depth:
            return
        attr_map = {k.lower(): (v or "") for k, v in attrs}
        if t == "pre":
            self._in_pre = True
            self._pre_buf.clear()
            self._pre_lang = ""
        elif t == "code":
            self._start_code(attr_map.get("class", ""))
        elif self._in_pre:
            if t == "br":
                self._pre_buf.append("\n")
        else:
            self._handle_flow_start(t, attr_map)

    def _handle_flow_start(self, t: str, attr_map: dict[str, str]) -> None:
        if t in _HEADING_TAGS:
            self._ensure_newlines(2)
            self._emit("#" * int(t[1]) + " ")
        elif t in _BLOCK_TAGS:
            self._emit_block_break()
            if t == "blockquote":
                self._emit("> ")
        elif t == "br":
            self._emit("\n")
        elif t in ("ul", "ol"):
            self._ensure_newlines(1 if self._list_stack else 2)
            self._list_stack.append([t, 0])
        elif t == "li":
            self._start_list_item()
        elif t in ("strong", "b"):
            self._emit("**")
        elif t in ("em", "i"):
            self._emit("*")
        elif t == "a":
            self._start_link(attr_map.get("href", ""))

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t in ("script", "style"):
            self._skip_depth = max(0, self._skip_depth - 1)
            return
        if self._skip_depth:
            return
        if t == "pre":
            if self._in_pre:
                self._flush_pre()
        elif t == "code" and not self._in_pre:
            self._flush_inline_code()
        elif self._in_pre:
            if t in ("p", "div", "li"):
                self._pre_buf.append("\n")
        else:
            self._handle_flow_end(t)

    def _handle_flow_end(self, t: str) -> None:
        if t in _HEADING_TAGS or t in _BLOCK_TAGS:
            self._emit_block_break()
        elif t in ("ul", "ol"):
            if self._list_stack:
                self._list_stack.pop()
            self._ensure_newlines(1 if self._list_stack else 2)
        elif t == "li":
            self._ensure_newlines(1)
        elif t in ("strong", "b"):
            self._emit("**")
        elif t in ("em", "i"):
            self._emit("*")
        elif t == "a" and self._link_stack:
            self._flush_link()

    def handle_data(self, data: str) -> None:
        if self._skip_depth or not data:
            return
        if self._in_pre:
            self._pre_buf.append(data)
            return
        if self._code_buf is not None:
            self._code_buf.append(data)
            return
        text = re.sub(r"[ \t\r\n]+", " ", data.replace("\xa0", " "))
        buf = self._active_buf()
        if buf is self._out and (self._at_line_start or (buf and buf[-1].endswith((" ", "\n")) and text.startswith(" "))):
            text = text.lstrip(" ")
        if text:
            self._emit(text)

    def get_markdown(self) -> str:
        if self._in_pre:
            self._flush_pre()
        self._flush_inline_code()
        while self._link_stack:
            self._flush_link()
        lines = [line.rstrip(" \t") for line in _norm_newlines("".join(self._out)).split("\n")]
        return re.sub(r"\n{3,}", "\n\n", "\n".join(lines)).strip("\n")


def html_to_markdown(raw_html: str) -> str:
    """Convert legacy Azure DevOps HTML work item text to clean Markdown using stdlib `html.parser`."""
    if not raw_html:
        return ""
    parser = _HtmlToMarkdown()
    parser.feed(_norm_newlines(raw_html))
    parser.close()
    return parser.get_markdown()


def _should_convert_html(body: str, multiline_format: str | None) -> bool:
    if isinstance(multiline_format, str) and multiline_format.strip():
        low = multiline_format.strip().lower()
        if low == "markdown":
            return False
        if low == "html":
            return True
    without_fences = _FENCED_CODE_RE.sub(r"\1", body)
    return _HTML_TAG_RE.search(without_fences) is not None


def _normalize_description(raw_body: object, multiline_format: str | None) -> str:
    if not isinstance(raw_body, str) or not raw_body:
        return ""
    text = _norm_newlines(raw_body)
    return html_to_markdown(text) if _should_convert_html(text, multiline_format) else text


def _description_format(item: Mapping[str, Any]) -> str | None:
    formats = item.get("multilineFieldsFormat")
    if isinstance(formats, Mapping):
        val = formats.get("System.Description")
        if isinstance(val, str):
            return val
    return None
