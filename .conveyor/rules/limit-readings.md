# Usage limit reader rules

- Keep a reading's login, answer time and error together. Never join the login of one source to the figures of
  another. Test a login switch in the same folder between two reads.
- Set a reading's time to when the answer came, not when the build or collect began. Parse times with the shared
  parser (`iso_epoch()` in `conveyor/pylib/snapshot/jqv.py`, wrapped by `epoch()` in
  `.claude/scripts/dashboard_limit_usage.py`), and test whole seconds, fractions and an offset.
- Drop any window whose reset time has passed, including from a cached or live snapshot. Test one second before
  and one second after the reset.
- Tell apart a CLI that is absent, one with no reading yet and one whose read failed. Test all three.
- Before sending a request, check the newest reading of each source and the kept 429 deadline (`in_backoff()` in
  `.claude/scripts/dashboard_limit_usage.py`).
