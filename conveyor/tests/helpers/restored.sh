# SPDX-License-Identifier: Apache-2.0
# Project-check helpers for restored.test.sh, kept apart so the case file stays within the 600-line engine test limit.

# The gates around cardtest's project check.
checkfix_in() {
  fx_in 'cd "$R"; c=c7 n=7 wt=$FXWT issue="{}" sprompt="Build it." br="" parsecheck="" tmain="" away="" go=end
    mergeparse() { :; }; lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; locked() { :; }
    began() { :; }; hiddenbegin() { :; }; redbrief() { :; }; checkedgate() { :; }
    '"$1"
}

# Prime the cache. The Test step must use its cached verdict and reason.
checktimeout() {
  ckpt after_build
  tune --arg c 'echo "$CONVEYOR_LOAD_FACTOR" >> "$STUB/runs"
    '"$1"'
    echo "FAIL x: timed out after 30 seconds"
    exit 1' '.test.checkCommand = $c' || fail "could not set the project check"
  fx_in 'cd "$R"; c=c7 n=7 wt=$FXWT issue="{}" sprompt="Build it." br="" parsecheck="" tmain="" docpass="" mk=""
    export CONVEYOR_LOAD_FACTOR=5
    treecheck "$wt"
    settle() { :; }; mergeparse() { :; }; lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }
    orderfix() { :; }; giveway() { :; }; began() { :; }; hiddenbegin() { :; }; redbrief() { :; }; checkedgate() { :; }
    session() { echo "$3" >> "$STUB/sessions"; echo "{}"; }
    mainredhold() { return 9; }; testedhere() { return 1; }; tests() { :; }; zerobounce() { :; }; tested() { :; }
    hiddentest() { :; }; mutstep() { :; }; cardland() { touch "$STUB/land"; }
    cardlanding'
  [ "$RC" = 0 ] || fail "the Test step stopped ($RC): $(cat "$T/$CASE/run.out")"
}
