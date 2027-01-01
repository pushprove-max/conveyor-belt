# SPDX-License-Identifier: Apache-2.0
"""Transcript fixtures shared by the tests of GET /api/terms/:id/chat."""
import json
import sqlite3
from contextlib import closing


def _jsonl(records):
    return ''.join(json.dumps(r) + '\n' for r in records)


def _make_opencode_db(db_path, session_id, count, *, pad=''):
    with closing(sqlite3.connect(db_path)) as db:
        db.executescript(
            'CREATE TABLE session_message (id TEXT PRIMARY KEY, session_id TEXT, seq INTEGER, type TEXT, time_updated INTEGER);'
            'CREATE TABLE session_part (message_id TEXT, session_id TEXT, ordinal INTEGER, type TEXT, call_id TEXT, '
            'time_updated INTEGER, data TEXT, PRIMARY KEY (session_id, message_id, ordinal));'
        )
        for i in range(count):
            mid = f'm{i:04d}'
            role = 'user' if i % 2 == 0 else 'assistant'
            db.execute(
                'INSERT INTO session_message VALUES (?, ?, ?, ?, ?)',
                (mid, session_id, i, role, 1000 + i),
            )
            db.execute(
                'INSERT INTO session_part VALUES (?, ?, ?, ?, ?, ?, ?)',
                (mid, session_id, 0, 'text', None, 1000 + i, json.dumps({'text': f'ev-{i}{pad}'})),
            )
        db.commit()


def _opencode_answer(db_path, session_id, seq, model, variant):
    with closing(sqlite3.connect(db_path)) as db:
        if not any(col[1] == 'data' for col in db.execute('PRAGMA table_info(session_message)')):
            db.execute('ALTER TABLE session_message ADD COLUMN data TEXT')
        db.execute('INSERT INTO session_message VALUES (?, ?, ?, ?, ?, ?)', (
            f'{session_id}-{seq}', session_id, seq, 'assistant', 1000 + seq,
            json.dumps({'model': {'id': model, 'providerID': 'openrouter', 'variant': variant}, 'content': []})))
        db.commit()


def _running(page):
    return page.get('model'), page.get('effort')
