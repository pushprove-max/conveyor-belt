# SPDX-License-Identifier: Apache-2.0
# The rule Build prompt (buildPrompt of the control record): full, the default, or lean for any builder.
# Sourced by lib/prompts.sh, so each caller that loads the card rules loads it too.

# The only tools of a Claude session with the rule Build prompt lean (builder(), lib/session.sh), and of its keep-warm
# ping (warmping(), lib/claudelast.sh).
# shellcheck disable=SC2034 # read by builder() (lib/session.sh) and warmping() (lib/claudelast.sh)
LEANTOOLS=Bash,Read,Edit,Write
# The rule Build prompt (buildPrompt of the control record the card started on, CARDCTL, else the one in force): lean
# when it is the word lean; full for each other value, and for a record with no such key or that cannot be read. With
# lean, session1() (lib/session.sh) gives each builder the short rules (buildargs()). Only Claude gets
# LEANTOOLS and the system prompt of leansystem().
buildlean() { [ "$(jq -r '.buildPrompt' <<<"${CARDCTL:-$(ctl 2>/dev/null)}" 2>/dev/null)" = lean ]; }
# The text of LEANSYSTEM (lib/paths.sh), the --system-prompt of a Claude session with the rule Build prompt lean
# (builder(), lib/session.sh) and of its keep-warm ping (warmping(), lib/claudelast.sh). Fails, printing why, when the
# file is missing or empty.
leansystem() {
  local s; s=$(cat "$LEANSYSTEM" 2>/dev/null) && [ -n "${s//[[:space:]]/}" ] || { echo "the lean system prompt file $LEANSYSTEM is missing or empty; a lean build never starts without it"; return 1; }
  printf '%s' "$s"
}
# The first line of a paragraph of card rules that tells a session how to run tests (rules/card-core.md,
# rules/card-lean.md, and a pack's own in its card-rules.md or an area rule file), and the paragraph given once in place
# of all of them with the rule Only the Test step runs tests on (cardrulesout()). <worktree>.test is the last Test step's
# output (testrun.sh).
TESTRUNS='Your own test runs, in a build or fix session:'
TESTSTEP='The tests, in a build or fix session:
- Do not run tests. The Test step selects the test files the change touches and runs them after the session. It also runs a failed file on main to find out whether the failure was there before.
- To know whether the tests pass, read the last Test step'"'"'s result: the file `<worktree>.test` beside this worktree (for the worktree `<dir>/<card>`, the file `<dir>/<card>.test`). When there is no such file, no Test step has run yet.'
# The end of cardrules() and leanprompt(): <rules>, with the rule Only the Test step runs tests on (teststeponly(),
# lib/prompts.sh) each paragraph that starts with the line TESTRUNS (up to its next empty line) left out and TESTSTEP in
# place of the first. On failure, prints why.
cardrulesout() { # <rules> [card]
  local r=$1 tc need=$FIRSTTEST
  packget test.command tc || { echo "the project pack $PACK could not be read"; return 1; }
  if [ -z "$tc" ]; then
    ! { testskipon || testsoloskip "${2:-}"; } || need=$FIRSTONE
    r+=$'\n\n'${NOTESTSYET//'<need>'/"$need"}
  fi
  ! teststeponly || r=$(H=$TESTRUNS T=$TESTSTEP awk '$0 == ENVIRON["H"] { skip = 1; if (!done++) print ENVIRON["T"]; next } skip && !NF { skip = 0 } !skip' <<<"$r") \
    || { echo "the card rules could not be made for the rule Only the Test step runs tests"; return 1; }
  printf '%s' "$r"
}
# The paragraph of cardrulesout() for a project whose test.command is empty, and its <need>: FIRSTTEST, as firsttests()
# (lib/zerotests.sh) sends back first code with no test, but FIRSTONE with the rule Skip the Test step on (testskipon(),
# lib/spine.sh) or when the Test step of <card> would be skipped now by the rule Test step at solo (testsoloskip(),
# lib/testrun.sh: the live cap is 1 and no other card is open or landed since this one started). With no <card> that rule
# is not read. The Test step asks testsoloskip() again when it starts: if the answer is then no, firsttests() tells the card.
FIRSTONE='When a change adds the first one'
FIRSTTEST='So that its Test step has a test to run, a change that adds product code must add at least one test
with the usual test tool of its language, also where `Tests a change needs` above asks for none. With the first one'
NOTESTSYET='The project has no tests yet. <need>, set test.command and productPaths in .conveyor/project.json, and test.full to the command that runs
each test of the project. Conveyor runs the test files of pytest,
go test, cargo test (unit tests inside src/ too), node --test, Bun, Vitest, Jest, Mocha, RSpec, Gradle, Maven, dotnet,
swift, PHPUnit, mix, CTest, Dart and Flutter itself. For any other test tool, also set test.fileCommand to a command
that runs one test file. Set tests.patterns there too if the default patterns miss the test files. Changes
to documents, .conveyor/ settings or non-program files such as .gitignore or a license alone need no test.'
# The project's own rules in <rules>, a card prompt's card rules (cardrules()): its card-rules.md, ruleFiles and area rule
# files, whole but for runs of empty lines. Left out, each line once, is what the engine writes: the core rules with the
# paragraphs of cardrulesout(), and the Card Spine text. No choice by words: a rule that asks for a case, a row or a
# fixture is a rule for more tests too, and the project's rules win over the rule on the tests a change needs.
# The first line of NOTESTSYET is left out with either <need>: testsoloskip() can change its answer after <rules> were made.
projectrules() { # <rules>
  local e s n=${NOTESTSYET%%$'\n'*}
  e=$(cat "$RULES") && e=$(cardrulesout "$e") && s=$(spinetext) || return 1
  e+=$'\n'${n//'<need>'/"$FIRSTTEST"}$'\n'${n//'<need>'/"$FIRSTONE"}
  awk 'NR == FNR { n[$0]++; next }
    !NF { gap = some; next }
    n[$0] > 0 { n[$0]--; next }
    { if (gap) print ""; gap = 0; some = 1; print }' <(printf '%s\n' "$e" "$s") - <<<"$1"
}
# The line cardrules() (lib/prompts.sh) puts before the area rules of a card, where leanown() parts them from the rules
# that all cards share.
AREAHEAD='The rules of the areas that this issue names:'
# The project's own rules in <rules> as a lean brief gives them: the card's area rules always whole, and the shared ones
# (card-rules.md and ruleFiles) whole up to LEANOWN_MAX bytes; longer, the brief names a copy of the shared ones to read,
# <worktree>.ownrules.<version>.md. All is made from <rules> alone, never from the files in the main checkout: another
# card can land a change to those at any time, and the card's reviews judge by the rules it was given. The version is the
# sha256 of the text: new rules are a new file, so a fix's brief differs from the one its session was told and fixwarm()
# (lib/claudelast.sh) sends it whole. mutclear() (lib/push.sh) removes the copies. On failure, prints why.
LEANOWN_MAX=1024
leanown() { # <rules> <worktree>
  local own area='' f v e
  own=$(projectrules "$1") || { echo "the project's own rules could not be read out of the card rules; a lean build never starts without them"; return 1; }
  if [[ $'\n'$own == *$'\n'"$AREAHEAD"$'\n\n'* ]]; then
    area=${own#*"$AREAHEAD"$'\n\n'}
    own=${own%%"$AREAHEAD"$'\n\n'*}; own=${own%$'\n\n'}
  fi
  if ! syssize "$own" "$LEANOWN_MAX"; then
    v=$(printf '%s' "$own" | p_sha256) || { echo "the version of the project's own rules could not be made"; return 1; }
    f=$2.ownrules.${v:0:12}.md
    e=$(p_write_atomic "$f" "project rules copy" "$own" 2>&1) || { echo "the card's copy of the project's own rules $f could not be written${e:+: $e}"; return 1; }
    own="Before you edit, read the file \`$f\` whole and obey it, also when you read an earlier version."
  fi
  printf '%s' "$own${own:+${area:+$'\n\n'}}$area"
}
# <prompt> as a builder in <worktree> gets it with the rule Build prompt lean: a card prompt (cardprompt(), lib/card.sh:
# `# Rules`, the card rules, then the line `Conveyor card <card>. `, <card> the worktree's name) gets the short rules
# (LEANRULES, lib/paths.sh, through cardrulesout() as the card rules go), their <testneed> place filled from the core rules
# (testneed(), lib/paths.sh), and the project's own rules (leanown()) in place of its card rules; any other prompt (a
# fix's delta) stays as it is. The card prompt itself stays whole: a review and the judge read it with the full rules.
# Fails, printing why, when the short rules are missing or empty, or the other rules could not be read.
leanprompt() { # <prompt> <worktree>
  local h=$'# Rules\n\n' m=$'\n\nConveyor card '"${2##*/}. " r need own
  [[ $1 == "$h"*"$m"* ]] || { printf '%s' "$1"; return 0; }
  r=$(cat "$LEANRULES" 2>/dev/null) && [ -n "${r//[[:space:]]/}" ] || { echo "the lean card rules file $LEANRULES is missing or empty; a lean build never starts without it"; return 1; }
  need=$(testneed 2>&1) || { printf '%s\n' "$need"; return 1; }
  own=${1#"$h"}; own=$(leanown "${own%%"$m"*}" "$2") || { printf '%s\n' "$own"; return 1; }
  r=${r//'<testneed>'/"$need"}
  [ -z "$own" ] || r+=$'\n\n''The project'"'"'s own rules, which win over `Tests a change needs`:'$'\n\n'$own
  r=$(cardrulesout "$r" "$2") || { printf '%s\n' "$r"; return 1; }
  printf '%s' "$h$r$m${1#*"$m"}"
}
# Bound the total --append-system-prompt argv argument safely below Linux MAX_ARG_STRLEN (128 KiB) and macOS ARG_MAX.
SYSRULES_MAX=65536
syssize() { local LC_ALL=C; (( ${#1} <= ${2:-SYSRULES_MAX} )); } # <text> [<max bytes>]
# Split shared static rules (sysrules()) off the front of <prompt> for Claude's --append-system-prompt when
# CONVEYOR_CLAUDEAPPEND is 1 and the rules fit SYSRULES_MAX. Sets SYSRULES (empty when kept whole) and SYSPROMPT.
# With resume set (buildargs()'s ASKRESUME), a prompt without "# Rules\n\n" keeps SYSRULES when it fits SYSRULES_MAX.
syssplit() { # <prompt> <card> [resume]
  SYSRULES='' SYSPROMPT=$1
  [ "${CONVEYOR_CLAUDEAPPEND:-}" = 1 ] || return 0
  SYSRULES=$(sysrules "$2") || { echo "$SYSRULES"; return 1; }
  if [[ $1 == $'# Rules\n\n'* ]]; then
    if syssize "$SYSRULES" && [[ $1 == "$SYSRULES"$'\n\n'* ]]; then
      SYSPROMPT=${1#"$SYSRULES"$'\n\n'}
    else
      SYSRULES=''
    fi
  elif [ -z "${3:-}" ] || ! syssize "$SYSRULES"; then
    SYSRULES=''
  fi
}
# Prepare session1's arguments before it checks whether the fix can resume the build.
# A lean session replaces the rules in both the prompt and the card prompt used by fixwarm.
buildargs() { # <agent> <session1 arguments...>
  local agent=$1
  shift
  BUILDARGS=("$@")
  if buildlean; then
    BUILDLEAN=1
    BUILDARGS[1]=$(leanprompt "$2" "$1") || { echo "${BUILDARGS[1]}"; return 1; }
    [ $# -lt 6 ] || BUILDARGS[5]=$(leanprompt "$6" "$1") || { echo "${BUILDARGS[5]}"; return 1; }
    [ "$agent" != claude ] || LEANSYS=$(leansystem) || { echo "$LEANSYS"; return 1; }
  elif [ "$agent" = claude ]; then
    claudedyn
    local SYSPROMPT
    syssplit "$2" "${1##*/}" "${ASKRESUME:-}" || return 1
    BUILDARGS[1]=$SYSPROMPT
  fi
}
