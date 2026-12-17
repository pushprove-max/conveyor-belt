# SPDX-License-Identifier: Apache-2.0
import base64
import json
import os
import shutil
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch

import dashboard_handlers as h

# Load the collector up to its command table. Use the same kept parts as a live publish.
PUBLISH = r'''
source <(sed '/^case "${1:-}" in/,$d' "$0")
set -e
NOW=1796817600
RUN=$(mktemp -d "$OUT/run.XXXXXX")
cd "$RUN"
cat > conveyor.json
echo '{"limit":null}' > limit.json
echo '{"decisions":null,"unsent":[]}' > decisions.json
echo '{"records":[{"repo":"sample","fast":{"present":true,"ahead":7}}]}' > lanes.json
foremen conveyor.json > foremen.json
publish
'''


class Units(unittest.TestCase):
    def setUp(self):
        h.fresh()
        h.control_setup()
        out = Path(h.OUT)
        for file in ('pulse.html', 'actions.json'):
            shutil.copy(Path(h.VIEW) / file, out)
        (out / 'cache').mkdir()
        fm = Path(h.HM, 'conveyor/state/foreman')
        fm.mkdir(parents=True, exist_ok=True)
        at = '2026-12-09T12:00:00Z'
        (fm / 'session').write_text(f'fm-side {at}\n')
        (fm / 'waiter.pid').write_text('42 abc123 41 fm-side\n')
        (fm / 'watchers.down').write_text('watch-limit.sh\n')
        h.write(os.path.join(h.BIN, 'ps'), '''#!/bin/sh
echo "42 41 bash /conveyor/foreman/waiter.sh"
echo "43 42 python3 -m pylib.foreman.watch_conveyor"
''', 0o755)
        parts = json.loads(Path(h.HERE, 'units-actions.json').read_text())['panels']
        needs = parts['needs']['data']['cards']
        yes, blocked = needs['waiting'][0], needs['blocked'][0]
        h.write(os.path.join(h.F, 'waiting'), str(yes['issue']))
        for c in (yes, blocked):
            c['card'] = f"c20261209T120000-sample-{c['issue']}"
        debug = parts['tests']['data']['testActions']
        debug['actions'][0]['round'] = 'abcdef012345'
        self.snap = {
            'time': at, 'day': at[:10], 'needsYou': {**needs, 'before': []}, 'testActions': debug,
            'queue': {'next': [], 'order': []}, 'belt': [], 'landed': [], 'landedCount': 0,
            'health': {'loop': True, 'builderCap': 3, 'blocked': [], 'waiting': [], 'stuck': [], 'unpushed': []},
            'control': {'mode': 'pause'}, 'cost': {'today': 0, 'week': 0, 'cards': [], 'landedAfter': {}},
        }

    def test_published_changes_and_requests_reach_the_other_end(self):
        # A hand-built panel or a permissive fetch stub hides dropped fields and invalid card or round IDs.
        _, jar = h.login()
        snap = self.snap
        yes = snap['needsYou']['waiting'][0]

        def publish():
            record = {'repo': 'sample', 'steered': True, 'snap': snap}
            subprocess.run(['bash', '-c', PUBLISH, h.SCRIPTS + '/dashboard.sh'], check=True,
                           env=dict(os.environ, CONVEYOR_DASHBOARD_DIR=h.OUT),
                           input=json.dumps({'host': 'buildhost', 'reachable': True, 'records': [record]}), text=True)

        publish()
        feed = h.ds.Feed(h.OUT)
        wait = feed.wait

        # Deliver a second publication at the stream's wait, then disconnect without a timer or a socket.
        def advance(version, timeout):
            if version is not None:
                if snap['belt']:
                    raise BrokenPipeError
                snap['belt'] = [
                    {'issue': 19, 'card': 'c19', 'title': 'Read inputs', 'step': 'build',
                     'live': {'action': 'Read: inputs.js'}},
                    {'issue': 21, 'card': 'c21', 'title': 'Check inputs', 'step': 'test',
                     'track': {'at': 3, 'tests': {'done': 3, 'of': 8}}},
                ]
                snap['queue']['order'] = [{'issue': 22, 'title': 'Next input'}]
                snap['landed'] = [{'issue': 20, 'card': 'c20', 'title': 'Saved input', 'time': snap['time']}]
                snap.update(landedCount=1, control={'mode': 'run'}, metrics={'rates': {'h24': {'cardsPerHour': 6}}})
                publish()
                feed.look()
            return wait(version, 0)

        def evidence(args, timeout, env=None):
            flag, repo, *ids = args[2:]
            self.assertEqual(repo, 'sample')
            if flag == '--shot':
                self.assertEqual(ids[0], yes['card'])
                body = base64.b64encode(ids[1].encode()).decode()
            elif flag == '--debug':
                self.assertEqual(ids, ['abcdef012345'])
                body = json.dumps({'debuggers': [{'text': 'debug output'}]})
            else:
                self.assertEqual((flag, ids), ('--excerpts', [yes['card']]))
                body = json.dumps({'excerpts': [{'at': yes['files']['paths'][0], 'from': 184, 'lines': ['saved source']}]})
            return subprocess.CompletedProcess(args, 0, body)

        feed.wait = advance
        with patch.object(h.ds, 'FEED', [feed]), subprocess.Popen(
            ['node', str(Path(h.HERE, 'units-chain.mjs'))], text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE
        ) as page:
            try:
                for line in page.stdout:
                    url, body = json.loads(line)
                    if body:
                        reply = h.ctl(body, jar, path=url)
                    else:
                        with patch.object(h.ds, 'run_script', evidence):
                            reply = h.get(url, jar)
                    self.assertEqual(reply.status, 200, f'{url} {body}: {reply}')
                    print(json.dumps(reply.text), file=page.stdin, flush=True)
            finally:
                page.stdin.close()
            self.assertEqual(page.wait(), 0)


if __name__ == '__main__':
    unittest.main()
