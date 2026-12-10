# SPDX-License-Identifier: Apache-2.0
# Case helpers for the checks before a review (cardreview(), lib/card.sh): each file that uses one sources this file.

# c7's card locals, as card() sets them before cardreview(), and its steps around the review stubbed. $T/$CASE/order
# gets a line for each fix session (the first heading of its prompt), each block, and `review` where the review is
# about to spend its review session (pretest(), the step just before it: the case's shell ends there). A session runs
# $FIX in the worktree. LINTFIX set, the review gate fixes lint findings once (lintgate() returns 2).
# shellcheck disable=SC2034 # PREREVIEW is read by the case files that source this file
PREREVIEW='c=c7 n=7 wt=$FXWT br="" sprompt="Build it." sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pass=1 issue="{}" docpass="" tsess="" cfix="" pfix="" parsecheck="" pretested="" from="" refix="" LINTFIX=""
  o=$T/$CASE/order; redbrief() { :; }; trialflag() { :; }; growbeside() { :; }; bugreproof() { :; }; locked() { :; }; checkedgate() { :; }
  lintgate() { [ -n "$LINTFIX" ] || return 0; LINTFIX=""; echo lintfix >> "$o"; return 2; }; reviewseen() { :; }; reusable() { return 1; }
  session() { echo "session: $(grep -m 1 "^# " <<<"$2")" >> "$o"; (cd "$1" && eval "${FIX:-:}"); echo "{}"; }
  block() { echo "block: ${4%%;*}" >> "$o"; }; pretest() { echo review >> "$o"; exit 0; }
'
# pretest() itself (PREREVIEW stubs it: P keeps the real one), its tests stubbed: each run appends `tests <n>` to the
# order and fails the first time; cardfailed() fits the card onto a moved main (go again) and runs $FIT in the
# worktree, as settle() does; main is red once $RED is set. After pretest(): `go=<go> pass=<pass>`.
# shellcheck disable=SC2016,SC2034 # expanded where fx_in runs it, with the engine loaded; read by the case files
PRETEST='P=$(declare -f pretest); '"$PREREVIEW"'eval "$P"; tmain="" voids=0 tbefore="" tfix="" pretfix="" pretold="" fc="" RED="" TN=0
  testskip() { return 1; }; owntests() { echo a.test.sh; }; treecheck() { :; }
  began() { :; }; stepwait() { :; }; slowtests() { :; }; voidrun() { :; }; passrec() { echo "{}"; }; pretestseen() { :; }; testrulespass() { :; }
  redmain() { [ -n "$RED" ]; }; tests() { TN=$((TN + 1)); echo "tests $TN" >> "$o"; [ "$TN" != 1 ]; }
  cardfailed() { local d=$PWD; cd "$wt" && eval "$FIT"; cd "$d" || exit 3; go=again; return 0; } # in this shell: FIT sets parsecheck and RED
'
# A card() local that the engine reads and PREREVIEW leaves unset fails only that one assignment under set -u, and the
# case can still pass on the rest: this fails it (bug it catches: a fixture that tests less than card() runs).
allset() { ! grep -q 'unbound variable' "$T/$CASE/run.out" || fail "the engine read a card() local the case did not set: $(grep 'unbound variable' "$T/$CASE/run.out")"; }
