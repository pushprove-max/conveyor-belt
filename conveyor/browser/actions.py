# SPDX-License-Identifier: Apache-2.0
"""Browser actions, manager-held @e1 accessibility refs, native input hit-testing, and snapshots."""
from __future__ import annotations

import asyncio
import base64
import itertools
import math
import time
from dataclasses import dataclass
from typing import Any

if __package__:
    from . import cdp as _cdp
    from . import hit_geom as _hit_geom
else:
    import cdp as _cdp
    import hit_geom as _hit_geom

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

_MISS = object()
_probe_numbers = itertools.count(1)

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
        self._css_sessions: set[str] = set()
        self.client.on_event('Page.frameNavigated', self._on_nav)
        self.client.on_event('DOM.documentUpdated', self._on_doc_updated)
        self.client.on_event('Target.detachedFromTarget', self._on_target_detached)
        self.client.on_event('Target.targetDestroyed', self._on_target_destroyed)

    def _on_nav(self, _method: str, params: dict[str, Any], target_id: str | None) -> None:
        frame = params.get('frame') or {}
        if target_id and not frame.get('parentId'):
            self.refs.clear_target(target_id)

    def _on_doc_updated(self, _method: str, _params: dict[str, Any], target_id: str | None) -> None:
        if target_id:
            self.refs.clear_target(target_id)

    def _on_target_detached(self, _method: str, params: dict[str, Any], _target_id: str | None) -> None:
        sid = params.get('sessionId', '')
        if sid:
            self._css_sessions.discard(sid)

    def _on_target_destroyed(self, _method: str, params: dict[str, Any], _target_id: str | None) -> None:
        tid = params.get('targetId', '')
        if tid:
            self._css_sessions.intersection_update(self.client.sessions)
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
            self._css_sessions.discard(removed.session_id)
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

    async def reload(self, target_id: str | None = None, *, ignore_cache: bool = False) -> dict[str, Any]:
        if target_id is not None and target_id not in self.client.targets:
            raise ValueError(f'unknown tab {target_id}')
        st, sid = await self._active_session(target_id)
        self.refs.clear_target(st.target_id)
        await self.client.send('Page.reload', {'ignoreCache': True} if ignore_cache else {}, session_id=sid)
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

    async def _resolve_object_id(
        self,
        sid: str,
        backend_node_id: int,
        ref_label: str | None = None,
        *,
        group: str | None = None,
        context_id: int | None = None,
    ) -> str:
        params: dict[str, Any] = {'backendNodeId': backend_node_id}
        if group:
            params['objectGroup'] = group
        if context_id is not None:
            params['executionContextId'] = context_id
        try:
            resolved = await self.client.send('DOM.resolveNode', params, session_id=sid)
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

    async def scroll_may_bring_native_input(self, sid: str, x: float, y: float) -> bool:
        """Return False only when no scroll can bring a native input under (x, y). Raise when that is not known."""
        group = f'native-reach-{next(_probe_numbers)}'  # Its own group: another viewer can probe this tab too.
        try:
            doc = await self.client.send(
                'Runtime.evaluate', {'expression': 'document', 'objectGroup': group}, session_id=sid,
            )
            doc_id = (doc.get('result') or {}).get('objectId')
            # Only this tree shows closed shadow roots: page script cannot see them.
            tree = await self.client.send(
                'DOM.describeNode', {'objectId': doc_id, 'depth': -1, 'pierce': True}, session_id=sid,
            )
            found = _hit_geom.native_input_ids(tree.get('node') or {})
            if not found:
                return found is None
            # Each answer is in before the release below, also when one is an error.
            object_ids = await asyncio.gather(
                *(self._resolve_object_id(sid, bid, group=group) for bid in found), return_exceptions=True,
            )
            for oid in object_ids:
                if isinstance(oid, BaseException):
                    raise oid
            res = await self.client.send(
                'Runtime.callFunctionOn',
                {
                    'objectId': doc_id,
                    'functionDeclaration': _hit_geom.NATIVE_REACH_JS,
                    # Check the whole pixel [floor(x), floor(x) + 1) x [floor(y), floor(y) + 1) containing (x, y).
                    'arguments': [{'value': math.floor(x)}, {'value': math.floor(y)}, *({'objectId': oid} for oid in object_ids)],
                    'returnByValue': True,
                },
                session_id=sid,
            )
        finally:
            await self.client.send('Runtime.releaseObjectGroup', {'objectGroup': group}, session_id=sid)
        reaches = (res.get('result') or {}).get('value')
        if not isinstance(reaches, bool):
            raise TypeError(f"the page gave no answer: {(res.get('exceptionDetails') or {}).get('text', reaches)}")
        return reaches

    async def _isolated_context_id(self, sid: str, frame_id: str) -> int:
        res = await self.client.send(
            'Page.createIsolatedWorld',
            {'frameId': frame_id, 'worldName': _hit_geom.HIT_TEST_WORLD},
            session_id=sid,
        )
        ctx_id = res.get('executionContextId')
        if isinstance(ctx_id, bool) or not isinstance(ctx_id, int):
            raise TypeError(f'Page.createIsolatedWorld returned no executionContextId for frame {frame_id!r}: {res!r}')
        return ctx_id

    async def _evaluate_document(self, sid: str, ctx_id: int, group: str) -> str | None:
        doc = await self.client.send(
            'Runtime.evaluate',
            {'expression': 'document', 'contextId': ctx_id, 'objectGroup': group},
            session_id=sid,
        )
        if doc.get('exceptionDetails'):
            raise RuntimeError(f'Could not read document for hit test: {doc["exceptionDetails"]}')
        return (doc.get('result') or {}).get('objectId')

    async def _box_model(self, sid: str, bid: int) -> dict[str, Any] | None:
        try:
            res = await self.client.send('DOM.getBoxModel', {'backendNodeId': bid}, session_id=sid)
        except _cdp.CDPError as exc:
            msg = str(exc).lower()
            if 'could not compute box model' in msg or 'no node with given id' in msg:
                return None
            raise
        model = res.get('model')
        return model if isinstance(model, dict) else None

    async def _elements_at_point(self, sid: str, scope_id: str, x: float, y: float, group: str) -> list[str]:
        async def _query(qx: float, qy: float) -> list[str]:
            hit = await self.client.send(
                'Runtime.callFunctionOn',
                {
                    'objectId': scope_id,
                    'functionDeclaration': _hit_geom.ELEMENTS_FROM_POINT_JS,
                    'arguments': [{'value': qx}, {'value': qy}],
                    'objectGroup': group,
                },
                session_id=sid,
            )
            if hit.get('exceptionDetails'):
                raise RuntimeError(f'elementsFromPoint failed: {hit["exceptionDetails"]}')
            arr_id = (hit.get('result') or {}).get('objectId')
            if not arr_id:
                return []
            props = await self.client.send(
                'Runtime.getProperties',
                {'objectId': arr_id, 'ownProperties': True},
                session_id=sid,
            )
            if props.get('exceptionDetails'):
                raise RuntimeError(f'Could not read elementsFromPoint list: {props["exceptionDetails"]}')
            indexed = [
                (int(p['name']), p['value']['objectId'])
                for p in (props.get('result') or [])
                if isinstance(p, dict)
                and str(p.get('name', '')).isdigit()
                and isinstance(p.get('value'), dict)
                and isinstance(p['value'].get('objectId'), str)
            ]
            indexed.sort(key=lambda item: item[0])
            return [oid for _, oid in indexed]

        items = await _query(x, y)
        if items:
            return items
        for rx, ry in _hit_geom.edge_lookup_points(x, y):
            items = await _query(rx, ry)
            if items:
                return items
        return items

    async def _pseudo_hits_point(
        self,
        sid: str,
        el_id: str,
        node: dict[str, Any],
        x: float,
        y: float,
    ) -> list[tuple[str, dict[str, str] | None]]:
        """Return visible, pointer-hittable pseudo-elements on node that cover (x, y)."""
        hits: list[tuple[str, dict[str, str] | None]] = []
        for pe in node.get('pseudoElements') or []:
            if not isinstance(pe, dict):
                continue
            pe_bid = pe.get('backendNodeId')
            if not isinstance(pe_bid, int):
                continue
            pe_model = await self._box_model(sid, pe_bid)
            if not _hit_geom.point_in_quad(x, y, (pe_model or {}).get('border') or []):
                continue
            pseudo = _hit_geom.pseudo_selector(pe)
            if pseudo is None:
                continue
            if pseudo == '::scroll-button':
                style = await _hit_geom.pseudo_computed_style(
                    self.client, sid, pe_bid, self._css_sessions, _cdp.CDPError,
                )
                if style is None:
                    continue
                if not style.get('pointer-events') or not style.get('visibility'):
                    raise TypeError(
                        f'CSS.getComputedStyleForNode omitted pointer-events/visibility for {pseudo}: {style!r}'
                    )
                if style['pointer-events'] != 'none' and style['visibility'] == 'visible':
                    hits.append((pseudo, style))
                continue
            res = await self.client.send(
                'Runtime.callFunctionOn',
                {
                    'objectId': el_id,
                    'functionDeclaration': _hit_geom.PSEUDO_HITTABLE_JS,
                    'arguments': [{'value': pseudo}],
                    'returnByValue': True,
                },
                session_id=sid,
            )
            if res.get('exceptionDetails'):
                raise RuntimeError(f'Could not read pseudo-element style for {pseudo}: {res["exceptionDetails"]}')
            hittable = (res.get('result') or {}).get('value')
            if not isinstance(hittable, bool):
                raise TypeError(f'Could not read pseudo-element hit state for {pseudo}: {res!r}')
            if hittable:
                hits.append((pseudo, None))
        return hits

    async def _any_pseudo_above(
        self,
        sid: str,
        pending: list[tuple[str, str, dict[str, str] | None]],
        target_id: str,
    ) -> bool:
        """Return True when any deferred (owner_id, pseudo, style) paints above target_id."""
        for owner_id, pseudo, style in pending:
            args: list[dict[str, Any]] = [{'value': pseudo}, {'objectId': target_id}]
            if style is not None:
                args.append({'value': style})
            res = await self.client.send(
                'Runtime.callFunctionOn',
                {
                    'objectId': owner_id,
                    'functionDeclaration': _hit_geom.PSEUDO_ABOVE_JS,
                    'arguments': args,
                    'returnByValue': True,
                },
                session_id=sid,
            )
            if res.get('exceptionDetails'):
                raise RuntimeError(f'Could not compare pseudo-element order for {pseudo}: {res["exceptionDetails"]}')
            above = (res.get('result') or {}).get('value')
            if not isinstance(above, bool):
                raise TypeError(f'Could not read pseudo-element order for {pseudo}: {res!r}')
            if above:
                return True
        return False

    async def _hit_scope(
        self,
        sid: str,
        ctx_id: int,
        scope_id: str,
        x: float,
        y: float,
        cx: float,
        cy: float,
        frame_ids: set[str],
        group: str,
        seen: set[int],
    ) -> tuple[int, dict[str, Any], str] | None | object:
        pending_pseudos: list[tuple[str, str, dict[str, str] | None]] = []
        for el_id in await self._elements_at_point(sid, scope_id, cx, cy, group):
            desc = await self.client.send(
                'DOM.describeNode', {'objectId': el_id, 'depth': 0, 'pierce': True}, session_id=sid,
            )
            node = desc.get('node') or {}
            bid = node.get('backendNodeId')
            if not isinstance(bid, int) or bid in seen:
                continue
            seen.add(bid)
            model = await self._box_model(sid, bid)
            border_quad = (model or {}).get('border') or []
            if str(node.get('nodeName', '')).lower() in _hit_geom.FRAME_TAGS:
                content_quad = (model or {}).get('content') or []
                if not _hit_geom.point_in_quad(x, y, content_quad):
                    if _hit_geom.point_in_quad(x, y, border_quad):
                        return None
                    pending_pseudos.extend(
                        (el_id, p, st) for p, st in await self._pseudo_hits_point(sid, el_id, node, x, y)
                    )
                    continue
                child_frame_id = node.get('frameId')
                if not isinstance(child_frame_id, str) or child_frame_id not in frame_ids:
                    return None
                size_res = await self.client.send(
                    'Runtime.callFunctionOn',
                    {'objectId': el_id, 'functionDeclaration': _hit_geom.FRAME_SIZE_JS, 'returnByValue': True},
                    session_id=sid,
                )
                if size_res.get('exceptionDetails'):
                    raise RuntimeError(f'Could not read frame size: {size_res["exceptionDetails"]}')
                size = (size_res.get('result') or {}).get('value')
                if not isinstance(size, dict):
                    return None
                mapped = _hit_geom.map_point_to_quad(x, y, content_quad, float(size['w']), float(size['h']))
                if mapped is None:
                    return None
                child_ctx = await self._isolated_context_id(sid, child_frame_id)
                child_doc = await self._evaluate_document(sid, child_ctx, group)
                if not child_doc:
                    return None
                inner = await self._hit_scope(
                    sid, child_ctx, child_doc, x, y, mapped[0], mapped[1], frame_ids, group, seen,
                )
                if inner is not None and inner is not _MISS and await self._any_pseudo_above(sid, pending_pseudos, el_id):
                    return None
                return inner
            for sr in node.get('shadowRoots') or []:
                if sr.get('shadowRootType') != 'user-agent' and isinstance(sr.get('backendNodeId'), int):
                    sr_id = await self._resolve_object_id(sid, sr['backendNodeId'], group=group, context_id=ctx_id)
                    inner = await self._hit_scope(sid, ctx_id, sr_id, x, y, cx, cy, frame_ids, group, seen)
                    if inner is not _MISS:
                        if inner is not None and await self._any_pseudo_above(sid, pending_pseudos, el_id):
                            return None
                        return inner
            if not _hit_geom.point_in_quad(x, y, border_quad):
                pending_pseudos.extend(
                    (el_id, p, st) for p, st in await self._pseudo_hits_point(sid, el_id, node, x, y)
                )
                continue
            if not _hit_geom.native_kind(node):
                return None
            if await self._any_pseudo_above(sid, pending_pseudos, el_id):
                return None
            return (bid, node, el_id)
        return None if pending_pseudos else _MISS

    async def _node_at_point(
        self,
        sid: str,
        x: float,
        y: float,
        group: str,
    ) -> tuple[int, dict[str, Any], str] | None:
        """Hit-test (x, y) in viewport CSS coords inside an isolated world, piercing shadows and same-origin frames."""
        ft_res = await self.client.send('Page.getFrameTree', session_id=sid)
        frame_tree = ft_res.get('frameTree') or {}
        root_frame_id = (frame_tree.get('frame') or {}).get('id')
        if not isinstance(root_frame_id, str) or not root_frame_id:
            return None
        ctx_id = await self._isolated_context_id(sid, root_frame_id)
        doc_id = await self._evaluate_document(sid, ctx_id, group)
        if not doc_id:
            return None
        res = await self._hit_scope(
            sid, ctx_id, doc_id, x, y, x, y, _hit_geom.collect_frame_ids(frame_tree), group, set(),
        )
        return None if res is _MISS else res  # type: ignore[return-value]

    async def hit_test_native_input(
        self,
        sid: str,
        x: float,
        y: float,
        *,
        backend_node_id: int | None = None,
    ) -> dict[str, Any] | None:
        """Inspect the element at (x, y) or backend_node_id for native select/date/time/color inputs."""
        group = f'native-hit-{next(_probe_numbers)}'
        used_group = False
        try:
            el_id: str | None = None
            if backend_node_id is None:
                used_group = True
                found = await self._node_at_point(sid, x, y, group)
                if found is None:
                    return None
                bid, node, el_id = found
            else:
                bid = backend_node_id
                try:
                    desc = await self.client.send('DOM.describeNode', {'backendNodeId': bid}, session_id=sid)
                except _cdp.CDPError:
                    return None
                node = desc.get('node') or {}
            kind = _hit_geom.native_kind(node)
            if not kind:
                return None
            if kind != 'select':
                return {
                    'nativeInput': True,
                    'kind': kind,
                    'backendDOMNodeId': bid,
                    'value': _hit_geom.node_attrs(node).get('value', ''),
                }
            if el_id is None:
                used_group = True
                el_id = await self._resolve_object_id(sid, bid, group=group)
            res = await self.client.send(
                'Runtime.callFunctionOn',
                {
                    'objectId': el_id,
                    'functionDeclaration': _hit_geom.SELECT_INFO_JS,
                    'returnByValue': True,
                },
                session_id=sid,
            )
            val = res.get('result', {}).get('value')
            if not isinstance(val, dict):
                raise TypeError(f'Could not read the select choices: {res.get("exceptionDetails", res)}')
            return {'nativeInput': True, 'kind': 'select', 'backendDOMNodeId': bid, **val}
        finally:
            if used_group:
                await self.client.send('Runtime.releaseObjectGroup', {'objectGroup': group}, session_id=sid)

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
