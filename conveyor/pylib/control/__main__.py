# SPDX-License-Identifier: Apache-2.0
"""python3 -S -m pylib.control: see pylib/control/__init__.py."""
import sys

from . import core, main

if sys.argv[1:2] == ["parents"]:
    try:
        record = core.load(sys.stdin.read())
        core.migrate_parents(record, sys.argv[2], sys.argv[3])
        print(core.dump(record))
    except core.Refused as e:
        sys.exit(str(e))
    sys.exit(0)

sys.exit(main(sys.argv))
