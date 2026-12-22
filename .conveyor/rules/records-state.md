# Records and state rules

Core: yes

- These paths keep core state: a change with code a caller can run needs a check through its real caller.
- A reader of cards reads all of them: active, retried, archived and adopted legacy cards. Test each kind.
- A name with a prefix and a length limit keeps the whole limit with the prefix in it. Test a name of the limit
  length, one character over and one character under.
- A write that must survive a power loss syncs the file and its folder. Where `F_FULLFSYNC` is there (macOS), use it,
  as `conveyor/pylib/tables.py` does. When it fails, report the failure.
- Take the lock before you read the state you change. Never read first and lock later. Test a second writer that
  acts between the read and the write, through the real caller.
- A plan may read outside the lock only when its commit checks each value it rests on again under the lock. A value
  that changed makes the commit pass over that candidate or plan again. Test changing the value between the plan and
  the commit, through the real caller.
- A cursor or time-ordered scan orders and resumes on (time, id), not time alone. Retries keep all inputs. Test two
  cards of one second across a page limit.
