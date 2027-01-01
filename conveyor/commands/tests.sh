# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh tests record <results file> [--sha <commit>] [--note <text>]`: records the results of a run of chosen
# test files, run by hand, in the record of suite runs that the Tests page reads (suitehand(), lib/suiterecord.sh). The
# commit is main's head (the pack's defaultBranch) when --sha is not given. A relative results file is of the folder
# it was called from (CALLED, lib/records.sh), as conveyor.sh has moved to main's checkout. `conveyor.sh tests run
# <test file>...`: runs those files of main one at a time on a test slot and records them (suiterun(), the same file).
# `conveyor.sh tests spine`: prints each file of the Card Spine (test.cardSpine) with its median run time in the record
# of suite runs ($SUITERUNS), the total, and whether cards run it; it changes no project or pack file (lib/records.sh
# initializes empty state files and the cards folder if absent). `tests spine core` prints the
# core paths. `tests spine add | remove | clear` change the list (below). `tests reset report | plan |
# replay | apply`: commands/tests-reset.sh. `tests trim ...`: commands/tests-trim.sh. Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/testlist.sh" || exit 1
packget defaultBranch BRANCH || { echo "conveyor: tests: the project pack's defaultBranch could not be read" >&2; exit 1; }
usage() { echo "usage: conveyor.sh tests record <results file> [--sha <commit>] [--note <text>] | tests run <test file>... | tests spine [core] | tests spine (add <test file>... [remove <test file>...] | remove <test file>... | clear) [--commit yes|no] | tests reset report [--board] | tests reset plan | tests reset save <plan json> | tests reset replay [--last <n>] | tests reset apply [--large] [--no-replay] [--plan <blob id>] | tests trim scan <test file>... | tests trim stop | tests trim (save | cards) <choices json> | tests trim back <card entry id> <test file> <case>" >&2; exit 2; }
# The jq def spineadd($f): each file of $f put in test.cardSpine once and in pipelineFiles as its own entry unless that
# entry is there, each pipelineFiles entry it writes also in test.spinePipelineFiles (which `tests spine remove` and
# `clear` read). Used by `tests spine add` below.
SPINEADD='def spineadd($f): reduce $f[] as $x (.; .test.cardSpine = ((.test.cardSpine // []) | if index([$x]) then . else . + [$x] end)
  | if (.pipelineFiles // []) | index([$x]) then .
    else .pipelineFiles = ((.pipelineFiles // []) + [$x]) | .test.spinePipelineFiles = ((.test.spinePipelineFiles // []) + [$x]) end);'
# `tests reset report | plan | replay | apply`: commands/tests-reset.sh.
[ "${2:-}" != reset ] || { . "$HERE/commands/tests-reset.sh"; exit; }
[ "${2:-}" != trim ] || { . "$HERE/commands/tests-trim.sh"; exit; }
# `tests spine add <test file>... [remove <test file>...]`, `tests spine remove <test file>...`, `tests spine clear` [--commit yes|no]: the one
# writer of test.cardSpine. add refuses, writing nothing, a path main's checkout does not track or that is no test file
# (spinebad(), lib/cardlist.sh, as a card's list reads the Spine), or that is not in the tip of the branch; remove refuses a path the list does not name. Each
# write is one packset() (lib/testfiles.sh: under the pack's lock, the read in the same jq as the write, keys in their
# order). add puts each file in pipelineFiles too, as its own entry, unless that entry is there already; remove and
# clear take out only the entries add wrote (test.spinePipelineFiles), so an entry from before add stays, and a folder
# entry is never touched.
# Then setup pack-commit's question (packcommit(), lib/setup.sh), or its answer given by --commit.
if [ "${2:-}" = spine ] && [[ ${3:-} =~ ^(add|remove|clear)$ ]]; then
  # fs: the files to add, rs: those to take out. `add <file>... remove <file>...` does both in the one write below, so
  # a refusal of either part changes nothing (the Rules tab's Card Spine Save, dashboard_server_spine.py).
  op=$3 commit=ask fs=() rs=() into=fs
  shift 3
  while [ $# -gt 0 ]; do
    case $1 in
      --commit) [ "$commit" = ask ] && [ $# -ge 2 ] && [[ $2 =~ ^(yes|no)$ ]] || usage; commit=$2; shift 2 ;;
      remove) [ "$op" = add ] && [ "$into" = fs ] && [ ${#fs[@]} -gt 0 ] || usage; into=rs; shift ;;
      *) if [ "$into" = rs ]; then rs+=("$1"); else fs+=("$1"); fi; shift ;;
    esac
  done
  if [ "$op" = clear ]; then [ ${#fs[@]} = 0 ] || usage; else [ ${#fs[@]} -gt 0 ] || usage; fi
  [ "$into" = fs ] || [ ${#rs[@]} -gt 0 ] || usage
  if [ "$op" = remove ]; then rs=("${fs[@]}") fs=(); fi
  . "$HERE/lib/slots.sh" && . "$HERE/lib/issues.sh" && . "$HERE/lib/pick.sh" && . "$HERE/lib/session.sh" || exit 1
  . "$HERE/lib/testrun.sh" && . "$HERE/lib/push.sh" && . "$HERE/lib/testfiles.sh" || exit 1
  . "$HERE/lib/run.sh" && . "$HERE/lib/machine.sh" && . "$HERE/lib/install.sh" && . "$HERE/lib/setup.sh" || exit 1
  names || exit 1
  fj=$(jq -nc '$ARGS.positional' --args "${fs[@]}") && rj=$(jq -nc '$ARGS.positional' --args "${rs[@]}") || exit 1
  if [ ${#fs[@]} -gt 0 ]; then
    spinebad "$MAIN" "${fs[@]}" || { echo "conveyor: tests spine add: $SPINEBAD cannot join the Card Spine: $SPINEWHY; nothing changed" >&2; exit 1; }
    # A file only staged passes spinebad(), but packcommit() commits the pack alone and a card starts from the branch
    # tip: there the file is missing and the card stops at its Test step. So each file must be in its tip.
    for f in "${fs[@]}"; do
      [ "$(git -C "$MAIN" cat-file -t "refs/heads/$BRANCH:$f" 2>/dev/null)" = blob ] \
        || { echo "conveyor: tests spine add: $f cannot join the Card Spine: it is not in the tip of $BRANCH; commit it first; nothing changed" >&2; exit 1; }
    done
  fi
  if [ ${#rs[@]} -gt 0 ]; then
    # The message's read; the write below checks the list again under the lock.
    packget test.cardSpine sj || { echo "conveyor: tests spine: the project pack's test.cardSpine could not be read" >&2; exit 1; }
    x=$(jq -r --argjson f "$rj" 'first($f[] as $x | select(index([$x]) == null) | $x) // empty' <<<"${sj:-[]}") || exit 1
    [ -z "$x" ] || { echo "conveyor: tests spine remove: $x is not in test.cardSpine; nothing changed" >&2; exit 1; }
  fi
  # The pipelineFiles entries add wrote are in test.spinePipelineFiles: remove and clear take out only those, so an
  # entry the file had before add (the path itself) stays; an empty record is dropped.
  # $f is added first, then $r (each file of the list on clear) taken out, each checked against the list as it was read.
  packset --argjson f "$fj" --argjson r "$rj" --arg op "$op" "$SPINEADD"'
    (.test.cardSpine // []) as $s
    | spineadd($f)
    | if $op == "add" and $r == [] then .
      elif $op == "clear" and $s == [] then .
      else
        (if $op == "clear" then $s else $r end) as $out
        | ((.test.spinePipelineFiles // []) as $w | [$out[] | select(. as $x | $w | index([$x]))]) as $mine
        | if [$out[] as $x | select(($s | index([$x])) == null)] != [] then error("a file to take out is not in test.cardSpine")
          else .test.cardSpine = ((.test.cardSpine // []) - $out) | if has("pipelineFiles") then .pipelineFiles -= $mine else . end
            | if .test.spinePipelineFiles then .test.spinePipelineFiles -= $mine else . end
            | if .test.spinePipelineFiles == [] then del(.test.spinePipelineFiles) else . end end
      end' || exit 1
  echo "conveyor: tests spine $op: test.cardSpine is now $(jq -c '.test.cardSpine' "$PACK")"
  packcommit "$commit"; exit
fi
# `tests spine core`: the core paths (spinecoreshow(), lib/spine.sh); it writes nothing.
if [ "${2:-}" = spine ] && [ "${3:-}" = core ]; then
  [ $# = 3 ] || usage
  spinecoreshow || { echo "conveyor: tests spine core: the project pack's pipelineFiles or areas could not be read" >&2; exit 1; }
  exit
fi
# The Spine's lines are spineshow()'s (lib/spine.sh), which doctor's spinedoctor() reads too; the rule Skip the Test
# step is the live control record's (rules.testskip).
if [ "${2:-}" = spine ]; then
  [ $# = 2 ] || usage
  packget test.cardSpine spine pipelineFiles pf || { echo "conveyor: tests spine: the project pack's test.cardSpine or pipelineFiles could not be read" >&2; exit 1; }
  skip=$(ctl | jq -r '.rules.testskip') && [ -n "$skip" ] || { echo "conveyor: tests spine: the control record could not be read" >&2; exit 1; }
  spineshow "${spine:-}" "$skip" "${pf:-}"; exit
fi
if [ "${2:-}" = run ]; then
  [ $# -ge 3 ] || usage
  # The run's libs, as commands/full-test.sh sources them: tests() (lib/testrun.sh), deps() (lib/push.sh), tadrop()
  # (lib/testaction.sh), patterntest() (lib/issues.sh).
  . "$HERE/lib/slots.sh" && . "$HERE/lib/issues.sh" && . "$HERE/lib/pick.sh" && . "$HERE/lib/session.sh" || exit 1
  . "$HERE/lib/testrun.sh" && . "$HERE/lib/push.sh" && . "$HERE/lib/followups.sh" && . "$HERE/lib/flaky.sh" || exit 1
  . "$HERE/lib/testfiles.sh" && . "$HERE/lib/fulltest.sh" && . "$HERE/lib/testaction.sh" || exit 1
  . "$HERE/lib/run.sh" && . "$HERE/lib/machine.sh" && . "$HERE/lib/install.sh" || exit 1
  # The pack's names and tunables (names(), lib/prompts.sh), as commands/full-test.sh loads them: tests() reads
  # TEST_TIMEOUT, LIVE and the rest.
  names || exit 1
  suiterun "${@:3}"; exit
fi
[ "${2:-}" = record ] && [ $# -ge 3 ] && [ -n "$3" ] || usage
file=$3 sha='' note='' hassha='' hasnote=''
shift 3
while [ $# -gt 0 ]; do
  case $1 in
    --sha) [ -z "$hassha" ] && [ $# -ge 2 ] && [ -n "$2" ] || usage; hassha=1; sha=$2; shift 2 ;;
    --note) [ -z "$hasnote" ] && [ $# -ge 2 ] && [[ $2 == *[![:space:]]* && $2 != *$'\n'* ]] || usage; hasnote=1; note=$2; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$hassha" ] || sha=refs/heads/$BRANCH
[[ $file == /* ]] || file=$CALLED/$file
suitehand "$file" "$sha" "$note"
