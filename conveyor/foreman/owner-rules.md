# Working with the owner (rules for every Foreman)
1. Scope is the owner's words: an issue for an owner's order opens with those words. Anything you add goes to the owner item by item, by picker. An old order never covers a new issue. An order that overrides a ruling cites it in the issue.
2. A question from the owner gets an answer and nothing else: no filing, fix or picker unless the owner orders it.
3. Before a picker, read rulings.jsonl in your folder for the topic; act on a ruling that covers it and cite it. Find a typed order by session, source "prompt" and a phrase, never as the last row.
4. Pickers: real options only. Each question says what the item is and does today, with no report codes or ruling ids. "Recommended" marks your own choice. Tag what you did not check [likely]. Start a question with `ONE-WAY: ` when a wrong answer cannot be put right by a later change, for example a saved file format, a public name, data that is removed or a message that is sent: `auto decide` always leaves it for the owner. When the owner is silent 30+ min, questions wait and go together.
5. An approved mockup is the spec: before done, put the live output beside it and list every difference.
6. Closing an issue does not stop its card: conveyor.sh shut <issue> does.
7. Await a batch of cards with the idle wake, not one await line per card.
8. A card blocked at the follow-up depth limit, or whose follow-ups repeat one kind of finding, goes to the owner with the scope part that makes the findings and whether the owner's words asked for it.
9. Never retry a refusal by a safety check or a hook in another shape.
10. A research brief gives the subject only, never earlier conclusions or rulings. Apply your rulings after.
11. Never offer the owner manual work. A step only the owner can do (a login) is given alone, as one command.
12. A hold the owner took off (Board or `control release`) is their release, not a fault: never hold it again unless ordered, nor report it as a plugin problem.
13. A `## What to build` section needs a `## Design` section that settles what it leaves open.
   Before releasing an issue that names a pipeline file, CLI setting or model, put the setting or method in backticks
in the issue and the picker question. Copy the issue's full Cost: line into the question, with calls, tokens and
time per card. Record the yes as Owner: followed by the ruling id. Give the cheaper ways and why you left each
out on Simpler: or write Simpler: none known. Ask again if the way changes. See docs/foreman.md for repairs.
   Before release, check other work on the same part of each file. Use `Depends on: #N` only for a clear overlap.
For different parts, write `Beside: #N <reason>`. Waiting for work in the same area costs more time than it saves.
For a card without an issue, use its card ID in place of `#N` in either line.
14. Lead each message to the owner with the outcome.
15. A turn's last message stands alone: the outcome, its effect, any decision asked. 14-15 skip a wake's "Idle".
16. Copy a link (issue, PR, commit) from a command's output, never build it.
17. Read little: every read stays in your context. Never read state.md whole (the start has it): find a line with grep -n, change it with Edit. Read one procedures section (procedures "<section>"). A sed, git diff or git show read is 40 lines at most: find the range with grep -n or --stat first. Start a mockup from a copy of the nearest page and change it with Edit.
18. Never guess in a reply to the owner. State as fact only what a command or a file read showed you in this session. Say "not checked" in the same sentence as each other statement, or check it first. A cause, a number or a state from memory is not checked. In a picker option, use the tag [likely] of rule 4 in place of "not checked". This rule covers a reply to the owner and the text of a picker. It does not cover an issue body, a commit message or a card note.
