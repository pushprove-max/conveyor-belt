# Board state

- A save of part of a setting never cuts an array. Merge the sent items into the stored array, or send the whole
  array. Test a save with an empty array, a missing array and an array of two or more items.
- Undo puts back only what the user changed. Guard each Undo write on the host under its lock (such as `from`, `--was`,
  `--at`, `--released` or `undoes`), checking the stored value against what the user's change left or what Undo was built
  from, rather than reading and then writing unconditionally. When another save changed the value after the user's
  change (including one that reaches the host between a read and the write), refuse Undo, keep that save and tell the
  user. Test Undo after a second save from another tab and when a second save changes the stored value before the
  guarded write runs.
- When a poll, SSE update or read refresh redraws a Board panel or Plan drawer, keep open folds, Wrap settings,
  open drawers and keyboard focus. Keep each reply or edit composer on the same item. If a merge renumbers the
  item, remap its ID. If the item is gone, close the composer and clear its target. In jsdom, simulate a refresh
  and check that the state survives, the drawer still closes and the composer follows or loses its target as above.
- Tag each temporary “started” note or banner with the target ID and the round or run token. Clear it automatically
  when the refreshed snapshot for that target reaches that round or run or shows a terminal state. In jsdom,
  simulate refreshes and check that an older snapshot keeps the note and that either condition clears it.
