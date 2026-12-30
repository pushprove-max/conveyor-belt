# SPDX-License-Identifier: Apache-2.0
"""Running cards since the last snapshot. Only the watch poller reads cards.jsonl."""
import json
import os
import time

from .rowsview import ENDS, START_STEP, _name
from .schema import load

KEYS = ('card', 'issue', 'name', 'title', 'cardKind', 'lane', 'pickedAt', 'step', 'stepAt', 'entry', 'mainRed')


def next_step(line, current):
    """Keep a step through its own result, as rowsview.latest_start does."""
    step = line['step']
    if step == 'start':
        return START_STEP.get(line['of'])
    if step in START_STEP and START_STEP[step] == current:
        return None
    if step == 'review':
        return {'GO': 'tests', 'NO-GO': 'fix'}.get(line.get('result'), 'review')
    if step == 'test':
        return {'held': 'tests', 'fail': 'fix'}.get(line.get('result'), 'review' if line.get('before') == 'review' else 'landing')
    return {'brief': 'build', 'decision': 'decision', 'build': 'review', 'fix': 'review', 'rebase': 'review',
            'split': 'brief', 'lint': 'lint', 'land': 'landing', 'fit': 'fit'}.get(step)


class Belt:
    def __init__(self, state):
        self.path = os.path.join(state, 'cards.jsonl')
        self.inode = None
        self.offset = 0
        self.rows = {}
        self.ready = False
        self.during = None
        self.due = False
        self.after = 0.0

    def baseline(self, seen):
        # The first snapshot covers the existing history, including archived and retried cards.
        if seen:
            self.inode, self.offset, _ = seen

    def begin(self):
        # Install the list before the read, without waiting on emit (a loop status may hold it).
        # Only publication under emit consumes the poller's entries.
        self.during = []

    def reset(self, snap):
        self.rows = {b['card']: {k: b.get(k) for k in KEYS} for b in snap.get('belt') or []
                     if isinstance(b, dict) and b.get('card') and not b.get('landed')}
        self.ready = True
        self.due = False
        changed = False
        for line in self.during or ():
            changed |= self.apply(line)
        self.during = None
        # Publish the newer rows with the snapshot so the feed never shows the stale list.
        return {'running': list(self.rows.values())} if changed else {}

    def apply(self, line):
        card, step = line['card'], line['step']
        if step in ENDS:
            return self.rows.pop(card, None) is not None
        if step == 'picked':
            row = {k: line.get(k) for k in KEYS}
            row.update(name=_name(line), pickedAt=line['time'], step='brief', stepAt=line['time'])
            self.rows[card] = row
            return True
        if card not in self.rows:
            return False
        row = self.rows[card]
        name = next_step(line, row['step'])
        if not name:
            return False
        if step == 'start' or row['step'] != name:
            row.update(step=name, stepAt=line['time'])
        return True

    def read(self, send):
        with open(self.path, 'rb') as f:
            st = os.fstat(f.fileno())
            if self.inode != st.st_ino or st.st_size < self.offset:
                # A rewrite (retry or archive) can remove a card entirely.
                if self.inode is not None:
                    self.due |= bool(self.rows)
                    self.rows.clear()
                self.inode, self.offset = st.st_ino, 0
            f.seek(self.offset)
            for raw in f:
                if not raw.endswith(b'\n'):
                    break
                try:
                    line = json.loads(raw)
                    load(line)
                    self.due |= self.apply(line)
                    if self.during is not None:
                        self.during.append({k: line[k] for k in (*KEYS, 'testFile', 'noIssue', 'branch', 'time', 'of', 'result', 'before') if k in line})
                except (ValueError, TypeError, KeyError) as e:
                    send('error', error=f'cards.jsonl at byte {self.offset}: {e}')
                self.offset += len(raw)

    def poll(self, changes, send, every):
        if ('state', 'cards.jsonl') in changes:
            try:
                self.read(send)
            except OSError as e:
                send('error', error=f'cards.jsonl at byte {self.offset}: {e}')
        if self.ready and self.due and time.monotonic() >= self.after:
            send('belt', cards=list(self.rows.values()))
            self.after = time.monotonic() + every
            self.due = False
