# SPDX-License-Identifier: Apache-2.0
"""Run the plan chain request from a file so the Board harness can restart it in its virtualenv."""
import json
import os
import sys

import dashboard_handlers as dh

dh.fresh()
dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({'records': [{'repo': 'sample', 'main': os.environ['R']}]}))
_, jar = dh.login()
url = '/' + sys.argv[1]
r = dh.post(url, json.loads(sys.argv[2]), jar) if len(sys.argv) > 2 else dh.get(url, jar)
assert r.status == 200, r
print(r.text)
