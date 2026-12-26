# SPDX-License-Identifier: Apache-2.0
"""python3 -S -m pylib.snapshot <state folder> <key>=<value>...: the snapshot (assemble.py) when no daemon
runs; stdb_rpc -m snapshot gives the same answer from the daemon."""
import gc
import sys

from .assemble import main

gc.disable()
sys.exit(main(sys.argv[1:]))
