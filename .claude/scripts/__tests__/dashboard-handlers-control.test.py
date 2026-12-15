# SPDX-License-Identifier: Apache-2.0
import json
import os
import shutil
import unittest
from pathlib import Path
from unittest.mock import patch

import dashboard_handlers as h


class ForemanControls(unittest.TestCase):
    def test_unlogged_standing_save_still_dates_the_change_for_stale_snapshots(self):
        h.fresh()
        h.control_setup()
        _, jar = h.login()
        with patch.object(h.ds, 'log_ruling', side_effect=OSError):
            reply = h.ctl(h.act('standing', 'review-retry', 'off'), jar)
        self.assertEqual(reply.status, 500, reply)
        self.assertTrue(reply.body.strip().endswith(b'ruling NOT logged'))
        self.assertGreater(int(reply.headers['X-Answered-At']), 0)

    @patch.dict(os.environ)
    def test_recovery_reaches_the_host_with_intact_arguments_and_logs_each_action(self):
        h.fresh()
        h.control_setup()
        _, jar = h.login()
        folder = Path(h.F)
        card = 'c20250101T000000-sample-42'
        split = card[:-2] + '0'
        note = "Don't expand $(echo shell)".ljust(500, '!')
        log = Path(h.RULINGS)
        # The Board's audit log cannot supply the rulings that triage reads on the host.
        os.environ.pop('CONVEYOR_RULING_LOG')
        os.environ.pop('CONVEYOR_FOREMAN_DIR', None)
        for name in ('conveyor/guards/lib/rulings.sh', 'conveyor/foreman/lib.sh', 'conveyor/foreman/marks.sh', 'conveyor/pylib/fences.py'):
            dest = Path(h.HM, name)
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(Path(h.ROOT, name), dest)
            self.addCleanup(dest.unlink)
        ids = [f'r-20250101-000000-1-{i:06x}' for i in range(3)]
        for rid, source, answer in zip(ids, ('standing', 'ask', 'standing'), ('release #42', 'hold 37', 'release 42 && stop')):
            path = folder / 'state' / ('foreman' if source == 'standing' else 'auto') / 'rulings.jsonl'
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open('a') as out:
                print(json.dumps({'id': rid, 'source': source, 'answer': answer}), file=out)
        rows = []
        for request, expected in [
            (['retry', '42', '--usd', '1'], None),
            (['retry', '42', '--usd', '10000'], None),
            (['retry', '42', '--fresh'], None),
            (['retry', split, '--fresh'], None),
            (['retry', card, '--fresh'], ['retry', '42', '--fresh']),
            (['retry', '42', '--no-decision'], None),
            (['decide', card, note], None),
            (['comment-retry', '42', note], ['retry', '42']),
            (['shut', card], None),
            (['skip-tests', card, 'land'], None),
            (['skip-tests', card, 'fix'], None),
            (['standing', 'first-test-retry', 'on'], ['auto', 'standing', 'first-test-retry', 'on']),
            (['standing', 'push-retry', 'on'], ['auto', 'standing', 'push-retry', 'on']),
            (['standing', 'shut-on-main', 'off'], ['auto', 'standing', 'shut-on-main', 'off']),
            # Each keyword must reach auto reserved as one argument, even for older pack entries.
            (['reserved', 'add', "owner's data"], ['auto', 'reserved', 'add', "owner's data"]),
            (['reserved', 'remove', 'a\u00a0b' * 27], ['auto', 'reserved', 'remove', 'a\u00a0b' * 27]),
            (['undo-auto', ids[0]], ['control', 'hold', '42']),
            (['undo-auto', ids[1]], ['control', 'release', '37']),
        ]:
            with self.subTest(request=request):
                h.fresh_control()
                reply = h.ctl(h.act(*request), jar)
                self.assertEqual(reply.status, 200, reply)
                if request[0] == 'undo-auto':
                    writes = [line for line in h.calls().splitlines() if ' control ' in line]
                    self.assertEqual(writes, [f'CONVEYOR_MAIN={h.HM} ' + ' '.join(expected)])
                else:
                    self.assertEqual(h.lines(folder / 'conveyor-args'), expected or request)
                if request[0] == 'comment-retry':
                    self.assertEqual(h.read(folder / 'gh-argv').split('\0'), ['issue', 'comment', '42', '--body', note, ''])
                    self.assertTrue((folder / 'gh-writes').exists())
                rows.append(json.loads(h.lines(log)[-1]))
                self.assertEqual(rows[-1]['question'], 'Board control: ' + ' '.join(request))
                self.assertEqual(len(h.lines(log)), len(rows))

        # A rejected comment must prevent the retry, even when the host would accept it.
        h.fresh_control()
        (folder / 'gh-fails').touch()
        self.assertEqual(h.ctl(h.act('comment-retry', '42', note), jar).status, 409)
        self.assertFalse(h.calls())

        # A compound ruling can be read but must never trigger a write.
        h.fresh_control()
        self.assertEqual(h.ctl(h.act('undo-auto', ids[2]), jar).status, 400)
        self.assertNotIn(' control ', h.calls())

        # Bad targets, unguarded option numbers and unsafe text must never reach the host or the ruling log.
        h.fresh_control()
        for request in [
            *[('retry', '42', '--usd', cap) for cap in ('0', '10001', '1.5', '1\n', 1)],
            ('retry', '0', '--fresh'), ('retry', card, '--no-decision'), ('retry', '42', '--usd'),
            ('retry', '42', '--fresh', '--no-decision'), ('decide', '42', note),
            ('comment-retry', card, note), ('shut', '42'), ('skip-tests', card, 'stop'),
            ('skip-tests', 'bad', 'land'), ('standing', 'unknown', 'on'), ('standing', 'asked-fix', 'yes'),
            ('reserved', 'add', 'x' * 81), ('reserved', 'remove', 'a\0b'), ('reserved', 'replace', 'topic'),
            # Blank or multiline keywords must not reach auto reserved add.
            ('reserved', 'add', '   '), ('reserved', 'add', 'two\nlines'),
            ('undo-auto', 'bad'), ('decide', card, '2'),
            *[(action, key, text) for action, key in [('decide', card), ('comment-retry', '42')]
              for text in ('', ' padded', 'two\nlines', note + '!')],
        ]:
            with self.subTest(request=request):
                self.assertEqual(h.ctl(h.act(*request), jar).status, 400)
        self.assertFalse(h.lines(folder / 'ssh-calls'))
        self.assertEqual(len(h.lines(log)), len(rows))


if __name__ == '__main__':
    unittest.main()
