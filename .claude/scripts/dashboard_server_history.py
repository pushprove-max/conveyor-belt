# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()), not a module of its own: GET /history's patches.
# The page reads the history each minute while a panel that lays in older entries is shown, with the ETag of the copy
# it holds in If-None-Match; a card that lands changes the history, so most reads get a new copy, which is the whole
# archive. In place of it, a read whose If-None-Match names a copy this server sent lately, and that says it reads a
# patch (X-History-Patch: 1, the handler's history()), gets only what changed:
# {base: <that ETag>, updatedAt, patch}, where patch turns that copy's panels into the new copy's (null: the same).
# A patch node is one of: {v: <value>} (the value whole), {o: {<key>: <node>}, x: [<key>]} (an object: each key of o
# patched or added at its end, each key of x left out) or {a: [<head>, <tail>, <items>]} (an array: its first head
# items, then items, then its last tail items). parts/app-tabs.js applies it (patched()).
import json  # already in the namespace run_part() gives; named here so ruff finds the names the code below uses
import os  # already in the namespace run_part() gives, as json above
import threading  # already in the namespace run_part() gives, as json above

HISTORY_BASES = 3  # the copies of GET /history a read is answered with a patch against: the last ones sent, per served folder
HISTORY_SENT = {}  # served folder -> [(ETag, body)] of the last HISTORY_BASES copies sent, the oldest first
HISTORY_PATCHES = {}  # served folder -> (ETag of the copy now served, {base ETag: the patch body, or None: send it whole})
HISTORY_SENT_LOCK = threading.Lock()


def history_diff(old, new):
    """The patch node that turns old into new, None when they are equal (Python's ==: history_patch checks the result,
    as 1 == True and key order are not seen here)."""
    if old == new:
        return None
    if type(old) is dict and type(new) is dict:
        o = {k: history_diff(old[k], v) if k in old else {'v': v} for k, v in new.items() if k not in old or old[k] != v}
        return {'o': o, 'x': [k for k in old if k not in new]}
    if type(old) is list and type(new) is list:
        n, head, tail = min(len(old), len(new)), 0, 0
        while head < n and old[head] == new[head]:
            head += 1
        while tail < n - head and old[-1 - tail] == new[-1 - tail]:
            tail += 1
        return {'a': [head, tail, new[head:len(new) - tail]]}
    return {'v': new}


def history_apply(old, node):
    """old with the patch node history_diff made laid in: new objects and lists, old itself unchanged."""
    if 'v' in node:
        return node['v']
    if 'o' in node:
        out = {k: v for k, v in old.items() if k not in node['x']}
        for k, q in node['o'].items():
            out[k] = history_apply(old.get(k), q)
        return out
    head, tail, items = node['a']
    return old[:head] + items + old[len(old) - tail:]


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
    its last HISTORY_BASES copies of the served folder directory, else body. Each patch is made once per pair."""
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
        if since in made[1]:
            return made[1][since] or body
    patch = history_patch(old, body, since)
    with HISTORY_SENT_LOCK:
        made[1][since] = patch
    return patch or body
