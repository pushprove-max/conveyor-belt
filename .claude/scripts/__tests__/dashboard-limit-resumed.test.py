# SPDX-License-Identifier: Apache-2.0
"""card_costs() of dashboard_limit_pricing.py (loaded through dashboard_limit.py) on the line of a resumed Claude call
that ran two models, as the engine reads it (conveyor/jq/sessionread.jq, given the totals the session had before the
call, clb: clbase(), lib/claudelast.sh). Issue 2881. Bug caught: the line's stats.byModel held the result's
modelUsage, which on a resumed session is the session's totals so far, so the Board priced each model's share of the
call at the whole session before it (a warm ping cost as much as the build it kept warm)."""
import importlib.util
import json
import os
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..'))
spec = importlib.util.spec_from_file_location('dashboard_limit', os.path.join(HERE, '..', 'dashboard_limit.py'))
d = importlib.util.module_from_spec(spec)
spec.loader.exec_module(d)
READ = os.path.join(HERE, '..', '..', '..', 'conveyor', 'jq', 'sessionread.jq')
OPUS, HAIKU = 'claude-opus-5-5', 'claude-haiku-5-5'


def mu(i, w, r, o):
    return {'inputTokens': i, 'cacheCreationInputTokens': w, 'cacheReadInputTokens': r, 'outputTokens': o}


# The session before the call: the build's totals on each model.
BEFORE = {OPUS: mu(100, 200000, 4000000, 40000), HAIKU: mu(50, 10000, 300000, 2000)}
# The call's own tokens: Opus 3 in, 1,000 written, 100,000 read, 400 out; Haiku 1 in, 0 written, 20,000 read, 10 out.
OWN = {OPUS: {'input': 3, 'write': 1000, 'read': 100000, 'output': 400}, HAIKU: {'input': 1, 'write': 0, 'read': 20000, 'output': 10}}
# Its result's modelUsage: the session's totals so far, the call's own tokens added to BEFORE.
AFTER = {m: mu(b['inputTokens'] + OWN[m]['input'], b['cacheCreationInputTokens'] + OWN[m]['write'],
               b['cacheReadInputTokens'] + OWN[m]['read'], b['outputTokens'] + OWN[m]['output']) for m, b in BEFORE.items()}


def read(clb):
    """The fields sessionread.jq gives of the resumed call's output, with clb as session1() passes it."""
    use = {'input_tokens': 4, 'cache_creation_input_tokens': 1000, 'cache_read_input_tokens': 120000, 'output_tokens': 410}
    out = '\n'.join(json.dumps(e) for e in [
        {'type': 'system', 'subtype': 'init', 'session_id': 's-1'},
        {'type': 'result', 'is_error': False, 'num_turns': 1, 'session_id': 's-1', 'usage': use, 'modelUsage': AFTER}])
    r = subprocess.run(['jq', '-cRn', '--arg', 'm', OPUS, '--arg', 'e', '', '--argjson', 's', '1', '--argjson', 'clb',
                        json.dumps(clb), '-f', READ], input=out + '\n', capture_output=True, text=True, check=True)
    return json.loads(r.stdout.strip().splitlines()[-1])


def priced(stats):
    step = {'step': 'warm', 'time': '2026-12-01T00:00:00Z', 'model': OPUS,
            'usage': {'input': 4, 'write': 1000, 'write1h': 0, 'read': 120000, 'output': 410}, 'stats': stats}
    return d.card_costs({'since': '2026-11-01T00:00:00Z', 'cards': [{'steps': [step]}]})['cards'][0]['steps'][0]


class ResumedTwoModels(unittest.TestCase):
    def test_priced_from_its_own_tokens(self):
        line = read({'id': 's-1', 'total': BEFORE})
        self.assertEqual({m: {k: v[k] for k in ('input', 'write', 'read', 'output')} for m, v in line['stats']['byModel'].items()}, OWN,
                         f"the resumed call's byModel is not its own tokens: {line['stats']}")
        got = priced({'models': line['stats']['models'], 'byModel': line['stats']['byModel']})
        # Each model's charge from the price table (rate_at) and its own tokens alone: a Board that left Haiku out, or
        # priced a model at its session totals, fails here.
        own = {}
        for m, t in OWN.items():
            p = d.rate_at(m, '2026-12-01T00:00:00Z')
            own[m] = {'usd': round((t['input'] * p[0] + t['write'] * d.write_rate(p) + t['read'] * p[2] + t['output'] * p[1]) / 1e6, 4),
                      'tokens': t['input'] + t['write'] + t['output']}  # the Board's tokens leave cache reads out
        self.assertTrue(all(v['usd'] > 0 for v in own.values()), f'a model of the fixture costs nothing: {own}')
        self.assertEqual((got['usd'], got['pricedBy']), (round(sum(v['usd'] for v in own.values()), 4), own),
                         f'the resumed two-model call is not priced at both models\' own tokens: {got}, not {own}')
        # The same call read with no totals before it (as before the fix) is priced at the session's totals.
        whole = priced(read(None)['stats'])
        self.assertGreater(whole['usd'], 10 * got['usd'], f'the fixture does not tell the session totals from the call: {whole}')


if __name__ == '__main__':
    unittest.main()
