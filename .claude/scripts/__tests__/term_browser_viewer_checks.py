# SPDX-License-Identifier: Apache-2.0
"""Viewer input-ordering and stale-tab verification helpers for the fake-CDP terminal browser test."""
from __future__ import annotations

import asyncio
import base64
import json
import time
from typing import Any

from term_browser_fake_cdp import FakeCDPServer, _open_viewer, _recv_json


async def verify_viewer_input_order(test: Any, cdp_mod: Any, port: int, fakes: list[FakeCDPServer]) -> None:
    """Drive a real viewer socket while the fake answers each move and wheel step after 60 ms (#4820)."""
    ws = await _open_viewer(cdp_mod, port)

    async def _mouse(event: str, x: int, **extra: Any) -> None:
        await ws.send_text(json.dumps({'type': 'mouse', 'event': event, 'x': x, 'y': 5, **extra}))

    async def _key(key: str) -> None:
        await ws.send_text(json.dumps({'type': 'key', 'event': 'down', 'key': key, 'text': key}))

    inputs: list[dict] = []
    pressed, finished = asyncio.Event(), asyncio.Event()
    answers: set[asyncio.Task[None]] = set()
    in_progress = {'mouseMoved': 0, 'mouseWheel': 0}
    most = dict(in_progress)

    try:
        fake = fakes[0]
        fake.location_bid = 101  # A plain button: a press on the default <select> opens the native picker.
        answer = fake._dispatch

        async def _answer_late(fake_ws: Any, msg: dict, kind: str) -> None:
            await asyncio.sleep(0.06)  # Chromium's measured answer time, not a poll.
            in_progress[kind] -= 1
            await answer(fake_ws, msg)

        async def _slow_dispatch(fake_ws: Any, msg: dict) -> None:
            params = msg.get('params') or {}
            if str(msg.get('method')).startswith('Input.'):
                inputs.append(params)
                kind = params['type']
                if kind == 'mousePressed':
                    pressed.set()
                if params.get('key') == 'z':
                    finished.set()
                if kind in in_progress:
                    # Answer in a task, so that a second move sent before this answer is seen as it arrives.
                    in_progress[kind] += 1
                    most[kind] = max(most[kind], in_progress[kind])
                    task = asyncio.create_task(_answer_late(fake_ws, msg, kind))
                    answers.add(task)
                    task.add_done_callback(answers.discard)
                    return
            await answer(fake_ws, msg)

        fake._dispatch = _slow_dispatch
        for x in range(120):
            await _mouse('move', x)
        sent_at = time.monotonic()
        await _mouse('down', 500, button='left')
        await asyncio.wait_for(pressed.wait(), timeout=9.0)
        test.assertLess(time.monotonic() - sent_at, 0.5)

        await _mouse('up', 500, button='left')
        for key in 'abc':
            await _key(key)
        await _mouse('down', 600, button='left')
        for x in range(601, 611):
            await _mouse('move', x, buttons=1)
        await _mouse('up', 611, button='left')
        for _ in range(50):
            await _mouse('wheel', 620, deltaY=10)
        for _ in range(3):
            await _mouse('wheel', 20, deltaY=10)  # Another scroll area.
        await _key('y')
        for i in range(40):
            await _mouse('wheel', 620, deltaY=1, modifiers=(i % 2) * 2)  # No two in a row can be added.
        await _key('z')
        await asyncio.wait_for(finished.wait(), timeout=9.0)
        if answers:
            await asyncio.wait(answers)
    finally:
        await ws.close()

    # A press or a release never starts a second move before the answer.
    test.assertEqual(most['mouseMoved'], 1)
    kinds = [p['type'] for p in inputs]
    click = kinds.index('mousePressed')
    test.assertEqual(set(kinds[:click]), {'mouseMoved'})
    # The click lands at its own position with no older move after it, then the keys in order.
    test.assertEqual(
        [(p['type'], p.get('x', p.get('key'))) for p in inputs[click:click + 6]],
        [('mousePressed', 500), ('mouseReleased', 500), ('keyDown', 'a'), ('keyDown', 'b'),
         ('keyDown', 'c'), ('mousePressed', 600)],
    )
    release = kinds.index('mouseReleased', click + 2)
    held = inputs[click + 6:release]
    test.assertEqual({(p['type'], p.get('button'), p.get('buttons')) for p in held}, {('mouseMoved', 'left', 1)})
    test.assertEqual((held[-1]['x'], inputs[release]['x']), (610, 611))
    # Waiting wheel steps are added together: each area gets its whole distance in few steps, before the later key.
    later = next(i for i, p in enumerate(inputs) if p.get('key') == 'y')
    wheel = inputs[release + 1:later]
    test.assertEqual({p['type'] for p in wheel}, {'mouseWheel'})
    test.assertEqual([sum(p['deltaY'] for p in wheel if p['x'] == x) for x in (620, 20)], [500, 30])
    test.assertLess(len(wheel), 10)
    # Bug: a key dropped all but the newest 3 waiting steps that cannot be added, so scroll distance was lost.
    backlog = inputs[later + 1:-1]
    test.assertEqual([(p['deltaY'], p['modifiers']) for p in backlog], [(1, 0), (1, 2)] * 20)


async def verify_viewer_stale_tab_move(
    test: Any, cdp_mod: Any, port: int, fakes: list[FakeCDPServer], rec: Any,
) -> None:
    """Send moves that name the tab of the picture on display while another tab is active in the service."""
    ws = await _open_viewer(cdp_mod, port)

    async def _send(**msg: Any) -> None:
        await ws.send_text(json.dumps(msg))

    async def _all_handled() -> None:
        await _send(type='copy')  # Its answer comes after Chromium read all that was written before it.
        await _recv_json(ws, cdp_mod, lambda m: m.get('type') == 'clipboard')

    async def _tabs_with_active(target_id: str) -> None:
        await _recv_json(ws, cdp_mod, lambda m: m.get('type') == 'tabs' and m.get('activeTargetId') == target_id)

    def _moves() -> list[tuple[float, str | None]]:
        return [(p['x'], sid) for method, p, sid in fakes[0].commands if method == 'Input.dispatchMouseEvent']

    try:
        await _send(type='nav', action='newTab', url='about:blank')
        await _tabs_with_active('T2')
        await _send(type='nav', action='switchTab', targetId='T1')
        await _send(type='mouse', event='move', x=9, y=5, targetId='T2')  # The page still shows T2.
        await _send(type='mouse', event='move', x=10, y=5, targetId='T1')
        await _all_handled()
        # Bug: the move at 9, over the picture of T2, was sent to T1.
        test.assertEqual(_moves(), [(10, 'S-T1')])

        # Bug: after an agent changed to the same tab a second time, each later move was dropped. The first
        # picture of that tab names it, and a move over that picture gets through.
        await rec.ctrl.switch_tab('T2')
        await _send(type='mouse', event='move', x=11, y=5, targetId='T1')
        await _send(type='nav', action='switchTab', targetId='T1')
        await _all_handled()
        await rec.ctrl.switch_tab('T2')
        jpeg = base64.b64encode(b'\xff\xd8\xff\xe0T2').decode('ascii')
        await fakes[0].emit('Page.screencastFrame', {'sessionId': 7, 'data': jpeg}, 'S-T2')
        op, frame = await asyncio.wait_for(ws.recv(), timeout=5.0)
        if op == cdp_mod.OP_TEXT:  # The switch's history update can arrive after the clipboard reply.
            test.assertEqual(json.loads(frame)['type'], 'tabs')
            op, frame = await asyncio.wait_for(ws.recv(), timeout=5.0)
        test.assertEqual(op, cdp_mod.OP_BINARY)
        shown = json.loads(frame[4:4 + int.from_bytes(frame[:4], 'big')])['targetId']
        await _send(type='mouse', event='move', x=12, y=5, targetId=shown)
        await _all_handled()
        test.assertEqual(_moves(), [(10, 'S-T1'), (12, 'S-T2')])
    finally:
        await ws.close()


def map_local_box(
    scope: str,
    l: float,
    t: float,
    r: float,
    b: float,
    frame_docs: dict[int, str],
    box_models: dict[int, dict[str, list[float]]],
    frame_sizes: dict[int, dict[str, float]],
) -> list[float] | None:
    """Project a local iframe box through its parent content quad homography."""
    for fbid, fdoc in frame_docs.items():
        if fdoc == scope:
            x0, y0, x1, y1, x2, y2, x3, y3 = box_models[fbid]['content']
            px1, py1, px2, py2, px3, py3 = x1 - x0, y1 - y0, x2 - x0, y2 - y0, x3 - x0, y3 - y0
            dx1, dy1, dx2, dy2 = px1 - px2, py1 - py2, px3 - px2, py3 - py2
            dx3, dy3 = px2 - px1 - px3, py2 - py1 - py3
            det = dx1 * dy2 - dx2 * dy1
            g, h = (dx3 * dy2 - dx2 * dy3) / det, (dx1 * dy3 - dx3 * dy1) / det
            a, b_, d, e = px1 * (1 + g), px3 * (1 + h), py1 * (1 + g), py3 * (1 + h)
            w, hh = frame_sizes[fbid]['w'], frame_sizes[fbid]['h']
            pts = []
            for lx, ly in ((l, t), (r, t), (r, b), (l, b)):
                u, v = lx / w, ly / hh
                den = g * u + h * v + 1.0
                pts.append((x0 + (a * u + b_ * v) / den, y0 + (d * u + e * v) / den))
            return [c for p in pts for c in p]
    return None


def hits_scope(
    scope: str,
    cx: float,
    cy: float,
    *,
    page_offset: tuple[float, float],
    frame_docs: dict[int, str],
    frame_sizes: dict[int, dict[str, float]],
    layers: dict[str, list[tuple[int, float, float, float, float]]],
    box_models: dict[int, dict[str, list[float]]],
    pseudo_elements: dict[int, list[dict[str, Any]]],
    bid_scope: dict[int, str],
    page_zoom: float = 1.0,
) -> list[int]:
    """Match Chromium's float32 rounded-point viewport bounds check and 1/zoom CSS px hit-test box."""
    import math
    import struct

    if scope.startswith('FRAME-DOC-'):
        for fbid, fdoc in frame_docs.items():
            if fdoc == scope:
                size = frame_sizes[fbid]
                fx = struct.unpack('f', struct.pack('f', cx))[0]
                fy = struct.unpack('f', struct.pack('f', cy))[0]
                rx, ry = math.floor(fx + 0.5), math.floor(fy + 0.5)
                if cx < 0 or cy < 0 or not (0 <= rx < size['w'] and 0 <= ry < size['h']):
                    return []
                break
    ox, oy = (0.0, 0.0) if scope.startswith('FRAME-DOC-') else page_offset
    px, py = cx + ox, cy + oy
    step = 1.0 / page_zoom
    hits: list[int] = []
    for bid, l, t, r, b in layers.get(scope, []):
        in_own = l < px + step and r > px and t < py + step and b > py
        in_pseudo = any(
            (pq := (box_models.get(pe['backendNodeId']) or {}).get('border'))
            and pq[0] < cx + step and pq[4] > cx and pq[1] < cy + step and pq[5] > cy
            for pe in pseudo_elements.get(bid, [])
        )
        if in_own or in_pseudo:
            hits.append(bid)
    for bid in hits:
        bid_scope[bid] = scope
    return hits


async def verify_e7_e8_hit_tests(
    test: Any,
    rec: Any,
    fake: FakeCDPServer,
    *,
    layers: dict[str, list[tuple[int, float, float, float, float]]],
    box_models: dict[int, dict[str, list[float]]],
    frame_docs: dict[int, str],
    frame_ids_by_bid: dict[int, str],
    frame_sizes: dict[int, dict[str, float]],
    pseudo_elements: dict[int, list[dict[str, Any]]],
    pseudo_styles: dict[tuple[int, str], dict[str, str]],
    pseudo_cdp_styles: dict[int, dict[str, str]],
    pseudo_above: dict[tuple[int, str, int], bool],
    pseudo_above_args: list[tuple[int, str, int, dict[str, str] | None]],
    pseudo_calls: list[tuple[int, str]],
    css_calls: list[int],
    efp_calls: list[tuple[str, float, float]],
    view_state: dict[str, float],
) -> None:
    """Verify perspective quads (E7), pseudo overlays (E8/E10), iframe bounds (E9), and zoom lookup (E12)."""
    def _rect(l: float, t: float, r: float, b: float) -> list[float]:
        return [l, t, r, t, r, b, l, b]

    # E7: 100x100 element under perspective(200px) rotateX(45deg); right edge at y=80 is x=140.
    persp_quad = [0.0, 0.0, 100.0, 0.0, 155.0, 110.0, 0.0, 110.0]
    fake.page_offset = (0, 0)
    box_models[108] = {'border': persp_quad, 'content': persp_quad}
    layers['DOC'] = [(108, 0, 0, 155, 110)]
    hit_persp = await rec.ctrl.click({'x': 120, 'y': 80})
    test.assertEqual((hit_persp['nativeInput'], hit_persp['backendDOMNodeId']), (True, 108))
    test.assertFalse((await rec.ctrl.click({'x': 141, 'y': 80}))['nativeInput'])
    box_models.pop(108, None)

    # E7: perspective-transformed same-origin iframe maps (120, 80) to local (600/7, 6200/77).
    frame_docs[300] = 'FRAME-DOC-300'
    frame_ids_by_bid[300] = 'F300'
    frame_sizes[300] = {'w': 100, 'h': 100}
    box_models[300] = {'border': persp_quad, 'content': persp_quad}
    layers['DOC'] = [(300, 0, 0, 155, 110)]
    layers['FRAME-DOC-300'] = [(108, 85.71, 80.51, 85.72, 80.52)]
    hit_frame = await rec.ctrl.click({'x': 120, 'y': 80})
    test.assertEqual((hit_frame['nativeInput'], hit_frame['backendDOMNodeId']), (True, 108))
    scope, mx, my = efp_calls[-1]
    test.assertEqual(scope, 'FRAME-DOC-300')
    test.assertAlmostEqual(mx, 600 / 7, places=6)
    test.assertAlmostEqual(my, 6200 / 77, places=6)

    # E9: borderless same-origin iframe at doc y=491 with height 106; press at vp y=105.5 hits select ending at 597.
    fake.page_offset = (120, 491)
    frame_sizes[300] = {'w': 1000, 'h': 106}
    box_models[300] = {'border': _rect(0, 0, 1000, 106), 'content': _rect(0, 0, 1000, 106)}
    layers['DOC'] = [(300, 120, 491, 1120, 597)]
    layers['FRAME-DOC-300'] = [(108, 0, 86, 1000, 106)]
    hit_e9 = await rec.ctrl.click({'x': 700, 'y': 105.5})
    test.assertEqual((hit_e9['nativeInput'], hit_e9['backendDOMNodeId']), (True, 108))
    test.assertEqual(efp_calls[-2][0:3], ('FRAME-DOC-300', 700, 105.5))
    retry_scope, retry_x, retry_y = efp_calls[-1]
    test.assertEqual((retry_scope, retry_x), ('FRAME-DOC-300', 700))
    test.assertLess(retry_y, 105.5)

    # E12: at 300% zoom, pressing at vp y=105.5 hits a select whose top is at vp y=105.375 (doc 596.375).
    view_state['zoom'] = 3.0
    try:
        fake.page_offset = (120, 491)
        layers['DOC'] = [(108, 0, 596.375, 1000, 616)]
        hit_e12 = await rec.ctrl.click({'x': 700, 'y': 105.5})
        test.assertEqual((hit_e12['nativeInput'], hit_e12['backendDOMNodeId']), (True, 108))
        test.assertEqual(efp_calls[-1], ('DOC', 700, 105.5))
        # Combined E9 + E12: borderless iframe of height 106 at 300% zoom, select top at 105.375.
        layers['DOC'] = [(300, 120, 491, 1120, 597)]
        layers['FRAME-DOC-300'] = [(108, 0, 105.375, 1000, 106)]
        hit_e12_iframe = await rec.ctrl.click({'x': 700, 'y': 105.5})
        test.assertEqual((hit_e12_iframe['nativeInput'], hit_e12_iframe['backendDOMNodeId']), (True, 108))
        # Bug it catches (E12): edge retry must not pull a valid x when only y rounds to the iframe bottom edge.
        layers['FRAME-DOC-300'] = [(108, 100.875, 105.375, 1000, 106)]
        hit_e12_bottom = await rec.ctrl.click({'x': 100.9, 'y': 105.5})
        test.assertEqual((hit_e12_bottom['nativeInput'], hit_e12_bottom['backendDOMNodeId']), (True, 108))
        test.assertEqual((efp_calls[-2][0], efp_calls[-2][2]), ('FRAME-DOC-300', 105.5))
        test.assertAlmostEqual(efp_calls[-2][1], 100.9, places=12)
        test.assertEqual((efp_calls[-1][0], efp_calls[-1][1]), ('FRAME-DOC-300', efp_calls[-2][1]))
        test.assertLess(efp_calls[-1][2], 105.5)
        # Symmetric right-edge case: only x rounds to the iframe width, so y must remain untouched on the hit retry.
        frame_sizes[300] = {'w': 101, 'h': 1000}
        box_models[300] = {'border': _rect(0, 0, 101, 1000), 'content': _rect(0, 0, 101, 1000)}
        layers['DOC'] = [(300, 120, 491, 221, 1491)]
        layers['FRAME-DOC-300'] = [(108, 80, 105.875, 101, 125)]
        hit_e12_right = await rec.ctrl.click({'x': 100.5, 'y': 105.9})
        test.assertEqual((hit_e12_right['nativeInput'], hit_e12_right['backendDOMNodeId']), (True, 108))
        test.assertEqual((efp_calls[-3][0], efp_calls[-3][1]), ('FRAME-DOC-300', 100.5))
        test.assertAlmostEqual(efp_calls[-3][2], 105.9, places=12)
        test.assertEqual((efp_calls[-1][0], efp_calls[-1][2]), ('FRAME-DOC-300', efp_calls[-3][2]))
        test.assertLess(efp_calls[-1][1], 100.5)
        # Corner case: both axes round to iframe edges, so the dual-axis retry still finds the select.
        frame_sizes[300] = {'w': 101, 'h': 106}
        box_models[300] = {'border': _rect(0, 0, 101, 106), 'content': _rect(0, 0, 101, 106)}
        layers['DOC'] = [(300, 120, 491, 221, 597)]
        layers['FRAME-DOC-300'] = [(108, 80, 86, 101, 106)]
        hit_e12_corner = await rec.ctrl.click({'x': 100.5, 'y': 105.5})
        test.assertEqual((hit_e12_corner['nativeInput'], hit_e12_corner['backendDOMNodeId']), (True, 108))
        test.assertEqual(efp_calls[-1][0], 'FRAME-DOC-300')
        test.assertLess(efp_calls[-1][1], 100.5)
        test.assertLess(efp_calls[-1][2], 105.5)
    finally:
        view_state['zoom'] = 1.0

    # E8: button outside select bounds with ::before covering the select blocks the picker.
    fake.page_offset = (120, 491)
    layers['DOC'] = [(101, 0, 500, 100, 550), (108, 0, 576, 1000, 616)]
    pseudo_elements[101] = [{'backendNodeId': 205, 'pseudoType': 'before'}]
    box_models[205] = {'border': _rect(0, 85, 1000, 125), 'content': _rect(0, 85, 1000, 125)}
    pseudo_styles[(101, '::before')] = {'pointerEvents': 'auto', 'visibility': 'visible'}
    test.assertFalse((await rec.ctrl.click({'x': 700, 'y': 105.5}))['nativeInput'])

    # E8: ::before with pointer-events: none or visibility: hidden does not block the select.
    pseudo_styles[(101, '::before')] = {'pointerEvents': 'none', 'visibility': 'visible'}
    hit_pe_none = await rec.ctrl.click({'x': 700, 'y': 105.5})
    test.assertEqual((hit_pe_none['nativeInput'], hit_pe_none['backendDOMNodeId']), (True, 108))
    pseudo_styles[(101, '::before')] = {'pointerEvents': 'auto', 'visibility': 'hidden'}
    hit_hidden = await rec.ctrl.click({'x': 700, 'y': 105.5})
    test.assertEqual((hit_hidden['nativeInput'], hit_hidden['backendDOMNodeId']), (True, 108))

    # E8: ::before starting below the press (viewport y=106, press y=105.5) does not block.
    pseudo_styles[(101, '::before')] = {'pointerEvents': 'auto', 'visibility': 'visible'}
    box_models[205] = {'border': _rect(0, 106, 1000, 126), 'content': _rect(0, 106, 1000, 126)}
    hit_below = await rec.ctrl.click({'x': 700, 'y': 105.5})
    test.assertEqual((hit_below['nativeInput'], hit_below['backendDOMNodeId']), (True, 108))

    # E8: ::after overlay on button also blocks the select underneath.
    pseudo_elements[101] = [{'backendNodeId': 206, 'pseudoType': 'after'}]
    box_models[206] = {'border': _rect(0, 85, 1000, 125), 'content': _rect(0, 85, 1000, 125)}
    pseudo_styles[(101, '::after')] = {'pointerEvents': 'auto', 'visibility': 'visible'}
    test.assertFalse((await rec.ctrl.click({'x': 700, 'y': 105.5}))['nativeInput'])

    # E8: frame with ::backdrop covering a select outside its border box also blocks.
    fake.page_offset = (0, 0)
    box_models[300] = {'border': _rect(0, 0, 20, 20), 'content': _rect(0, 0, 20, 20)}
    pseudo_elements[300] = [{'backendNodeId': 207, 'pseudoType': 'backdrop'}]
    box_models[207] = {'border': _rect(0, 0, 200, 200), 'content': _rect(0, 0, 200, 200)}
    pseudo_styles[(300, '::backdrop')] = {'pointerEvents': 'auto', 'visibility': 'visible'}
    layers['DOC'] = [(300, 0, 0, 200, 200), (108, 50, 50, 150, 150)]
    test.assertFalse((await rec.ctrl.click({'x': 100, 'y': 100}))['nativeInput'])

    # E8 (r5): ::scroll-button(inline-end) keeps its pseudoIdentifier in the style lookup and blocks select.
    pseudo_elements.pop(300, None)
    fake.page_offset = (120, 491)
    layers['DOC'] = [(101, 0, 500, 100, 550), (108, 0, 576, 1000, 616)]
    pseudo_elements[101] = [{'backendNodeId': 208, 'pseudoType': 'scroll-button', 'pseudoIdentifier': 'inline-end'}]
    box_models[208] = {'border': _rect(0, 85, 1000, 125), 'content': _rect(0, 85, 1000, 125)}
    pseudo_styles[(101, '::scroll-button(inline-end)')] = {'pointerEvents': 'auto', 'visibility': 'visible'}
    pseudo_calls.clear()
    test.assertFalse((await rec.ctrl.click({'x': 700, 'y': 105.5}))['nativeInput'])
    test.assertEqual(pseudo_calls, [(101, '::scroll-button(inline-end)')])
    pseudo_styles[(101, '::scroll-button(inline-end)')] = {'pointerEvents': 'none', 'visibility': 'visible'}
    hit_sb_none = await rec.ctrl.click({'x': 700, 'y': 105.5})
    test.assertEqual((hit_sb_none['nativeInput'], hit_sb_none['backendDOMNodeId']), (True, 108))

    # E10: Chromium omits pseudoIdentifier for ::scroll-button; read style via CDP instead of raising.
    pseudo_elements[101] = [{'backendNodeId': 208, 'pseudoType': 'scroll-button'}]
    pseudo_cdp_styles[208] = {'pointer-events': 'auto', 'visibility': 'visible', 'position': 'absolute', 'z-index': '2'}
    css_calls.clear()
    pseudo_above_args.clear()
    pseudo_above[(101, '::scroll-button', 108)] = True
    test.assertFalse((await rec.ctrl.click({'x': 700, 'y': 105.5}))['nativeInput'])
    test.assertEqual(css_calls, [208])
    test.assertEqual(pseudo_above_args[-1], (101, '::scroll-button', 108, pseudo_cdp_styles[208]))
    pseudo_cdp_styles[208] = {'pointer-events': 'none', 'visibility': 'visible', 'position': 'absolute', 'z-index': '2'}
    hit_sb_cdp_none = await rec.ctrl.click({'x': 700, 'y': 105.5})
    test.assertEqual((hit_sb_cdp_none['nativeInput'], hit_sb_cdp_none['backendDOMNodeId']), (True, 108))
    pseudo_cdp_styles[208] = {'pointer-events': 'auto', 'visibility': 'visible', 'position': 'absolute', 'z-index': '-1'}
    pseudo_above[(101, '::scroll-button', 108)] = False
    hit_sb_cdp_behind = await rec.ctrl.click({'x': 700, 'y': 105.5})
    test.assertEqual((hit_sb_cdp_behind['nativeInput'], hit_sb_cdp_behind['backendDOMNodeId']), (True, 108))
    pseudo_above[(101, '::scroll-button', 108)] = True

    # Bug: external tab close emits Target.targetDestroyed (and/or Target.detachedFromTarget) after CDPClient
    # removes the target/session, so actions.py could not find the session ID to discard from _css_sessions.
    test.assertEqual(rec.ctrl._css_sessions, {'S-T1'})
    for detach_first in (False, True):
        tid = (await rec.ctrl.new_tab('about:blank'))['targetId']
        sid = rec.cdp.targets[tid].session_id
        test.assertFalse((await rec.ctrl.click({'x': 700, 'y': 105.5}))['nativeInput'])
        test.assertEqual(rec.ctrl._css_sessions, {'S-T1', sid})
        if detach_first:
            await fake.emit('Target.detachedFromTarget', {'sessionId': sid})
            await rec.cdp.send('Target.getTargets')
            test.assertEqual(rec.ctrl._css_sessions, {'S-T1'})
        fake.targets.pop(tid, None)
        await fake.emit('Target.targetDestroyed', {'targetId': tid})
        await rec.cdp.send('Target.getTargets')
        test.assertEqual(rec.ctrl._css_sessions, {'S-T1'})

    # E8 (r5): a pseudo-element painting behind a select does not block its picker.
    pseudo_elements[101] = [{'backendNodeId': 209, 'pseudoType': 'before'}]
    box_models[209] = {'border': _rect(0, 85, 1000, 125), 'content': _rect(0, 85, 1000, 125)}
    pseudo_styles[(101, '::before')] = {'pointerEvents': 'auto', 'visibility': 'visible'}
    pseudo_above[(101, '::before', 108)] = False
    hit_behind = await rec.ctrl.click({'x': 700, 'y': 105.5})
    test.assertEqual((hit_behind['nativeInput'], hit_behind['backendDOMNodeId']), (True, 108))
    pseudo_above[(101, '::before', 108)] = True
    test.assertFalse((await rec.ctrl.click({'x': 700, 'y': 105.5}))['nativeInput'])
