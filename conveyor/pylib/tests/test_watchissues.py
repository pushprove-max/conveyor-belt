# SPDX-License-Identifier: Apache-2.0
"""watchissues (the issuesNow line of `conveyor.sh watch`): open issues absent from the last snapshot or whose hold
differs, computed from the feed's own GitHub issue list and control.json without a build or added GitHub call. Run by
conveyor/unit/unit.sh when pylib/watchissues.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import json
import os
import tempfile
import unittest

from pylib import watchissues
from pylib.tests import snapfix
from pylib.watchissues import IssuesNow


def issue(num, title=None, labels=(), author_association='OWNER', **extra):
    return {
        'number': num,
        'title': f'issue {num}' if title is None else title,
        'body': '',
        'labels': [{'name': lb} for lb in labels],
        'authorAssociation': author_association,
        **extra,
    }


def snapshot(order=(), holding=(), waiting=(), skipped=(), belt=(), awaiting=(), umbrellas=(), open_held=(), open_issues=()):
    return {
        'queue': {
            'order': [{'issue': n} for n in order],
            'holding': [{'issue': n} for n in holding],
            'waiting': [{'issue': n} for n in waiting],
            'skipped': [{'issue': n} for n in skipped],
        },
        'belt': [{'issue': n} for n in belt],
        'awaitingDeploy': [{'issue': n} for n in awaiting],
        'open': {
            'umbrellas': [{'issue': n} for n in umbrellas],
            'held': [h if isinstance(h, dict) else {'issue': h} for h in open_held],
            'issues': [{'issue': n} for n in open_issues],
        },
    }


class TestIssuesNow(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.state, self.main, self.github = (os.path.join(tmp.name, n) for n in ('state', 'main', 'github'))
        for d in (self.state, os.path.join(self.main, '.conveyor'), self.github):
            os.makedirs(d)
        self.write_pack(snapfix.PACK)
        self.tracker = IssuesNow(self.state, self.main, self.github)

    def write_pack(self, pack):
        with open(os.path.join(self.main, '.conveyor', 'project.json'), 'w', encoding='utf-8') as f:
            json.dump(pack, f)

    def write_control(self, data):
        with open(os.path.join(self.state, 'control.json'), 'w', encoding='utf-8') as f:
            f.write(data if isinstance(data, str) else json.dumps(data))

    def write_issues(self, data):
        with open(os.path.join(self.github, 'issues'), 'w', encoding='utf-8') as f:
            f.write(data if isinstance(data, str) else json.dumps(data))

    def test_new_issue_emitted_with_shape_sorted_areas_priority_and_now(self):
        # Bug caught: a newly filed issue absent from the last snapshot was invisible until the next snapshot build,
        # or lost its priority/areas/held/now fields or unsorted area labels.
        self.write_issues([
            issue(1, labels=['P1']),
            issue(9, title='x' * 250, labels=['area:ui', 'P0', 'area:api']),
        ])
        self.write_control({'held': [9], 'now': [9]})
        self.tracker.note_snapshot(snapshot(order=[1]))
        got = self.tracker.changed()
        self.assertEqual(got, [{
            'issue': 9,
            'title': 'x' * 200,
            'priority': 'P0',
            'areas': ['area:api', 'area:ui'],
            'held': True,
            'now': True,
        }])
        self.assertIsNone(self.tracker.changed(), 'unchanged delta must not emit a duplicate line')

    def test_release_sends_held_false_and_hold_sends_held_true_and_revert_emits_empty(self):
        # Bug caught: releasing a held issue or holding a queued issue waited for a full snapshot rebuild; reverting
        # back to match the snapshot failed to send [] to clear the stale override on the page.
        self.write_issues([issue(7, labels=['P1']), issue(8, labels=['P2'])])
        self.write_control({'held': [7]})
        self.tracker.note_snapshot(snapshot(holding=[7], order=[8]))
        self.assertIsNone(self.tracker.changed(), 'no initial empty issuesNow line when snapshot matches')

        self.write_control({'held': [8]})
        self.assertEqual(self.tracker.changed(), [
            {'issue': 7, 'title': 'issue 7', 'priority': 'P1', 'areas': [], 'held': False, 'now': False},
            {'issue': 8, 'title': 'issue 8', 'priority': 'P2', 'areas': [], 'held': True, 'now': False},
        ])

        self.write_control({'held': [7]})
        self.assertEqual(self.tracker.changed(), [], 'reverting to match the snapshot must send an empty list')
        self.assertIsNone(self.tracker.changed(), 'repeating the empty delta must emit nothing')

    def test_excludes_closed_prs_umbrellas_label_rules_and_snapshot_non_queue_issues(self):
        # E1. Bug caught: closed issues, PRs, umbrellas, built/never/disabled-priority/disabled-followup issues, or
        # issues already in the snapshot outside the queue (belt, awaitingDeploy, open.umbrellas, and open.held rows
        # without an approve reason such as blocked cards or landed-open issues) leaked into issuesNow as newly added
        # Queue rows (even if held in control.json), while issues in queue.holding/queue.waiting also present in
        # open.held/open.issues must still report hold changes.
        self.write_control({'held': [16], 'rules': {'never': ['area:skip'], 'followups': False, 'P2': False}})
        self.write_issues([
            issue(1, state='CLOSED'),
            issue(2, isPullRequest=True),
            issue(3, pull_request={'url': 'https://api.github.com/repos/o/r/pulls/3'}),
            issue(4, pullRequest={'id': 'x'}),
            issue(5, url='https://github.com/o/r/pull/5'),
            issue(6, parts=[{'number': 60, 'open': True}]),
            issue(7, labels=['built']),
            issue(8, labels=['area:skip']),
            issue(9, labels=['follow-up', 'P0']),
            issue(10, labels=['P2']),
            issue(11, labels=['P1']),  # on belt
            issue(12, labels=['P1']),  # awaitingDeploy
            issue(13, labels=['P1']),  # queue.skipped
            issue(14, labels=['P1']),  # open.umbrellas
            issue(15, labels=['P1'], state='OPEN'),  # the one valid new issue
            issue(16, labels=['P1']),  # in open.held + open.issues as a blocked card (no approve reason)
            issue(17, labels=['P1']),  # in open.held + open.issues as landed-open (no approve reason)
            issue(18, labels=['P1']),  # in queue.holding AND open.held + open.issues: released -> held=False
        ])
        self.tracker.note_snapshot(snapshot(
            holding=[18],
            belt=[11],
            awaiting=[12],
            skipped=[13],
            umbrellas=[14],
            open_held=[
                {'issue': 16, 'reasons': [{'kind': 'card', 'step': 'blocked', 'card': 'c16'}]},
                {'issue': 17, 'reasons': [{'kind': 'card', 'step': 'landed', 'card': 'c17', 'open': 1}]},
                {'issue': 18, 'reasons': [{'kind': 'you'}]},
            ],
            open_issues=[16, 17, 18],
        ))
        got = self.tracker.changed()
        self.assertEqual([(x['issue'], x['held']) for x in got], [(15, False), (18, False)])

    def test_heldnew_collaborator_start_seen_and_filedheld(self):
        # Bug caught: issuesNow disagreed with snapshot/upnext/ on whether an outside/collaborator issue or filed-held
        # follow-up is held, flashing it in Up Next before the snapshot put it in Held Back.
        self.write_issues([
            issue(1, author_association='NONE'),
            issue(2, author_association='COLLABORATOR'),
            issue(3, author_association='COLLABORATOR'),
            issue(4, labels=['follow-up'], body='Summary\n\nFiled held: it names an unapproved change\n'),
        ])
        self.write_control({'startCollaborator': 'held', 'startSeen': [3]})
        self.tracker.note_snapshot(snapshot())
        got = {x['issue']: x['held'] for x in self.tracker.changed()}
        self.assertEqual(got, {1: True, 2: True, 3: False, 4: True})

        self.write_control({'startCollaborator': 'queue', 'startSeen': [3]})
        got = {x['issue']: x['held'] for x in self.tracker.changed()}
        self.assertEqual(got, {1: True, 2: False, 3: False, 4: True})

    def test_missing_or_corrupt_inputs_emit_nothing_instead_of_guessing(self):
        # E2. Bug caught: a corrupt or non-whole control.json (wrong type for held, bool in held, or over nowmax)
        # defaulted to empty holds and emitted held=false for held issues instead of being refused by control.core.
        self.write_issues([issue(7)])
        self.tracker.note_snapshot(snapshot(holding=[7]))

        over = list(range(1, watchissues._ctl_facts()['nowmax'] + 2))  # one more than NOWMAX (lib/control.sh)
        for bad in ('{not json', '[]', {'held': 'not-a-list'}, {'held': [True, '1', 7]}, {'now': over}):
            self.write_control(bad)
            self.assertIsNone(self.tracker.changed(), f'expected invalid control {bad!r} to be refused')

        self.write_control({})
        self.write_issues('{not json')
        self.assertIsNone(self.tracker.changed())

        self.write_issues([issue(7)])
        os.remove(os.path.join(self.main, '.conveyor', 'project.json'))
        self.assertIsNone(self.tracker.changed())

    def test_odd_issue_entries_and_card_id_in_now_are_ignored(self):
        # Bug caught: malformed entries in issues or string card ids in a valid control.json now list crashed the feed
        # or emitted bad rows; whole float issue numbers in held (core.Num) still match their issue.
        self.write_control({'held': [2.0], 'now': [2, 'c20261221T000000-proj-0']})
        self.write_issues([
            'not-a-dict',
            {'number': True, 'title': 'bool'},
            {'number': 0, 'title': 'zero'},
            {'number': 1, 'title': 123, 'authorAssociation': 'OWNER'},
            issue(2, labels=['P1', 'bad-label', {'name': 5}]),
        ])
        self.tracker.note_snapshot(snapshot())
        self.assertEqual(self.tracker.changed(), [
            {'issue': 2, 'title': 'issue 2', 'priority': 'P1', 'areas': [], 'held': True, 'now': True},
        ])

    def test_snapshot_baseline_absorbs_or_keeps_sent(self):
        # Bug caught: an older snapshot finishing without a new issue cleared sent so a later close failed to send [];
        # while a newer snapshot containing the issue must reset sent so no spurious [] follows a later change.
        self.write_issues([issue(1), issue(2)])
        self.write_control({})
        self.tracker.note_snapshot(snapshot(order=[1]))
        self.assertEqual([x['issue'] for x in self.tracker.changed()], [2])

        # Older snapshot still lacks #2 -> sent is kept, so closing #2 emits [].
        self.tracker.note_snapshot(snapshot(order=[1]))
        self.write_issues([issue(1)])
        self.assertEqual(self.tracker.changed(), [])

        # Newer snapshot absorbs #2 -> sent resets to None, so closing #2 emits nothing.
        self.write_issues([issue(1), issue(2)])
        self.assertEqual([x['issue'] for x in self.tracker.changed()], [2])
        self.tracker.note_snapshot(snapshot(order=[1, 2]))
        self.assertIsNone(self.tracker.sent)
        self.write_issues([issue(1)])
        self.assertIsNone(self.tracker.changed())

    def test_waiting_issue_hold_change_and_pack_reload(self):
        # Bug caught: holding an issue in queue.waiting was missed when waiting was omitted from the baseline; and
        # pack edits were ignored until watch restarted.
        self.write_issues([issue(5, labels=['area:a'])])
        self.write_control({'held': [5]})
        self.tracker.note_snapshot(snapshot(waiting=[5]))
        self.assertEqual(self.tracker.changed()[0]['held'], True)

        # Updating pack areaPrefix takes effect without creating a new IssuesNow.
        pack = json.loads(json.dumps(snapfix.PACK))
        pack['labels']['areaPrefix'] = 'team:'
        self.write_issues([issue(5, labels=['team:core'])])
        self.write_pack(pack)
        self.assertEqual(self.tracker.changed()[0]['areas'], ['team:core'])

    def test_adopted_start_held_filing_and_reopened(self):
        # E5. Bug caught: watchissues computed held without adopted(), so an owner issue in a startHeld span, a
        # follow-up above the filing mark, or a REOPENED issue not in startSeen emitted held=false while the next
        # snapshot's adopt() put it in Held Back.
        self.write_issues([
            issue(50, stateReason='REOPENED'),  # not in startSeen -> held
            issue(51, stateReason='REOPENED'),  # in startSeen -> released
            issue(101),  # in open-ended startHeld span -> held
            issue(102, labels=['follow-up']),  # follow-up in startHeld span (below filing) -> not held
            issue(103, author_association='COLLABORATOR'),  # collaborator with startCollaborator=queue -> not held
            issue(110),  # above filing mark -> held
            issue(111, labels=['follow-up']),  # follow-up above filing mark -> held
        ])
        self.write_control({
            'start': 'held',
            'startHeld': [{'from': 100, 'to': 105}, {'from': 120, 'to': None}],
            'startCollaborator': 'queue',
            'startSeen': [51],
            'filing': 109,
        })
        self.tracker.note_snapshot(snapshot())
        got = {x['issue']: x['held'] for x in self.tracker.changed()}
        self.assertEqual(got, {50: True, 51: False, 101: True, 102: False, 103: False, 110: True, 111: True})

        # Open-ended startHeld span also holds owner issues past its from mark.
        self.write_control({
            'start': 'held',
            'startHeld': [{'from': 100, 'to': None}],
            'startCollaborator': 'queue',
            'startSeen': [51],
        })
        got = {x['issue']: x['held'] for x in self.tracker.changed()}
        self.assertEqual(got, {50: True, 51: False, 101: True, 102: False, 103: False, 110: True, 111: False})

    def test_release_of_held_and_skipped_issue_emits_held_false(self):
        # E6. Bug caught: _baseline() put every queue.skipped issue into other even when queue.holding also listed it
        # (for example, a held issue with a non-label rule like no live benefit), so releasing it emitted no line.
        self.write_issues([
            issue(7, labels=['P1']),  # in holding + skipped (non-label rule): released -> held=False
            issue(8, labels=['P1']),  # in holding + skipped (non-label rule): still held -> omitted
            issue(9, labels=['P1']),  # in skipped only (unheld): omitted until held changes
            issue(10, labels=['area:skip']),  # in holding + skipped (label rule): excluded by rules.never
        ])
        self.write_control({'held': [8], 'rules': {'never': ['area:skip']}})
        self.tracker.note_snapshot(snapshot(holding=[7, 8, 10], skipped=[7, 8, 9, 10]))
        got = self.tracker.changed()
        self.assertEqual([(x['issue'], x['held']) for x in got], [(7, False)])

    def test_hold_of_skipped_only_or_approve_held_emits_held_true(self):
        # E9. Bug caught: _baseline() put issues only in queue.skipped (for example, skipped by a bad Depends on line)
        # or waiting for a yes (marked {"kind": "approve"} in open.held, in no queue list) into other instead of
        # queue_held as not held, so holding them in control.json emitted no line.
        self.write_issues([
            issue(9, labels=['P1'], body='Depends on: not a valid ref'),
            issue(10, labels=['P1']),
        ])
        self.write_control({})
        self.tracker.note_snapshot(snapshot(
            skipped=[9],
            open_held=[
                {'issue': 9, 'reasons': [{'kind': 'rule', 'rule': 'bad Depends on line'}]},
                {'issue': 10, 'reasons': [{'kind': 'approve'}]},
            ],
            open_issues=[9, 10],
        ))
        self.assertIsNone(self.tracker.changed(), 'unheld skipped/approve issues emit nothing before hold changes')

        self.write_control({'held': [9]})
        self.assertEqual(self.tracker.changed(), [{
            'issue': 9, 'title': 'issue 9', 'priority': 'P1', 'areas': [], 'held': True, 'now': False,
        }])

        self.write_control({'held': [10]})
        self.assertEqual(self.tracker.changed(), [{
            'issue': 10, 'title': 'issue 10', 'priority': 'P1', 'areas': [], 'held': True, 'now': False,
        }])

    def test_odd_open_held_rows_and_blocked_before_approve(self):
        # Bug caught: open.held duplicated _issue_nums() row validation instead of reusing it, and inserting non-approve
        # rows before checking all approve rows put an issue into both other and queue_held so a hold emitted no line.
        self.write_issues([issue(1, labels=['P1']), issue(7, labels=['P1']), issue(10, labels=['P1']), issue(11, labels=['P1'])])
        snap = snapshot(holding=[11])
        # Set open.held directly because snapshot() wraps non-dict items as {'issue': item}.
        snap['open']['held'] = [
            'not-a-dict',
            {'issue': True, 'reasons': [{'kind': 'approve'}]},
            {'issue': 0, 'reasons': [{'kind': 'approve'}]},
            {'issue': '7', 'reasons': [{'kind': 'approve'}]},
            {'issue': 1, 'reasons': [{'kind': 'card', 'step': 'blocked', 'card': 'c1'}]},
            {'issue': 7, 'reasons': [{'kind': 'card', 'step': 'blocked', 'card': 'c7'}]},
            {'issue': 10, 'reasons': [{'kind': 'card', 'step': 'blocked', 'card': 'c10'}]},
            {'issue': 10, 'reasons': [{'kind': 'approve'}]},
            {'issue': 11, 'reasons': [{'kind': 'approve'}]},
        ]
        self.tracker.note_snapshot(snap)
        self.assertEqual(self.tracker.baseline, ({10: False, 11: True}, {1, 7}))

        self.write_control({'held': [1, 7, 10, 11]})
        self.assertEqual(self.tracker.changed(), [{
            'issue': 10, 'title': 'issue 10', 'priority': 'P1', 'areas': [], 'held': True, 'now': False,
        }])

        self.tracker.note_snapshot({'open': {'held': 'bad'}})
        self.assertEqual(self.tracker.baseline, ({}, set()))


if __name__ == '__main__':
    unittest.main()
