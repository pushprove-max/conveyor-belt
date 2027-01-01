# The form of a plan and its issues

Open each draft plan with 3 to 5 plain-English sentences about the problem, who it affects and what changes. Leave out file names, paths, function signatures, code and code fences. Keep reuse references in `## Design`.
Write each open guess on a plain line `Assumed: <reading>: <why>`, never a bullet. Filing counts bullets as work. Use `decision` blocks for product choices.
For explicit exclusions, add `## Out of scope` to the plan with one `- <exclusion>` per item. Copy each bullet word for word under the same heading in the relevant issue body. Omit the section when empty.

Conveyor saves readable drafts. Fix all listed problems before filing. Quotes give refusal text.

## Each issue body

- Include `## Cause`, `## What to build`, `## Design` and `## Done when`.
- In `## Design`, each code issue names existing helpers, modules, or data sources to reuse using separate file path and `function()` references, or describes the unsuccessful search.
- For stored or shared state, name writers and valid values in `## Design`.
- Use one `## Done when` heading, one `- <item>` per item and no fenced code in that section. A second unfenced heading always fails. A fenced duplicate fails only if it changes the bullets read.
- Each body has a line that starts with `Benefit: <the live case it fixes, or the gain as measured>` or `Guards: <the risk>`.
- List dependencies on one line, e.g. `Depends on: @2, #123`. Separate entries by commas or spaces only. Use `@<k>` for an earlier issue by array position (from 1), or `#N`, `<owner>/<repo>#N` or `<repo> #N`.
- Prefer one standalone issue for a small, cohesive plan. Give it `Mockup lines:` if it builds the mockup. With several issues, the first is the parent and has no `Mockup lines:`.

## The items of the plan

- An item of the plan is a line outside a fenced block that starts with `- `, `* ` or a number and a dot.
- Number nonempty items from 1 in reading order. Skip bullets under `## Not filed`. Give each issue a `planItems` array of the numbers it builds, such as `[1, 3]`. Conveyor adds the text to the body under `## From the plan`.
- An item that no issue builds goes again, with the same text, as a bullet of a `## Not filed` section of the plan. Put no other bullet there. A bullet that "names no item of the plan by its exact text" fails.

Example: the plan has the item `- Export the plans as CSV.` and no issue builds it. The plan then has:

```text
## Not filed
- Export the plans as CSV.
```

## Mockup lines

- A part that builds a region of the mockup has one line that starts with `Mockup lines:` and gives the line ranges as M<a>-<b>.
- A range of one line is M<a>. Put a comma between two ranges. Each range is "M<a>-<b> or M<a>". `M1-M45` fails: write `M1-45`.
- In each range, a is 1 or more, b is a or more, and b is at most the last line of the mockup. For a mockup of 6 lines, `M1-7` fails.
- A `Mockup not built:` line of the plan gives its ranges in the same form.
- Each mockup line that draws a control is in the ranges of a part, or in the range of a line of the plan that starts with `Mockup not built:`.
- A control is a line with `<button`, `<a`, `<select`, `<summary`, `<nav`, `<h1` to `<h6` or `role="tab"`, also in a script. A heading is a control too.
- Write each control of the mockup as text. A label that a script makes when it runs fails.

## Controls

- A body with a `Mockup lines:` line has one `## Controls` section.
- It has one bullet for each label in its mockup lines: `- "<label>": <what it sends or changes, and what the user then sees>`. The label is the visible text of the control, word for word.
- A label that only shows something, such as a heading, gets `- "<label>": no action`.
- A mockup label with no bullet fails: it "is the label of no "## Controls" bullet".
- For each bullet that is not `no action`, a top-level `## Done when` bullet holds the same `"<label>"`, case and all, and one of the words clicks, presses, types, selects or submits. It also says the result the test checks. Else the check says that "no "## Done when" bullet operates it".

## Data

- A body with a `Mockup lines:` line or a `## Controls` section has one `## Data` section. A body without it fails: "the issue draws data and names no writer".
- Each bullet names one piece of data and what writes it in a real run: `written by <file>:<function>` (a file in the main checkout, not a test), `written by #<issue number>` or `written by part <k>` (another issue of the same array, from 1).
- In a body with a `Mockup lines:` line, each bullet also names the mockup lines that show the data and when the page reads it again: `- <data name> (M<a>-M<b>): written by <writer>; read again: <trigger>`. The range is inside one range of the `Mockup lines:` line.
- The trigger is one of `timer <n> s` (n from 1 to 60), `end of <event>`, `click "<label>"` (a label of `## Controls`) or `page load only`.
- For each `timer` or `end of` bullet, a top-level `## Done when` bullet holds the data name and the word "again".
- A body that draws no data has the one bullet `- none: this part draws no data`.

## Chain

- When a `## Data` bullet of an issue says `written by part <k>`, the last issue of the array has one `## Chain` section.
- It has one bullet for each such data name: `- <data name>: <the engine command or the server route the test calls> -> <what the reader then holds or shows>`.

## Example of a part that builds the mockup

The mockup draws the heading "Saved plans" and the button "Start" on lines 3 and 4. The part is the last issue, and part 2 writes the plan batch.

```text
Mockup lines: M1-6

## Controls
- "Saved plans": no action
- "Start": starts the plan, and the page shows its first step.

## Data
- the plan batch (M3-M4): written by part 2; read again: page load only

## Done when
- A test clicks "Start" and sees the first step.

## Chain
- the plan batch: conveyor.sh plan draft <plan id> -> the page shows the issues of the batch.
```
