# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh control [<action>]`: the control record's actions (control(), lib/control.sh), sourced by conveyor.sh.
# depends locks the card record for a split part. For a GitHub issue it takes only the moved
# log's lock when an added dependency is the first one the issue waits on (movedlocked moveddep, depends(), lib/control.sh).
# `control` with no action reads the record and changes nothing: no lock either (below).
# A seat set to a CLI has that CLI's models read first (hostclis()), outside the lock: a CLI may take seconds to list them.
# `card <issue> pick` (Pick for me) locks only to record the judge's usage (cardpick(), lib/control.sh).
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
# A resume puts back the cards a sign-in failure blocked (signinback()), but a Tests page card, which startonce()
# refuses: retry reads the records (check()), once (startonce()), and gives a shut self-heals batch card its entries back (healstake(), lib/followups.sh).
. "$HERE/lib/followups.sh" || exit 1
. "$HERE/lib/views.sh" || exit 1
. "$HERE/lib/session.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/lane.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
. "$HERE/lib/slices.sh" || exit 1
# A card's seats, the light judge, Self-heals steps without a named CLI (except opencode:*) and Pick for me refresh
# Codex and Antigravity lists first so a model either CLI reports is shown in the catalogue.
cardclis() {
  local c
  for c in codex antigravity; do
    ! command -v "${CLIBIN[$c]:-$c}" >/dev/null || hostclis "$c" >/dev/null
  done
}
shift; if [ "${1:-}" = depends ]; then
  shift
  if [[ ${1:-} =~ $CARDIDRE ]]; then . "$HERE/lib/testaction.sh" || exit 1; fi
  depends "$@"
elif [ "${1:-}" = compact ]; then shift; compactset "$@"
elif [ "${1:-}" = card ] && [ "${3:-}" = pick ]; then
  [ $# = 3 ] && [[ $2 =~ ^[1-9][0-9]{0,8}$ ]] || { echo "usage: conveyor.sh control card <issue> pick" >&2; exit 2; }
  cardclis
  # An OpenCode or agy judge runs as a review does (ocrun(), lib/review.sh, agyro(), lib/agy.sh, on the cores slot_keepwords() gives, lib/slots.sh).
  . "$HERE/lib/slots.sh" || exit 1
  . "$HERE/lib/review.sh" || exit 1
  cardpick "$2"
else case ${1:-}:${2:-} in model:* | reviewer:* | judge:* | tests:* | relnotes:* | fix:* | test-fix:*) [[ " $CLINAMES " != *" ${2:-} "* ]] || hostclis "$2" >/dev/null ;; esac
  # An OpenCode builder, fix or test-fix seat, and a Self-heals step set to an OpenCode model, are checked by one
  # OpenCode run (up to 60 s) before the lock (occheck()).
  case ${1:-}:${2:-} in model:opencode | fix:opencode | test-fix:opencode) occheck "$(hostclis 2>/dev/null | jq -c '.opencode' 2>/dev/null)" "${@:3}" || exit $? ;; esac
  # A Self-heals step's named CLI is refreshed before the lock (as model|reviewer|judge do), and an OpenCode step is
  # checked once before the lock (occheck()).
  if [ "${1:-}" = heals ] && [ -n "${3:-}" ] && [ "${3:-}" != default ]; then
    if [[ " $CLINAMES " == *" ${3:-} "* ]]; then
      if [ -n "${4:-}" ]; then
        hostclis "$3" >/dev/null || :
        [ "$3" != opencode ] || occheck "$(jq -c '.opencode' <<<"${HOST_R:-}" 2>/dev/null)" "${@:4}" || exit $?
      fi
    elif [[ ${3:-} == opencode:* ]]; then
      occheck "$(hostclis 2>/dev/null | jq -c '.opencode' 2>/dev/null)" "${@:3}" || exit $?
    else
      cardclis
    fi
  fi
  if [ "${1:-}" = audits ] && [ -n "${2:-}" ] && [ "${3:-}" != --reset ]; then
    cardclis
  fi
  case ${1:-}:${3:-}:${4:-} in card:builder:?* | card:reviewer:?* | card:judge:?*) [ "$4" = clear ] || cardclis ;; esac
  case ${1:-}:${2:-}:${3:-} in judge:light:?*) [ "$3" = default ] || cardclis ;; esac # `judge light [<cli>] <model>` (judgeLight)
  # `hold` and `release` of card ids of cards with no GitHub issue, alone or with issue numbers (testcardact(),
  # lib/testcardact.sh). A list with an argument that is neither is refused before any card is changed, naming it, as is
  # a card id that is no waiting card (a main-red fix card's, a picked card's, a card not held, to release).
  tcact=${1:-}; tcids=(); tcnums=()
  if [ "$tcact" = hold ] || [ "$tcact" = release ]; then
    for tcx in "${@:2}"; do if [[ $tcx =~ ^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0$ ]]; then tcids+=("$tcx"); else tcnums+=("$tcx"); fi; done
  fi
  # `now <card id>` (control()) reads the pick of the cards with no GitHub issue (nowrefuse(): testpick()) and releases
  # a held one (testcardact()). `now <issue>` reads their record too (TACARDS): a card id of now that no entry names was
  # shut, and takes no place (nowcards()).
  if [ "$tcact" = now ] && [ -n "${2:-}" ]; then
    . "$HERE/lib/testaction.sh" || exit 1
    [[ $2 != --batch && ! $2 =~ ^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0$ ]] || . "$HERE/lib/testcardact.sh" || exit 1
  fi
  # `release <issue>` of the umbrella of a split into cards releases its held parts (umbrellaparts(), control()).
  if [ "$tcact" = release ] && [ ${#tcids[@]} = 0 ]; then . "$HERE/lib/testaction.sh" && . "$HERE/lib/testcardact.sh" || exit 1; fi
  # `release` (shutback()) and `resume` (signinback()) call retry(), which reads lintrule() for a kept yes-stopped patch.
  if [ "$tcact" = release ] || [ "$tcact" = resume ]; then declare -F lintrule >/dev/null || . "$HERE/lib/lint.sh" || exit 1; fi
  if [ ${#tcids[@]} != 0 ]; then
    for tcx in "${tcnums[@]}"; do [[ $tcx =~ ^[1-9][0-9]{0,8}$ ]] || { echo "conveyor: control $tcact: \"$tcx\" is neither an issue number nor a card id of a card with no GitHub issue; nothing changed" >&2; exit 2; }; done
    . "$HERE/lib/testaction.sh" || exit 1
    . "$HERE/lib/testcardact.sh" || exit 1
    # An owner's release of an umbrella a split into GitHub issues holds is refused before a card is released, so
    # nothing changes (splitrefuse(), lib/control.sh); control() checks it again under the lock, and releases the
    # parts of an umbrella of a split into cards.
    if [ "$tcact" = release ] && [ ${#tcnums[@]} != 0 ] && [ -z "${CONVEYOR_RELEASEBY:-}" ]; then
      tcc=$(ctl) || exit 1
      splitrefuse --cards "$tcc" "${tcnums[@]}" > /dev/null || exit $?
    fi
    # With issue numbers too, the cards' lines wait: a control that saves prints one line for the whole list, and one
    # that fails prints them, as the cards were changed.
    if [ ${#tcnums[@]} = 0 ]; then testcardact "$tcact" "${tcids[@]}" || exit $?
    else tcout=$(testcardact "$tcact" "${tcids[@]}") || { tcrc=$?; [ -z "$tcout" ] || printf '%s\n' "$tcout"; exit "$tcrc"; }; fi
    # The loop wakes and reads the record. With issue numbers, control() wakes it once it has
    # saved their hold or release: a wake before that could let the woken pick take an issue this holds. A control
    # that fails still wakes it here, for the cards changed above.
    # The owner's release of cards alone clears the count of the cards blocked in a row, as control() does for issues.
    if [ ${#tcnums[@]} = 0 ]; then
      [ "$tcact" != release ] || [ -n "${CONVEYOR_RELEASEBY:-}" ] || blockclear || { wakeloop; exit 1; }
      wakeloop; exit 0
    fi
    locked control "$tcact" "${tcnums[@]}" > /dev/null && { ctlsaid "$tcact" "${@:2}"; exit 0; }
    tcrc=$?; printf '%s\n' "$tcout"; wakeloop; exit "$tcrc"
  fi
  # With no action it only reads the record (ctlread(), lib/control.sh), which ctlput() writes whole (a new file moved
  # in place): no lock, so a reader such as the Foreman's (foreman/flaky-fresh.sh, a 10 s limit) is not held up by a
  # command that holds the lock while GitHub answers (control start).
  # A pause takes the control record's own lock alone (ctllocked(), lib/control.sh), not the card records' one that a
  # pick holds while it commits. The pause is saved at once, even between picks.
  if [ $# = 0 ]; then control
  elif [ "$1" = pause ]; then ctllocked control "$@"
  else
    locked control "$@" || exit $?
    if [ "$1" = now ] && [ "${2:-}" != --batch ] && [ -e "$CARDS/release/run.json" ]; then
      suite=$(jq -r 'select(.ended == null and .state == "running" and (.suiteStarted | type == "string")
        and .suiteResult != "passed" and .suiteResult != "failed") | [.pid, .version] | @tsv' "$CARDS/release/run.json") || exit 1
      if [ -n "$suite" ]; then
        read -r pid version <<<"$suite"
        if relalive "$pid"; then echo "Waits for the release tests of $version"; fi
      fi
    fi
  fi
fi
