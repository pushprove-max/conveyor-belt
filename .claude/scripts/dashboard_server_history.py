# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()), not a module of its own: GET /history's patches.
# The page reads the history each minute while a panel that lays in older entries is shown, with the ETag of the copy
# it holds in If-None-Match; a card that lands changes the history, so most reads get a new copy, which is the whole
# archive. In place of it, a read whose If-None-Match names a copy this server sent lately, and that says it reads a
# patch of this form (X-History-Patch: HISTORY_PATCH_FORM, history_since()), gets only what changed:
# {base: <that ETag>, updatedAt, patch}, where patch turns that copy's panels into the new copy's (null: the same).
# A patch node is one of: {v: <value>} (the value whole), {o: {<key>: <node>}, x: [<key>]} (an object: each key of o
# patched or added at its end, each key of x left out) or {r: [<run>]} (an array: the items of each run in turn, a run
# being [i, n], the n items of the old array from index i, or {v: [<items>]}, items it adds; history_runs()).
# parts/app-tabs.js applies it (patched()).
import json  # already in the namespace run_part() gives; named here so ruff finds the names the code below uses
import os  # already in the namespace run_part() gives, as json above
import threading  # already in the namespace run_part() gives, as json above

HISTORY_BASES = 3  # the copies of GET /history a read is answered with a patch against: the last ones sent, per served folder
HISTORY_SENT = {}  # served folder -> [(ETag, body)] of the last HISTORY_BASES copies sent, the oldest first
HISTORY_PATCHES = {}  # served folder -> (ETag of the copy now served, {base ETag: the patch body, None: send it whole, or a
# threading.Event while a read makes it})
HISTORY_SENT_LOCK = threading.Lock()
# The patch form a page says it reads in X-History-Patch: 2 is the {r} array node. A tab opened before an update sends
# 1, the {a} splice form its patched() reads, which drops an {r} node, so it gets the whole copy.
HISTORY_PATCH_FORM = '2'


def history_since(headers):
    """The ETag a read of GET /history is patched from: its If-None-Match when its X-History-Patch names the form this
    server makes (HISTORY_PATCH_FORM), else None: the copy goes whole."""
    return headers.get('If-None-Match') if headers.get('X-History-Patch') == HISTORY_PATCH_FORM else None


def history_diff(old, new):
    """The patch node that turns old into new, None when they are equal (Python's ==: history_patch checks the result,
    as 1 == True and key order are not seen here)."""
    if old == new:
        return None
    if type(old) is dict and type(new) is dict:
        o = {k: history_diff(old[k], v) if k in old else {'v': v} for k, v in new.items() if k not in old or old[k] != v}
        return {'o': o, 'x': [k for k in old if k not in new]}
    if type(old) is list and type(new) is list:
        return {'r': history_runs(old, new)}
    return {'v': new}


def history_runs(old, new):
    """The runs that make the list new from the list old: [i, n] (the n items of old from index i) or {v: [<items>]}
    (items new to it). Items are matched by JSON text: the old item after the last one taken first, else the first old
    item with that text; so an item added at the front and one changed at the end send those two items alone."""
    text = [json.dumps(x) for x in old]
    first = {}
    for i, t in enumerate(text):
        first.setdefault(t, i)
    runs = []
    for x in new:
        t = json.dumps(x)
        last = runs[-1] if runs else None
        if type(last) is list and last[0] + last[1] < len(text) and text[last[0] + last[1]] == t:
            last[1] += 1
        elif t in first:
            runs.append([first[t], 1])
        elif type(last) is dict:
            last['v'].append(x)
        else:
            runs.append({'v': [x]})
    return runs


def history_apply(old, node):
    """old with the patch node history_diff made laid in: new objects and lists, old itself unchanged."""
    if 'v' in node:
        return node['v']
    if 'o' in node:
        out = {k: v for k, v in old.items() if k not in node['x']}
        for k, q in node['o'].items():
            out[k] = history_apply(old.get(k), q)
        return out
    return [y for run in node['r'] for y in (old[run[0]:run[0] + run[1]] if type(run) is list else run['v'])]


def history_patch(old, new, base):
    """The body of the patch from the copy old (body bytes, ETag base) to the copy new, or None when it is not smaller
    than new or does not give new exactly (compared as JSON text, so 1 and true, or keys in another order, differ)."""
    try:
        was, now = json.loads(old), json.loads(new)
        if not isinstance(was.get('panels'), dict) or not isinstance(now.get('panels'), dict):
            return None
    except (ValueError, AttributeError):
        return None
    patch = history_diff(was['panels'], now['panels'])
    got = was['panels'] if patch is None else history_apply(was['panels'], patch)
    if json.dumps(got) != json.dumps(now['panels']):
        return None
    body = json.dumps({'base': base, 'updatedAt': now.get('updatedAt'), 'patch': patch}, separators=(',', ':')).encode()
    return body if len(body) < len(new) else None


def history_reply(directory, body, tag, since):
    """What GET /history sends for the copy body with the ETag tag (None: sent whole, and not kept): the patch from the
    copy whose ETag is since (the read's If-None-Match, as the page sends it: one ETag) when this server sent it among
    its last HISTORY_BASES copies of the served folder directory, else body. Each patch is made once per pair: a read
    of a pair whose patch another read is making waits for that one's."""
    if not tag:
        return body
    d = os.path.realpath(directory)
    with HISTORY_SENT_LOCK:
        sent = HISTORY_SENT.setdefault(d, [])
        if all(t != tag for t, _ in sent):
            sent.append((tag, body))
            del sent[:-HISTORY_BASES]
        old = next((b for t, b in sent if t == since and t != tag), None)
        made = HISTORY_PATCHES.get(d)
        if made is None or made[0] != tag:
            made = HISTORY_PATCHES[d] = (tag, {})
        if old is None:
            return body
        mine = since not in made[1]
        if mine:
            made[1][since] = threading.Event()  # being made: a read of the same pair meanwhile waits for it
        got = made[1][since]
    if not isinstance(got, threading.Event):
        return got or body
    if not mine:
        got.wait()
        return made[1][since] or body
    patch = None
    try:
        patch = history_patch(old, body, since)
    finally:
        with HISTORY_SENT_LOCK:
            made[1][since] = patch
        got.set()
    return patch or body
