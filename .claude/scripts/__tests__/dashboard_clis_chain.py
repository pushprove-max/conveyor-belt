# SPDX-License-Identifier: Apache-2.0
"""Pass the expired-cache collector reading through the Board routes to the jsdom view."""
import json
import os
import subprocess
import sys
from pathlib import Path
from unittest import mock

import dashboard_handlers as dh


def main(cache):
    sys.path.insert(0, os.path.join(dh.ROOT, 'conveyor'))
    from pylib.snapshot.panels import _panel_health, _read_regular_json

    dh.fresh()
    dh.control_setup()
    dh.fresh_control()
    admin = dh.login(trust=True)[1]
    versions = _read_regular_json(cache)
    host = versions['host']
    health = _panel_health({}, [], None, {}, {}, None, None, versions)
    snapshot = {'updatedAt': host['checkedAt'], 'panels': {'health': health}}
    Path(dh.OUT, 'data.js').write_text('window.DASH = ' + json.dumps(snapshot) + ';', encoding='utf-8')
    feed = dh.ds.Feed(dh.OUT)
    feed.look()
    # Disconnect the stream after the first snapshot, before the heartbeat wait.
    with mock.patch.object(dh.ds, 'FEED', [feed]), mock.patch.object(feed, 'wait', side_effect=[feed.wait(None, 0), BrokenPipeError]):
        events = dh.get('/events', admin)
    assert events.status == 200 and events.text.startswith('event: snapshot'), events
    cli = host['clis']['claude']
    # Reproduce a session that exits between the initial status and the explicit check.
    cli['busyProcesses'] = [{'pid': 1234, 'command': 'claude', 'role': 'session'}]
    worker = {'cli': 'claude', 'jobId': 'cu-chain', 'state': 'starting', 'fromVersion': cli['version']}

    def run(argv, _timeout, **_kw):
        if '--publish' in argv:
            return subprocess.CompletedProcess(argv, 0, '', '')
        command = argv[-1]
        if 'clis update claude' in command:
            host['worker'] = worker
            cli['state'] = 'updating'
            payload = dict(worker, ok=True)
        else:
            if 'clis check --force' in command:
                # Live sessions on the release host would turn this one-click update into Update anyway.
                host['busyUnknown'] = False
                cli.update(latest='2.1.341', busyCards=[], busyProcesses=[])
            else:
                assert 'clis status' in command, command
            payload = host
        return subprocess.CompletedProcess(argv, 0, json.dumps(payload), '')

    with mock.patch.object(dh.ds, 'conveyor_host', return_value=('host', None, dh.M, {})), \
            mock.patch.object(dh.ds, 'run_script', side_effect=run):
        replies = [dh.get('/api/clis', admin), dh.post('/api/clis/check', {}, admin),
                   dh.post('/api/clis/update', {'cli': 'claude', 'machine': 'host'}, admin)]
        worker['state'] = 'verifying'
        replies.append(dh.get('/api/clis', admin))
        worker.update(state='done', completedAt=host['checkedAt'], toVersion=cli['latest'], smokeOk=True, modelsCount=3)
        cli.update(state='up-to-date', version=cli['latest'])
        host['history'].append(dict(worker, ts=host['checkedAt'], status='done', outputTail='smoke <ok>'))
        replies.append(dh.get('/api/clis', admin))
    assert [r.status for r in replies] == [200, 200, 202, 200, 200], replies
    assert json.loads(Path(dh.OUT, 'cli-versions.json').read_text())['history'][0]['smokeOk']
    transcript = [json.loads(events.text.split('data: ', 1)[1]), [[r.status, r.json()] for r in replies]]
    subprocess.run(['node', os.path.join(dh.HERE, 'dashboard-clis-chain.mjs')],
                   input=json.dumps(transcript), text=True, check=True, timeout=20)


if __name__ == '__main__':
    main(sys.argv[1])
