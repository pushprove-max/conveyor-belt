# Test file rules

Before you end, check each test you add or change:

1. Each comment matches the assertion and input in the code: the bug it catches, each character or byte count, and the
   severity that gives a reason.
2. Before the case returns, restore each env variable, folder, trap, background process and temp file it changed.
   The case stays pool-safe and hermetic.
3. The test fails without the fix. It never relies on a severity, a mock or a reason text that the real engine
   cannot give.
4. An area test file stays at 600 lines or fewer. Use the existing fixtures. Do not add a copy of a fixture or a
   `sleep` poll.
