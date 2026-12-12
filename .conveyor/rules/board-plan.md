# Board Plan controls

- Before changing a control, find the click sequences and assertions that depend on it in
  `.claude/scripts/__tests__/dashboard-view.*.test.mjs` and the Plan comparisons in `conveyor/tests/plansafe.test.sh`
  (`t_mockupdiffplanlist`, `t_mockupdiffplanmockup`, `t_mockupdiffclick` and `t_mockupdiffstepline`).
- In the fixtures, open a saved plan and use the visible actions to reach the affected stage. Do not set the stage directly.
- When a label changes, update the dependent clicks and expected labels. Keep the assertions that check control order
  and the result of each action.
