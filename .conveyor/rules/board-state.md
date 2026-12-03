# Board rules settings

- A save of part of a setting never cuts an array. Merge the sent items into the stored array, or send the whole
  array. Test a save with an empty array, a missing array and an array of two or more items.
- Undo puts back only what the user changed. Before Undo writes, read the stored value again. When another save
  changed it after the user's change, keep that save and tell the user. Test Undo after a second save from another tab.
- A draft the user types stays until the user saves it or cancels it. A click on the same choice again does not
  discard the draft.
