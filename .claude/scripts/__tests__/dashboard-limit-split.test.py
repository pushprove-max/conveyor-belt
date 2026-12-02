# SPDX-License-Identifier: Apache-2.0
"""card_costs() of dashboard_limit_pricing.py (loaded through dashboard_limit.py) on the cards the rows view makes of
the card records (pylib.views rows, as rows() of lib/views.sh gives them to the snapshot): a split line whose judge was
asked (splitcall(), lib/slices.sh: it has sec) is a step of its card, priced at its model into the card's total and, in
the last 24 hours, into the models the window counts. Bugs caught: a split line was no step of its card, so the split
judge's calls were priced at $0 in the card's total and missing from the 24 hours; a split line whose judge was not
asked (no sec, no usage) became an unpriced step, so its card had no total."""
import importlib.util
import json
import os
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

NOW = time.time()
# The judge j at $1 input and $2 output a million tokens: 1,000,000 input and 500,000 output tokens are $2.
PRICES = {'j': {'input': 1, 'output': 2, 'cacheRead': 0}}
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
        ])
        for c in ('c1-7', 'c2-8'):
            got = [[s.get('step'), s.get('usd')] for s in cards[c]['steps']]
            self.assertEqual((cards[c]['usd'], got), (2.0, [['split', 2.0]]),
                             f'{c}: the split judge call (1,000,000 input and 500,000 output tokens on j) is not priced in its card total')
        self.assertEqual((cards['c3-9']['usd'], cards['c3-9']['steps']), (0, []),
                         'c3-9: a split line with no judge asked (no sec) became a step of its card')
        self.assertEqual(seen.get('j'), 1,
                         f'the 24 hours do not count the one split judge call within them (c1-7), or count the one of two days ago: {seen}')


if __name__ == '__main__':
    unittest.main()
