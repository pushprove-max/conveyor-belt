# SPDX-License-Identifier: Apache-2.0
"""card_costs() of dashboard_limit_pricing.py (loaded through dashboard_limit.py) on the cards the rows view makes of
the card records (pylib.views rows, as rows() of lib/views.sh gives them to the snapshot): a split line whose judge was
asked (splitcall(), lib/slices.sh: it has sec) is a step of its card, priced at its model into the card's total and, in
the last 24 hours, into the models the window counts. Bugs caught: a split line was no step of its card, so the split
judge's calls were priced at $0 in the card's total and missing from the 24 hours; a split line whose judge was not
asked (no sec, no usage) became an unpriced step, so its card had no total; Metrics (rates() of
pylib/snapshot/timerates.py and of jq/metrics.jq) left split steps out, so their dollars were $0 in its 24 hours, or
could drop a split step left unpriced from the steps it counts as left out; and
left keep-warm pings (warm lines) out, so their dollars were in no step of Metrics, where they belong under fix."""
import importlib.util
import json
import os
import subprocess
import sys
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..'))
sys.path.insert(0, os.path.join(HERE, '..', '..', '..', 'conveyor'))
spec = importlib.util.spec_from_file_location('dashboard_limit', os.path.join(HERE, '..', 'dashboard_limit.py'))
d = importlib.util.module_from_spec(spec)
spec.loader.exec_module(d)
from pylib import views  # after the path to it is set
from pylib.snapshot.timerates import rates

with open(os.path.join(HERE, '..', '..', '..', 'conveyor', 'jq', 'metrics.jq'), encoding='utf-8') as f:
    METRICS = f.read()

NOW = time.time()
# The judge j at $1 input and $2 output a million tokens: 1,000,000 input and 500,000 output tokens are $2.
# The judge k has a price row too, but no split call exactly priced at k is in the window.
PRICES = {'j': {'input': 1, 'output': 2, 'cacheRead': 0}, 'k': {'input': 1, 'output': 2, 'cacheRead': 0}}
USAGE = {'input': 1000000, 'write': 0, 'write1h': 0, 'read': 0, 'output': 500000}
SPLIT = {'verdict': 'keep', 'why': 'one change', 'mode': 'on', 'hash': 'h',
         'size': {'doneWhen': 3, 'files': 1, 'areas': 1, 'chars': 10}}


def stamp(age):
    return time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(NOW - age))


def line(card, issue, step, age, **more):
    return {'card': card, 'issue': issue, 'step': step, 'time': stamp(age), 'tokens': {'claude': 0, 'codex': 0},
            'result': 'ok', 'sha': '', 'reason': '', **more}


def asked(card, issue, age):
    """The split line of a card whose judge was asked: its model, tokens, usage and sec (splitcheck())."""
    return line(card, issue, 'split', age, result='kept', split=SPLIT, model='j', effort='medium', sec=4,
                tokens={'claude': 1500000, 'codex': 0}, usage=USAGE)


def priced(lines):
    """The cards of lines, as the rows view makes them, priced with the 24 hours as the window (since)."""
    data = ''.join(json.dumps(x) + '\n' for x in lines).encode()
    rows = views.VIEWS['rows'][2](views.records(data), '3', 'a', 'b', 'c', 'd', 'e', 'f')
    part = d.card_costs({'cards': rows, 'prices': PRICES, 'since': stamp(86400)})
    return {c['card']: c for c in part['cards']}, {s['model']: s['sessions'] for s in part.get('seen', [])}


class SplitPriced(unittest.TestCase):
    def test_split_step_in_card_and_24h(self):
        # c1-7: its judge asked 50 minutes ago; c2-8: two days ago; c3-9: under the limits (no judge, no sec).
        cards, seen = priced([
            line('c1-7', 7, 'picked', 3600), asked('c1-7', 7, 3000),
            line('c2-8', 8, 'picked', 2 * 86400 + 600), asked('c2-8', 8, 2 * 86400),
            line('c3-9', 9, 'picked', 3600), line('c3-9', 9, 'split', 3000, result='kept', split={**SPLIT, 'verdict': 'under'}),
            # c5-11: its judge asked three hours ago, with no usage in its answer (askuse(): sec and unread, no usage).
            line('c5-11', 11, 'picked', 3 * 3600 + 600), line('c5-11', 11, 'split', 3 * 3600, result='kept', split=SPLIT, model='j',
                                                               effort='medium', sec=4, unread='the answer holds no token usage'),
            # c6-12: the same, at the same time, on k: with no exactly priced split call at k, estimate_rest() leaves it unpriced.
            line('c6-12', 12, 'picked', 3 * 3600 + 600), line('c6-12', 12, 'split', 3 * 3600, result='kept', split=SPLIT, model='k',
                                                              effort='medium', sec=4, unread='the answer holds no token usage'),
        ])
        self.assertEqual([s.get('usd') for s in cards['c6-12']['steps']], [None],
                         'c6-12: the unread split call on k, with no split call priced at k to estimate from, got a price')
        for c in ('c1-7', 'c2-8'):
            got = [[s.get('step'), s.get('usd')] for s in cards[c]['steps']]
            self.assertEqual((cards[c]['usd'], got), (2.0, [['split', 2.0]]),
                             f'{c}: the split judge call (1,000,000 input and 500,000 output tokens on j) is not priced in its card total')
        self.assertEqual((cards['c3-9']['usd'], cards['c3-9']['steps']), (0, []),
                         'c3-9: a split line with no judge asked (no sec) became a step of its card')
        self.assertEqual(seen.get('j'), 2,
                         f'the 24 hours do not count the two split judge calls within them (c1-7, c5-11), or count the one of two days ago: {seen}')
        # Bug caught: Metrics' step kinds (KIND of snapshot/timerates.py, $kind of jq/metrics.jq) had no split, so the
        # $2 of c1-7's split judge was in its card total but $0 in Metrics -> 24 hours. Both the port and the jq run.
        # Bug caught too: a Metrics that counted priced split calls alone dropped c5-11's, whose judge gave no usage:
        # its running hour, its estimated $2 (card_costs() prices an unread step at the average of its kind) and its
        # estimated step were missing from the 24 hours.
        # Bug caught too: a Metrics that dropped steps with no price (usd null) left c6-12's split call out of leftOut,
        # so the 24 hours showed no step left out of its dollars.
        cs = list(cards.values())
        got = rates(cs, {}, [], [], 60, [], NOW, NOW - 7 * 86400, NOW - 14 * 86400, {}, {}, None)
        got = [got['h24']['usd'], got['h24']['byStep']['judge']['usd'], got['h24']['prev']['usd'], got['d7']['usd'],
               got['h24']['runningHours'], got['h24']['estimate'], got['h24']['leftOut']]
        prog = METRICS + ('\nrates($cs; {}; []; []; 60; []; $now; $now - 604800; $now - 1209600; {}; {}; null)'
                          ' | [.h24.usd, .h24.byStep.judge.usd, .h24.prev.usd, .d7.usd, .h24.runningHours, .h24.estimate, .h24.leftOut]')
        out = subprocess.run(['jq', '-nc', '--argjson', 'cs', json.dumps(cs), '--argjson', 'now', str(NOW), prog],
                             capture_output=True, text=True, check=True).stdout
        for who, v in (('timerates.py', got), ('metrics.jq', json.loads(out))):
            self.assertEqual(v, [4, 4, 0, 6, 2, 1, 1],
                             f'{who}: Metrics [24 hours, its judge, the 24 hours before, 7 days, running hours, estimated steps,'
                             f' steps left out] do not count the $2 of each split judge call, drop the one with no usage,'
                             f' or do not count the unpriced one as left out with no dollars: {v}')


class WarmPriced(unittest.TestCase):
    def test_warm_ping_under_fix(self):
        # Bug caught: Metrics' step kinds (KIND of snapshot/timerates.py, $kind of jq/metrics.jq) had no warm, so a
        # keep-warm ping (a warm line with usage, warmstop(), lib/claudelast.sh) was in its card total but $0 in
        # Metrics: not in the 24 hours, not under fix. c4-10: one ping answered ($2), one that got no answer (no usage).
        cards, _ = priced([
            line('c4-10', 10, 'picked', 3600), line('c4-10', 10, 'warm', 3000, model='j', sec=3, usage=USAGE),
            line('c4-10', 10, 'warm', 2900, result='failed', model='j', sec=2, reason='the ping got no answer'),
        ])
        got = [[s.get('step'), s.get('usd')] for s in cards['c4-10']['steps']]
        self.assertEqual((cards['c4-10']['usd'], got), (2.0, [['warm', 2.0]]),
                         'c4-10: the answered ping is not priced in its card total, or the one with no usage is a step')
        cs = list(cards.values())
        got = rates(cs, {}, [], [], 60, [], NOW, NOW - 7 * 86400, NOW - 14 * 86400, {}, {}, None)
        got = [got['h24']['usd'], got['h24']['byStep']['fix']['usd'], got['h24']['byStep']['judge']['usd'], got['h24']['runningHours']]
        prog = METRICS + ('\nrates($cs; {}; []; []; 60; []; $now; $now - 604800; $now - 1209600; {}; {}; null)'
                          ' | [.h24.usd, .h24.byStep.fix.usd, .h24.byStep.judge.usd, .h24.runningHours]')
        out = subprocess.run(['jq', '-nc', '--argjson', 'cs', json.dumps(cs), '--argjson', 'now', str(NOW), prog],
                             capture_output=True, text=True, check=True).stdout
        for who, v in (('timerates.py', got), ('metrics.jq', json.loads(out))):
            self.assertEqual(v, [2, 2, 0, 1],
                             f'{who}: Metrics [24 hours, its fix, its judge, running hours] do not count the $2 ping under fix: {v}')


if __name__ == '__main__':
    unittest.main()
