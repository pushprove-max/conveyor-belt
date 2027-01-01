# SPDX-License-Identifier: Apache-2.0
# Trim Tests (`conveyor.sh tests trim`, commands/tests-trim.sh; the Board's view parts/tests-trim.js): finds the test
# cases that nobody needs, over many files. A scan is a test action of the kind trim for each file (lib/testaction.sh):
# one session of the Tests model, whose record keeps blob (the git blob id of its file at main's commit), whole and
# cases (a verdict for each case). The rules with no shell are in pylib/trimtests.py. The owner's choices become cards
# through testissue(), and the check of such a card is trimproof(). Sourced by lib/testaction.sh.
# $TRIMDRAFT: the draft saved for later, {time, groups}. $TRIMCARDS: a line for each card made, {time, id, event: card |
# back, issue or card (the id of a card with no GitHub issue), name, files} (back: of, file and case in place of files).
# $TRIMPRESS: the newest scan asked for, {time, files: [<test file>]}: the files that the review shows.
TRIMDRAFT=$ST/teststrim.json TRIMPRESS=$ST/teststrim-press.json TRIMCARDS=$ST/trimcards.jsonl
# The cards' titles start with TRIMFIX or TRIMBACK (lib/speedproof.sh), which pylib/trimtests.py writes.
trimpy() { PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.trimtests "$@"; } # <command> <argument>...

# 0 when <file> has a done scan of the content <blob>, so no second call is needed (taenqueue(), under the queue's lock).
trimkept() { # <file> <blob>
  tarecords | jq -e --arg f "$1" --arg b "$2" 'any(.[]; .action == "trim" and .state == "done" and .file == $f and .blob == $b)' > /dev/null
}
# `tests trim scan <test file>...`: one queued action for each file with no valid result, in the order given.
trimscan() { # <test file>...
  local f sha cli model effort trimblob trimbatch n=0 kept=0 bad=0
  [ $# -gt 0 ] || { echo "usage: conveyor.sh tests trim scan <test file>..." >&2; return 2; }
  for f in "$@"; do
    [[ -n $f && $f != -* && $f != /* && /$f/ != */../* && /$f/ != */./* && $f != *//* && $f != *[$'\n\t\r']* ]] \
      || { echo "conveyor: tests trim scan: $f is not a path of the repository; nothing started" >&2; return 2; }
  done
  taseat || return
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}") || { echo "conveyor: tests trim scan: $BRANCH has no commit; nothing started" >&2; return 1; }
  taput "$TRIMPRESS" "$(jq -cn --arg t "$(clock)" '{time: $t, files: $ARGS.positional}' --args "$@")" \
    || { echo "conveyor: tests trim scan: the files of this scan could not be written; nothing started" >&2; return 1; }
  # shellcheck disable=SC2034 # trimblob, trimbatch: read by taenqueue()
  trimbatch=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  for f in "$@"; do
    # A path main does not have is queued too: its action fails with the reason before any model call (trimasks()).
    trimblob=$(git -C "$MAIN" rev-parse -q --verify "$sha:$f") || trimblob=''
    if taenqueue trim "$f" "$sha" > /dev/null; then
      if [ "$TAENQ_NEW" = 0 ]; then kept=$((kept + 1)); else n=$((n + 1)); fi
    else
      [ "$TAENQ_NEW" = 1 ] || return 1
      bad=$((bad + 1))
    fi
  done
  echo "Trim Tests: $n scan(s) started or queued, $kept file(s) with a valid or running scan, $bad that could not start"
}
# The prompt of action <id> in the caller's p (tastart(), before the run record), with the names its answer is checked
# by in <id>.names. Fails the action when its file cannot be read.
trimasks() { # <id> <worktree> <test file>
  local m near out
  [ -n "$(testrunnable -- "$3")" ] || { tafail "$1" "$3 is not a test file"; return 1; }
  m=$(areamap) || { tafail "$1" "the pack's area map could not be read"; return 1; }
  near=$(set -o pipefail; testtracked -z "$2" | jq -Rsc --arg f "$3" --argjson m "$m" "$AREAJQ"'
      def folder: split("/")[:-1]; ($f | areaof($m)) as $a
      | split("\u0000") | map(select(. != "" and . != $f and (if $a == null then folder == ($f | folder) else areaof($m) == $a end)))') \
    || { tafail "$1" "the test files of the group could not be listed"; return 1; }
  out=$(trimpy names "$2" "$3" "$TESTACTS/$1.names" <<<"$near" 2>&1) || { tafail "$1" "${out##*$'\n'}"; return 1; }
  p="$(<"$HERE/lib/trim-prompt.md")"$'\n\n'"$out"
}
# `tests trim stop`: ends each scan; the queued ones first, so that none of them starts.
trimstop() {
  local id n=0 rc=0
  while IFS= read -r id; do
    if tastop "$id" > /dev/null; then n=$((n + 1)); else rc=1; fi
  done < <(tarecords | jq -r '[.[] | select(.action == "trim" and (.state == "queued" or .state == "running"))] | sort_by(.state) | .[].id')
  echo "Trim Tests: stopped $n scan(s)"
  return "$rc"
}
trimsave() { # <draft json>
  local d
  d=$(trimpy draft <<<"$1" 2>&1) || { echo "conveyor: tests trim save: $d; nothing saved" >&2; return 2; }
  taput "$TRIMDRAFT" "$(jq -c --arg t "$(clock)" '{time: $t} + .' <<<"$d")" || { echo "conveyor: tests trim save: the draft could not be written" >&2; return 1; }
  echo "Trim Tests: the choices are saved"
}
# 0 when the card of a line of $TRIMCARDS ended without landing, so its scan result may go in another card. Fails for a
# card that is open, landed, or whose state cannot be read.
trimgone() { # <line>
  local n c
  n=$(jq -r '.issue // empty' <<<"$1")
  if [ -n "$n" ]; then
    [ "$(gh_run --timeout 20 issue view "$n" --json closed 2>/dev/null | jq -r .closed 2>/dev/null)" = true ]
  else
    c=$(jq -r --arg id "$(jq -r .card <<<"$1")" 'first(.cards[]? | select(.id == $id)) | .card // empty' "$TACARDS" 2>/dev/null)
    [ -n "$c" ] && [ "$(cardall "$c" | jq -rs "$CARDEND"'cardend.step // empty')" = closed ]
  fi
}
# Files one card through testissue() (the title, body and file given) and keeps its line in $TRIMCARDS: <line json> with
# the card's issue or id. FILEAT: the commit that has the file, for one that main lacks.
trimfile() { # <test file> <title> <body> <line json>
  local out said
  out=$(mktemp) || return 1
  TESTFILED=''
  testissue "$1" "$2" "$3" > "$out"; said=$(<"$out"); rm -f "$out"
  [ -n "$TESTFILED" ] || return 1
  jq -c --arg t "$(clock)" --arg id "$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')" --arg n "$TESTFILED" \
    '{time: $t, id: $id} + . + (if $n | test("^[0-9]+$") then {issue: ($n | tonumber)} else {card: $n} end)' <<<"$4" >> "$TRIMCARDS" \
    || { echo "conveyor: the card is made ($said), but Trim Tests could not keep its record: do not make it again" >&2; return 1; }
  printf '%s\n' "$said"
}
# `tests trim cards <draft json>`: one card for each group of the draft, from the scan results and the owner's choices.
trimcards() { # <draft json>
  local d recs blobs made='' old c n=0 of at f lock
  d=$(trimpy draft <<<"$1" 2>&1) || { echo "conveyor: tests trim cards: $d; no card made" >&2; return 2; }
  # One maker at a time, so two presses never put one scan in two cards.
  { exec {lock}>>"$TRIMCARDS.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: tests trim cards: the record of the cards could not be locked; no card made" >&2; return 1; }
  recs=$(mktemp) || { exec {lock}>&-; return 1; }
  tarecords '' 'map(select(.action == "trim"))' > "$recs"
  blobs=$(while IFS= read -r f; do printf '%s\t%s\n' "$f" "$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH:$f")"; done < <(jq -r '.groups[].files[].file' <<<"$d") \
    | jq -Rcn '[inputs | split("\t") | {key: .[0], value: .[1]}] | from_entries')
  made=$(trimpy cards "$recs" "$blobs" <<<"$d" 2>&1) || { rm -f "$recs"; exec {lock}>&-; echo "conveyor: tests trim cards: $made; no card made" >&2; return 2; }
  rm -f "$recs"
  while IFS= read -r old; do
    trimgone "$old" && continue
    exec {lock}>&-
    echo "conveyor: tests trim cards: a scan result is in a card already, which has not ended or could not be read: $(jq -r '.name + (if .issue then " (#\(.issue))" else " (\(.card))" end)' <<<"$old"); no card made" >&2; return 2
  done < <([ ! -s "$TRIMCARDS" ] || jq -c --argjson d "$d" '([$d.groups[].files[].id]) as $ids | select(.event == "card" and any(.files[]; .id | IN($ids[])))' "$TRIMCARDS")
  of=$(wc -l <<<"$made"); at=$(clock) # one time for the cards of one press: the Board lists them together, in this order
  while IFS= read -r c; do
    trimfile "$(jq -r '.files[0].file' <<<"$c")" "$(jq -r .title <<<"$c")" "$(jq -r .body <<<"$c")" "$(jq -c --arg t "$at" '{time: $t, event: "card", name, files}' <<<"$c")" \
      || { exec {lock}>&-; echo "conveyor: tests trim cards: made $n of $of cards, then stopped at $(jq -r .name <<<"$c")" >&2; return 1; }
    n=$((n + 1))
  done <<<"$made"
  exec {lock}>&-
  rm -f "$TRIMDRAFT" # its choices are in the cards now
  echo "Trim Tests: made $n card(s)"
}
# `tests trim back <card line's id> <test file> <case>`: a card that puts one case back that a landed trim card removed.
trimback() { # <id> <test file> <case>
  local l sha b whole who rs rc lock FILEAT=''
  { exec {lock}>>"$TRIMCARDS.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: tests trim back: the record of the cards could not be locked; no card made" >&2; return 1; }
  l=$(jq -c --arg id "$1" --arg f "$2" --arg c "$3" 'select(.event == "card" and .id == $id and any(.files[]; .file == $f and any(.removed[]; .case == $c)))' "$TRIMCARDS" 2>/dev/null)
  [ -n "$l" ] || { exec {lock}>&-; echo "conveyor: tests trim back: no trim card $1 removes $3 of $2; no card made" >&2; return 2; }
  while IFS= read -r b; do
    trimgone "$b" && continue
    exec {lock}>&-; echo "conveyor: tests trim back: a card that puts $3 back is there already; no card made" >&2; return 2
  done < <(jq -c --arg id "$1" --arg f "$2" --arg c "$3" 'select(.event == "back" and .of == $id and .file == $f and .case == $c)' "$TRIMCARDS")
  if [ "$(jq 'has("issue")' <<<"$l")" = true ]; then who="#$(jq -r .issue <<<"$l")"; rs=$(stdb ask issue cards "$(jq -r .issue <<<"$l")"; endedrecs)
  else
    who=$(jq -r --arg id "$(jq -r .card <<<"$l")" 'first(.cards[]? | select(.id == $id)) | .card // empty' "$TACARDS" 2>/dev/null)
    rs=$(cardall "$who"); who="Card $who"
  fi
  sha=$(jq -rRn --argjson l "$l" '[inputs | fromjson? | objects | select(.step == "landed" and ($l.issue == null or .issue == $l.issue)) | .sha | strings] | last // empty' <<<"$rs")
  [ -n "$sha" ] || { exec {lock}>&-; echo "conveyor: tests trim back: the card that removes $3 has not landed; no card made" >&2; return 2; }
  whole=$(jq -r --arg f "$2" 'first(.files[] | select(.file == $f)) | .whole' <<<"$l")
  b=$(trimpy back "$2" "$3" "$whole" "$who" "$sha") || { exec {lock}>&-; return 1; }
  # shellcheck disable=SC2034 # read by testissue(): the commit that still had the file
  FILEAT=$sha^
  trimfile "$2" "$(jq -r .title <<<"$b")" "$(jq -r .body <<<"$b")" "$(jq -cn --arg of "$1" --arg f "$2" --arg c "$3" '{event: "back", of: $of, file: $f, case: $c}')"; rc=$?
  exec {lock}>&-
  return "$rc"
}
# The check of a trim or Put back card (fixproof(), lib/speedproof.sh): the cases of its changed test files match the
# issue's list, and no other file changed but for a list's line of a case or file that went or came back. Writes the
# result, or the reason first, in <worktree>.unfixed, and fails when they do not.
trimproof() { # <card> <worktree> <issue json>
  local fs=() ts=() os=()
  rm -f "$2.unfixed"
  # No change at all (an ALREADY-DONE) is not checked: it goes its own way (nochange()).
  cardchange "$2" HEAD || return 0
  mapfile -d '' -t fs < <(git -C "$2" diff --cached --name-only -z --no-renames HEAD); wait $! \
    && { mapfile -d '' -t ts < <(testrunnable -z -- "${fs[@]}"); wait $!; } \
    && { mapfile -d '' -t os < <(printf '%s\0' "${fs[@]}" | testpaths -v -z); wait $!; } \
    || { echo 'the changed files of the card could not be listed' > "$2.unfixed"; return 1; }
  jq -r '.body // ""' <<<"$3" | trimpy check "$2" "${#ts[@]}" "${ts[@]}" "${os[@]}" > "$2.unfixed" 2>&1
}
