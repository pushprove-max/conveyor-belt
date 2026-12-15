# Foreman stop and process rules

- Before you signal or report a process, check again that it is the one you read: its pid and start time, or its
  lock owner. A pid alone can be a new process.
- A list of what a stop or restart acts on comes from the code that starts those processes, not a second list.
- Test each stop or restart with a second actor that starts, ends or lands between your read and your act, through
  the real caller.
- Keep waiter ACK and handoff temporary files in the persistent Foreman state directory. Never use `TMPDIR` for them.
- Persist wake-seen state before stopping a watcher or handing off a wake so `SIGTERM` cannot lose reported keys.
- Exclude headless exec runs and same-process child or subagent sessions before claiming or prompting for takeover.
