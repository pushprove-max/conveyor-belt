# SPDX-License-Identifier: Apache-2.0
# What test.cardSpine (docs/configuration.md, The Card Spine) changes in the tests a card owes (#2998); lib/prompts.sh
# sources this file. One text says it, so the builder and the reviewer read the same rule: cardrules() adds it after the
# card rules, and names() puts it (SPINE) at the end of the review prompt's tests-and-words bullet. The build brief's
# `# What the review will check` copies that bullet (reviewrule(), lib/willcheck.sh) with SPINEBRIEF in its place: the
# whole text there would take the room of the review's findings (WILLCHECK_MAX), and the brief's card rules hold it.
# With no Spine, none of them changes.
# A core path is given by the pack file the session can read whole, never only by the area rules the prompt holds
# (cardrules() gives only those of the paths the issue names), and an area is core only when its rule file says so:
# an area rule can be test hygiene alone.

# The text spinetext() gave names() for the pack it last read: empty with no Spine, or before names() runs.
# shellcheck disable=SC2034 # set in lib/prompts.sh, read there and in lib/willcheck.sh
SPINE=''
# What the build brief's copy of the review's tests-and-words bullet says in place of SPINE (reviewrule()).
# shellcheck disable=SC2034 # read in lib/willcheck.sh
SPINEBRIEF='With `test.cardSpine` set, the Card Spine text at the end of the card rules takes the place of each test rule in this one.'
# Prints SPINETEXT with its <core> place filled with the pack's pipelineFiles (", " between; "none" when it lists none)
# when test.cardSpine lists a file; nothing when the setting is unset or []. Fails when the pack cannot be read.
spinetext() {
  local sj pf c
  packget test.cardSpine sj pipelineFiles pf || return 1
  c=$(jq -nr --argjson s "${sj:-null}" --argjson p "${pf:-null}" \
    'if ($s | type) == "array" and ($s | length) > 0 then ($p // []) | if . == [] then "none" else join(", ") end else empty end') || return 1
  [ -z "$c" ] || printf '%s' "${SPINETEXT//'<core>'/"$c"}"
}
# The bug-card check it names is bugproof() (lib/bugproof.sh). Its skips (test files alone, test files and pages that
# no test reads: pagesonly(), comments alone in product files: commentsonly()) are the changes with no code a caller
# can run, so they free a change of both the real-caller check and the failing case.
SPINETEXT='In this project `test.cardSpine` in `.conveyor/project.json` is set: its Card Spine tests guard the core, and these lines take the place of each rule that asks a changed behaviour for a test. A card that is not a bug and changes no core path needs no new test, and a missing test on it is not a finding. A core path is a file that `pipelineFiles` lists, or a file under one (<core>), or a path that a glob of `areas` in `.conveyor/project.json` maps to an area rule file that says the path keeps core state or an invariant: read that file, whether or not the issue names the path. A change to a core path needs an executable check that runs the changed code through its real caller, and one with none is a finding. A bug card needs one focused regression case, new or existing, in the file that owns the behaviour, that fails on main'"'"'s code for the reason the issue names and passes with the fix; a bug card with none is a finding, a heals batch card too. A change with no code a caller can run, as the bug-card check finds it (a change to test files alone, to test files and pages that no test reads, or to comments alone in product files), needs neither an executable check nor a failing case. Only the follow-up of a finding marked `[cleanup]` needs no test that must fail.'
