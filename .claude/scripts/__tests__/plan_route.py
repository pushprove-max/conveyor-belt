# SPDX-License-Identifier: Apache-2.0
"""Run the plan chain request from a file so the Board harness can restart it in its virtualenv."""
import base64
import json
import os
import sys

import dashboard_handlers as dh

dh.fresh()
dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({'records': [{'repo': 'sample', 'main': os.environ['R']}]}))
_, jar = dh.login()
url = '/' + sys.argv[1]
if url.startswith('/api/plans/issues?'):
    gh = os.path.join(dh.BIN, 'gh')
    # stub: supply one open issue for Load GitHub Issue without contacting GitHub.
    dh.write(gh, """#!/usr/bin/env bash
[[ $* == 'issue list --state open '* ]] || exit 1
echo '[{"number":47,"labels":[{"name":"bug"},{"name":"board"}],"title":"Keep filters","body":"Save the query"}]'
""", 0o755)
r = dh.post(url, json.loads(sys.argv[2]), jar) if len(sys.argv) > 2 else dh.get(url, jar)
assert r.status == 200, (r.status, r.body)
print(base64.b64encode(r.body).decode() if '/shots/' in url else r.text)
