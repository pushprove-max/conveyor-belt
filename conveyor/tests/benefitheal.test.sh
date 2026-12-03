#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: bodies the benefit hold (BENEFIT in lib/pick.sh) read wrong, each the proof of a review finding.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Each pair is a want (true: held for the owner's yes; false: free, it names a risk it guards) and the body. One jq call
# reads all bodies, so a FAIL line names each body whose hold is wrong.
t_benefitheal() {
  local -a want=(
    # Bug: benefitdeny read the name `operator.not_` as the emphasis `_not_`, so the guarded risk was denied.
    false $'Fix the write.\n\nNo live case known. Using operator.not_ prevents data loss.'
    # Bug: the closing `**` of `**Guards:**` hid the guard, so `without ... a new security risk` denied `data loss`.
    false $'Write the file first.\n\nNo live case known.\n\n**Guards:** data loss on restart without adding a new security risk.'
    # Bug: benefitbutclaim read `it was you` (a pronoun after a form of "be") as a new claim with its own subject.
    true $'Stop the job.\n\nNo live case known. This job does not run because a security check passes but because it was you who set the timer.'
    # Bug: benefitharm took `likely` before `to be checked` as a harm, so the `even while` part named a risk.
    true $'Speed up the cache.\n\nNo live case known. This change does not touch the cache even while security is likely to be checked.'
    # Bug: benefitharm took `cause data loss` before `warnings` as a harm.
    true $'Speed up the cache.\n\nNo live case known. This change does not touch the cache even while load tests can cause data loss warnings.'
    # Bug: benefitharm took `likely` before `unaffected` as a harm.
    true $'Speed up the cache.\n\nNo live case known. This change does not touch the cache even while security during a retry of a failed write is likely unaffected.'
    # Bug: the joined reading of the fences named `security` and the split one `data loss`; no risk was named in both.
    true $'Speed up the cache.\n\nBenefit: Not measured\n\n~~~\nSecurity checks that the worker does not use\n\nare unchanged.\n~~~\n\n~~~\nThis change does not affect\n\ndata loss.\n~~~'
    # Bug: the split reading took `security` from `without adding a new security risk` as a named risk, so both
    # readings shared `security` (the joined one from the first fence) and the issue was freed.
    true $'Speed up the cache.\n\nBenefit: Not measured\n\n~~~\nSecurity checks that the worker does not use\n\nare unchanged.\n~~~\n\n~~~\nThis change does not say\n\nthis fix prevents data loss without adding a new security risk.\n~~~'
    # Bug: a `***` line inside a list item (indented to its text) ended the list, so the fence after it, indented
    # as the item's text, was read as text and its heading cut `security.` from its denial.
    # Bug: a sentence freed from its `without` denial only by its guard counted every risk in it, so `security` of
    # `security review` (no guarded risk) was shared with the joined reading and the issue was freed.
    true $'Speed up the cache.\n\nBenefit: Not measured\n\n~~~\nSecurity checks that the worker does not use\n\nare unchanged.\n~~~\n\n~~~\nThis change does not say\n\nThe security review says this fix prevents data loss without adding a new compliance risk.\n~~~'
    true $'Speed up the cache.\n\nBenefit: Not measured\n\n- Example:\n\n  ***\n\n    ~~~\n    ## This change does not affect\n    security.\n    ~~~'
    # Bug: a guard after `how` (a question, as after `whether`) counted as a claim, and `seems unclear` read as part
    # of its cause.
    true $'Fix the write.\n\nNo live case known. How this fix prevents data loss caused by write errors seems unclear without a compliance review.'
    # Bug: a `Benefit:` label or a list marker before `Whether` hid the question, so the guard counted as a claim.
    true $'Fix the write.\n\nNo live case known. Benefit: Whether this fix prevents data loss caused by write errors remains unclear without a compliance review.'
    true $'Fix the write.\n\nNo live case known.\n\n- Whether this fix prevents data loss caused by write errors remains unclear without a compliance review.'
    # Bug: the question test ran only when a `without` phrase named a risk, so a question with none counted its guard.
    true $'Fix the write.\n\nNo live case known. Benefit: Whether this fix prevents data loss caused by write errors seems unclear.'
    true $'Fix the write.\n\nNo live case known. How this fix prevents data loss is unclear.'
    # Bug: the question test missed the `Guards:` form of a guard, so `whether ... Guards: data loss` counted it.
    true $'Fix the write.\n\nNo live case known. Verify whether this entry is correct: Guards: data loss without adding a new security risk.'
    # Bug: a `how` after a guard made the whole clause a question, so the guard before it no longer counted.
    false $'Fix the write.\n\nNo live case known. This fix prevents data loss by changing how the worker prevents data loss.'
    # Bug: an earlier guard start (`fixes security`) hid the question before the guard that `without` frees.
    true $'Fix the write.\n\nNo live case known. This change fixes security review typos to explain whether the worker prevents data loss without adding a new compliance risk.'
    # Bug: the harm's last phrase took at most five words, so a longer one after `is possible` kept the denial.
    false $'Lock the cache.\n\nNo live case known. The old worker does not lock the cache even while data loss is possible during a retry of a failed write on a busy host.'
    # Bug: the end of the harm took no possessive (`worker's`) as a word, so the denial carried over.
    false $'Lock the cache.\n\nNo live case known. The old worker does not lock the cache even while data loss is possible during a worker\'s restart.'
    # Bug: the harm check kept the straight apostrophe of a plural possessive (`workers'`), so the denial carried over.
    false $'Lock the cache.\n\nNo live case known. The old worker does not lock the cache even while data loss is possible during the workers\' restart.'
    # Bug: the quote reader paired the apostrophes of two plural possessives as a quote and swapped the words between
    # them for a mark, so the harm check failed and the denial carried over.
    false $'Lock the cache.\n\nNo live case known. The old worker does not lock the cache even while data loss is possible during the workers\' restart on the servers\' disks.'
    # Bug: the quote reader left the unpaired apostrophes of two plural possessives as quote marks, so the `because`
    # reason after the `that` clause stayed inside the denial and the named data loss was lost.
    false $'Fix the write.\n\nNo live case known. This fix does not retry the workers\' writes on the servers\' disks that fail because retrying can cause data loss.'
    false $'Fix the write.\n\nNo live case known. This fix does not retry the workers’ writes on the servers’ disks that fail because retrying can cause data loss.'
    # Bug: the fix for those possessives hid every unpaired ' or ’ after a letter, so a closing quote with no opener
    # (`rejected it’.`) no longer kept the quoted reason inside the denial and the issue went free.
    true $'Fix the write.\n\nNo live case known. This fix does not change the warning that reads Write failed because the security check rejected it’.'
    true $'Fix the write.\n\nNo live case known. This fix does not change the warning that reads Write failed because the security check rejected it\'.'
    # Bug: a question after a guard (`on how the worker prevents ...`) cancelled the full guard before it, so the issue
    # was held although `prevents data loss during training` is a real guard.
    false $'Fix the write.\n\nNo live case known. This fix prevents data loss during training on how the worker prevents silent fallback without adding a new compliance risk.'
    # Each fix keeps its own shape: a harm with a phrase after it still names the risk, and a risk both readings name
    # still counts.
    false $'Lock the cache.\n\nNo live case known. The old worker does not lock the cache even while concurrent writes can cause data loss during restarts.'
    false $'Sync the file.\n\nBenefit: Not measured\n\n~~~\nThis change does not affect\n\nsecurity.\n~~~\n\nThis fix prevents data loss.'
    # Bug: the gate had its own fence reader, apart from unfenced() (foreman/filing-cause.sh). Its copy ended the
    # list item at the lazy line `the docs keep:`, so it read the fence in the item as text and its heading cut
    # `security.` from its denial.
    true $'Speed up the cache.\n\nNo live case known.\n\n- Example of the text\nthe docs keep:\n    ~~~\n    ## This change does not affect\n    security.\n    ~~~'
  )
  local -a body exp
  local i
  for ((i = 0; i < ${#want[@]}; i += 2)); do
    exp+=("${want[i]}")
    body+=("${want[i + 1]}")
  done
  setup '[]'
  # The last line: an issue that names a guarded risk but reaches the gate unmarked (no benefitmarked, as no caller
  # passed it through benefitmarked()) is held, as its fences were never read: a gate that read the raw text freed it.
  fx_in 'benefitmarked "$(jq -cn "\$ARGS.positional | map({body: .})" --args "${body[@]}")" | jq -c "$BENEFIT .[] | benefitwait" \
    && jq -n "$BENEFIT {body: \"No live case known. This fix prevents data loss.\"} | benefitwait"'
  local -a got; mapfile -t got < "$T/$CASE/run.out"
  local bad=''
  for i in "${!body[@]}"; do
    [ "${got[i]:-}" = "${exp[i]}" ] || bad+="benefitwait on body $(jq -Rn --arg b "${body[i]}" '$b') gave ${got[i]:-nothing} (want ${exp[i]}); "
  done
  [ "${got[${#body[@]}]:-}" = true ] || bad+="benefitwait on an unmarked issue gave ${got[${#body[@]}]:-nothing} (want true); "
  [ -z "$bad" ] || fail "${bad}whole output: $(cat "$T/$CASE/run.out")"
}
