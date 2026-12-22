# Board terminal rules

- After each `await`, check that the answer still applies before you write state: the entry is not disposed,
  `state.tabs` still holds that entry, the sequence number is the newest, and the page is unlocked and not unloading.
  Test an answer that comes after a tab switch, a lock and a close.
- The active tab changes when the user picks a tab, ends a session, focuses a split pane or locks the page, and when a
  refresh drops a dead session. A change to one of these paths checks the others: the notice, History, the touch keys,
  the saved session and the reconnect of the new tab.
- A close, an eviction, an exit, an error and a user's Disconnect are different ends. Test the banner and whether the
  page reconnects for each one the change touches.
- A session is local or on a build host (`term_is_remote_session_id()`). A change to one side checks the other.
- A server path that takes a ticket, slot, file descriptor or child process gives it back on every exit. Test the
  refused and the failed path.
