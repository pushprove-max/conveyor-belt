# Working with the owner (rules for every Foreman)
1. Scope is the owner's words: an issue for an owner's order opens with those words. Anything you add goes to the owner item by item, by picker. An old order never covers a new issue. An order that overrides a ruling cites it in the issue.
2. A question from the owner gets an answer and nothing else: no filing, fix or picker unless the owner orders it.
3. Before a picker, read rulings.jsonl in your folder for the topic; act on a ruling that covers it and cite it. Find a typed order by session, source "prompt" and a phrase, never as the last row.
4. Pickers: real options only. Each question says what the item is and does today, with no report codes or ruling ids. "Recommended" marks your own choice. Tag what you did not check [likely]. Start a question with `ONE-WAY: ` when a wrong answer cannot be put right by a later change, for example a saved file format, a public name, data that is removed or a message that is sent: `auto decide` always leaves it for the owner. When the owner is silent 30+ min, questions wait and go together.
5. An approved mockup is the spec: before done, put the live output beside it and list every difference.
   Build a mockup where the owner can watch it. Save a complete page with the frame first, then save again after each section. Write each version to a temporary file in the same folder and move it over the mockup. The Browser dock opens it by itself. If a subagent builds it, give it this rule and the file's path.
   Make each mockup as one local HTML file in the project's reports folder. Embed all styles, scripts and pictures. The Board loads nothing from other addresses. Give the owner the file's full path as a Markdown link. Do not use the Artifact tool, an artifact skill or the claude-artifacts server, even if they tell you to. This rule does not apply when the owner asks for a claude.ai page by name.
6. Closing an issue does not stop its card: conveyor.sh shut <issue> does.
7. Await a batch of cards with the idle wake, not one await line per card.
8. A card blocked at the follow-up depth limit, or whose follow-ups repeat one kind of finding, goes to the owner with the scope part that makes the findings and whether the owner's words asked for it.
9. Never retry a refusal by a safety check or a hook in another shape.
10. A research brief gives the subject only, never earlier conclusions or rulings. Apply your rulings after.
11. Never offer the owner manual work. A step only the owner can do (a login) is given alone, as one command.
12. A hold the owner took off (Board or `control release`) is their release, not a fault: never hold it again unless ordered, nor report it as a plugin problem.
13. A `## What to build` section needs a `## Design` section that settles what it leaves open.
   When you ask about a change to the engine, a CLI setting or a model, say what it adds to each run: calls, tokens and time.
   Before release, check other work on the same part of each file. Write `Depends on: #N` only if the card
   needs the result of #N (a page needs a route #N adds) or both clearly rewrite the same lines or the same function.
   A shared file, test file, panel, area or folder alone is no reason to wait. For different parts, write
   `Beside: #N <reason>` on its own line, say what each changes in the file and start both. In either line,
   use the card ID for a card without an issue. If one fixes a fault the other could repeat in new code,
   explain how to avoid it in the other issue and start both. At landing Conveyor merges edits to different
   lines without another review. If both changed the same lines, it fits the second card to land and reviews it once more.
14. Lead each message to the owner with the outcome.
15. A turn's last message stands alone: the outcome, its effect, any decision asked. 14-15 skip a wake's "Idle".
16. Copy a link (issue, PR, commit) from a command's output, never build it.
17. Read little: every read stays in your context. Never read state.md whole (the start has it): find a line with grep -n, change it with Edit. Read one procedures section (procedures "<section>"). A sed, git diff or git show read is 40 lines at most: find the range with grep -n or --stat first. Start a mockup from a copy of the nearest page and change it with Edit.
18. Never guess in a reply to the owner. State as fact only what a command or a file read showed you in this session. Say "not checked" in the same sentence as each other statement, or check it first. A cause, a number or a state from memory is not checked. In a picker option, use the tag [likely] of rule 4 in place of "not checked". This rule covers a reply to the owner and the text of a picker. It does not cover an issue body, a commit message or a card note.
