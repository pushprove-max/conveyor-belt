# SPDX-License-Identifier: Apache-2.0
# The newest picked line's <fields>, as one compact JSON object.
pickline() { st 'select(.step == "picked")' | jq -sc "last | {$1}"; }
# Issues of each kind an issue can be: #5 a plain one (the oldest), #6 a flaky-test issue, #7 a release fix.
kindsqueue() {
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01 | jq -c '.title = "Flaky test: a.test.sh fails at random"') \
    <(issue 7 2026-03-01 | jq -c '.body = "Fix it.\n\nRelease fix: 1.2.0"'))"
  : > "$ST/cards.jsonl"
}

# The loop's pick turn (turnpick(), lib/run.sh, with run()'s variables as t_locklimit sets them; cardrun() only says
# what it starts) below the cap 2: cA, of #9, holds Card 1 and waits on #5 (urgent: the urgent pick takes only a
# retried issue, and #5's earlier card was retried). The lanes are <lanes>, else Card 1 GitHub issues and Card 2 test
# fixes. The same-file check's model is a command that keeps the prompt and answers NONE. With LANDING
# set, cC, of #8, holds Card 2 and lands: offcap() leaves it out of the cap's count (building), not out of mine. With
# TURNONLY set, the run is limited by --only to it (ONLY, set after the engine's files are sourced: lib/paths.sh sets it '').
laneturn() { # <urgent> [<lanes>]
  local a b='' m lanes=${2:-'[["issue"], ["test"]]'}
  ctlset ".cap = 2 | .lanes = $lanes"; heldline cA 9 1; heldline c20261101T000000-p-5 5 1 "$ST/retried.jsonl"
  sleep 60 & a=$! # sleep: a live cA keeps lane 1 held for assignments(); it is killed, not waited on
  m="['$a']='cA 9'"
  if [ -n "${LANDING:-}" ]; then
    heldline cC 8 2; mkdir -p "$T/$CASE/cards" && echo land > "$T/$CASE/cards/cC.nocap"
    sleep 60 & b=$! # sleep: a live process stands in for cC, as for cA
    m+=" ['$b']='cC 8'"
  fi
  fx_in 'CONVEYOR_OVERLAP_CMD=$(asknone); cardrun() { echo "started: $2"; }
    ONLY='"${TURNONLY:-}"' asking=1 urgent='"$1"' red="" building=1 cap=2 left=5 pct="" running=1 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    if [ -n "$urgent" ]; then live() { echo "{\"cA\":{\"waits\":{\"on\":\"retry-5\"}}}"; }; fi
    LANEEDIT='"${LANEEDIT:-}"'
    if [ -n "$LANEEDIT" ]; then
      editlanes() {
        local lanes
        lanes=$(ctl | jq -c ".lanes[1] |= reverse | .lanes") || exit 8
        locked control lanes "$lanes" >/dev/null || exit 8
        echo "$lanes" >> "$T/$CASE/edits"
        if [ "$LANEEDIT" = once ] && [ -f "$T/$CASE/asked" ]; then mv "$T/$CASE/asked" "$T/$CASE/first"; fi
      }
      if [ "$LANEEDIT" = always ]; then
        eval "saved_$(declare -f overlap)"
        overlap() { saved_overlap "$@" && editlanes; }
      else
        # The Board writes after the server chose a card, just before the pick locks the records.
        eval "saved_$(declare -f picklocked)"
        picklocked() {
          if [ "$1" = pickstart ] && { [ "$LANEEDIT" = repeat ] || [ ! -e "$T/$CASE/edits" ]; }; then editlanes; fi
          saved_picklocked "$@"
        }
      fi
    fi
    declare -A mine=('"$m"'); stdb pickindex retried rewrite; turnpick; wait'
  kill "$a" $b 2>/dev/null
}
