# Records and state rules

Core: yes

- These paths keep core state: a change with code a caller can run needs a check through its real caller.
- A card reader reads every card: active, retried, archived and adopted legacy. Test each kind.
- A prefixed name with a length limit keeps the whole limit, prefix included. Test a name at the limit, one character
  over and one under.
- A write that must survive a power loss syncs the file and its folder. Use `F_FULLFSYNC` on macOS, as
  `conveyor/pylib/tables.py` does. Report a failure.
- Take the lock before you read the state you change. Never read first and lock later. Test a second writer that
  acts between the read and the write, through the real caller.
- A cursor or time-ordered scan orders and resumes on (time, id), not time alone. Retries keep all inputs. Test two
  cards of one second across a page limit.
