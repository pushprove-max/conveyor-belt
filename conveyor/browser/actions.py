# SPDX-License-Identifier: Apache-2.0
"""Browser actions, manager-held @e1 accessibility refs, native input hit-testing, and snapshots."""
from __future__ import annotations

import asyncio
import base64
import time
from dataclasses import dataclass
from typing import Any

if __package__:
    from . import cdp as _cdp
else:
    import cdp as _cdp

_INTERACTIVE_ROLES = frozenset({
    'button',
    'link',
    'textbox',
    'searchbox',
    'combobox',
    'listbox',
    'option',
    'checkbox',
    'radio',
    'switch',
    'slider',
    'spinbutton',
    'menuitem',
    'menuitemcheckbox',
    'menuitemradio',
    'tab',
    'treeitem',
    'heading',
})

_NATIVE_INPUT_TYPES = frozenset({
    'date',
    'time',
    'datetime-local',
    'month',
    'week',
    'color',
})
# True when the page can hold a native input. What a script cannot look into counts as one: a frame, and a
# custom element, whose shadow tree can be closed.
_MAY_HAVE_NATIVE_JS = (
    "[...document.querySelectorAll('*')].some((el) => el.shadowRoot || el.localName.includes('-') || el.matches('"
    + ','.join(['select', 'iframe', 'frame', 'object', *(f'input[type="{t}"]' for t in sorted(_NATIVE_INPUT_TYPES))])
    + "'))"
)

_KEY_DEFS: dict[str, tuple[str, int]] = {
    'Enter': ('Enter', 13),
    'Tab': ('Tab', 9),
    'Escape': ('Escape', 27),
    'Esc': ('Escape', 27),
    'Backspace': ('Backspace', 8),
    'Delete': ('Delete', 46),
    'Space': ('Space', 32),
    ' ': ('Space', 32),
    'ArrowUp': ('ArrowUp', 38),
    'ArrowDown': ('ArrowDown', 40),
    'ArrowLeft': ('ArrowLeft', 37),
    'ArrowRight': ('ArrowRight', 39),
    'Home': ('Home', 36),
    'End': ('End', 35),
    'PageUp': ('PageUp', 33),
    'PageDown': ('PageDown', 34),
}


class StaleRefError(ValueError):
    """Raised when an @eN reference is unknown, invalidated by navigation, or detached."""


@dataclass
class RefEntry:
    ref: str
    target_id: str
    frame_id: str
    doc_gen: int
    backend_node_id: int
    role: str
    name: str
    tag: str = ''
    input_type: str = ''


class RefTable:
    """Stores manager-held @e1 accessibility refs scoped to (target, frame, docGen, backendDOMNodeId)."""

    def __init__(self) -> None:
        self._refs: dict[str, dict[str, RefEntry]] = {}  # target_id -> {ref: RefEntry}
        self._next_id = 0

    def clear_target(self, target_id: str) -> None:
        self._refs.pop(target_id, None)

    def replace_target(self, target_id: str, entries: list[RefEntry]) -> None:
        self._refs[target_id] = {e.ref: e for e in entries}

    def alloc_ref(self) -> str:
        self._next_id += 1
        return f'@e{self._next_id}'

    def resolve(self, ref: str, client: _cdp.CDPClient, target_id: str | None = None) -> RefEntry:
        if not ref.startswith('@'):
            raise TypeError(f'not an accessibility ref: {ref!r}')
        found: RefEntry | None = None
        if target_id and target_id in self._refs:
            found = self._refs[target_id].get(ref)
        else:
            for mapping in self._refs.values():
                if ref in mapping:
                    found = mapping[ref]
                    break
        if found is None:
            raise StaleRefError(f'unknown ref {ref}; run snapshot first')
        target = client.targets.get(found.target_id)
        if target is None:
            self._refs.pop(found.target_id, None)
            raise StaleRefError(f'stale ref {ref}: tab {found.target_id} was closed; run snapshot again')
        if target.doc_gen != found.doc_gen:
            raise StaleRefError(
                f'stale ref {ref}: document changed (docGen {found.doc_gen} -> {target.doc_gen}); run snapshot again'
            )
        if target.frame_id and found.frame_id and target.frame_id != found.frame_id:
            raise StaleRefError(f'stale ref {ref}: frame changed; run snapshot again')
        return found


def _ax_val(node: dict[str, Any], key: str) -> str:
    raw = node.get(key)
    if isinstance(raw, dict):
        val = raw.get('value')
        return '' if val is None else str(val)
    return '' if raw is None else str(raw)


def _format_snapshot_text(nodes: list[dict[str, Any]], title: str, url: str) -> str:
    lines = [f'# {title or "(untitled)"} — {url or "about:blank"}']
    for n in nodes:
        label = f' "{n["name"]}"' if n.get('name') else ''
        val = f' value="{n["value"]}"' if n.get('value') not in ('', None) else ''
        lines.append(f'{n["ref"]} {n["role"]}{label}{val}')
    return '\n'.join(lines)


def _is_ref(target: Any) -> bool:
    return isinstance(target, str) and target.startswith('@e') and target[2:].isdigit()


class BrowserController:
    """High-level browser command runner backed by a single CDPClient."""

    def __init__(self, client: _cdp.CDPClient) -> None:
        self.client = client
        self.refs = RefTable()
        self.client.on_event('Page.frameNavigated', self._on_nav)
        self.client.on_event('DOM.documentUpdated', self._on_doc_updated)
        self.client.on_event('Target.targetDestroyed', self._on_target_destroyed)

    def _on_nav(self, _method: str, params: dict[str, Any], target_id: str | None) -> None:
        frame = params.get('frame') or {}
        if target_id and not frame.get('parentId'):
            self.refs.clear_target(target_id)

    def _on_doc_updated(self, _method: str, _params: dict[str, Any], target_id: str | None) -> None:
        if target_id:
            self.refs.clear_target(target_id)

    def _on_target_destroyed(self, _method: str, params: dict[str, Any], _target_id: str | None) -> None:
        tid = params.get('targetId', '')
        if tid:
            self.refs.clear_target(tid)

    async def _active_session(self, target_id: str | None = None) -> tuple[_cdp.TargetState, str]:
        return await self.client.ensure_session(target_id)

    def _find_target_id(self, selector: str | int) -> str:
        pages = self.client.page_targets()
        if isinstance(selector, int) or (isinstance(selector, str) and selector.isdigit()):
            idx = int(selector)
            if idx < 0 or idx >= len(pages):
                raise ValueError(f'tab index {idx} out of range (0..{max(0, len(pages) - 1)})')
            return pages[idx].target_id
        s = str(selector)
        if s in self.client.targets:
            return s
        matches = [p.target_id for p in pages if p.target_id.startswith(s)]
        if len(matches) == 1:
            return matches[0]
        if len(matches) > 1:
            raise ValueError(f'ambiguous tab prefix {s!r}: matches {matches}')
        raise ValueError(f'tab not found: {s!r}')

    async def open_url(self, url: str) -> dict[str, Any]:
        if '://' not in url and url != 'about:blank':
            url = 'http://' + url
        st, sid = await self._active_session()
        self.refs.clear_target(st.target_id)
        res = await self.client.send('Page.navigate', {'url': url}, session_id=sid)
        st.url = url
        st.frame_id = res.get('frameId', st.frame_id)
        st.doc_gen += 1
        return {'targetId': st.target_id, 'url': url, 'frameId': st.frame_id, 'docGen': st.doc_gen}

    async def new_tab(self, url: str = 'about:blank') -> dict[str, Any]:
        res = await self.client.send('Target.createTarget', {'url': url})
        tid = res['targetId']
        self.client._upsert_target({'targetId': tid, 'type': 'page', 'url': url})
        self.client.active_target_id = tid
        st, _ = await self.client.ensure_session(tid)
        await self.client.screencast.restart_if_active()
        return {'targetId': st.target_id, 'url': st.url or url, 'active': True}

    async def list_tabs(self) -> dict[str, Any]:
        pages = self.client.page_targets()
        tabs = []
        for idx, p in enumerate(pages):
            tabs.append({
                'index': idx,
                'targetId': p.target_id,
                'title': p.title,
                'url': p.url,
                'openerId': p.opener_id,
                'active': p.target_id == self.client.active_target_id,
                'docGen': p.doc_gen,
            })
        return {'tabs': tabs, 'activeTargetId': self.client.active_target_id}

    async def switch_tab(self, selector: str | int) -> dict[str, Any]:
        tid = self._find_target_id(selector)
        self.client.active_target_id = tid
        st, _ = await self.client.ensure_session(tid)
        try:
            await self.client.send('Target.activateTarget', {'targetId': tid})
        except _cdp.CDPError:
            pass
        await self.client.screencast.restart_if_active()
        return {'targetId': st.target_id, 'title': st.title, 'url': st.url, 'active': True}

    async def close_tab(self, selector: str | int | None = None) -> dict[str, Any]:
        tid = self._find_target_id(selector) if selector is not None else self.client.active_target_id
        if not tid:
            raise ValueError('no active tab to close')
        await self.client.send('Target.closeTarget', {'targetId': tid})
        self.refs.clear_target(tid)
        removed = self.client.targets.pop(tid, None)
        if removed and removed.session_id:
            self.client.sessions.pop(removed.session_id, None)
        if self.client.active_target_id == tid:
            pages = self.client.page_targets()
            self.client.active_target_id = pages[0].target_id if pages else None
            if self.client.active_target_id:
                await self.client.screencast.restart_if_active()
        return {'closedTargetId': tid, 'activeTargetId': self.client.active_target_id}

    async def back(self) -> dict[str, Any]:
        return await self._history_step(-1)

    async def forward(self) -> dict[str, Any]:
        return await self._history_step(1)

    async def _history_step(self, delta: int) -> dict[str, Any]:
        st, sid = await self._active_session()
        hist = await self.client.send('Page.getNavigationHistory', session_id=sid)
        idx = int(hist.get('currentIndex', 0)) + delta
        entries = hist.get('entries') or []
        if idx < 0 or idx >= len(entries):
            return {'moved': False, 'targetId': st.target_id, 'url': st.url}
        entry = entries[idx]
        await self.client.send('Page.navigateToHistoryEntry', {'entryId': entry['id']}, session_id=sid)
        self.refs.clear_target(st.target_id)
        st.doc_gen += 1
        st.url = entry.get('url', st.url)
        return {'moved': True, 'targetId': st.target_id, 'url': st.url, 'docGen': st.doc_gen}

    async def reload(self) -> dict[str, Any]:
        st, sid = await self._active_session()
        self.refs.clear_target(st.target_id)
        await self.client.send('Page.reload', session_id=sid)
        st.doc_gen += 1
        return {'reloaded': True, 'targetId': st.target_id, 'docGen': st.doc_gen}

    async def snapshot(self, target_id: str | None = None) -> dict[str, Any]:
        st, sid = await self._active_session(target_id)
        res = await self.client.send('Accessibility.getFullAXTree', session_id=sid)
        raw_nodes = res.get('nodes') or []
        ref_entries: list[RefEntry] = []
        out_nodes: list[dict[str, Any]] = []
        for ax in raw_nodes:
            if ax.get('ignored'):
                continue
            backend_id = ax.get('backendDOMNodeId')
            if not isinstance(backend_id, int):
                continue
            role = _ax_val(ax, 'role').lower()
            name = _ax_val(ax, 'name')
            value = _ax_val(ax, 'value')
            if role not in _INTERACTIVE_ROLES:
                continue
            ref = self.refs.alloc_ref()
            entry = RefEntry(
                ref=ref,
                target_id=st.target_id,
                frame_id=st.frame_id,
                doc_gen=st.doc_gen,
                backend_node_id=backend_id,
                role=role,
                name=name,
            )
            ref_entries.append(entry)
            out_nodes.append({
                'ref': ref,
                'role': role,
                'name': name,
                'value': value,
                'backendDOMNodeId': backend_id,
            })
        self.refs.replace_target(st.target_id, ref_entries)
        text = _format_snapshot_text(out_nodes, st.title, st.url)
        return {
            'targetId': st.target_id,
            'frameId': st.frame_id,
            'docGen': st.doc_gen,
            'url': st.url,
            'title': st.title,
            'nodes': out_nodes,
            'text': text,
        }

    async def _resolve_backend_node(self, target: str, target_id: str | None = None) -> tuple[_cdp.TargetState, str, int, str | None]:
        if _is_ref(target):
            entry = self.refs.resolve(target, self.client, target_id=target_id)
            st, sid = await self._active_session(entry.target_id)
            return st, sid, entry.backend_node_id, entry.ref
        st, sid = await self._active_session(target_id)
        doc = await self.client.send('DOM.getDocument', {'depth': 1}, session_id=sid)
        root_id = doc.get('root', {}).get('nodeId')
        if not root_id:
            raise RuntimeError('document root unavailable')
        q = await self.client.send('DOM.querySelector', {'nodeId': root_id, 'selector': target}, session_id=sid)
        node_id = q.get('nodeId') or 0
        if not node_id:
            raise ValueError(f'element not found for selector: {target!r}')
        desc = await self.client.send('DOM.describeNode', {'nodeId': node_id}, session_id=sid)
        backend_id = desc.get('node', {}).get('backendNodeId')
        if not isinstance(backend_id, int):
            raise TypeError(f'cannot resolve backend node for selector: {target!r}')
        return st, sid, backend_id, None

    async def _resolve_object_id(self, sid: str, backend_node_id: int, ref_label: str | None = None) -> str:
        try:
            resolved = await self.client.send('DOM.resolveNode', {'backendNodeId': backend_node_id}, session_id=sid)
        except _cdp.CDPError as exc:
            if ref_label:
                raise StaleRefError(f'stale ref {ref_label}: element no longer exists ({exc})') from exc
            raise
        obj_id = resolved.get('object', {}).get('objectId')
        if not obj_id:
            if ref_label:
                raise StaleRefError(f'stale ref {ref_label}: element could not be resolved; run snapshot again')
            raise ValueError('could not resolve DOM node to JS object')
        return obj_id

    async def _node_center(self, sid: str, backend_node_id: int, ref_label: str | None = None) -> tuple[float, float]:
        try:
            await self.client.send('DOM.scrollIntoViewIfNeeded', {'backendNodeId': backend_node_id}, session_id=sid)
        except _cdp.CDPError as exc:
            if ref_label:
                raise StaleRefError(f'stale ref {ref_label}: node gone ({exc})') from exc
        try:
            quads = await self.client.send('DOM.getContentQuads', {'backendNodeId': backend_node_id}, session_id=sid)
            qlist = quads.get('quads') or []
            if qlist and len(qlist[0]) >= 8:
                q = qlist[0]
                cx = sum(q[i] for i in (0, 2, 4, 6)) / 4.0
                cy = sum(q[i] for i in (1, 3, 5, 7)) / 4.0
                return cx, cy
        except _cdp.CDPError as exc:
            if ref_label:
                raise StaleRefError(f'stale ref {ref_label}: node detached ({exc})') from exc
        try:
            box = await self.client.send('DOM.getBoxModel', {'backendNodeId': backend_node_id}, session_id=sid)
            content = box.get('model', {}).get('content') or []
            if len(content) >= 8:
                cx = sum(content[i] for i in (0, 2, 4, 6)) / 4.0
                cy = sum(content[i] for i in (1, 3, 5, 7)) / 4.0
                return cx, cy
        except _cdp.CDPError as exc:
            if ref_label:
                raise StaleRefError(f'stale ref {ref_label}: box model unavailable ({exc})') from exc
        raise ValueError(f'element {ref_label or backend_node_id} has no visible layout box')

    async def may_have_native_input(self, sid: str) -> bool:
        """Return False only when the page says that no element in it can be a native input."""
        res = await self.client.send(
            'Runtime.evaluate', {'expression': _MAY_HAVE_NATIVE_JS, 'returnByValue': True}, session_id=sid,
        )
        return (res.get('result') or {}).get('value') is not False

    async def hit_test_native_input(
        self,
        sid: str,
        x: float,
        y: float,
        *,
        backend_node_id: int | None = None,
    ) -> dict[str, Any] | None:
        """Inspect the element at (x, y) or backend_node_id for native select/date/time/color inputs."""
        bid = backend_node_id
        if bid is None:
            try:
                hit = await self.client.send(
                    'DOM.getNodeForLocation',
                    {'x': round(x), 'y': round(y), 'includeUserAgentShadowDOM': False},
                    session_id=sid,
                )
                bid = hit.get('backendNodeId')
            except _cdp.CDPError:
                return None
        if not isinstance(bid, int):
            return None
        try:
            desc = await self.client.send('DOM.describeNode', {'backendNodeId': bid}, session_id=sid)
        except _cdp.CDPError:
            return None
        node = desc.get('node') or {}
        tag = str(node.get('nodeName', '')).lower()
        raw_attrs = node.get('attributes') or []
        attrs = {raw_attrs[i].lower(): raw_attrs[i + 1] for i in range(0, len(raw_attrs) - 1, 2)}
        if tag == 'select':
            info: dict[str, Any] = {'nativeInput': True, 'kind': 'select', 'backendDOMNodeId': bid, 'options': [], 'value': ''}
            try:
                obj_id = await self._resolve_object_id(sid, bid)
                res = await self.client.send(
                    'Runtime.callFunctionOn',
                    {
                        'objectId': obj_id,
                        'functionDeclaration': (
                            'function() { return { value: this.value, '
                            'options: Array.from(this.options || []).map(o => '
                            '({ value: o.value, label: o.text, selected: o.selected, disabled: o.disabled })) }; }'
                        ),
                        'returnByValue': True,
                    },
                    session_id=sid,
                )
                val = res.get('result', {}).get('value')
                if isinstance(val, dict):
                    info['value'] = val.get('value', '')
                    info['options'] = val.get('options') or []
            except _cdp.CDPError:
                pass
            return info
        if tag == 'input':
            itype = attrs.get('type', 'text').lower()
            if itype in _NATIVE_INPUT_TYPES:
                return {
                    'nativeInput': True,
                    'kind': itype,
                    'backendDOMNodeId': bid,
                    'value': attrs.get('value', ''),
                }
        return None

    async def click(
        self,
        target: str | dict[str, Any],
        *,
        button: str = 'left',
        click_count: int = 1,
    ) -> dict[str, Any]:
        if isinstance(target, dict) and 'x' in target and 'y' in target:
            st, sid = await self._active_session()
            x, y = float(target['x']), float(target['y'])
            native = await self.hit_test_native_input(sid, x, y)
            if native is not None:
                return {'clicked': True, 'x': x, 'y': y, 'targetId': st.target_id, **native}
        else:
            st, sid, bid, ref_label = await self._resolve_backend_node(str(target))
            x, y = await self._node_center(sid, bid, ref_label)
            native = await self.hit_test_native_input(sid, x, y, backend_node_id=bid)
            if native is not None:
                return {'clicked': True, 'x': x, 'y': y, 'targetId': st.target_id, **native}
        await self.client.send(
            'Input.dispatchMouseEvent',
            {'type': 'mouseMoved', 'x': x, 'y': y},
            session_id=sid,
        )
        await self.client.send(
            'Input.dispatchMouseEvent',
            {'type': 'mousePressed', 'x': x, 'y': y, 'button': button, 'clickCount': click_count},
            session_id=sid,
        )
        await self.client.send(
            'Input.dispatchMouseEvent',
            {'type': 'mouseReleased', 'x': x, 'y': y, 'button': button, 'clickCount': click_count},
            session_id=sid,
        )
        return {'clicked': True, 'x': x, 'y': y, 'targetId': st.target_id, 'nativeInput': False}

    async def fill(self, target: str, value: str) -> dict[str, Any]:
        st, sid, bid, ref_label = await self._resolve_backend_node(target)
        obj_id = await self._resolve_object_id(sid, bid, ref_label)
        res = await self.client.send(
            'Runtime.callFunctionOn',
            {
                'objectId': obj_id,
                'functionDeclaration': (
                    'function(v) { this.focus(); '
                    'if ("value" in this) { this.value = v; } else { this.textContent = v; } '
                    'this.dispatchEvent(new Event("input", { bubbles: true })); '
                    'this.dispatchEvent(new Event("change", { bubbles: true })); '
                    'return { value: ("value" in this) ? this.value : this.textContent }; }'
                ),
                'arguments': [{'value': value}],
                'returnByValue': True,
            },
            session_id=sid,
        )
        return {'filled': True, 'targetId': st.target_id, 'value': res.get('result', {}).get('value', {}).get('value', value)}

    async def type_text(self, text: str, target: str | None = None) -> dict[str, Any]:
        if target:
            st, sid, bid, ref_label = await self._resolve_backend_node(target)
            obj_id = await self._resolve_object_id(sid, bid, ref_label)
            await self.client.send(
                'Runtime.callFunctionOn',
                {'objectId': obj_id, 'functionDeclaration': 'function() { this.focus(); }'},
                session_id=sid,
            )
        else:
            st, sid = await self._active_session()
        await self.client.send('Input.insertText', {'text': text}, session_id=sid)
        return {'typed': True, 'targetId': st.target_id, 'length': len(text)}

    async def press(self, key: str) -> dict[str, Any]:
        st, sid = await self._active_session()
        code, vk = _KEY_DEFS.get(key, (f'Key{key.upper()}' if len(key) == 1 and key.isalpha() else key, ord(key[0]) if len(key) == 1 else 0))
        base: dict[str, Any] = {'key': key, 'code': code, 'windowsVirtualKeyCode': vk, 'nativeVirtualKeyCode': vk}
        down = {'type': 'keyDown', **base}
        if len(key) == 1:
            down['text'] = key
        await self.client.send('Input.dispatchKeyEvent', down, session_id=sid)
        await self.client.send('Input.dispatchKeyEvent', {'type': 'keyUp', **base}, session_id=sid)
        return {'pressed': True, 'key': key, 'targetId': st.target_id}

    async def select_option(self, target: str, value: str) -> dict[str, Any]:
        st, sid, bid, ref_label = await self._resolve_backend_node(target)
        obj_id = await self._resolve_object_id(sid, bid, ref_label)
        res = await self.client.send(
            'Runtime.callFunctionOn',
            {
                'objectId': obj_id,
                'functionDeclaration': (
                    'function(want) {'
                    ' if ((this.tagName || "").toLowerCase() !== "select") return { ok: false, error: "element is not a <select>" };'
                    ' const opts = Array.from(this.options || []);'
                    ' const match = opts.find(o => o.value === want || o.text === want);'
                    ' if (!match) return { ok: false, error: "option not found: " + want };'
                    ' this.value = match.value;'
                    ' this.dispatchEvent(new Event("input", { bubbles: true }));'
                    ' this.dispatchEvent(new Event("change", { bubbles: true }));'
                    ' return { ok: true, value: match.value, label: match.text };'
                    '}'
                ),
                'arguments': [{'value': value}],
                'returnByValue': True,
            },
            session_id=sid,
        )
        out = res.get('result', {}).get('value') or {}
        if not out.get('ok'):
            raise ValueError(out.get('error', f'failed to select {value!r}'))
        return {'selected': True, 'targetId': st.target_id, 'value': out.get('value', value), 'label': out.get('label', '')}

    async def scroll(self, direction: str = 'down', amount: int = 500, *, dx: float | None = None, dy: float | None = None) -> dict[str, Any]:
        st, sid = await self._active_session()
        if dx is None and dy is None:
            d = direction.lower()
            if d == 'down':
                dx, dy = 0.0, float(amount)
            elif d == 'up':
                dx, dy = 0.0, -float(amount)
            elif d == 'right':
                dx, dy = float(amount), 0.0
            elif d == 'left':
                dx, dy = -float(amount), 0.0
            else:
                raise ValueError(f'unknown scroll direction: {direction!r}')
        dx_val = float(dx or 0.0)
        dy_val = float(dy or 0.0)
        await self.client.send(
            'Input.dispatchMouseEvent',
            {'type': 'mouseWheel', 'x': 640, 'y': 400, 'deltaX': dx_val, 'deltaY': dy_val},
            session_id=sid,
        )
        return {'scrolled': True, 'targetId': st.target_id, 'deltaX': dx_val, 'deltaY': dy_val}

    async def wait(
        self,
        *,
        selector: str | None = None,
        text: str | None = None,
        ref: str | None = None,
        ms: int | None = None,
        timeout_ms: int = 10000,
    ) -> dict[str, Any]:
        if ms is not None:
            await asyncio.sleep(max(0, ms) / 1000.0)
            return {'waited': True, 'ms': ms}
        deadline = time.monotonic() + (timeout_ms / 1000.0)
        while True:
            if ref is not None:
                entry = self.refs.resolve(ref, self.client)
                st, sid = await self._active_session(entry.target_id)
                await self._resolve_object_id(sid, entry.backend_node_id, entry.ref)
                return {'waited': True, 'ref': ref, 'targetId': st.target_id}
            if selector is not None:
                st, sid = await self._active_session()
                res = await self.client.send(
                    'Runtime.evaluate',
                    {'expression': f'Boolean(document.querySelector({selector!r}))', 'returnByValue': True},
                    session_id=sid,
                )
                if res.get('result', {}).get('value') is True:
                    return {'waited': True, 'selector': selector, 'targetId': st.target_id}
            if text is not None:
                st, sid = await self._active_session()
                res = await self.client.send(
                    'Runtime.evaluate',
                    {'expression': f'(document.body && document.body.innerText || "").includes({text!r})', 'returnByValue': True},
                    session_id=sid,
                )
                if res.get('result', {}).get('value') is True:
                    return {'waited': True, 'text': text, 'targetId': st.target_id}
            if selector is None and text is None and ref is None:
                raise ValueError('wait requires selector, text, ref, or ms')
            if time.monotonic() >= deadline:
                raise TimeoutError(f'wait timed out after {timeout_ms}ms')
            await asyncio.sleep(0.05)

    async def dialog(self, action: str, prompt_text: str | None = None) -> dict[str, Any]:
        act = action.lower()
        if act not in ('accept', 'dismiss'):
            raise ValueError(f'dialog action must be accept or dismiss, got {action!r}')
        st, sid = await self._active_session()
        params: dict[str, Any] = {'accept': act == 'accept'}
        if prompt_text is not None:
            params['promptText'] = prompt_text
        await self.client.send('Page.handleJavaScriptDialog', params, session_id=sid)
        prev = st.open_dialog
        st.open_dialog = None
        return {'handled': True, 'action': act, 'previous': prev, 'targetId': st.target_id}

    async def eval_js(self, expression: str, *, await_promise: bool = True) -> dict[str, Any]:
        st, sid = await self._active_session()
        res = await self.client.send(
            'Runtime.evaluate',
            {
                'expression': expression,
                'returnByValue': True,
                'awaitPromise': await_promise,
            },
            session_id=sid,
        )
        exc = res.get('exceptionDetails')
        if exc:
            raise RuntimeError(exc.get('exception', {}).get('description') or exc.get('text', 'JS exception'))
        return {'targetId': st.target_id, 'result': res.get('result', {})}

    async def screenshot(self, *, fmt: str = 'png', full_page: bool = False) -> bytes:
        _, sid = await self._active_session()
        params: dict[str, Any] = {'format': fmt}
        if full_page:
            params['captureBeyondViewport'] = True
        res = await self.client.send('Page.captureScreenshot', params, session_id=sid)
        return base64.b64decode(res.get('data', ''))
