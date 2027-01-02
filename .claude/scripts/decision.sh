#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# decision.sh add <id> <question> <proposedDefault> <source> [--options '<JSON array>'] [--reask <what is new>] [--unit <unit>] [--prev <row or null>] [--at <askedAt>]
#           | answer <id> <answer> [--asked-at <askedAt> | --correct] [--question <question>] [--picker] [--by <who>]
#           | reopen <id> [--at <askedAt>] | list [--all] | said <id> | rulings <term>...
#           | digest [<YYYY-MM-DD>] [--no-picks | --picks <ledger>...]
# digest: the owner's day's page; dashboard.sh writes it beside data.js.
# answer records the answer in the ledger. --picker also writes the ruling log. No answer is delivered to any pane
# or session. The Foreman session and the dashboard read answers from the ledger.
# --by <who>: who gave the answer (the Board's /answer gives `owner`), kept as a line {"by": <who>, "row": <the row it
# wrote>} in the mark file beside the ledger (<ledger without .jsonl>.answeredby.jsonl), not in the row: an engine of
# an older version, which refuses a row with a key it does not know, still reads the ledger. A mark names only the row
# it was written with, so an answer without --by (a correction too) and a reopen, which write new rows, name no one,
# and a row never credits someone with an answer they did not give. needsmain() (conveyor/lib/needsask.sh) dates a
# release as the owner's only for a row marked `owner`.
# add with no --unit records the live unit its id names (Decision 44).
# rulings <term>...: the owner's earlier picker answers from the ruling log, for a plan author to read before it writes
# a question. Void rows are left out; a term is plain text matched in any case on the question or the answer;
# newest first, one line each, `<id> <et>: <question> -> <answer>`. Exit 0 with nothing printed when no row matches.
# The decisions ledger, .claude/metrics/decisions.jsonl in the primary checkout:
# append-only, one complete snapshot per line, the latest line per id wins.
# The dashboard's Needs you card shows the unanswered ones with their default;
# the page never adds, reopens or applies one, and answers only through
# dashboard_server.py's /answer, which runs `answer --asked-at`. Every read-validate-append holds
# the ledger's lock, so a duplicate id or a double answer cannot race in.
# --options: the 2 to 4 answers the card offers as buttons. Without them it shows
# the default alone. Each option and the default must pass the server's /answer
# check. Options exclude \p{C} and \p{Z} except ASCII space.
# ask-records-decision.sh holds the same pattern.
#
# A question the owner still has open, or answered in the last 24 hours, is not added
# again: add exits 3 naming the earlier decision and its answer, prints that
# decision's snapshot, and appends nothing. --reask with the new facts, logged in
# the source, adds it anyway; a --reask of an existing id appends a fresh open
# snapshot. Exit 1 is every other failure. In Claude, ask-records-decision.sh refuses no
# picker on 3: it asks an open decision it repeats afresh with --reask, else adds
# the picker's row with --reask.
# --unit: the unit the decision holds, stored as the row's `unit`; the units mod reads it, never the id. Every
# row add appends carries it when given; answer and reopen copy the whole row.
# --at <askedAt>: the time of the asking, in place of now, for a caller that shows its question with a time of its own
# (foremanat(), conveyor/lib/foremanfirst.sh). With no --at, a row never gets a time ahead of the clock: ruling-log.sh
# compares a picker's with the time of the owner's message.
# CONVEYOR_LEDGER: the ledger file itself, in place of the checkout's; the Board names each project's ledger by it,
# as the host file's records[].ledger gives it.
# Test seams: CONVEYOR_MAIN; XDG_CONFIG_HOME (where the host file is); CONVEYOR_RULING_LOG.
set -uo pipefail
DIGEST_USAGE='digest [<YYYY-MM-DD>] [--no-picks | --picks <ledger>...]'
USAGE="usage: decision.sh add <id> <question> <proposedDefault> <source> [--options '<JSON array>'] [--reask <what is new>] [--unit <unit>] [--prev <row or null>] [--at <askedAt>] | answer <id> <answer> [--asked-at <askedAt> | --correct] [--question <question>] [--picker] [--by <who>] | reopen <id> [--at <askedAt>] | list [--all] | said <id> | rulings <term>... | $DIGEST_USAGE
answer records the answer in the ledger without sending it to a pane or session. --question checks the question text.
--picker requires --asked-at and --question. It reads the picker event from stdin and also writes the ruling log."
case ${1:-} in
  --help|-h) printf '%s\nexample: decision.sh add push-sample-project-abc123 "Push 3 commits?" "yes" "main, 2026-10-19"\n' "$USAGE"; exit 0 ;;
esac
# The Mac's Homebrew flock and GNU tools lead PATH, ahead of a login shell's /usr/bin, so a direct run finds them as the
# Board's does. Twin of dashboard.sh's Mac PATH repair.
if [ "$(uname -s)" = Darwin ]; then
  for d in /opt/homebrew/bin /opt/homebrew/opt/*/libexec/gnubin; do [ ! -d "$d" ] || PATH=$d:$PATH; done
  export PATH
fi
# This machine's primary checkout, by dashboard.sh's rule: CONVEYOR_MAIN (the project's main checkout, also named by
# the decision-log hooks when the plugin runs from its own install), else this script's git common dir (twin of
# paths.sh's PP_MAIN); never the host file's `main`, which is the Conveyor host's checkout. It moves with the Board,
# which sources no support script of the project's, so it sources no paths.sh.
if [ -n "${CONVEYOR_MAIN:-}" ]; then PP_MAIN=$CONVEYOR_MAIN
else
  PP_MAIN=$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || PP_MAIN=''
  case $PP_MAIN in
    */.git) PP_MAIN=${PP_MAIN%/.git} ;;
    *) echo "decision: cannot resolve the primary checkout from $(dirname "$0") (git common dir: ${PP_MAIN:-none}); set CONVEYOR_MAIN" >&2; exit 1 ;;
  esac
fi
L=${CONVEYOR_LEDGER:-$PP_MAIN/.claude/metrics/decisions.jsonl}
RULINGS=${CONVEYOR_RULING_LOG:-}
die() { echo "decision: $*" >&2; exit 1; }
ruling_paths() {
  local HERE MAIN=$PP_MAIN cfg projects='' repo remote=false log
  local -A seen=()
  logs=()
  unread=()
  if [ -n "$RULINGS" ]; then logs+=("$RULINGS"); return; fi
  HERE=$(dirname "$0")/../../conveyor || die "cannot locate the engine from $0"
  . "$HERE/lib/standing.sh" || die "cannot load standing.sh"
  # Only --picks spans projects. Resolve each ledger's local checkout and count a shared Foreman once.
  if [ "$#" -gt 0 ]; then
    . "$HERE/lib/hostlocal.sh" || die "cannot load hostlocal.sh"
    cfg=$(_hostlocal_file) || die "cannot locate the host file"
    if [ -e "$cfg" ]; then
      projects=$(jq -r '.records[]? | select(.ledger as $l | $ARGS.positional | index($l)) |
        [.repo, .main] | @tsv' --args "$@" < "$cfg") || die "cannot read projects from $cfg"
    fi
  fi
  if [ -z "$projects" ]; then
    RULINGS=$(rulingslog) || die "cannot locate the ruling log for $PP_MAIN (rulings_log failed)"
    logs+=("$RULINGS")
    return
  fi
  local CONVEYOR_FOREMAN_DIR=''
  if host_is_remote "$cfg"; then remote=true
  elif [ "$?" != 1 ]; then die "cannot read the host in $cfg"; fi
  while IFS=$'\t' read -r repo MAIN; do
    if $remote; then
      MAIN=$(host_foreman_main "$repo" "$MAIN") || { unread+=("$repo (local checkout not found)"); continue; }
    fi
    [ -n "$MAIN" ] && log=$(rulingslog) || { unread+=("$repo (ruling log not found)"); continue; }
    [ -z "${seen[$log]:-}" ] || continue
    seen[$log]=1
    logs+=("$log")
  done <<<"$projects"
}
usage() { die "$USAGE"; }

# lock <-s|-x> -- held on the ledger itself until the script exits.
lock() { [ -r "$L" ] && exec 9<"$L" || die "no ledger at $L"; flock "$1" 9 || die "could not lock $L"; }

# The ledger's one fence: every reader that gates on a row reads through fold.
# A row is one line holding a complete snapshot; a blank line is no row.
BAD_LINES='split("\n") | to_entries | map(select(.value | test("\\S")) | select((.value | try fromjson catch null)
  | type == "object"
    and (keys - ["history","options","unit"] == ["answer","answeredAt","askedAt","id","proposedDefault","question","source"])
    and ((.history // []) | type == "array")
    and ((has("options") | not) or (.options | type == "array" and all(.[]; type == "string")))
    and ((has("unit") | not) or (.unit | type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")))
    and (.id | type == "string" and length > 0)
    and all(.askedAt, .proposedDefault, .question, .source; type == "string")
    and (.answer | type) == (.answeredAt | type) and (.answer | type | . == "string" or . == "null")
  | not) | .key + 1 | tostring) | join(", ")'

# The latest snapshot per id, in asking order. One malformed line fails the
# whole read, naming the line: a corrupt ledger is never an empty one. The line goes before the ledger's path: a
# reader that cuts a long error (askfiling()'s block reason, conveyor/lib/decision.sh) keeps it under a long path.
fold() {
  local bad
  bad=$(jq -Rrs "$BAD_LINES" "$L" 2>/dev/null) || die "malformed ledger $L"
  [ -z "$bad" ] || die "malformed ledger (line $bad) $L"
  jq -cs '[to_entries[] | .value + {_i: .key}] | group_by(.id) | map(last + {_i: first._i}) | sort_by(._i) | map(del(._i))' "$L" 2>/dev/null \
    || die "malformed ledger $L"
}

append() { printf '%s\n' "$1" >> "$L" || die "could not append to $L"; printf '%s\n' "$1"; }
# answered <by> <row>: append the answered row, after the mark that names who gave it (none for an empty <by>). The mark
# goes first: a reader between the two writes finds a mark for no row, never the owner's row with no mark.
answered() {
  [ -z "$1" ] || printf '%s\n' "$(jq -c --arg by "$1" '{by: $by, row: .}' <<<"$2")" >> "${L%.jsonl}.answeredby.jsonl" \
    || die "could not append to ${L%.jsonl}.answeredby.jsonl"
  append "$2"
}
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
STAMP='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' # the form of now()
# asktime <--at's time, or nothing> <the row the new asking replaces, or nothing>: the askedAt of an asking: now, or the
# caller's time, refused when it is not later than the row's: an answer to the earlier asking could then close this one.
asktime() {
  [ -n "$1" ] || { now; return; }
  jq -ern --arg at "$1" --argjson r "${2:-null}" '$at | select(. > ($r.askedAt // ""))' \
    || die "--at $1 is not later than the time the decision was last asked"
}
# PICKED: the end of an answer given in a session's picker, " (<ruling id>)", " (typed, <ruling id>)" or
# " (may be typed, <ruling id>)" (.claude/hooks/ruling-log.sh). Twin of FOREMANPICK (conveyor/lib/foremanfirst.sh).
PICKED=' \((typed, |may be typed, )?[A-Za-z0-9]+-[0-9]{8}-[0-9]{6}-[0-9]+-[0-9a-f]{6}\)$'
# said <row>: what became of a decision, for a refusal: the answer, who gave it (its mark, else a picker's ruling id) and when.
said() {
  local mk=${L%.jsonl}.answeredby.jsonl; [ -e "$mk" ] || mk=/dev/null
  jq -r --arg picked "$PICKED" --slurpfile m "$mk" '. as $r | (last($m[] | select(.row == $r) | .by) // "") as $by
    | if . == null then "it is not asked" elif .answeredAt == null then "it is open, asked at \(.askedAt)"
      else "\"\(.answer)\", by \(if $by == "owner" then "the owner on the Board" elif $by == "engine" then "the engine"
        elif $by != "" then $by elif .answer | test($picked) then "the owner in a session" else "auto mode or a session" end) at \(.answeredAt)" end' <<<"$1"
}

# Same question: equal once case, punctuation and spacing are dropped, or a
# reworded one whose content words (stop words out, plural/-ing/-ed endings
# off) are at least half, and at least three, already in the earlier question,
# naming no other environment and no other number or ordinal ("round 13",
# "fourteenth round": each round is its own decision). "thirteenth",
# "13th" and "13" are one number; cardinal words ("one more round") are not
# numbers. Measured on the 2026-10-03/04 repeats: 0.57,
# 0.57 and 0.78 matched; the changed reader order scored 0.36 and stays a new
# decision (decision-ledger.test.sh). A ceiling: a paraphrase sharing under
# half its words gets through; a new decision reusing most of an open one's
# words is refused and goes through --reask.
SAME_Q='
def stop: ["a","an","the","to","of","in","on","at","for","by","with","and","or","but","so","if","it","its",
  "is","are","be","been","was","were","do","does","did","should","shall","would","could","can","will","may",
  "must","we","i","you","they","them","their","this","that","these","those","there","here","what","which",
  "who","how","when","where","why","now","then","than","as","from","into","up","out","any","all","some","new",
  "happen","going","forward","instead","get","keep","yes","no","not","just","also","only","our","my","your",
  "about","s","t","plus"];
def stem: if length > 5 and endswith("ing") then .[:-3] elif length > 4 and endswith("ed") then .[:-2]
  elif length > 3 and endswith("s") and (endswith("ss") | not) then .[:-1] else . end;
def flat: ascii_downcase | [scan("[a-z0-9]+")] | join(" ");
def toks: ascii_downcase | gsub("can[’'"'"']?t\\b"; "cannot") | gsub("[’'"'"']"; "") | [scan("[a-z0-9]+")];
def words: toks | map(select(. as $w | stop | index($w) | not) | stem) | unique;
def envs: ascii_downcase | [scan("[a-z0-9]+")] | map(select(IN("dev", "prod", "production", "staging")) | if . == "production" then "prod" else . end) | unique;
def nums: ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
  "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth",
  "nineteenth", "twentieth"] as $ord
  | toks | map(if test("^[0-9]+(st|nd|rd|th)?$") then sub("(st|nd|rd|th)$"; "") | tonumber
    else . as $w | $ord | index($w) // empty | . + 1 end) | unique;
def recent: .answeredAt == null or .answeredAt >= (now - 86400 | strftime("%Y-%m-%dT%H:%M:%SZ"));
def same_q($new): . as $old | ($new | flat) == ($old | flat) or (
  ($new | words) as $n | ($old | words) as $o | ([$n[] | select(. as $w | $o | index($w))] | length) as $k
  | $k >= 3 and $k * 2 >= ($n | length)
    and (($new | envs) as $a | ($old | envs) as $b | $a == $b or $a == [] or $b == [])
    and (($new | nums) as $a | ($old | nums) as $b | $a == $b or $a == [] or $b == []));'

# dup <cur> <id> <question> -- the newest earlier decision this question
# repeats, or nothing: still open, or answered in the last 24 hours. Only when
# none does is the same id asking something else a write failure (exit 1).
# A push ask id (push-<repo>-<sha12>; a picker header "Push ..." is not one) repeats only its own id (each push names its commits, so a new tip is a new decision); a near-text
# repeat is let through only when both rows hold a unit and the units differ (a picker ask holds none, so it is still
# refused); an exact repeat counts across units.
dup() {
  local d
  if [[ $2 =~ ^push-.+-[0-9a-f]{12}$ ]]; then
    d=$(jq -c --arg id "$2" "$SAME_Q"'[.[] | select(recent and .id == $id)] | last // empty' <<<"$1")
  else
    d=$(jq -c --arg q "$3" --arg u "${unit:-}" "$SAME_Q"'[.[] | select(recent and ((.question | flat) == ($q | flat)
      or (((.unit // "") == "" or $u == "" or (.unit // "") == $u) and (.question | same_q($q)))))] | last // empty' <<<"$1")
  fi
  [ -n "$d" ] && { printf '%s\n' "$d"; return; }
  ! jq -e --arg id "$2" 'any(.[]; .id == $id)' <<<"$1" >/dev/null || die "decision $2 already exists"
}

# refuse <snapshot> [note] -- exit 3: the question is already the owner's, with their answer.
refuse() {
  jq -r --arg note "${2:-}" '"decision: this repeats \(.id), asked \(.askedAt): "
    + (if .answeredAt == null then "still open, no answer yet" else "answered \"\(.answer)\" at \(.answeredAt)" end)
    + ". Use that decision; re-ask only with new facts (decision.sh add ... --reask \"<what is new>\")."
    + (if $note == "" then "" else " " + $note end)' <<<"$1" >&2
  printf '%s\n' "$1"
  exit 3
}

# gate <cur> <id> <question> -- refuse a repeat (exit 3), or the id asking something else (exit 1).
gate() {
  local d
  d=$(dup "$1" "$2" "$3") || exit 1
  [ -n "$d" ] || return 0
  refuse "$d"
}

bad() { echo "decision: $*" >&2; exit 2; }

case "${1:-}" in
  add)
    # --prev: the row of this id the caller read (null: none). A row that changed since, an answer above all, is not
    # asked over.
    reask="" opts="" unit="" was="" at=""
    [ $# -ge 5 ] || usage
    id=$2 q=$3 dflt=$4 src=$5; shift 5
    while [ $# -gt 0 ]; do
      case $1 in
        --options) [ $# -ge 2 ] && [ -n "$2" ] || usage; opts=$2; shift 2 ;;
        --reask) [ $# -ge 2 ] || usage; reask=$2; shift 2
          [ -n "${reask//[[:space:]]/}" ] || die "--reask needs the new facts" ;;
        --prev) [ $# -ge 2 ] && jq -e 'type == "object" or . == null' <<<"$2" >/dev/null 2>&1 || usage; was=$2; shift 2 ;;
        --at) [ $# -ge 2 ] && [[ $2 =~ $STAMP ]] || usage; at=$2; shift 2 ;;
        # The ledger reader's pattern (BAD_LINES): a unit that fails it would make every read fail.
        --unit) [ $# -ge 2 ] && [[ $2 =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || usage; unit=$2; shift 2 ;;
        *) usage ;;
      esac
    done
    opts=$(jq -cn --arg d "$dflt" --arg opts "$opts" '
      def refuse($why): "decision: \($why)\n" | halt_error(1);
      def answer($field):
        if type != "string" or length == 0 then refuse("\($field) needs at least 1 character of text")
        elif length > 500 then refuse("\($field) cannot exceed 500 characters")
        elif test("[\r\n\u0085\u2028\u2029]") then refuse("\($field) must fit on one line")
        elif (test("\\A(?:[^\\p{C}\\p{Z}]| )+\\z") | not) then refuse("\($field) needs printable characters only")
        else . end;
      ($d | answer("default answer")) |
      if $opts == "" then null
      else (try ($opts | fromjson) catch null) |
        if type == "array" and length >= 2 and length <= 4 then map(answer("each option"))
        else refuse("--options takes a JSON array of 2 to 4 answers") end
      end') || exit 1
    [ -n "$id" ] || die "an id is required"
    # Decision 44: an id that names a live unit (a worktree on <owner>/<unit>) records it, the longest match
    # winning: [plan-|review-stop-]<unit> then end or -<letter>.
    if [ -z "$unit" ]; then
      stem=${id#plan-}; [ "$stem" != "$id" ] || stem=${id#review-stop-}
      while read -r b; do
        u=${b#refs/heads/*/}
        [ "$u" != "$b" ] && [[ $u =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || continue
        case $stem in "$u"|"$u"-[a-z]*) [ "${#u}" -le "${#unit}" ] || unit=$u ;; esac
      done < <(git -C "$PP_MAIN" worktree list --porcelain 2>/dev/null | sed -n 's/^branch //p')
      [ -z "$unit" ] || echo "decision.sh: recorded --unit $unit from the id" >&2
    fi
    # The first ask on a fresh checkout starts the ledger; answer and list still refuse a missing one.
    [ -e "$L" ] || { mkdir -p "${L%/*}" && : >> "$L"; } || die "could not create $L"
    lock -x
    cur=$(fold) || exit 1
    [ -z "$was" ] || jq -e --arg id "$id" --argjson was "$was" '(first(.[] | select(.id == $id)) // null) == $was' <<<"$cur" >/dev/null \
      || die "decision $id changed since it was read: $(said "$(jq -c --arg id "$id" 'first(.[] | select(.id == $id)) // null' <<<"$cur")")"
    [ -n "$reask" ] || gate "$cur" "$id" "$q"
    at=$(asktime "$at" "$(jq -c --arg id "$id" '.[] | select(.id == $id)' <<<"$cur")") || exit 1
    append "$(jq -cn --arg id "$id" --arg q "$q" --arg d "$dflt" --arg s "$src${reask:+; re-ask: $reask}" --arg at "$at" --argjson o "$opts" --arg u "$unit" \
      '{id: $id, askedAt: $at, question: $q, proposedDefault: $d, source: $s, answeredAt: null, answer: null}
       + (if $o == null then {} else {options: $o} end) + (if $u == "" then {} else {unit: $u} end)')" ;;
  answer)
    # --asked-at: answer only the snapshot the caller read. A hook that read
    # its open rows before a reopen must not close the reopened ask.
    # ponytail: whole-second stamps; a reopen in the ask's own second passes, but for one with --at.
    asked="" correct=0 by="" question="" picker=0
    [ $# -ge 3 ] || usage
    i=4
    while [ $i -le $# ]; do
      case ${!i} in
        --asked-at) j=$((i + 1)); [ $j -le $# ] && [ $correct = 0 ] || usage; asked=${!j}; i=$((i + 2)) ;;
        --question) j=$((i + 1)); [ $j -le $# ] || usage; question=${!j}; i=$((i + 2)) ;;
        --picker) picker=1; i=$((i + 1)) ;;
        --correct) [ -z "$asked" ] || usage; correct=1; i=$((i + 1)) ;;
        --by) j=$((i + 1)); [ $j -le $# ] && [[ ${!j} =~ ^[a-z][a-z0-9-]{0,31}$ ]] || usage; by=${!j}; i=$((i + 2)) ;;
        *) usage ;;
      esac
    done
    [ -n "$3" ] || die "an answer is required"
    [ "$picker" = 0 ] || { [ -n "$asked" ] && [ -n "$question" ]; } || usage
    lock -x
    cur=$(fold) || exit 1
    prev=$(jq -c --arg id "$2" '.[] | select(.id == $id)' <<<"$cur")
    [ -n "$prev" ] || die "unknown decision $2"
    # --correct: a mis-recorded answer is replaced; the old one stays in history with who and when.
    if [ $correct = 1 ]; then
      jq -e '.answeredAt != null' <<<"$prev" >/dev/null || die "decision $2 is not answered yet; answer it without --correct"
      answered "$by" "$(jq -c --arg a "$3" --arg at "$(now)" --arg who "${USER:-unknown}" \
        '.history = ((.history // []) + [{who: $who, at: $at, answer: .answer}]) | .answer = $a' <<<"$prev")"
      exit $?
    fi
    jq -e '.answeredAt == null' <<<"$prev" >/dev/null || die "decision $2 is already answered: $(said "$prev") (to fix a wrong answer: answer $2 <answer> --correct)"
    [ -z "$asked" ] || jq -e --arg a "$asked" '.askedAt == $a' <<<"$prev" >/dev/null \
      || die "decision $2 was reopened after this answer read it"
    [ -z "$question" ] || jq -e --arg q "$question" '.question == $q' <<<"$prev" >/dev/null \
      || die "decision $2 changed its question"
    # Hold the Board lock through the ruling write. A losing terminal must leave no approval.
    if [ "$picker" = 1 ]; then
      ruling=$(bash "${BASH_SOURCE[0]%/*}/../hooks/ruling-log.sh" --terminal) || exit 1
      rid=$(jq -er --arg q "$question" --arg a "$3" 'select(.question == $q and .answer == $a) | .id' <<<"$ruling") \
        || die "could not log the picker answer"
      answered "" "$(jq -c --arg a "$3 ($rid)" --arg at "$(now)" '.answeredAt = $at | .answer = $a' <<<"$prev")" >/dev/null
      printf '%s\n' "$ruling"
      exit 0
    fi
    answered "$by" "$(jq -c --arg a "$3" --arg at "$(now)" '.answeredAt = $at | .answer = $a' <<<"$prev")" ;;
  reopen)
    # reopen <id> [--at <time>]: a notification closed a chat ask without the owner's answer.
    # The fresh askedAt keeps a prompt that arrived before the
    # reopen from closing it again; the wrong answer stays in the history.
    [ $# -eq 2 ] || { [ $# -eq 4 ] && [ "$3" = --at ] && [[ $4 =~ $STAMP ]]; } || usage
    lock -x
    cur=$(fold) || exit 1
    prev=$(jq -c --arg id "$2" '.[] | select(.id == $id)' <<<"$cur")
    [ -n "$prev" ] || die "unknown decision $2"
    ! jq -e '.answeredAt == null' <<<"$prev" >/dev/null || die "decision $2 is still open"
    at=$(asktime "${4:-}" "$prev") || exit 1
    append "$(jq -c --arg at "$at" '.askedAt = $at | .answeredAt = null | .answer = null' <<<"$prev")" ;;
  digest)
    # digest [<YYYY-MM-DD>]: the owner's day from the ledger and the ruling log, no model. The day is an ET day (default
    # today): open asks oldest first, then the day's answers and corrections, then picker answers no ledger row holds.
    # A picker answer names no project, so the Board writes one page a project with --no-picks (no picker section),
    # then the picker section alone with --picks <ledger>..., holding the answers none of those ledgers has a row for.
    shift; day=$(TZ=America/New_York date +%Y-%m-%d) mode=all
    case ${1:-} in --*|'') ;; *) day=$1; shift ;; esac
    case ${1:-} in
      '') ;;
      --no-picks) [ $# -eq 1 ] || bad "usage: decision.sh $DIGEST_USAGE"; mode=ledger ;;
      --picks) [ $# -ge 2 ] || bad "usage: decision.sh $DIGEST_USAGE"; shift; mode=picks ;;
      *) bad "usage: decision.sh $DIGEST_USAGE" ;;
    esac
    jq -ne --arg d "$day" '$d | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") and ((try (strptime("%Y-%m-%d") | mktime | strftime("%Y-%m-%d")) catch "") == $d)' \
      >/dev/null 2>&1 || bad "digest: '$day' is not a date (YYYY-MM-DD)"
    if [ "$mode" = picks ]; then rows=$(for L in "$@"; do lock -s; fold || exit 1; exec 9<&-; done | jq -cs 'add') || exit 1
    else lock -s; rows=$(fold) || exit 1; exec 9<&-; fi
    # The ledger and the picker rows reach jq by stdin and a file, never as arguments: at their real sizes (over 1 MB)
    # an argument list is past the host's limit and jq never starts. Each log gives an array or its unread path.
    # --no-picks omits the picker section, so skip reading $RULINGS and creating the temp file.
    pf=""
    pk_args=(--argjson pk '[]')
    if [ "$mode" != ledger ]; then
      if [ "$mode" = picks ]; then ruling_paths "$@"; else ruling_paths; fi
      pf=$(mktemp "${TMPDIR:-/tmp}/decision-digest.XXXXXX") || die "could not make a temp file"
      trap '[ -z "$pf" ] || rm -f "$pf"' EXIT
      for log in "${logs[@]}"; do
        jq -nRc '[inputs | fromjson? | objects | select(.source == "ask" and .void != true)]' 2>/dev/null < "$log" >> "$pf" ||
          unread+=("$log")
      done
      for log in "${unread[@]}"; do
        jq -cn --arg log "$log" '$log' >> "$pf" || die "cannot record unread ruling log $log"
      done
      pk_args=(--slurpfile pk "$pf")
    fi
    printf '%s' "$rows" | TZ=America/New_York jq -nr "${pk_args[@]}" --arg day "$day" --arg mode "$mode" "$SAME_Q"'
      def one: tostring | gsub("[\r\n]+"; " ");
      def q300: one | .[:300];
      def et: try (fromdateiso8601 | strflocaltime("%Y-%m-%d %H:%M")) catch "?";
      def sec($h; $l): $h + " (\($l | length))", (if $l == [] then "- none" else $l[] end);
      input as $rows | ([$pk[] | arrays] | add) as $picks |
      (if $mode == "picks" then empty else
      "# The owner'"'"'s decisions, \($day) (ET)",
      sec("## Open"; [$rows[] | select(.answeredAt == null)] | sort_by(.askedAt)
        | map("- \(.id), asked \(.askedAt | et) ET: \(.question | q300) (default: \(.proposedDefault | one))")),
      sec("## Answered \($day)"; [$rows[] | select(.answeredAt != null)
          | ([.answeredAt, ((.history // [])[] | .at)] | map(select(type == "string" and ((et)[:10]) == $day)) | last) as $t
          | select($t != null) | . + {_t: $t}] | sort_by(._t)
        | map("- \(._t | et | .[11:]) \(.id): \(.question | q300) -> \(.answer | one)"
          + (if (.history // []) == [] then "" else " (corrected; earlier: \(.history | map(.answer | one) | join("; ")))" end))) end),
      (if $mode == "ledger" then empty
       elif $picks == null then "## Other picker answers \($day) (not read)"
       else [$rows[] | .question | flat] as $rq
         | sec("## Other picker answers \($day)"; [$picks[] | select(((.utc // "") | et)[:10] == $day)
           | ((.question // "") | flat) as $f | select(any($rq[]; . == $f) | not)] | sort_by(.utc)
         | map("- \(.utc | et | .[11:]) \(.id): \(.question | q300) -> \(.answer | one)")) end),
      ($pk[] | strings | "- NOT READ: \(.)")'
    rc=$?; exit $rc ;;
  list)
    # list --all: every snapshot in the order written, so also a question that its decision no longer asks.
    [ $# -eq 1 ] || [ "$*" = 'list --all' ] || usage
    lock -s
    cur=$(fold) || exit 1
    if [ $# -eq 1 ]; then printf '%s\n' "$cur"; else jq -cs . "$L" || die "could not read $L"; fi ;;
  said)
    # said <id>: the answer to the decision, who gave it and when, in the words answer refuses a second one with.
    [ $# -eq 2 ] || usage
    lock -s
    cur=$(fold) || exit 1
    said "$(jq -c --arg id "$2" 'first(.[] | select(.id == $id)) // null' <<<"$cur")" ;;
  rulings)
    [ $# -ge 2 ] || usage
    shift
    for t in "$@"; do [ -n "$t" ] || usage; done
    ruling_paths
    [ -r "$RULINGS" ] || die "cannot read the ruling log $RULINGS"
    # The terms go in as JSON, not --args: jq would take a term starting with - as an option.
    terms=$(printf '%s\n' "$@" | jq -Rsc 'ascii_downcase | split("\n")[:-1]') || die "could not read the terms"
    jq -nRr --argjson terms "$terms" '
      [inputs | try fromjson catch empty | objects
       | select(.source == "ask" and .void != true)
       | (("\(.question)\n\(.answer)") | ascii_downcase) as $text
       | select(any($terms[]; . as $t | $text | contains($t)))]
      | sort_by(.utc) | reverse | .[]
      | "\(.id) \(.et): \(.question) -> \(.answer)" | gsub("[\r\n]"; " ")' "$RULINGS" || die "cannot read the ruling log $RULINGS" ;;
  *) usage ;;
esac
