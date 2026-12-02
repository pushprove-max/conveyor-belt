# SPDX-License-Identifier: Apache-2.0
"""The selection math of a card's tests (select.py: the coverage map, the links and the caps; readers.py: the last
passes' readers; rerun.py: the list of a run again) and its one-call CLI (__main__.py):

  cd conveyor && python3 -S -m pylib.testsel select < request.json   # the <worktree>.testlist object
  cd conveyor && python3 -S -m pylib.testsel rerun < request.json    # the <worktree>.rerun text
  cd conveyor && python3 -S -m pylib.testsel cov < request.json      # covof's math of one changed shell file
  cd conveyor && python3 -S -m pylib.testsel narrow < request.json   # test-changed.sh's narrowing decisions
  cd conveyor && python3 -S -m pylib.testsel readers < request.json  # readersin()'s readers of a change

The request names what git and the engine have read; __main__.py says its keys."""
