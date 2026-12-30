# Test file rules

Before you end, check each test you add or change:

1. Each comment matches the assertion and input in the code: the bug it catches, each character or byte count, and the
   severity that gives a reason.
2. Before the case returns, restore each env variable, folder, trap, background process and temp file it changed.
   The case stays pool-safe and hermetic.
3. The test fails without the fix. It never relies on a severity, a mock or a reason text that the real engine
   cannot give.
4. An area test file stays at 600 lines or fewer (the lint checks `conveyor/tests/*.test.sh` against this limit). Use
   the existing fixtures. Do not add a copy of a fixture or a `sleep` poll. Joining statements on one line to fit is not
   a fix; move a helper to `conveyor/tests/helpers/` or a case to a file of the same area.

## Fast-test rebuild guidance

When optimizing or rebuilding a slow test file:

1. Map every existing check, failure mode, and real caller before editing so no protected behavior is dropped.
   Diagnose the real CPU or wall-time bottleneck first instead of guessing.
2. Reuse fast repository levers around the bottleneck:
   - Engine stages: start from stage checkpoints (`ckpt after_build`, `after_nogo`, `ready_to_land`, `blocked_kept` in
     `conveyor/tests/ckpt.sh`) and call the narrowest real stage function via `fx_in` instead of replaying earlier
     stages through `loop run`.
   - Sync and time: replace `sleep` polls with event barriers (FIFOs, promises, channels) or the Board virtual clock
     (`advance()` in `.claude/scripts/__tests__/dashboard-view.helpers.mjs`).
   - Board tests: keep pure rules in plain unit tests (`dashboard-logic.<area>.test.mjs`), use scoped jsdom boots
     (`v2({ tab: ... })` / `v2({ query: ... })` in `.claude/scripts/__tests__/dashboard-view.ct2-helpers.mjs`), and
     share one fixture or boot per file where cases stay isolated.
   - Acceleration: rely on eligibility-sensitive acceleration (`zyg_ok` / `zyg_stdb` in `conveyor/tests/zygcall.sh`),
     where `zyg_ok` skips cases with their own `host.json` and `zyg_stdb` exports `CONVEYOR_STDB_SOCK` only when the
     case uses the run's `python3` (no custom `python3` hook), while `stdb()` (`conveyor/lib/records.sh`) bypasses the
     socket when `CONVEYOR_STDB_DIRECT` is set. Never add blanket socket exports that bypass a case's hooks, host file,
     or direct on-disk checks.
3. Anti-weakening rules:
   - Delete or merge a case only when another kept test proves the same behavior.
   - Never weaken assertions, skip required process, concurrency, or error paths, fabricate synthetic results, bypass the
     real caller, or copy production logic into test helpers.
