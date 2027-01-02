# SPDX-License-Identifier: Apache-2.0
"""Projective quad geometry and frame-tree helpers for browser hit-testing."""
from __future__ import annotations

import math
import re
import struct
from pathlib import Path
from typing import Any

_HERE = Path(__file__).parent
_FLAT_PARENT_JS = (_HERE / 'flat_parent.js').read_text(encoding='utf-8')
_FN_HEADER_RE = re.compile(r'^(function\s+\w+\([^)]*\)\s*\{)', re.MULTILINE)


def _load_dom_fn(name: str) -> str:
    """Load a page function script with the shared flat_parent.js helper injected in its body."""
    src = (_HERE / name).read_text(encoding='utf-8')
    out, count = _FN_HEADER_RE.subn(lambda m: f'{m.group(1)}\n{_FLAT_PARENT_JS}\n', src, count=1)
    if count != 1:
        raise ValueError(f'{name} has no top-level function declaration')
    return out


HIT_TEST_WORLD = 'conveyor-hit-test'
NATIVE_REACH_JS = _load_dom_fn('native_reach.js')
PSEUDO_ABOVE_JS = _load_dom_fn('pseudo_order.js')
NATIVE_INPUT_TYPES = frozenset({
    'date',
    'time',
    'datetime-local',
    'month',
    'week',
    'color',
})
FRAME_TAGS = frozenset({'iframe', 'frame', 'object'})
# Return all elements overlapping Chromium's hit-test location so Python can filter by exact box geometry.
ELEMENTS_FROM_POINT_JS = (
    'function(x, y) {'
    ' return typeof this.elementsFromPoint === "function" ? this.elementsFromPoint(x, y) : [];'
    ' }'
)
FRAME_SIZE_JS = (
    'function() {'
    ' const win = this.ownerDocument && this.ownerDocument.defaultView;'
    ' if (!win) return null;'
    ' const cs = win.getComputedStyle(this);'
    ' return {'
    ' w: this.clientWidth - (parseFloat(cs.paddingLeft) || 0) - (parseFloat(cs.paddingRight) || 0),'
    ' h: this.clientHeight - (parseFloat(cs.paddingTop) || 0) - (parseFloat(cs.paddingBottom) || 0),'
    ' };'
    ' }'
)
PSEUDO_HITTABLE_JS = (
    'function(pseudo) {'
    ' const win = this.ownerDocument && this.ownerDocument.defaultView;'
    ' if (!win) return null;'
    ' const cs = win.getComputedStyle(this, pseudo);'
    ' return cs.pointerEvents !== "none" && cs.visibility === "visible";'
    ' }'
)
SELECT_INFO_JS = (
    'function() { return { value: this.value, disabled: this.matches(":disabled"),'
    ' options: Array.from(this.options, o =>'
    ' ({ value: o.value, label: o.label, selected: o.selected, disabled: o.matches(":disabled") })) }; }'
)


def node_attrs(node: dict[str, Any]) -> dict[str, str]:
    raw = node.get('attributes') or []
    return {raw[i].lower(): raw[i + 1] for i in range(0, len(raw) - 1, 2)}


def native_kind(node: dict[str, Any]) -> str:
    """Return 'select', or the type of a date, time or color input, or '' for each other node."""
    tag = str(node.get('nodeName', '')).lower()
    if tag == 'select':
        return tag
    itype = node_attrs(node).get('type', 'text').lower() if tag == 'input' else ''
    return itype if itype in NATIVE_INPUT_TYPES else ''


def native_input_ids(document: dict[str, Any]) -> list[int] | None:
    """List the native inputs in a pierced DOM tree, and its frames, which can hold some.

    None when one is a child of an element with a closed shadow root: page script cannot see what scrolls it there.
    """
    found: list[int] = []
    nodes = [(document, False)]
    while nodes:
        node, unseen = nodes.pop()
        if native_kind(node) or str(node.get('nodeName', '')).lower() in FRAME_TAGS:
            if unseen:
                return None
            found.append(node['backendNodeId'])
        roots = [r for r in node.get('shadowRoots') or [] if r.get('shadowRootType') != 'user-agent']
        nodes += [(root, unseen) for root in roots]
        closed = any(root.get('shadowRootType') == 'closed' for root in roots)
        nodes += [(child, unseen or closed) for child in node.get('children') or []]
    return found


def pseudo_selector(pe: dict[str, Any]) -> str | None:
    """Build the getComputedStyle pseudo-element selector for a CDP DOM.Node pseudo-element."""
    pe_type = pe.get('pseudoType')
    if not isinstance(pe_type, str) or not pe_type:
        return None
    pe_ident = pe.get('pseudoIdentifier')
    if isinstance(pe_ident, str) and pe_ident:
        return f'::{pe_type}({pe_ident})'
    return f'::{pe_type}'


def _is_missing_node_error(exc: Exception) -> bool:
    msg = str(exc).lower()
    return 'no node with given id' in msg or 'could not find node' in msg


def parse_computed_style(res: Any, label: str) -> dict[str, str]:
    """Convert a CSS.getComputedStyleForNode response into a kebab-case property map."""
    entries = res.get('computedStyle') if isinstance(res, dict) else None
    if not isinstance(entries, list):
        raise TypeError(f'CSS.getComputedStyleForNode returned no computedStyle for {label}: {res!r}')
    out: dict[str, str] = {}
    for item in entries:
        if isinstance(item, dict) and isinstance(item.get('name'), str) and isinstance(item.get('value'), str):
            out[item['name']] = item['value']
    return out


async def pseudo_computed_style(
    client: Any,
    sid: str,
    pe_bid: int,
    css_sessions: set[str],
    cdp_error: type[Exception],
) -> dict[str, str] | None:
    """Read a pseudo-element's computed style via CDP when getComputedStyle cannot address it."""
    if sid not in css_sessions:
        await client.send('CSS.enable', session_id=sid)
        css_sessions.add(sid)
    await client.send('DOM.getDocument', {'depth': 0}, session_id=sid)
    try:
        pushed = await client.send(
            'DOM.pushNodesByBackendIdsToFrontend',
            {'backendNodeIds': [pe_bid]},
            session_id=sid,
        )
    except cdp_error as exc:
        if _is_missing_node_error(exc):
            return None
        raise
    node_ids = pushed.get('nodeIds') or []
    nid = node_ids[0] if node_ids else 0
    if not isinstance(nid, int) or nid <= 0:
        return None
    try:
        res = await client.send('CSS.getComputedStyleForNode', {'nodeId': nid}, session_id=sid)
    except cdp_error as exc:
        if _is_missing_node_error(exc):
            return None
        raise
    return parse_computed_style(res, f'backendNodeId {pe_bid}')


def quad_uv(x: float, y: float, quad: list[float]) -> tuple[float, float] | None:
    """Map (x, y) into unit-square (u, v) coords of a convex quad via homography, or None if degenerate."""
    if len(quad) < 8:
        return None
    x0, y0, x1, y1, x2, y2, x3, y3 = quad[:8]
    # Shift origin to (x0, y0) for numerical accuracy and a simpler 3x3 homography.
    px1, py1 = x1 - x0, y1 - y0
    px2, py2 = x2 - x0, y2 - y0
    px3, py3 = x3 - x0, y3 - y0
    dx1, dy1 = px1 - px2, py1 - py2
    dx2, dy2 = px3 - px2, py3 - py2
    dx3, dy3 = px2 - px1 - px3, py2 - py1 - py3
    det = dx1 * dy2 - dx2 * dy1
    if not math.isfinite(det) or det == 0.0:
        return None
    g = (dx3 * dy2 - dx2 * dy3) / det
    h = (dx1 * dy3 - dx3 * dy1) / det
    if not (math.isfinite(g) and math.isfinite(h)):
        return None
    # Positive corner weights guarantee a convex quad that does not cross the vanishing line.
    if not (1.0 + g > 0.0 and 1.0 + h > 0.0 and 1.0 + g + h > 0.0):
        return None
    a, b = px1 * (1.0 + g), px3 * (1.0 + h)
    d, e = py1 * (1.0 + g), py3 * (1.0 + h)
    det_h = a * e - b * d
    if not math.isfinite(det_h) or det_h == 0.0:
        return None
    dx, dy = x - x0, y - y0
    u_num = e * dx - b * dy
    v_num = a * dy - d * dx
    w_den = (d * h - e * g) * dx + (b * g - a * h) * dy + det_h
    if not math.isfinite(w_den) or w_den == 0.0 or (w_den > 0.0) != (det_h > 0.0):
        return None
    u, v = u_num / w_den, v_num / w_den
    if not (math.isfinite(u) and math.isfinite(v)):
        return None
    return u, v


def point_in_quad(x: float, y: float, quad: list[float]) -> bool:
    """Return True when (x, y) lies inside the half-open quad [0, 1) x [0, 1)."""
    uv = quad_uv(x, y, quad)
    return uv is not None and 0.0 <= uv[0] < 1.0 and 0.0 <= uv[1] < 1.0


def map_point_to_quad(
    x: float,
    y: float,
    quad: list[float],
    width: float,
    height: float,
) -> tuple[float, float] | None:
    """Map a top-level viewport CSS point into a frame's content box using its rendered content quad."""
    if width <= 0 or height <= 0:
        return None
    uv = quad_uv(x, y, quad)
    if uv is None or not (0.0 <= uv[0] < 1.0 and 0.0 <= uv[1] < 1.0):
        return None
    return uv[0] * width, uv[1] * height


def edge_lookup_points(x: float, y: float) -> list[tuple[float, float]]:
    """Return single-axis then dual-axis retries with fraction >= 0.5 pulled one float32 ULP below f + 0.5."""
    if not math.isfinite(x) or not math.isfinite(y):
        return []

    def _pull(v: float) -> float:
        if v < 0.0:
            return v
        f = math.floor(v)
        if v - f < 0.5:
            return v
        half = f + 0.5
        if half >= 2 ** 23:
            return float(f)
        # Blink's PointF is float32; stepping one ULP below f + 0.5 keeps ToRoundedPoint at f.
        bits = struct.unpack('>I', struct.pack('>f', half))[0]
        return float(struct.unpack('>f', struct.pack('>I', bits - 1))[0])

    ex, ey = _pull(x), _pull(y)
    points: list[tuple[float, float]] = []
    if ey != y:
        points.append((x, ey))
    if ex != x:
        points.append((ex, y))
    if ex != x and ey != y:
        points.append((ex, ey))
    return points


def collect_frame_ids(frame_tree: dict[str, Any]) -> set[str]:
    """Collect frame IDs belonging to the current target's frame tree."""
    out: set[str] = set()
    stack = [frame_tree]
    while stack:
        entry = stack.pop()
        frame = entry.get('frame')
        if isinstance(frame, dict) and isinstance(frame.get('id'), str):
            out.add(frame['id'])
        for child in entry.get('childFrames') or []:
            if isinstance(child, dict):
                stack.append(child)
    return out
