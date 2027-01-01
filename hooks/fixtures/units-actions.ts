// SPDX-License-Identifier: Apache-2.0
// The two files of the Board the Pulse pane's Actions tab reads, for units.test.tsx (a mod test cannot read a file
// of the plugin): ACTIONS, the whole of .claude/dashboard/actions.json, and NEEDS_FIXES, the FIXES block of
// .claude/dashboard/parts/needs-actions.js. One JSON string a line; hooks/units-actions-fixture.test.sh checks that each is
// those lines of its file, so a change to either file fails that test until this one has it too.
export const ACTIONS = [
  "[",
  "  {\"id\": \"pause\", \"presses\": 1, \"undo\": \"resume\", \"key\": \"p\"},",
  "  {\"id\": \"resume\", \"presses\": 1, \"undo\": \"pause\", \"key\": \"p\"},",
  "  {\"id\": \"stop\", \"presses\": 2, \"undo\": null, \"key\": \"s\"},",
  "  {\"id\": \"machine-pause\", \"presses\": 1, \"undo\": \"machine-resume\", \"key\": \"a\"},",
  "  {\"id\": \"machine-resume\", \"presses\": 1, \"undo\": \"machine-pause\", \"key\": \"a\"},",
  "  {\"id\": \"full-test-push\", \"presses\": 2, \"undo\": null, \"key\": \"l\"},",
  "  {\"id\": \"push-now\", \"presses\": 2, \"undo\": null, \"key\": \"n\"},",
  "  {\"id\": \"push-anyway\", \"presses\": 2, \"undo\": null, \"key\": \"w\"},",
  "  {\"id\": \"full-test\", \"presses\": 2, \"undo\": null, \"key\": \"t\"},",
  "  {\"id\": \"merge-pr\", \"presses\": 2, \"undo\": null, \"key\": \"g\"},",
  "  {\"id\": \"retry\", \"presses\": 2, \"undo\": null, \"key\": null},",
  "  {\"id\": \"retry-fresh\", \"presses\": 2, \"undo\": null, \"key\": null},",
  "  {\"id\": \"fix\", \"presses\": 2, \"undo\": null, \"key\": null},",
  "  {\"id\": \"unblock\", \"presses\": 1, \"undo\": \"release\", \"key\": null},",
  "  {\"id\": \"close\", \"presses\": 2, \"undo\": null, \"key\": null},",
  "  {\"id\": \"approve\", \"presses\": 2, \"undo\": null, \"key\": null},",
  "  {\"id\": \"decline\", \"presses\": 2, \"undo\": null, \"key\": null},",
  "  {\"id\": \"release\", \"presses\": 1, \"undo\": \"hold\", \"key\": null},",
  "  {\"id\": \"release-skip\", \"presses\": 2, \"undo\": null, \"key\": null},",
  "  {\"id\": \"skip-tests-land\", \"presses\": 2, \"undo\": null, \"key\": null},",
  "  {\"id\": \"skip-tests-fix\", \"presses\": 2, \"undo\": null, \"key\": null},",
  "  {\"id\": \"stop-card\", \"presses\": 2, \"undo\": null, \"key\": null},",
  "  {\"id\": \"start-over\", \"presses\": 2, \"undo\": null, \"key\": null}",
  "]",
].join('\n') + '\n'

export const NEEDS_FIXES = [
  "const FIXES = [",
  "  [/^(worktree: the kept patch of card \\S+ could not be taken out of the worktree|review [0-9]+: the engine could not compare the port with the kept patch)/,",
  "    ['--fresh'], (n) => ['Fix builds ', n(), ' again from nothing, without its kept work, which Conveyor cannot use. That work moves to kept-dropped/ in the state folder.']],",
  "];",
].join('\n') + '\n'
