# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# release-prep's diff scan (relscan()): tools/commitaudit.py on the commits from the newest vX.Y.Z tag to the commit
# release-prep tests, a read of git alone, with no model call. It gives patternWarnings, which release-prep keeps in
# the run's record (commands/release-prep.sh) and the snapshot gives as release.patternWarnings (lib/snapshot.sh,
# pylib/snapshot/release.py): {sha (the commit scanned), baseTag (the tag; null with none, which scans nothing), count
# (every warning not dismissed), items (the first RELSCANMAX of them: {kind (trap: a pattern built into
# commitaudit.py; pattern: one of the patterns file; cascade: a file whose review findings came in a burst), id (the
# pattern's id; null for a cascade), severity (a cascade's P0 or P1 when it has findings of that severity, else null),
# file, line (null for a cascade), summary, and filed: the card that holds it, only while that card has not ended:
# relscanfiled()}), more (the rest of them, past the first RELSCANMAX, so that a dismiss finds and counts each one its
# dismissal covers), dismissed (how many warnings the store of dismissals left out),
# dismissedItems (every one of those, in the shape of items with why, the reason of its dismissal, so that keep finds
# any of them and the Board's Diff Scan shows why), dismissError (null, or why that store could not be read, so that none was left out), error (null, or why the scan
# gave no warnings, on one line)}. A warning stops nothing, and a scan that fails, or runs over RELSCANSECS seconds,
# stops nothing either: it gives its error, with count 0.
# The patterns file is $TESTACTS/patterns.json (lib/testaction.sh, which release-prep does not load: the same path
# here), passed only in the shape commitaudit.py reads (a JSON list of objects); the pattern scan's store at that path
# (lib/patternscan.sh) is an object, so the built-in patterns alone run then.
# The store of dismissals is $CARDS/$RELSCANSTORE, a JSON list of {id, file, text, why, time}, oldest first, at most
# RELSCANKEEP of them; its one writer is `conveyor.sh release-scan dismiss | keep` (commands/release-scan.sh). A
# warning is dismissed while an entry has its pattern id, its file and the text of its line where the diff has it
# (relscanwline(): at the tag for a "del" pattern): the dismissal holds when the line moves and ends when the line changes. A cascade has no line, so
# none is dismissed.
# The store of filed warnings is $CARDS/$RELSCANFILED, a JSON list of {id, file, text, nth, card (an issue number, or
# the id of a card with no GitHub issue), time}, oldest first; its one writer is `conveyor.sh release-scan file`
# (commands/release-scan.sh), which, past RELSCANKEEP entries, drops those of cards that have ended. Its key is a
# dismissal's, with the text read where the diff has the line (relscanwline()), and nth: which of the warnings of that
# pattern id, file and text, in line order, it is (relscankeys()), so that a filed warning claims no other line of the
# same text. Release-prep and release never wait on its cards.
. "${BASH_SOURCE[0]%/*}/testdebug.sh" && . "${BASH_SOURCE[0]%/*}/relrun.sh" || return 1 # tadebugline(): a line of a file at a commit; relrunjq(): the release run's record written under its lock
# shellcheck disable=SC2034 # RELSCANKEEP is read by commands/release-scan.sh
RELSCANSECS=15 RELSCANMAX=20 RELSCANSTORE=release/scan-dismissed.json RELSCANKEEP=500 RELSCANFILED=release/scan-filed.json
relscan() { # <commit> <newest vX.Y.Z tag, or empty>
  local sha=$1 base=$2 pats out err rc args=() ids='[]' w='' why='' gone fl
  [ -n "$base" ] || { jq -cn --arg s "$sha" '{sha: $s, baseTag: null, count: 0, items: [], dismissed: 0, dismissedItems: [], dismissError: null, error: null}'; return 0; }
  pats=${TESTACTS:-${STATE%/*}/testactions}/patterns.json
  if ids=$(jq -ce 'select(type == "array" and all(.[]; type == "object")) | [.[].id]' "$pats" 2>/dev/null); then args=(--patterns "$pats"); else ids='[]'; fi
  if ! out=$(mktemp) || ! err=$(mktemp); then why='a temporary file for the diff scan could not be made'
  else
    timeout "$RELSCANSECS" python3 "$CODE/tools/commitaudit.py" --repo "$MAIN" --diff "$base..$sha" "${args[@]}" --out "$out" < /dev/null > /dev/null 2> "$err"; rc=$?
    if [ $rc = 124 ]; then why="the diff scan of $base..${sha:0:12} ran over $RELSCANSECS seconds and was stopped"
    elif [ $rc != 0 ]; then why="the diff scan of $base..${sha:0:12} failed (exit $rc): $(grep -v '^[[:space:]]*$' "$err" | tail -n 1)"
    # Only the dossier's shape read here: its patternHits and cascades lists, each item an object.
    elif ! w=$(jq -ce --argjson ids "$ids" '
        select((.patternHits | type) == "array" and (.cascades | type) == "array" and all(.patternHits[], .cascades[]; type == "object"))
        | [(.patternHits[] | {kind: (if .patternId | IN($ids[]) then "pattern" else "trap" end), id: .patternId, severity: null, file, line, summary: .reason}),
           (.cascades[] | {kind: "cascade", id: null, severity: (if .p0 > 0 then "P0" elif .p1 > 0 then "P1" else null end), file, line: null,
                           summary: "\(.findings) review findings in \(.days) days"})]' "$out" 2>/dev/null); then
      why="the diff scan of $base..${sha:0:12} wrote no list of warnings that reads"
    fi
  fi
  rm -f "${out:-}" "${err:-}"
  if [ -n "$why" ]; then
    w=$(jq -cn --arg s "$sha" --arg b "$base" --arg e "${why:0:300}" '{sha: $s, baseTag: $b, count: 0, items: [], dismissed: 0, dismissedItems: [], dismissError: null, error: ($e | gsub("[\\r\\n\\t]"; " "))}')
  else
    gone=$(relscangone "$sha" "$base" "$w"); fl=$(relscanfiled "$sha" "$base" "$w") || fl='{}'
    w=$(printf '%s\n%s\n%s\n' "$gone" "$fl" "$w" | jq -cs --arg s "$sha" --arg b "$base" --argjson max "$RELSCANMAX" '.[0] as $g | .[1] as $fl | .[2] | to_entries
      | map(.value += ($fl[.key | tostring] | if . == null then {} else {filed: .} end))
      | [.[] | select(.key | IN($g.gone[]) | not) | .value] as $kept | [.[] | select(.key | IN($g.gone[])) | .value + {why: ($g.why[.key | tostring] // null)}] as $out
      | {sha: $s, baseTag: $b, count: ($kept | length), items: $kept[:$max], more: $kept[$max:], dismissed: ($out | length), dismissedItems: $out, dismissError: $g.error, error: null}')
  fi
  printf '%s\n' "$w"
}
# The text of line <line> of <file> at <commit> (tadebugline(), lib/testdebug.sh), white space at each end removed: a
# dismissal's key with the pattern id and the file. Fails when git cannot read the file there or the file has no such
# line.
relscanline() { # <commit> <file> <line>
  local t
  [[ $3 =~ ^[1-9][0-9]*$ ]] && t=$(tadebugline "$1" "$2" "$3") || return 1
  t=${t#"${t%%[![:space:]]*}"}; printf '%s\n' "${t%"${t##*[![:space:]]}"}"
}
# The store of dismissals, printed (an absent store is []); exit 1 with why when it is there and not a JSON list of
# objects.
relscanstore() {
  local f=$CARDS/$RELSCANSTORE
  [ -e "$f" ] || { echo '[]'; return 0; }
  jq -ce 'select(type == "array" and all(.[]; type == "object"))' "$f" 2>/dev/null || { echo "the store of dismissed warnings, $f, is not a JSON list that reads"; return 1; }
}
# {gone: [the indexes in <warnings> of the dismissed ones], why: {<index>: the reason of its dismissal}, error: null, or why the store could not be read, which
# dismisses nothing}. The store (up to RELSCANKEEP entries) and the warnings go to jq on its input, never as an
# argument, whose size the system limits.
relscangone() { # <commit> <base> <warnings list>
  local s i d f l t texts=''
  s=$(relscanstore) || { jq -cn --arg e "$s, so no warning is left out" '{gone: [], error: $e}'; return 0; }
  while IFS=$'\t' read -r i d f l; do
    t=$(relscanwline "$1" "$2" "$d" "$f" "$l") && texts+=$(jq -cn --argjson i "$i" --arg t "$t" '{i: $i, t: $t}')$'\n'
  done < <(printf '%s\n%s\n' "$s" "$3" | jq -rs '.[0] as $s | .[1] | to_entries[] | select(.value.id != null and (.value.line | type) == "number")
    | select(.value as $v | any($s[]; .id == $v.id and .file == $v.file)) | [.key, .value.id, .value.file, .value.line] | @tsv')
  printf '%s\n%s\n%s' "$s" "$3" "$texts" | jq -cs '.[0] as $s | .[1] as $w
    | [.[2:][] | .i as $i | .t as $t | first($s[] | select(.id == $w[$i].id and .file == $w[$i].file and .text == $t)) | {i: $i, why}] as $hit
    | {gone: [$hit[].i], why: ([$hit[] | {key: (.i | tostring), value: .why}] | from_entries), error: null}'
}
# The text of a warning's line (relscanline()) where the diff of <base>..<commit> has it: at <base> for a pattern of
# the patterns file whose side is "del" (a line the range took out, numbered in the old file, which <commit> may no
# longer have), else at <commit>.
relscanwline() { # <commit> <base> <pattern id> <file> <line>
  local at=$1
  [ "$(jq -r --arg i "$3" 'if type == "array" then first(.[] | objects | select(.id == $i) | .side) else null end // "add"' \
    "${TESTACTS:-${STATE%/*}/testactions}/patterns.json" 2>/dev/null)" != del ] || at=$2
  relscanline "$at" "$4" "$5"
}
# The keys of the store of filed warnings, a JSON list of {i (the index in <warnings>), id, file, line, text, nth}: one
# for each warning of <warnings> with a pattern id and a line, whose pattern id and file an object of <list> has, and
# whose line reads (relscanwline()). nth counts the warnings of the same pattern id, file and text before it, in line order.
relscankeys() { # <commit> <base> <warnings list> <list of {id, file}>
  local i d f l t ks=''
  while IFS=$'\t' read -r i d f l; do
    t=$(relscanwline "$1" "$2" "$d" "$f" "$l") && ks+=$(jq -cn --argjson i "$i" --arg d "$d" --arg f "$f" --argjson l "$l" --arg t "$t" '{i: $i, id: $d, file: $f, line: $l, text: $t}')$'\n'
  done < <(printf '%s\n%s\n' "$4" "$3" | jq -rs '.[0] as $s | .[1] | to_entries[] | select(.value.id != null and (.value.line | type) == "number")
    | select(.value as $v | any($s[]; .id == $v.id and .file == $v.file)) | [.key, .value.id, .value.file, .value.line] | @tsv')
  printf '%s' "$ks" | jq -cs 'group_by([.id, .file, .text]) | map(sort_by(.line) | to_entries | map(.value + {nth: .key})) | add // [] | sort_by(.i)'
}
# {"<index in <warnings>>": the card of the store of filed warnings that holds it}, for each warning whose key
# (relscankeys()) an entry has and whose card has not ended (relscanopen(), asked once a card). A store that is not
# there or does not read holds none (the command that writes it refuses to write over one that does not read).
relscanfiled() { # <commit> <base> <warnings list>
  local s ks i c o='{}'; local -A op=()
  s=$(jq -ce 'select(type == "array" and all(.[]; type == "object"))' "$CARDS/$RELSCANFILED" 2>/dev/null) || { echo '{}'; return 0; }
  ks=$(relscankeys "$1" "$2" "$3" "$s") || { echo '{}'; return 0; }
  while IFS=$'\t' read -r i c; do
    if [ -z "${op[$c]:-}" ]; then
      if relscanopen "$c"; then op[$c]=open; else op[$c]=ended; fi
    fi
    [ "${op[$c]}" = open ] || continue
    o=$(jq -c --arg i "$i" --arg c "$c" '.[$i] = ($c | tonumber? // $c)' <<<"$o")
  done < <(printf '%s\n%s\n' "$s" "$ks" | jq -rs '.[0] as $s | .[1][] | . as $k
    | (last($s[] | select(.id == $k.id and .file == $k.file and .text == $k.text and .nth == $k.nth) | .card | select(. != null) | tostring) // empty) | [$k.i, .] | @tsv')
  printf '%s\n' "$o"
}
# Whether <card> (an issue number, or the id of a card with no GitHub issue) has not ended. An issue: its newest card
# in the card records or the ended list has no landed, pushed or closed line (one in flight or blocked), or, with no
# card there yet, GitHub does not say it is closed. A card with no GitHub issue: its entry in the record of those cards
# (TACARDS, lib/testaction.sh) is there and not picked yet, or its card has no such line; one that `shut` took off that
# record before its pick has ended. Records that cannot be read, and a GitHub that does not answer, count as not
# ended, so no second card is filed on no answer.
relscanopen() { # <card>
  local l c st n=null tc=${TESTACTS:-${STATE%/*}/testactions}/cards.json
  if [[ $1 =~ ^[0-9]+$ ]]; then
    n=$1; l=$(endedrecs && stdb ask issue cards "$1") || return 0
    if ! jq -es --argjson n "$n" 'any(.[]; objects | (.card | strings) and .issue == $n)' <<<"$l" > /dev/null 2>&1; then
      st=$(timeout 20 gh issue view "$1" --json closed 2>/dev/null | jq -r '.closed' 2>/dev/null) || st=''
      [ "$st" != true ]; return
    fi
  else
    c=$({ endedrecs && stdb ask lines cards; } | jq -Rrn --arg b "$1" 'last(inputs | fromjson? | objects | select(.step == "picked" and .entry == $b) | .card | strings) // empty') || return 0
    if [ -z "$c" ]; then
      [ -e "$tc" ] || return 1
      c=$(jq -r --arg b "$1" 'first(.cards[]? | objects | select(.id == $b) | .card // "queued")' "$tc" 2>/dev/null) || return 0
      [ -n "$c" ] || return 1
      [ "$c" != queued ] || return 0
    fi
    l=$(cardall "$c") || return 0
  fi
  jq -es --argjson n "$n" 'map(objects | select((.card | strings) and ($n == null or .issue == $n))) as $l
    | ($l | map(select(.step | IN("landed", "pushed", "closed"))) | last) as $e | $e == null or $e.card != ($l | last).card' <<<"$l" > /dev/null
}
# The line release-prep prints of relscan()'s <patternWarnings>.
relscansaid() { # <patternWarnings>
  jq -r '"conveyor: release-prep: " + if .error then "no diff scan warnings: \(.error)" elif .baseTag == null then "no vX.Y.Z tag yet, so no diff scan"
    else "the diff scan of \(.baseTag)..\(.sha[0:12]) found \(.count) warning\(if .count == 1 then "" else "s" end)" + (if .count > 0 then ", which stop nothing" else "" end)
      + (if (.dismissed // 0) > 0 then "; \(.dismissed) dismissed left out" else "" end) + (if .dismissError then "; \(.dismissError)" else "" end) end' <<<"$1"
}
