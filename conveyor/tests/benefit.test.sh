#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the benefit hold before the build (BENEFIT and NOBENEFIT, lib/pick.sh; its rule in jq/upnext.jq).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs: an issue that says no live case is known, or that its gain was not measured, and names no risk it guards
# against is built with no yes on its benefit; a `Visible change approved:` line lets it through, or a risk word in
# that line's condition does; an issue that says so but guards one of the risks (each on its own) is held; an issue
# with no benefit wording is held; a `Benefit approved:` line does not release the hold, alone or beside a visible-change
# approval; a `Benefit approved:` line under `Nothing visible changes.` puts the issue behind the visible-change gate;
# a risk word in a denial frees the issue (`does not affect security`, #18's `unrelated to security`, #20's `without a
# security risk`, #23's `review ended without finding any risk`, #25's denial of a list of risks with commas, #26's
# `leaves security unchanged`, #35's `without` before two risk words, #36's `security review` before a `without`
# that denies a compliance risk: only a guarded risk before it stays named, #40's `prevents security review delays`, where the risk word is not
# what is guarded), also when a later "or" or "when" cuts the risk from the denial before it (#41, #42,
# #44's `unrelated to when`, #47's denied list of effects cut by commas and an "or", #48's `not` in a `because` part
# carried into its `when` part); a risk next to a denial of something else is
# held (#19's `data loss without a crash`, #34's `data loss without adding a new security risk`, where `without` denies
# only the risk after it, #37's same sentence with a plain `new risk`, #38's qualifier `during writes` and #39's list
# `data loss and compliance risks` before the `without`, #21's `leaves the public API unchanged`, #22's `regardless of whether`, #24's opening `Without a crash,`,
# #27's `not` in an `if` part after the risk, #28's `Security is unchanged` before `and data loss is possible`, #29's `never` in a
# `that` clause after the risk, #31's `does not affect security` before `and data loss is possible`, #43's `not` before a "but",
# #45's `not` in an `if` part before the risk, #46's `no` before a comma and an "and", #49's `without` before an "and",
# #54's `not` before a `because` part that names the risk); a `not` right before a `because` denies the reason
# (#55's `not because security is at risk`), and so does a denial before a `that` clause the reason is part of
# (#56's `does not alter the steps that run while security checks are active`), but a `won't` before a `because`
# denies the act and not the reason (#57), and a `because` after a `that` clause says why the act is denied, so the
# denial does not carry into it (#58 is a review's proof input; it fails when a `because` part after a `that` clause is
# carried), while an `unless` after one is inside the denied thing (#59, a review's proof input, fails when the
# exception reaches past `because`), and a `because` inside a quote that is open after a `that` clause is part of the
# denied thing (#60 is a review's proof input with curly quotes, #61 the same with straight quotes; each fails when the
# `because` exception ignores the open quote; #62 fails when a quote closed before the `because` still keeps it denied;
# #63 to #65 are a review's proof inputs: #63 fails when a pair of ' is not read as a quote, #64 when a code span of
# two backticks is not, and #65 when a quote mark alone in brackets is read as an open quote; #66 fails when a quote
# mark of no known shape lets the `because` part count, and #67 when an apostrophe in a word is read as a quote); "caused by" describes the risk in a list, so the denial still covers it
# (#50 is a review's proof input; #51 fails when "and" ends the denial of a split-off part); a "caused by" (or
# "followed by", "led by") phrase after a guarded risk keeps the guard, so a "without" after it does not deny it
# (#52 at the end of the list, #53 in the middle), even when a word of that phrase or of the last qualifier can be a
# verb (#69's `caused by stale results after a write has failed`) or is `whether` (#70), and with no cap on its
# words (#71's six-word `during a retry of a failed write` and #73's `caused by a retry of a failed write` fail when
# one is capped at five) or with the Foreman's `Guards:` form (#72 fails when the guard needs a space right after
# `guards`; #71 and #72 are a review's proof inputs), but a claim with a
# `whether` before its guard is a question, so the "without" denies the risk (#68 and #115 are a review's proof inputs); a line end inside a
# sentence does not end it (#74 is a review's proof input: #42 wrapped before its `when`), but one before a list item
# does (#75 fails when the item is read as part of the line's denial), and a line that starts with emphasis is no list
# item (#76 is a review's proof input: #74 with `*when ...*`) but one that starts with a label is a new part (#77 is a
# review's proof input: a `Guards:` line under `Benefit: Not measured`), a bold one too (#109 fails when `**Guards:**`
# joins the line above) but not bold text that goes on past its colon (#111, a review's proof input, fails when
# `**Security: Check failed**` is cut from the denial above it), and the line under a heading is a new part (#110 fails when `## Benefit: Not measured` joins
# the sentence under it; #109 and #110 are a review's proof inputs), but no line inside a code fence is a heading or a
# label (#112 and #113, a review's proof inputs, fail when a fenced `## ...` or `**Security:**` line is cut from the
# denial above it; #114 fails when the fence's closing line does not end it, so its denial reaches the label after it); a denial before
# a list of risks led by a word that is no risk denies the whole list (#30's `does not affect the cache, security or
# data loss`, #32's `does not address latency or data loss in the importer`); a denial after a `that` clause on a
# risk at the start denies it (#33's `The security check that runs at startup is not affected`; #83, a review's proof
# input, fails when a word between "The" and the risk hides the denial; #87 when five words after the denial hide it;
# #119, a review's proof input, when a digit after the denial hides it; #120, a review's proof input, when a second
# `that` clause after the denial hides it),
# but a denial inside that clause does not (#84 and #78, review proof inputs, fail when `never` or `do not` in the
# clause denies the risk; #104 and #108, review proof inputs, when an adverb or a subject before `do not` hides that it
# is the clause's verb; #107, a review's proof input, when an adverb before the real denial hides it; #142, a review's
# proof input, #143 and #144 when a subject longer than a pronoun or a determiner and one word may hold its own verb);
# a part after
# "and" that says something of its own risk is cut from a denial before it, also with a verb the rule does not list, a `that` clause or a phrase before the verb (#81, #82 and #86, review proof
# inputs, fail when the join takes the part's own verb for part of a list), but after a phrase such as `during writes`, a
# verb that benefitverb does not list keeps the issue held, as the rule cannot tell it from a noun (#118, a review's proof input, fails
# when a guess at the verb frees it), while a risk with only a `that` clause
# stays in the denied list (#85, a review's proof input, fails when the clause cuts it out; #103
# and #106, review proof inputs, when a clause with its own subject before the verb cuts it out; #105, a review's proof
# input, fails when the join takes a main verb after the clause's verb as part of the clause); an `unless` or `while`
# part ends a denial, so the risk it names counts (#88 and #89, review proof inputs, fail when an `unless` or a `while`
# carries the denial), but not after `even` (#79, a review's proof input, fails when `even while` ends the denial) unless that part names
# the risk as a harm (#129, #130 and #132, review proof inputs, fail when it carries; #131 when a check is a harm); a
# `because` part followed by a `but because` with no main clause after it is the reason the sentence denies (#80, a review's
# proof input, fails when the denial stops at the first `because`), but a `but because` that starts a clause of its own
# does not deny it (#90, a review's proof input, fails when the main clause is not read); a `Benefit approved:` line put first in the
# section of what customers or staff will see hides the change below it from the visible-change gate; the benefit rule
# names an issue whose Depends on: line cannot be read, so a run limited by --only to it waits for a yes that cannot
# queue it;
# the rule it is skipped by does not say why; a run limited by --only to a held issue ends instead of waiting for the
# yes; the Board sends the owner to Rules, which cannot release it; a `Benefit approved:` line releases it though
# the owner did not put it there (benefitYes false), or with no benefitYes.
# One fixture, one pick list: upnext is the list pick takes its first from (pick takes only an issue whose rule is null
# and that is not before).
# The issue opened by the owner (issue()), with benefitYes true (the owner put its approval line there), or, with a
# third argument, that value ("none": no field).
benefitbody() { issue "$1" 2026-01-01 | jq -c --arg b "$2" --arg o "${3:-true}" '.body = $b | if $o == "none" then . else .benefitYes = ($o == "true") end'; }
# The issues of t_benefithold, set in its array cases. Each issue: its number, held (the benefit rule), free, before
# (free, but waits for the visible-change approval) or deps (skipped by the rule of an unreadable Depends on: line), and
# its body. Each issue's benefitYes is true but those of who in t_benefithold.
benefitcases() {
  local see=$'## What customers or staff will see\nA faster page.\n\nVisible change approved: owner, 2026-11-20'
  cases=(
    1 held $'Speed up the cache.\n\nNo live case known.'
    2 held $'Speed up the cache.\n\nThe effect was not measured.\n\n'"$see"
    3 free $'Check the token.\n\nNo live case known; it guards a security risk.'
    4 free $'Keep the audit log.\n\nNot measured; it guards a compliance risk.'
    5 free $'Write the file first.\n\nNo live case known; it prevents data loss.'
    6 free $'Stop the default.\n\nNo live case known; it removes a silent fallback.'
    7 free $'Stop on a bad key.\n\nNo live case known; the step must fail loud.'
    8 free 'Fix the cache key.'
    9 free $'Speed up the cache.\n\nNot measured.\n\nBenefit approved: owner, 2026-11-27'
    10 free $'Speed up the cache.\n\nNot measured.\n\n'"$see"$'\nBenefit approved: owner, 2026-11-27'
    11 free $'Speed up the cache.\n\nNot measured.\n\n## What customers or staff will see\nNothing visible changes.\n\nBenefit approved: owner, 2026-11-27'
    12 held $'Speed up the cache.\n\nNot measured.\n\nVisible change approved: owner, 2026-11-27; condition: security staff only'
    13 held $'Speed up the cache.\n\nNo live case known. This change does not affect security.'
    14 before $'Add an export.\n\n## What customers or staff will see\nBenefit approved: owner, 2026-11-27\nStaff get a new export button.'
    15 deps $'Speed up the cache.\n\nDepends on: # 2 3\n\nNot measured.'
    16 held $'Speed up the cache.\n\nNot measured.\n\nBenefit approved: owner, 2026-11-27'
    17 held $'Speed up the cache.\n\nNot measured.\n\nBenefit approved: owner, 2026-11-27'
    18 held $'Speed up the cache.\n\nNo live case known. This change is unrelated to security.'
    19 free $'Fix the write order.\n\nNo live case known. The old write order can cause data loss without a crash.'
    20 held $'Speed up the cache.\n\nNo live case known. The step ends without a security risk.'
    21 free $'Write the file first.\n\nNo live case known. This fix prevents data loss and leaves the public API unchanged.'
    22 free $'Fix the write order.\n\nNo live case known. The old write order can cause data loss regardless of whether the process crashes.'
    23 held $'Speed up the cache.\n\nNo live case known. The security review ended without finding any risk.'
    24 free $'Fix the write order.\n\nNo live case known. Without a crash, the old write order can still cause data loss.'
    25 held $'Speed up the cache.\n\nNo live case known. This change does not affect security, compliance, or data loss.'
    26 held $'Speed up the cache.\n\nNo live case known. This change leaves security unchanged and compliance is unaffected.'
    27 free $'Sync the file.\n\nNo live case known. Data loss can happen if the write is not synced.'
    28 free $'Fix the write order.\n\nNo live case known. Security is unchanged and data loss is possible with the old write order.'
    29 free $'Fix the write order.\n\nNo live case known. This fix prevents data loss on disks that never report write errors.'
    30 held $'Speed up the cache.\n\nNo live case known. This change does not affect the cache, security or data loss.'
    31 free $'Fix the write order.\n\nNo live case known. This fix does not affect security and data loss is possible with the old write order.'
    32 held $'Speed up the cache.\n\nNo live case known. This cache change does not address latency or data loss in the importer.'
    33 held $'Speed up the cache.\n\nNo live case known. The security check that runs at startup is not affected.'
    34 free $'Write the file first.\n\nNo live case known. This fix prevents data loss without adding a new security risk.'
    35 held $'Speed up the cache.\n\nNo live case known. The step ends without a security risk or any compliance risk.'
    36 held $'Speed up the cache.\n\nNo live case known. The security review ended without finding any compliance risk.'
    37 free $'Write the file first.\n\nNo live case known. This fix prevents data loss without adding a new risk.'
    38 free $'Write the file first.\n\nNo live case known. This fix prevents data loss during writes without adding a new security risk.'
    39 free $'Write the file first.\n\nNo live case known. This fix prevents data loss and compliance risks without adding a new security risk.'
    40 held $'Speed up the cache.\n\nNo live case known. This fix prevents security review delays without adding a compliance risk.'
    41 held $'Speed up the cache.\n\nNo live case known. This change does not affect security or introduce a compliance risk.'
    42 held $'Speed up the cache.\n\nNo live case known. This change does not alter when security checks run.'
    43 free $'Check the token.\n\nNo live case known. This change does not touch the API, but it guards security.'
    44 held $'Speed up the cache.\n\nNo live case known. This change is unrelated to when security checks run.'
    45 free $'Sync the file.\n\nBenefit: No live case known.\nGuards: If the write is not synced, this change prevents data loss.'
    46 free $'Take the lock.\n\nNo live case known. This runs with no lock, and that can cause data loss.'
    47 held $'Speed up the cache.\n\nNo live case known. This change does not affect security, introduce a compliance risk, or delay the build.'
    48 held $'Speed up the cache.\n\nNo live case known. Because this change does not alter when security checks run, it needs no new audit.'
    49 free $'Take the lock.\n\nNo live case known. The old code runs without a lock and can cause data loss.'
    50 held $'Speed up the cache.\n\nNo live case known. This cache change does not address latency or data loss caused by write errors.'
    51 held $'Speed up the cache.\n\nNo live case known. This cache change does not address latency and data loss caused by write errors.'
    52 free $'Write the file first.\n\nNo live case known. This fix prevents data loss and compliance risks caused by write errors without adding a new security risk.'
    53 free $'Write the file first.\n\nNo live case known. This fix prevents data loss followed by a crash and compliance risks without adding a new security risk.'
    54 free $'Stop the retry.\n\nNo live case known. This fix does not retry failed writes because retrying can cause data loss.'
    55 held $'Rename the option.\n\nNo live case known. This change renames the option not because security is at risk but because the name is misleading.'
    56 held $'Speed up the cache.\n\nNo live case known. This change does not alter the steps that run while security checks are active.'
    57 free $'Stop the retry.\n\nNo live case known. The old worker retries failed writes. The new worker won\'t because retrying can cause data loss.'
    68 held $'Write the file first.\n\nNo live case known. Whether this fix prevents data loss caused by write errors remains unclear without a compliance review.'
    69 free $'Write the file first.\n\nNo live case known. This fix prevents data loss caused by stale results after a write has failed without adding a new security risk.'
    70 free $'Write the file first.\n\nNo live case known. This fix prevents data loss during checks of whether writes succeeded without adding a new security risk.'
    71 free $'Write the file first.\n\nNo live case known. This fix prevents data loss during a retry of a failed write without adding a new security risk.'
    72 free $'Write the file first.\n\nNo live case known.\n\nGuards: data loss on restart without adding a new security risk.'
    73 free $'Write the file first.\n\nNo live case known. This fix prevents data loss caused by a retry of a failed write without adding a new security risk.'
    74 held $'Speed up the cache.\n\nNo live case known. This change does not alter\nwhen security checks run.'
    75 free $'Take the lock.\n\nNo live case known. This does not touch the cache\n- It prevents data loss'
    76 held $'Speed up the cache.\n\nNo live case known. This change does not alter\n*when security checks run*.'
    77 free $'Sync the file.\n\nBenefit: Not measured\nGuards: This fix prevents data loss.'
    58 free $'Stop the retry.\n\nNo live case known. This fix does not retry writes that fail because retrying can cause data loss.'
    59 held $'Speed up the cache.\n\nNo live case known. This cache fix does not change the rule that rejects writes unless the security check passes.'
    60 held $'Speed up the cache.\n\nNo live case known. This cache fix does not change the warning that reads “Write failed because the security check rejected it”.'
    61 held $'Speed up the cache.\n\nNo live case known. This cache fix does not change the warning that reads "Write failed because the security check rejected it".'
    62 free $'Stop the retry.\n\nNo live case known. This fix does not retry writes that log “failed” because retrying can cause data loss.'
    63 held $'Speed up the cache.\n\nNo live case known. This cache fix does not change the warning that reads \'Write failed because the security check rejected it\'.'
    64 held $'Speed up the cache.\n\nNo live case known. This cache fix does not change the warning that reads ``Write failed because the security check rejected it``.'
    65 free $'Stop the retry.\n\nNo live case known. This fix does not retry writes that log the Unicode character U+0022 (") because retrying can cause data loss.'
    66 held $'Stop the retry.\n\nNo live case known. This fix does not retry writes that log a 5" disk because retrying can cause data loss.'
    67 free $'Stop the retry.\n\nNo live case known. This fix does not retry writes that the worker\'s queue holds because retrying can cause data loss.'
    81 free $'Fix the write order.\n\nNo live case known. This fix does not affect security and data loss persists with the old write order.'
    82 free $'Fix the write order.\n\nNo live case known. This fix does not affect security and data loss that starts during a restart is possible.'
    83 held $'Speed up the cache.\n\nNo live case known. The startup security check that runs at boot is not affected.'
    84 free $'Fix the write order.\n\nNo live case known. Data loss on disks that never report write errors is possible with the old write order.'
    85 held $'Speed up the cache.\n\nNo live case known. This cache change does not address latency and data loss that can occur during a restart.'
    86 free $'Fix the write order.\n\nNo live case known. This fix does not affect security and data loss during writes persists.'
    87 held $'Speed up the cache.\n\nNo live case known. The security check that runs at boot is not affected by this cache change.'
    118 held $'Fix the write order.\n\nNo live case known. This fix does not affect security and data loss during writes increases.'
    119 held $'Speed up the cache.\n\nNo live case known. The security check that runs at boot is not affected on version 2.'
    120 held $'Speed up the cache.\n\nNo live case known. The security check that runs at boot is not affected on version 2 that is in production.'
    78 free $'Fix the write order.\n\nNo live case known. Data loss on disks that do not flush still persists.'
    79 held $'Speed up the cache.\n\nNo live case known. This change does not touch the cache even while security checks run.'
    80 held $'Speed up the cache.\n\nNo live case known. This job does not run because a security check passes but because the timer expires.'
    88 free $'Restore the backup.\n\nNo live case known. This fix does not restore the backup unless the primary copy is at risk of data loss.'
    89 free $'Lock the cache.\n\nNo live case known. The old worker does not lock the cache while concurrent writes can cause data loss. This fix adds the lock.'
    90 free $'Stop the retry.\n\nNo live case known. This fix does not retry failed writes because retrying can cause data loss, but because the timer is shared, it leaves the schedule alone.'
  )
  benefitquotecases
  benefitclausecases
}
# The cases of a `that` clause with its own subject or an adverb, added to benefitcases' list (103-108, 142-145 and 148-151).
benefitclausecases() {
  cases+=(
    103 held $'Speed up the cache.\n\nNo live case known. This cache change does not address latency and data loss that the old write order can cause.'
    104 free $'Fix the write order.\n\nNo live case known. Data loss on disks that sometimes do not flush worsens.'
    105 free $'Fix the write order.\n\nNo live case known. This fix does not affect security and data loss that the old write order caused can recur.'
    106 held $'Speed up the cache.\n\nNo live case known. This cache change does not address latency and data loss that concurrent writes can cause.'
    107 held $'Speed up the cache.\n\nNo live case known. The security check that runs daily is not affected.'
    108 free $'Fix the write order.\n\nNo live case known. Data loss on disks that the cache does not flush worsens.'
    # Bugs, review proof inputs: an adverb after the verb of a clause with its own subject cut the risk out of the
    # denial (148), and `prevents` there read as part of the subject, so `can recur` became the clause's verb (149).
    148 held $'Speed up the cache.\n\nNo live case known. This cache change does not address latency and data loss that the old write order can cause today.'
    149 free $'Fix the write order.\n\nNo live case known. This fix does not affect security and data loss that the cache prevents can recur.'
    # Bugs, review proof inputs: a main verb the rule does not list after such a clause joined it, so the separate
    # claim stayed denied (150); a guard verb that is no helping verb (`stops`) read as part of the subject (151).
    150 free $'Fix the write order.\n\nNo live case known. This fix does not affect security and data loss that the old write order caused worsens.'
    151 free $'Fix the write order.\n\nNo live case known. This fix does not affect security and data loss that the cache stops can recur.'
    # Bug, a review's proof input (142): the subject check took `the worker runs` for a subject with no verb, so the
    # main clause's `does not affect` counted as the clause's own denial and the issue went free. The rule cannot tell
    # a noun from a verb, so a denial after a subject longer than a pronoun, or a determiner and one word, keeps it
    # held (143, `it runs`; 144, `the local cache`).
    142 held $'Speed up the cache.\n\nNo live case known. The security check that the worker runs does not affect cache behavior.'
    143 held $'Speed up the cache.\n\nNo live case known. The security check that it runs does not affect cache behavior.'
    144 held $'Fix the write order.\n\nNo live case known. Data loss on disks that the local cache does not flush worsens.'
    # Bug, a review's proof input (145): `this` counted as a determiner before a noun, so `this triggers` read as a
    # subject with no verb and the main clause's `will not affect` freed the issue. `this` can be the subject alone.
    145 held $'Speed up the cache.\n\nNo live case known. The security check that this triggers will not affect cache behavior.'
  )
}
# The cases of quotes and code spans, added to benefitcases' list.
benefitquotecases() {
  cases+=(
    # Bug: a mark, `but` (98) or `not` (99) in a quote or code span cut the sentence or denied a risk outside it (91-99).
    95 free $'Stop the retry.\n\nNo live case known. This fix does not retry writes that fail because retrying can cause data loss after the log says ("Write failed.")'
    96 free $'Stop the retry.\n\nNo live case known. This fix does not retry writes that fail because retrying can cause data loss after \'Worker\'s write failed.\''
    97 held $'Speed up the cache.\n\nNo live case known. This change renames the `data.loss` metric.'
    98 free $'Stop the retry.\n\nNo live case known. This fix does not retry writes that fail because retrying can cause data loss after the log says "Write failed. Try again but log the error."'
    99 free $'Stop the retry.\n\nNo live case known. This fix prevents data loss after the log says "Write failed. Do not retry."'
    91 free $'Stop the retry.\n\nNo live case known. This fix does not retry writes that fail because retrying can cause data loss after the log says "Write failed."'
    92 free $'Stop the retry.\n\nNo live case known. This fix does not retry writes that fail because retrying can cause data loss after “Disk full. Write failed.”'
    93 free $'Stop the retry.\n\nNo live case known. This fix does not retry writes that fail because retrying can cause data loss in `os.write`.'
    # Bug: a code span (100) or quote (101) that wraps before a label was not read as one, so its period hid the reason;
    # a risk the quote itself denies (102) released the issue.
    100 free $'Stop the retry.\n\nNo live case known. This fix does not retry writes that fail because retrying can cause data loss after the log says `Write failed.\nRetry: log the error.`'
    101 free $'Stop the retry.\n\nNo live case known. This fix does not retry writes that fail because retrying can cause data loss after the log says "Write failed.\nRetry: log the error."'
    102 held $'Speed up the cache.\n\nNo live case known. The log says "No data loss".'
    # Bug: a quote (159) or code span (160) whose risk is said to be unchanged kept only its risk word, so the
    # `is unchanged` denial was lost and the issue was released.
    159 held $'Speed up the cache.\n\nNo live case known. The audit says "Security is unchanged".'
    160 held $'Speed up the cache.\n\nNo live case known. The audit says `security stays untouched`.'
    # Bug: a risk said to be unchanged with a modal verb (`will be`, `would be`, `should stay`) was not read as unchanged,
    # so the risk word released the issue: in plain text (154), a quote (155), a code span (156) and with `would be`
    # (157), `should stay` (158) and `may remain` (166). The subjects of 158 and 166 have three words before the modal, so
    # the modal cannot count as a fourth subject word before a bare `stay` or `remain`.
    154 held $'Speed up the cache.\n\nNo live case known. Security checks will be unchanged.'
    155 held $'Speed up the cache.\n\nNo live case known. The audit says "Security checks will be unchanged".'
    156 held $'Speed up the cache.\n\nNo live case known. The audit says `Security checks will be unchanged`.'
    157 held $'Speed up the cache.\n\nNo live case known. Security checks would be unchanged.'
    158 held $'Speed up the cache.\n\nNo live case known. Security checks for writes should stay unchanged.'
    166 held $'Speed up the cache.\n\nNo live case known. Security checks for writes may remain unchanged.'
    # Bug: an `unchanged` said of something else in a quote (146) or code span (147) dropped the risk the pair names,
    # so an issue that guards data loss was held.
    146 free $'Write the file first.\n\nNo live case known. The audit says "This fix prevents data loss and leaves the public API unchanged".'
    147 free $'Write the file first.\n\nNo live case known. The audit says `prevents data loss and keeps the API unchanged`.'
    94 held $'Speed up the cache.\n\nNo live case known. This cache fix does not change the warning that reads "Disk full. Write failed because the security check rejected it."'
  )
}
# The cases of bold labels, headings and code fences, added to benefitcases' list (see #109 to #114 above), and of a
# guard's `whether` and possessives (#115 to #117).
benefitlinecases() {
  cases+=(
    109 free $'Sync the file.\n\nBenefit: Not measured\n**Guards:** This fix prevents data loss.'
    110 free $'Sync the file.\n\n## Benefit: Not measured\nThis fix prevents data loss.'
    111 held $'Speed up the cache.\n\nBenefit: Not measured\nThis change does not alter the warning titled\n**Security: Check failed**.'
    112 held $'Speed up the cache.\n\nBenefit: Not measured\n\n```text\n## This change does not affect\nsecurity.\n```'
    113 held $'Speed up the cache.\n\nBenefit: Not measured\n\n~~~\nThis change does not alter the warning titled\n**Security:** Check failed.\n~~~'
    114 free $'Sync the file.\n\nBenefit: Not measured\n\n```\nThis change does not alter\n```\n**Guards:** This fix prevents data loss.'
    # Bug (review proof inputs): a `whether` inside the sentence, not at its start, did not make the guard a question,
    # so the claim released the issue (115); a possessive in the guard's qualifier (116) or its `caused by` phrase (117)
    # ended the guard, so the `without` denied the guarded risk.
    115 held $'Write the file first.\n\nNo live case known. It is unclear whether this fix prevents data loss during a retry of a failed write without adding a new security risk.'
    116 free $'Write the file first.\n\nNo live case known.\nGuards: data loss on a worker\'s restart without adding a new security risk.'
    117 free $'Write the file first.\n\nNo live case known. This fix prevents data loss caused by a worker\'s crash without adding a new security risk.'
    # Bug (review proof inputs): a wrapped line that starts with bold italic (136, 137) was read as a rule line, and one
    # that reads like a label (138) as a new field, so the line break dropped the `not` and the risk released the issue.
    136 held $'Speed up the cache.\n\nNo live case known. This change does not alter\n***when security checks run***.'
    137 held $'Speed up the cache.\n\nNo live case known. This change does not alter\n___when security checks run___.'
    138 held $'Speed up the cache.\n\nNo live case known. This change does not alter the warning\nSecurity check failed: retry after signing in.'
    # Bug (121, a review's proof input; 122 the same gap): emphasis marks after `even` or `not` hid the word from the
    # reason part's check, so `**even** while` and `**not** because` ended the denial and the risk released the issue.
    121 held $'Speed up the cache.\n\nNo live case known. This change does not touch the cache **even** while security checks run.'
    122 held $'Rename the option.\n\nNo live case known. This change renames the option **not** because security checks run.'
    # Bug (163, a review's proof input; 164 the same gap): `_` is a word character, so the denial's word edge was not
    # found inside `__not__` or `__never__`, no denial carried into the reason part and the risk released the issue.
    163 held $'Rename the option.\n\nNo live case known. This change renames the option __not__ because security checks run.'
    164 held $'Rename the option.\n\nNo live case known. This change renames the option __never__ because security checks run.'
    # Bug (review proof inputs): `_` read as a word edge or as the `'` of `n't`, so a name (`.metadata_never_index`, `region_t`) denied the guarded data loss and held the issue (167, 168), and `region_t` in a `that` clause hid its real `does not matter` (169).
    167 free $'Skip the index.\n\nNo live case known. Handling .metadata_never_index prevents data loss.'
    168 free $'Check the region.\n\nNo live case known. Checking each region_t prevents data loss.'
    169 held $'Check the region.\n\nNo live case known. Data loss that region_t sees does not matter.'
    # Bug (review proof inputs): a comma near `but because` decided whether it starts a new claim, so a new claim with
    # no comma in it kept the guarded risk denied (123, and 127 with no comma before `but`), and a denial with
    # `, as designed` after it (124) or a comma before `but` (126) named the denied risk. Only a main clause after the
    # `because` clause starts a new claim; commas in the denied reason keep it denied (125), and a main clause the gate
    # cannot see keeps it denied too, so the issue waits for a yes (128).
    123 free $'Stop the retry.\n\nNo live case known. This fix does not retry failed writes because retrying can cause data loss, but because it must it still logs failures.'
    124 held $'Speed up the cache.\n\nNo live case known. This job does not run because a security check passes but because the timer expires, as designed.'
    125 held $'Speed up the cache.\n\nNo live case known. This job does not run because a lint, a test or a security check passes  but because the timer expires.'
    126 held $'Speed up the cache.\n\nNo live case known. This job does not run because a security check passes, but because the timer expires.'
    127 free $'Stop the retry.\n\nNo live case known. This fix does not retry failed writes because retrying can cause data loss but because the timer is shared, it leaves the schedule alone.'
    128 held $'Speed up the cache.\n\nNo live case known. This job does not run because a security check passes but because the timer is shared, the job waits.'
    # Bug (review proof inputs): `even while` carried the denial into a part that names the risk as a harm, so the
    # risk the fix guards against was dropped: by a cause verb (129), with the harm verb after the risk (130) or after
    # a phrase that says when it occurs (132); a part that only names a security check (131) still keeps the denial.
    129 free $'Lock the cache.\n\nNo live case known. The old worker does not lock the cache even while concurrent writes can cause data loss. This fix adds the lock.'
    130 free $'Lock the cache.\n\nNo live case known. The old worker does not lock the cache even while data loss can occur. This fix adds the lock.'
    131 held $'Speed up the cache.\n\nNo live case known. This change does not touch the cache even while security is being checked.'
    132 free $'Lock the cache.\n\nNo live case known. The old worker does not lock the cache even while data loss during concurrent writes is possible. This fix adds the lock.'
    # Bug (165, a review's proof input): the phrase after the risk word was capped at five words, so a six-word
    # phrase (`during a retry of a failed write`) failed the harm shape, the denial carried on and the issue was held.
    165 free $'Lock the cache.\n\nNo live case known. The old worker does not lock the cache even while data loss during a retry of a failed write is possible. This fix adds the lock.'
    # Bug (review proof inputs 133, 134): a fence after a list marker opened no fence, so a fenced heading (133) or
    # bold label (134) was cut from the denial above it and its risk released the issue; 135 fails when a line
    # indented less than the item's text does not end that fence, so its denial reaches the label after it.
    133 held $'Speed up the cache.\n\nBenefit: Not measured\n\n- ~~~\n  ## This change does not affect\n  security.\n  ~~~'
    134 held $'Speed up the cache.\n\nBenefit: Not measured\n\n- ~~~\n  This change does not alter the warning titled\n  **Security:** Check failed.\n  ~~~'
    135 free $'Sync the file.\n\nBenefit: Not measured\n\n1. ```\n   This change does not alter\n**Guards:** This fix prevents data loss.'
    # Bug (a review's proof inputs): a tab after the marker (139), a fence on a later line of the item, four spaces in
    # (140), and a tab before a fenced line (141, which ended the fence early) each cut the heading from its denial.
    139 held $'Speed up the cache.\n\nBenefit: Not measured\n\n-\t~~~\n    ## This change does not affect\n    security.\n    ~~~'
    140 held $'Speed up the cache.\n\nBenefit: Not measured\n\n- Example:\n\n    ~~~\n    ## This change does not affect\n    security.\n    ~~~'
    141 held $'Speed up the cache.\n\nBenefit: Not measured\n\n- ~~~\n\t## This change does not affect\n\tsecurity.\n  ~~~'
    # Bug (review proof inputs): a blank line inside a fence did not end the part, so `are unchanged` joined the
    # part whose denial ends at `use` and hid it, and the risk released the issue (161); a blank line of spaces and a
    # tab (162); ending the part there instead cut `security` from the `not` before the blank line, so only a risk
    # that both readings name may release the issue (152); a guard both readings name still releases it (153).
    161 held $'Speed up the cache.\n\nBenefit: Not measured\n\n~~~\nSecurity checks that the worker does not use\n\nare unchanged.\n~~~'
    162 held $'Speed up the cache.\n\nBenefit: Not measured\n\n```\nSecurity checks that the worker does not use\n  \t\nare unchanged.\n```'
    152 held $'Speed up the cache.\n\nBenefit: Not measured\n\n~~~\nThis change does not affect\n\nsecurity.\n~~~'
    153 free $'Sync the file.\n\nBenefit: Not measured\n\n~~~\nNotes:\n\nThis fix prevents data loss.\n~~~'
  )
}
# Prints, on one line, each case of the caller's `cases` (with its `who`, `why` and `deps`) whose [rule, before] in the
# list $1 is not its want, so one run checks every case and the `FAIL [case]:` line names each mismatch.
benefitmisses() { # <list of [number, rule, before]>
  local i n want got bad=''
  for ((i = 0; i < ${#cases[@]}; i += 3)); do
    n=${cases[i]}
    case ${cases[i + 1]} in
      held) want=$(jq -cn --arg w "$why" '[$w, false]') ;;
      deps) want=$(jq -cn --arg w "$deps" '[$w, false]') ;;
      before) want='[null,true]' ;;
      *) want='[null,false]' ;;
    esac
    got=$(jq -c --argjson n "$n" 'map(select(.[0] == $n)) | .[0][1:]' <<<"$1")
    [ "$got" = "$want" ] || bad+="issue #$n with benefitYes ${who[$n]:-true} and the body $(jq -cn --arg b "${cases[i + 2]}" '$b') is not ${cases[i + 1]} ([rule, before]): want $want, got $got; "
  done
  printf '%s' "$bad"
}
# Bugs: the first mismatch ended t_benefithold, so a case after it (#103 and #104 after #80) was never checked; and the
# mismatches after the first went on lines of their own, with no `FAIL [case]:` prefix, so the case record lost them.
t_benefitmisses() {
  local why='held' deps='deps' bad
  local -a cases=(1 held 'first body' 2 free 'second body' 3 free 'third body')
  local -A who=()
  bad=$(benefitmisses '[[1,null,false],[2,"held",false],[3,null,false]]')
  [[ $bad == *'issue #1 '* && $bad == *'issue #2 '* ]] || fail "benefitmisses on #1 and #2 both wrong did not name both: $bad"
  [[ $bad != *'issue #3 '* && $bad != *$'\n'* ]] || fail "benefitmisses named the right #3 or put a mismatch on a line of its own: $bad"
  bad=$(benefitmisses '[[1,"held",false],[2,null,false],[3,null,false]]')
  [ -z "$bad" ] || fail "benefitmisses with every case right printed: $bad"
  bad=$(benefitmisses '[]')
  [[ $bad == *'issue #1 '*'issue #2 '*'issue #3 '* ]] || fail "benefitmisses on an empty list did not name every case missing: $bad"
}
t_benefithold() {
  local why='no live benefit: the issue says no live case is known or the gain was not measured, and names no risk it guards against; a line starting "Benefit approved:" releases it only when the repository owner or the GitHub account of Conveyor added that line'
  local deps='the line "Depends on: # 2 3", not a list of issues in the form #N'
  local -a cases; benefitcases; benefitlinecases
  local -A who=([16]=false [17]=none)
  local i list=() dup bad=''
  # The gh stub keeps one issue a number, so a number given twice tests one case's body against the other's want.
  dup=$(for ((i = 0; i < ${#cases[@]}; i += 3)); do echo "${cases[i]}"; done | sort | uniq -d | tr '\n' ' ')
  [ -z "$dup" ] || fail "benefitcases gives these issue numbers to more than one case: $dup"
  for ((i = 0; i < ${#cases[@]}; i += 3)); do list+=("$(benefitbody "${cases[i]}" "${cases[i + 2]}" "${who[${cases[i]}]:-}")"); done
  setup "$(printf '%s\n' "${list[@]}" | jq -cs .)"
  # The visible-change gate on, so issue 11 shows whether a benefit approval line is read as part of its section.
  loop control rules visible=on >/dev/null || fail "control rules visible=on was refused"
  fx_in 'upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map([.number, .rule, .before])"'
  local out; out=$(cat "$T/$CASE/run.out")
  bad=$(benefitmisses "$out")
  [ -z "$bad" ] || fail "${bad}whole list: $out"
  # A run limited by --only to a held issue hears wait, so it polls until the owner's yes comes, not ends.
  # The loop (turnpick) reads only pick's standard output; fx_in puts both streams in run.out, so pick's stderr (the
  # loop log, such as the release limit's reason from rellimit()) goes to pick.err: a wait sent to stderr fails here.
  fx_in 'ONLY="[1]" locked pick "" "" "$(cat "$STUB/issues.json")" 2> "$T/$CASE/pick.err"'
  [ "$(cat "$T/$CASE/run.out")" = wait ] || fail "pick with --only [1], #1 held by the benefit rule (body \"No live case known.\"), did not say wait on its standard output: stdout $(cat "$T/$CASE/run.out"); stderr $(cat "$T/$CASE/pick.err")"
  # ... and one limited to #15, whose Depends on: line no approval makes readable, does not wait for the benefit's yes.
  fx_in 'ONLY="[15]" locked pick "" "" "$(cat "$STUB/issues.json")" 2> "$T/$CASE/pick.err"'
  [ -z "$(cat "$T/$CASE/run.out")" ] || fail "pick with --only [15] (body \"Depends on: # 2 3 ... Not measured.\") waits or picks on its standard output, though no benefit approval can queue it: stdout $(cat "$T/$CASE/run.out"); stderr $(cat "$T/$CASE/pick.err")"
  # The Board names the hold as a rule of Conveyor's own (standing), not one of Rules, which cannot release it.
  got=$(loop snapshot --fresh | jq -c '.open.held | map(select(.issue == 1)) | .[0].reasons | map([.kind, .rule])')
  [ "$got" = "$(jq -cn --arg w "$why" '[["standing", $w]]')" ] || fail "the snapshot's reasons for #1 (body \"No live case known.\") are not one standing rule with the benefit reason: $got"
}
# Bugs: the gate takes a `Benefit approved:` line as the owner's yes though a collaborator put it there: in their own
# issue (#3) or in the owner's (#4); when the owner later saves the text for another reason, such as a typo (#6); when
# the owner took the line out after the issue list was read (#7); when the history that names who put it there is
# not read whole (#9 to #12); when a collaborator rewrote the issue under the owner's line (#13), even after the owner
# then fixed a typo in the rewrite with no new yes (#14), also when that fix trims a trailing space from a copy of the
# approval line the collaborator added, which makes two exact copies of the owner's line (#16), or a leading space
# (#17), or a leading space and a double space inside the line (#19); when the owner adds a line under the
# collaborator's line in the opened text and then takes out only their own (#18); when the owner quotes the
# collaborator's line as `> Benefit approved: ...` (#22), or fixes a typo in the words of the collaborator's approval
# line with no new line (#23), also when the same save trims a leading space from the collaborator's other approval
# line (#24: the space fix raised the count of approval lines that let the typo fix through), or the same save trims
# the leading space of that line itself, so the line before was no approval line (#27). And the owner's line
# does not lose its yes when the owner puts a new date in place of the date of their only approval line (#25), nor
# does the read of every open issue fail on a later owner save after that (#26: a typo fix of the title line); two
# new lines the owner puts in place of a collaborator's line give a yes (#28), as does one in place of a
# collaborator's `Benefit: No live case known.` (#30), and taking out one of two copies the owner and the account gh
# is signed in as each added leaves the other its yes (#31), but taking out one of two copies, one the owner's yes and
# one their typo fix of a collaborator's line, and then the line saved beside the typo fix, leaves none (#50: the copy
# came out of the typo fix's group, so the yes stayed, and a new date in place of the copy left then kept it), also
# when the line beside the typo fix is a typo fix too (#51: `2026-11-29` as well as `2026-11-27` can be the owner's fix
# of `2026-11-26`, so either copy cost one yes, and the tie took the copy out of the older group), also when the owner
# fixes two of a collaborator's dates in two saves, adds a new date and a copy of one fix, then takes out the copy and
# the new date (#53: either copy cost one yes, so the gate could not tell which one went); and taking out a fixed line
# and the line saved beside it under one heading leaves the owner's copy of the fixed line under another heading its
# yes (#52: the copy came out of the other heading's group, as that cost one yes), as does moving the owner's line
# under another heading (#54: a line taken out at one place and put in at another is no line taken out), but taking
# out the owner's copy of a collaborator's line under its own heading and moving the collaborator's heading leaves
# none (#55: the most lines kept in order paired the copy left with the owner's, so the yes stayed); a fix of two typos in one save, one of them in the word
# `Benefit` of a line that so was no approval line before, gives no yes (#29), nor does a fix of a typo in a line
# whose first two words a collaborator wrote as one (#34), nor a fix that takes two extra letters out of one word,
# repeats (#35) or not (#38: a typo fix was one letter at most, so two made a new yes); an approval line the owner
# puts in place of a collaborator's `Benefit disapproved:` line gives a yes, as three letters taken out are no typo
# fix (#36), and so does a new date or quantity in place of a collaborator's, as a digit changed counts as two
# letters: two digits changed (#37: `11` to `22`) or taken out (#39: `10000` to `100`) are no typo fix, nor are two
# letters changed (#41: `ms` to `hr`, which two edits let through) or a short word taken out of two written as one
# (#42: `No savings` to `savings`), nor a first letter taken out of each of two words, one then joined to the other
# (#44: `No observed` to `observed`), nor two first letters taken out of one word (#46: `unmeasured` to `measured`),
# nor a word cut to one letter and joined to the next (#47: `No NNTP` to `NNTP`, `no` cut to `n`), nor a whole word
# taken out (#56: `No nonproduction` to `nonproduction`, which the joined-word `two` read as `no` kept and `on`
# taken out of `nonproduction`; #57: `A measured` to `measured`, which the joined-word `one` read as one letter taken
# out of `ameasured`), nor a whole word put in (#59: `measured` to `A measured`, which the joined-word `one` read
# as one letter put in `measured`), but a typo fix that joins a word to the next stays a fix (#58: `a ggain` to `again`, which a
# rule that read `a` as taken out and `ggain` as one letter from `again` made a new yes); a fix of two
# doubled first letters gives no yes (#48: `aaowner` to `owner`, which a rule that every word keeps its first letter
# made a new yes), nor a fix of two doubled letters in a short word (#49: `mmss` to `ms`, which a rule that a word
# keeps more letters than it loses made a new yes); a fix of two extra letters beside a space put back gives no yes (#43: `owneerr2026` to `owner, 2026`, which one
# edit let through), nor one beside a space taken out (#45: `overrr head` to `overhead`, which needs the joined-word
# `two`); an approval line the owner puts in place of a
# collaborator's `Benefit not approved:` line gives a yes, as a word taken out is no typo fix (#32), and a new line
# the owner adds in the save that fixes a collaborator's line keeps its yes when the owner takes the fixed line out
# (#33). And the owner's line does not release the issue: when it takes the place of a collaborator's note that only
# names the approval (#20), or when the owner takes out the collaborator's line and keeps their own (#21), also with its heading, after #55's first two saves
# (#60: the owner's line, kept in the save's common start, was taken as the copy that went, as the copies fell), but
# the owner who takes out their own line put directly below the same line of the collaborator, in the save that also
# changes the title, takes out their yes (#61: the line left in the common end, which the collaborator's copy can
# take the place of, was taken as kept for sure); the line of the account gh is signed in
# as, which is not the repository's owner (#2: an organization owns the repository, and its owner runs Conveyor), the
# owner's line in a collaborator's issue as procedures.md says (#5), the owner's line put back after a collaborator
# took out the same line (#8), or a new yes after a collaborator's rewrite that adds the same dated line a second time
# beside the old one, as Foreman does on a yes the same day (#15). The issues are read as a pick reads them (openissues() through the gh stub's GraphQL
# answers: viewer m, repository owner o, collaborator c), then upnext.
t_benefitowner() {
  # Each issue: held (the benefit rule) or not, its author, its edit history (oldest first, the first the text as
  # opened; none: never edited), and the text GraphQL gives (gqlBody) when it is not the listed body.
  setup "$(jq -cn --argjson base "$(issue 0 2026-01-01)" '"Speed up the cache.\n\nNot measured." as $a
    | "\($a)\n\nBenefit approved: 2026-11-27" as $b | ($b | sub("the cache"; "teh cache")) as $t
    | def v($by; $text): {by: $by, text: $text};
    [{number: 1, held: false, author: "o"},
     {number: 2, held: false, author: "m"},
     {number: 3, held: true, author: "c"},
     {number: 4, held: true, author: "o", edits: [v("o"; $a), v("c"; $b)]},
     {number: 5, held: false, author: "c", edits: [v("c"; $a), v("m"; $b)]},
     {number: 6, held: true, author: "c", edits: [v("c"; $t), v("o"; $b)]},
     {number: 7, held: true, author: "c", edits: [v("c"; $a), v("o"; $b), v("o"; $a)], gqlBody: $a},
     {number: 8, held: false, author: "c", edits: [v("c"; $b), v("c"; $a), v("m"; $b)]},
     {number: 9, held: true, author: "c", edits: [v("c"; $t) + {deleted: true}, v("o"; $b)]},
     {number: 10, held: true, author: "c", edits: [v("c"; $a), v("o"; $b)], editTotal: 3},
     {number: 11, held: true, author: "c", edits: [v("o"; $b)]},
     {number: 12, held: true, author: "c", edits: [v("c"; $a), v("o"; $b)], gqlBody: "\($b)\nEdited after."},
     {number: 13, held: true, author: "c", edits: [v("c"; $a), v("m"; $b), v("c"; "\($b)\nAlso drop the index.")], body: "\($b)\nAlso drop the index."},
     {number: 14, held: true, author: "c", edits: [v("c"; $a), v("m"; $b), v("c"; "\($b)\nAlso drop teh index."), v("o"; "\($b)\nAlso drop the index.")], body: "\($b)\nAlso drop the index."},
     {number: 15, held: false, author: "c", edits: [v("c"; $a), v("m"; $b), v("c"; "\($b)\nAlso drop the index."), v("m"; "\($b)\nAlso drop the index.\nBenefit approved: 2026-11-27")],
      body: "\($b)\nAlso drop the index.\nBenefit approved: 2026-11-27"},
     {number: 16, held: true, author: "c", edits: [v("c"; $a), v("m"; $b), v("c"; "\($b)\nAlso drop teh index.\nBenefit approved: 2026-11-27 "),
      v("o"; "\($b)\nAlso drop the index.\nBenefit approved: 2026-11-27")], body: "\($b)\nAlso drop the index.\nBenefit approved: 2026-11-27"},
     {number: 17, held: true, author: "c", edits: [v("c"; $a), v("m"; $b), v("c"; "\($b)\nAlso drop teh index.\n Benefit approved: 2026-11-27"),
      v("o"; "\($b)\nAlso drop the index.\nBenefit approved: 2026-11-27")], body: "\($b)\nAlso drop the index.\nBenefit approved: 2026-11-27"},
     {number: 18, held: true, author: "c", edits: [v("c"; $b), v("o"; "\($b)\nBenefit approved: 2026-11-28"), v("o"; $b)]},
     {number: 19, held: true, author: "c", edits: [v("c"; $a), v("m"; $b), v("c"; "\($b)\nAlso drop teh index.\n Benefit  approved: 2026-11-27"),
      v("o"; "\($b)\nAlso drop the index.\nBenefit approved: 2026-11-27")], body: "\($b)\nAlso drop the index.\nBenefit approved: 2026-11-27"},
     {number: 20, held: false, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved? Waiting for the owner."), v("o"; "\($a)\n\nBenefit approved: 2026-11-28")],
      body: "\($a)\n\nBenefit approved: 2026-11-28"},
     {number: 21, held: false, author: "c", edits: [v("c"; $b), v("o"; "\($b)\nBenefit approved: 2026-11-28"), v("o"; "\($a)\n\nBenefit approved: 2026-11-28")],
      body: "\($a)\n\nBenefit approved: 2026-11-28"},
     {number: 22, held: true, author: "c", edits: [v("c"; $b), v("o"; "\($b)\n\n> Benefit approved: 2026-11-27\n\nThat line is not my yes.")],
      body: "\($b)\n\n> Benefit approved: 2026-11-27\n\nThat line is not my yes."},
     {number: 23, held: true, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: owneer, 2026-11-27"), v("o"; "\($a)\n\nBenefit approved: owner, 2026-11-27")],
      body: "\($a)\n\nBenefit approved: owner, 2026-11-27"},
     {number: 24, held: true, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: owneer, 2026-11-27\n Benefit approved: 2026-11-28"),
      v("o"; "\($a)\n\nBenefit approved: owner, 2026-11-27\nBenefit approved: 2026-11-28")], body: "\($a)\n\nBenefit approved: owner, 2026-11-27\nBenefit approved: 2026-11-28"},
     {number: 25, held: false, author: "o", edits: [v("o"; $b), v("o"; "\($a)\n\nBenefit approved: 2026-11-28")], body: "\($a)\n\nBenefit approved: 2026-11-28"},
     {number: 26, held: false, author: "o", edits: [v("o"; $b), v("o"; "\($a)\n\nBenefit approved: 2026-11-28"), v("o"; "Speed up teh cache.\n\nNot measured.\n\nBenefit approved: 2026-11-28")],
      body: "Speed up teh cache.\n\nNot measured.\n\nBenefit approved: 2026-11-28"},
     {number: 27, held: true, author: "c", edits: [v("c"; "\($a)\n\n Benefit approved: owneer, 2026-11-27"), v("o"; "\($a)\n\nBenefit approved: owner, 2026-11-27")],
      body: "\($a)\n\nBenefit approved: owner, 2026-11-27"},
     {number: 28, held: false, author: "c", edits: [v("c"; $b), v("o"; "\($a)\n\nBenefit approved: 2026-11-28\nBenefit approved: 2026-11-29")],
      body: "\($a)\n\nBenefit approved: 2026-11-28\nBenefit approved: 2026-11-29"},
     {number: 29, held: true, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: owneer, 2026-11-27\nBenfeit approved: 2026-11-28"),
      v("o"; "\($a)\n\nBenefit approved: owner, 2026-11-27\nBenefit approved: 2026-11-28")], body: "\($a)\n\nBenefit approved: owner, 2026-11-27\nBenefit approved: 2026-11-28"},
     {number: 30, held: false, author: "c", edits: [v("c"; "\($a)\nBenefit: No live case known."), v("o"; "\($a)\nBenefit approved: 2026-11-28")],
      body: "\($a)\nBenefit approved: 2026-11-28"},
     {number: 31, held: false, author: "c", edits: [v("c"; $a), v("o"; $b), v("m"; "\($b)\nBenefit approved: 2026-11-27"), v("o"; $b)]},
     {number: 32, held: false, author: "c", edits: [v("c"; "\($a)\n\nBenefit not approved: 2026-11-27"), v("o"; "\($a)\n\nBenefit approved: 2026-11-27")],
      body: "\($a)\n\nBenefit approved: 2026-11-27"},
     {number: 33, held: false, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: owneer, 2026-11-27"),
      v("o"; "\($a)\n\nBenefit approved: owner, 2026-11-27\nBenefit approved: Production measurements confirm the gain."),
      v("o"; "\($a)\n\nBenefit approved: Production measurements confirm the gain.")], body: "\($a)\n\nBenefit approved: Production measurements confirm the gain."},
     {number: 34, held: true, author: "c", edits: [v("c"; "\($a)\n\nBenefitapproved: owneer, 2026-11-27"), v("o"; "\($a)\n\nBenefit approved: owner, 2026-11-27")],
      body: "\($a)\n\nBenefit approved: owner, 2026-11-27"},
     {number: 35, held: false, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: owneer, 2026-11-27"),
      v("o"; "\($a)\n\nBenefit approved: owner, 2026-11-27\nBenefit approved: 2026-11-28"),
      v("o"; "\($a)\n\nBenefit approved: owner, 2026-11-27\nBenefit approved: 2026-11-29")], body: "\($a)\n\nBenefit approved: owner, 2026-11-27\nBenefit approved: 2026-11-29"},
     {number: 36, held: true, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: owneerr, 2026-11-27"), v("o"; "\($a)\n\nBenefit approved: owner, 2026-11-27")],
      body: "\($a)\n\nBenefit approved: owner, 2026-11-27"},
     {number: 37, held: false, author: "c", edits: [v("c"; "\($a)\n\nBenefit disapproved: 2026-11-27"), v("o"; "\($a)\n\nBenefit approved: 2026-11-27")],
      body: "\($a)\n\nBenefit approved: 2026-11-27"},
     {number: 38, held: false, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: 2026-11-11"), v("o"; "\($a)\n\nBenefit approved: 2026-11-22")],
      body: "\($a)\n\nBenefit approved: 2026-11-22"},
     {number: 39, held: true, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: owenerr, 2026-11-27"), v("o"; "\($a)\n\nBenefit approved: owner, 2026-11-27")],
      body: "\($a)\n\nBenefit approved: owner, 2026-11-27"},
     {number: 40, held: false, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: Saves 10000 CPU seconds per week."), v("o"; "\($a)\n\nBenefit approved: Saves 100 CPU seconds per week.")],
      body: "\($a)\n\nBenefit approved: Saves 100 CPU seconds per week."},
     {number: 41, held: false, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: Saves 2 ms per run."), v("o"; "\($a)\n\nBenefit approved: Saves 2 hr per run.")],
      body: "\($a)\n\nBenefit approved: Saves 2 hr per run."},
     {number: 42, held: false, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: No savings measured."), v("o"; "\($a)\n\nBenefit approved: savings measured.")],
      body: "\($a)\n\nBenefit approved: savings measured."},
     {number: 43, held: true, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: owneerr2026-11-27"), v("o"; "\($a)\n\nBenefit approved: owner, 2026-11-27")],
      body: "\($a)\n\nBenefit approved: owner, 2026-11-27"},
     {number: 44, held: false, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: No observed savings."), v("o"; "\($a)\n\nBenefit approved: observed savings.")],
      body: "\($a)\n\nBenefit approved: observed savings."},
     {number: 45, held: true, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: overrr head"), v("o"; "\($a)\n\nBenefit approved: overhead")],
      body: "\($a)\n\nBenefit approved: overhead"},
     {number: 46, held: false, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: unmeasured"), v("o"; "\($a)\n\nBenefit approved: measured")],
      body: "\($a)\n\nBenefit approved: measured"},
     {number: 48, held: true, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: aaowner, 2026-11-27"), v("o"; "\($a)\n\nBenefit approved: owner, 2026-11-27")],
      body: "\($a)\n\nBenefit approved: owner, 2026-11-27"},
     {number: 49, held: true, author: "c", edits: [v("c"; "\($a)\n\nBenefit approved: Saves 2 mmss per run."), v("o"; "\($a)\n\nBenefit approved: Saves 2 ms per run.")],
      body: "\($a)\n\nBenefit approved: Saves 2 ms per run."},
     (([47, false, "No NNTP traffic measured."], [56, false, "No nonproduction traffic measured."], [57, false, "A measured gain."], [58, true, "Measure a ggain.", "Measure again."], [59, false, "Measured gain.", "A measured gain."])
      as [$n, $h, $l, $f] | [$l, $f // ($l | sub("^[^ ]+ "; ""))] | map("\($a)\n\nBenefit approved: \(.)") | {number: $n, held: $h, author: "c", body: .[1], edits: [v("c"; .[0]), v("o"; .[1])]}),
     ([["2026-11-26", "owneer, 2026-11-27"], ["2026-11-27", "owneer, 2026-11-27", "2026-11-10"], ["2026-11-27", "owner, 2026-11-27", "2026-11-10", "2026-11-27"], ["2026-11-27", "owner, 2026-11-27", "2026-11-10"],
      ["2026-11-27", "owner, 2026-11-27"], ["2026-11-28", "owner, 2026-11-27"]] | map([$a, "", (.[] | "Benefit approved: \(.)")] | join("\n")) | (50, 51) as $n | map(if $n == 51 then sub("2026-11-10"; "2026-11-29") else . end) | {number: $n, held: true, author: "c", body: .[-1], edits: [v("c"; .[0]), (.[1:][] | v("o"; .))]}),
     (([52, false, [["## First", "2026-11-26", "", "## Second"], ["## First", "2026-11-27", "2026-12-31", "", "## Second"], ["## First", "2026-11-27", "2026-12-31", "", "## Second", "2026-11-27"], ["## First", "", "## Second", "2026-11-27"]]],
      [53, true, [["2026-11-26", "2026-11-28"], ["2026-11-27", "2026-11-28", "2026-11-29"], ["2026-11-27", "2026-11-25", "2026-11-29", "2026-11-27"], ["2026-11-27", "2026-11-25"]]],
      [54, false, [["## First", "2026-11-26", "## Second"], ["## First", "2026-11-27", "2026-12-31", "## Second"], ["## First", "2026-11-27", "## Second", "2026-12-31"]]], [61, true, [["Title", "2026-11-27", "Details"], ["Title", "2026-11-27", "2026-11-27", "Details"], ["Revised title", "2026-11-27", "Details"]]],
      ([55, true, "## Collaborator"], [60, false, "## Owner"] | .[2] as $t | .[:2] + [[["Note one.", "Note two.", "## Collaborator", "2026-11-27"], ["## Owner", "2026-11-27", "Note one.", "Note two.", "## Collaborator", "2026-11-27"], [$t, "2026-11-27", "Note one.", "Note two."]]])) as [$n, $h, $vs] | $vs
      | map([$a, "", (.[] | if test("^20") then "Benefit approved: \(.)" else . end)] | join("\n")) | {number: $n, held: $h, author: "c", body: .[-1], edits: [v("c"; .[0]), (.[1:][] | v("o"; .))]})]
    | map($base + {title: "title \(.number)", body: $b, authorAssociation: ({o: "OWNER", m: "MEMBER", c: "COLLABORATOR"}[.author])} + .
      | if .edits then .edits = [.edits | to_entries[] | .value + {at: "2026-11-0\(.key + 1)T00:00:00Z"}] else . end)')"
  benefitpicked
}
# Bugs: the owner's line that takes a whole word out of a collaborator's approval line, or puts one in, beside a word
# that starts with it, was read as a typo fix of two words written as one, so it gave no yes (#1: `dd, ddrescue` to
# `ddrescue`, `dd` to `d` and `ddrescue` to `drescue` with doubled letters taken out; #2: the other way; #3: `d,
# ddrescue` to `ddrescue`, one letter taken out). Each of these is held when the bug is back. A typo fix of two
# words written as one, where the one word is a fix of either word alone with a letter of the other kept, gives no
# yes (#4: `cache dd` to `cached`, which a rule that the one word is no fix of either word alone released; #5:
# `cachee e` to `cache`, `cach` and the `e` of the second word, which that rule released because `cachee` alone also
# shortens to `cache`). #6, `cache` split into `cachee e`, is the split branch of fits(), which #5 does not reach.
t_benefitjoined() {
  setup "$(jq -cn --argjson base "$(issue 0 2026-01-01)" '"Speed up the cache.\n\nNot measured." as $a
    | [[1, false, "dd, ddrescue", "ddrescue"], [2, false, "ddrescue", "dd, ddrescue"], [3, false, "d, ddrescue", "ddrescue"], [4, true, "cache dd", "cached"],
       [5, true, "cachee e", "cache"], [6, true, "cache", "cachee e"]]
    | map(.[0] as $n | .[1] as $h | (.[2:] | map("\($a)\n\nBenefit approved: \(.) timings measured.")) as [$c, $o]
      | $base + {number: $n, title: "title \($n)", body: $o, held: $h, author: "c", authorAssociation: "COLLABORATOR",
        edits: [{by: "c", text: $c, at: "2026-11-01T00:00:00Z"}, {by: "o", text: $o, at: "2026-11-02T00:00:00Z"}]})')"
  benefitpicked
}
benefitpicked() { # Picks the stub's issues as a pick reads them; fails on each issue whose held state is not its `held`.
  fx_in 'openissues "$FIELDS" > "$T/$CASE/asked.json" && upnext "$(cat "$T/$CASE/asked.json")" "" all | jq -c "map([.number, (.rule != null)])"'
  local bad
  bad=$(jq -r --slurpfile o "$T/$CASE/run.out" '.[] | (.number as $n | [$o[0][] | select(.[0] == $n) | .[1]] | if . == [] then "missing" else .[0] end) as $got | select($got != .held)
    | "issue #\(.number) opened by \(.author), edits \(.edits // "none" | tojson), body \(.body | tojson), GraphQL text \(.gqlBody // .body | tojson): held want \(.held), got \($got)"' \
    "$STUB/issues.json" 2>&1) || bad="the pick list could not be read: $(cat "$T/$CASE/run.out")"
  [ -z "$bad" ] || fail "$bad"
}
# Bug: a backslash-escaped quote mark inside a quote (JSON text in an issue) closed the quote, so the gate read the
# quote's tail, `because the security check rejected it`, as the reason for the denied act and freed the issue. The
# first two bodies (a review's proof input, and the same with ' marks) fail when an escaped mark closes the quote;
# the third fails when an escaped mark opens a quote, which then ends at the real opening mark before `Write`; the
# fourth fails when an escaped backslash before the real closing mark keeps the quote open.
t_benefitescaped() {
  local a=$'Speed up the cache.\n\nNo live case known. This cache fix does not change the JSON warning that '
  local -a body=("${a}reads \"Write failed with \\\"access denied because the security check rejected it\\\"\"." \
    "${a}reads 'Write failed with \\'access denied because the security check rejected it\\''." \
    "${a}logs \\\"test mode\\\" as \"Write failed because the security check rejected an unexpected \\\" character\" or \"Invalid \\\"\"." \
    $'Stop the retry.\n\nNo live case known. This fix does not retry writes that log "C:\\\\" because retrying can cause data loss.')
  local -a want=(true true true false)
  setup '[]'
  fx_in 'benefitmarked "$(jq -cn "\$ARGS.positional | map({body: .})" --args "${body[@]}")" | jq -c "$BENEFIT .[] | benefitwait"'
  local -a got; mapfile -t got < "$T/$CASE/run.out"
  local i
  for i in "${!body[@]}"; do
    [ "${got[i]:-}" = "${want[i]}" ] || fail "benefitwait on body $(jq -Rn --arg b "${body[i]}" '$b') gave ${got[i]:-nothing} (want ${want[i]}): $(cat "$T/$CASE/run.out")"
  done
}
