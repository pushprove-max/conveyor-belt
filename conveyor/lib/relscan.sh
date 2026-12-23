# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# shellcheck shell=bash
# release-prep's diff scan (relscan()): tools/commitaudit.py on the commits from the newest vX.Y.Z tag to the commit
# release-prep tests, a read of git alone, with no model call. It gives patternWarnings, which release-prep keeps in
# the run's record (commands/release-prep.sh) and the snapshot gives as release.patternWarnings (lib/snapshot.sh,
# pylib/snapshot/release.py): {sha (the commit scanned), baseTag (the tag; null with none, which scans nothing), count
# (every warning not dismissed), items (the first RELSCANMAX of them: {kind (trap: a pattern built into
# commitaudit.py; pattern: one of the patterns file; cascade: a file whose review findings came in a burst), id (the
# pattern's id; null for a cascade), severity (a cascade's P0 or P1 when it has findings of that severity, else null),
# file, line (null for a cascade), summary, side (not for a cascade: "del" for a pattern of the patterns file whose side
# was "del" when it scanned, else "add"; relscanwline() reads its line by it), and filed: the card that holds it, only
# while that card has not ended: relscanfiled()}), more (the rest of them, past the first RELSCANMAX, so that a dismiss finds and counts each one its
# dismissal covers), dismissed (how many warnings the store of dismissals left out),
# dismissedItems (every one of those, in the shape of items with why, the reason of its dismissal, so that keep finds
# any of them and the Board's Diff Scan shows why), dismissError (null, or why that store could not be read, so that none was left out), error (null, or why the scan
# gave no warnings, on one line)}. A warning stops nothing, and a scan that fails, or runs over RELSCANSECS seconds,
# stops nothing either: it gives its error, with count 0.
# The patterns file is $TESTACTS/$PSSTORE (lib/paths.sh, lib/patternscan.sh), passed only in the shape commitaudit.py
# reads (a JSON list of objects); the pattern scan's store at that path is an object, so the built-in patterns alone
# run then.
# The store of dismissals is $CARDS/$RELSCANSTORE, a JSON list of {id, file, text, why, time}, oldest first, at most
# RELSCANKEEP of them; its one writer is `conveyor.sh release-scan dismiss | keep` (commands/release-scan.sh). A
# warning is dismissed while an entry has its pattern id, its file and the text of its line where the diff has it
# (relscanwline(): at the tag for a "del" pattern): the dismissal holds when the line moves and ends when the line changes. A cascade has no line, so
# none is dismissed.
# The store of filed warnings is $CARDS/$RELSCANFILED, a JSON list of {id, file, text, line, at, blob, card (an issue
# number, or the id of a card with no GitHub issue), time}, oldest first (an entry from before at/blob lacks them);
# its one writer is `conveyor.sh release-scan file` (commands/release-scan.sh), which, past RELSCANKEEP entries, drops
# those of cards that have ended. Its key is a dismissal's, with the text read where the diff has the line
# (relscanwline()), the commit it is numbered in (at), and that file's blob SHA (blob, relscankeys()). While the file
# has the same blob (or commit at), an entry holds the warning at its line alone, so an unrelated commit never makes a
# filed warning claim another line of the same text; once the file changes, it holds each warning of its pattern id,
# file and text (relscanheld()), as which line it was cannot be told. Release-prep and release never wait on its cards.
. "${BASH_SOURCE[0]%/*}/testdebug.sh" && . "${BASH_SOURCE[0]%/*}/relrun.sh" || return 1 # tadebugline(): a line of a file at a commit; relrunjq(): the release run's record written under its lock
. "${BASH_SOURCE[0]%/*}/patternscan.sh" || return 1 # PSSTORE, the patterns file's name
# shellcheck disable=SC2034 # RELSCANKEEP is read by commands/release-scan.sh
RELSCANSECS=15 RELSCANMAX=20 RELSCANSTORE=release/scan-dismissed.json RELSCANKEEP=500 RELSCANFILED=release/scan-filed.json
relscan() { # <commit> <newest vX.Y.Z tag, or empty>
  local sha=$1 base=$2 out err pf='' rc args=() ids='{}' w='' why='' gone fl
  [ -n "$base" ] || { jq -cn --arg s "$sha" '{sha: $s, baseTag: null, count: 0, items: [], dismissed: 0, dismissedItems: [], dismissError: null, error: null}'; return 0; }
  if ! out=$(mktemp) || ! err=$(mktemp) || ! pf=$(mktemp); then why='a temporary file for the diff scan could not be made'
  else
    # One read of the patterns file (its copy, pf) gives both the patterns commitaudit.py scans with and the sides the
    # warnings record, so a write to the file during the scan never gives a warning another pattern's side.
    if cp "$TESTACTS/$PSSTORE" "$pf" 2>/dev/null && ids=$(relscansides "$pf"); then args=(--patterns "$pf"); else ids='{}'; fi
    timeout "$RELSCANSECS" python3 "$CODE/tools/commitaudit.py" --repo "$MAIN" --diff "$base..$sha" "${args[@]}" --out "$out" < /dev/null > /dev/null 2> "$err"; rc=$?
    if [ $rc = 124 ]; then why="the diff scan of $base..${sha:0:12} ran over $RELSCANSECS seconds and was stopped"
    elif [ $rc != 0 ]; then why="the diff scan of $base..${sha:0:12} failed (exit $rc): $(grep -v '^[[:space:]]*$' "$err" | tail -n 1)"
    # Only the dossier's shape read here: its patternHits and cascades lists, each item an object.
    elif ! w=$(jq -ce --argjson ids "$ids" '
        select((.patternHits | type) == "array" and (.cascades | type) == "array" and all(.patternHits[], .cascades[]; type == "object"))
        | [(.patternHits[] | {kind: (if $ids[.patternId | tostring] then "pattern" else "trap" end), id: .patternId, severity: null, file, line, summary: .reason,
             side: ($ids[.patternId | tostring] // "add")}),
           (.cascades[] | {kind: "cascade", id: null, severity: (if .p0 > 0 then "P0" elif .p1 > 0 then "P1" else null end), file, line: null,
                           summary: "\(.findings) review findings in \(.days) days"})]' "$out" 2>/dev/null); then
      why="the diff scan of $base..${sha:0:12} wrote no list of warnings that reads"
    fi
  fi
  rm -f "${out:-}" "${err:-}" ${pf:+"$pf"}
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
# {<pattern id>: its side ("del" for a "del" pattern, else "add")} of <file> (else the patterns file as it is now);
# fails when the file is not there or not in the shape commitaudit.py reads (a JSON list of objects).
relscansides() { # [<file>]
  jq -ce 'select(type == "array" and all(.[]; type == "object")) | map({key: (.id | tostring), value: (if .side == "del" then "del" else "add" end)}) | from_entries' \
    "${1:-$TESTACTS/$PSSTORE}" 2>/dev/null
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
  local s ks
  s=$(relscanstore) || { jq -cn --arg e "$s, so no warning is left out" '{gone: [], error: $e}'; return 0; }
  ks=$(relscankeys "$1" "$2" "$3" "$s") || ks='[]'
  printf '%s\n%s\n' "$s" "$ks" | jq -cs '.[0] as $s
    | [.[1][] | . as $k | first($s[] | select(.id == $k.id and .file == $k.file and .text == $k.text)) | {i: $k.i, why}] as $hit
    | {gone: [$hit[].i], why: ([$hit[] | {key: (.i | tostring), value: .why}] | from_entries), error: null}'
}
# The text of a warning's line (relscanline()) where the diff of <base>..<commit> has it: at <base> for a warning of a
# pattern whose side was "del" in the scan that gave it (its side, relscan(): a line the range took out, numbered in
# the old file, which <commit> may no longer have), else at <commit>.
relscanwline() { # <commit> <base> <the warning's side> <file> <line>
  local at=$1
  [ "$3" != del ] || at=$2
  relscanline "$at" "$4" "$5"
}
# The blob SHA of <file> at commit <commit>, or empty when git cannot name it.
relscanblob() { # <commit> <file>
  [[ $1 =~ ^[0-9a-f]{7,64}$ && -n $2 ]] && git -C "$MAIN" rev-parse -q --verify "$1:$2" 2>/dev/null || :
}
# The keys of the store of filed warnings, a JSON list of {i (the index in <warnings>), id, file, line, at, blob, text}:
# one for each warning of <warnings> with a pattern id and a line, whose pattern id and file an object of <list> has,
# and whose line reads (relscanwline(), at the warning's side; a warning of a scan kept from before side was recorded
# has none, and takes its pattern's side in the patterns file as it is now, relscansides()). at is the commit whose file
# the line is numbered in (<base> for a "del" side, else <commit>; null when git cannot name it), and blob is that
# file's git blob SHA at at (null when git cannot name it).
relscankeys() { # <commit> <base> <warnings list> <list of {id, file}>
  local i d f l sd t at b ks='' sides ca cb=''
  sides=$(relscansides) || sides='{}'
  ca=$(git -C "$MAIN" rev-parse -q --verify "$1^{commit}" 2>/dev/null) || ca=''
  [ -z "$2" ] || cb=$(git -C "$MAIN" rev-parse -q --verify "$2^{commit}" 2>/dev/null) || cb=''
  while IFS=$'\t' read -r i d f l sd; do
    if [ "$sd" = del ]; then at=$cb; else at=$ca; fi
    t=$(relscanwline "$1" "$2" "$sd" "$f" "$l") && b=$(relscanblob "$at" "$f") && ks+=$(jq -cn --argjson i "$i" --arg d "$d" --arg f "$f" --argjson l "$l" --arg a "$at" --arg b "$b" --arg t "$t" \
      '{i: $i, id: $d, file: $f, line: $l, at: (if $a == "" then null else $a end), blob: (if $b == "" then null else $b end), text: $t}')$'\n'
  done < <(printf '%s\n%s\n' "$4" "$3" | jq -rs --argjson sides "$sides" '.[0] as $s | .[1] | to_entries[] | select(.value.id != null and (.value.line | type) == "number")
    | select(.value as $v | any($s[]; .id == $v.id and .file == $v.file))
    | [.key, .value.id, .value.file, .value.line, ((.value.side | strings) // $sides[.value.id | tostring] // "add")] | @tsv')
  printf '%s' "$ks" | jq -cs 'sort_by(.i)'
}
# For each key of <keys> (relscankeys()), the indexes of the entries of <store> (filed warnings) that hold it: a JSON
# list of {i, e}, those whose blob (or commit at) and line are the key's first, then the rest, each newest first. An
# entry whose file blob (or commit at) and line are a key's holds that key alone: the same file content numbers the
# same line across unrelated commits. An entry no key of the scan has that way (the file changed, or the entry was
# written before at/blob were kept) holds every key of its pattern id, file and text: which of those lines it was filed
# for cannot be told once the file changed, so none of them goes in a second card while its card is open.
relscanheld() { # <keys> <store>
  printf '%s\n%s\n' "$2" "$1" | jq -cs 'def same($e; $k): $e.id == $k.id and $e.file == $k.file and $e.text == $k.text;
    def exact($e; $k): same($e; $k) and $e.line == $k.line
      and ((($e.blob | type) == "string" and $e.blob == $k.blob) or (($e.at | type) == "string" and $e.at == $k.at));
    .[0] as $s | .[1] as $ks
    | [$s | to_entries[] | .key as $e | select(any($ks[]; exact($s[$e]; .))) | $e] as $u
    | [$ks[] | . as $k | {i: $k.i, e: (([$s | to_entries[] | select(exact(.value; $k)) | .key] | reverse)
        + ([$s | to_entries[] | select(same(.value; $k) and (.key | IN($u[]) | not)) | .key] | reverse))}]'
}
# {"<index in <warnings>>": the card of the store of filed warnings that holds it}, for each warning with an entry
# (relscanheld(), newest first) whose card has not ended (relscanopen(), asked once a card): the newest such card. A
# store that is not there or does not read holds none (the command that writes it refuses to write over one that does
# not read). Entries written before blob was stored get their blob resolved from at:file in memory so unrelated commits
# do not widen them either.
relscanfiled() { # <commit> <base> <warnings list>
  local s ks h i c o='{}' ea ef b bm='{}'; local -A op=() got=()
  s=$(jq -ce 'select(type == "array" and all(.[]; type == "object"))' "$CARDS/$RELSCANFILED" 2>/dev/null) || { echo '{}'; return 0; }
  ks=$(relscankeys "$1" "$2" "$3" "$s") || { echo '{}'; return 0; }
  while IFS=$'\t' read -r ea ef; do
    [ -n "$ea" ] && [ -n "$ef" ] || continue
    b=$(relscanblob "$ea" "$ef")
    [ -z "$b" ] || bm=$(jq -c --arg k "$ea"$'\t'"$ef" --arg b "$b" '.[$k] = $b' <<<"$bm")
  done < <(printf '%s\n%s\n' "$s" "$ks" | jq -rs '.[0] as $s | .[1] as $ks
    | [$s[] | select((.at | type) == "string" and (.blob | type) != "string" and (.file | type) == "string"
        and (. as $e | any($ks[]; .id == $e.id and .file == $e.file))) | [.at, .file]] | unique[] | @tsv')
  [ "$bm" = '{}' ] || s=$(jq -c --argjson bm "$bm" 'map(if (.at | type) == "string" and (.blob | type) != "string" and (.file | type) == "string" then ($bm["\(.at)\t\(.file)"] // null) as $b | if $b != null then . + {blob: $b} else . end else . end)' <<<"$s") || { echo '{}'; return 0; }
  h=$(relscanheld "$ks" "$s") || { echo '{}'; return 0; }
  while IFS=$'\t' read -r i c; do
    [ -z "${got[$i]:-}" ] || continue
    if [ -z "${op[$c]:-}" ]; then
      if relscanopen "$c"; then op[$c]=open; else op[$c]=ended; fi
    fi
    [ "${op[$c]}" = open ] || continue
    got[$i]=1; o=$(jq -c --arg i "$i" --arg c "$c" '.[$i] = ($c | tonumber? // $c)' <<<"$o")
  done < <(printf '%s\n%s\n' "$s" "$h" | jq -rs '.[0] as $s | .[1][] | .i as $i | .e[] | select($s[.].card != null) | [$i, ($s[.].card | tostring)] | @tsv')
  printf '%s\n' "$o"
}
# Whether <card> (an issue number, or the id of a card with no GitHub issue) has not ended. An issue: its newest card
# in the card records or the ended list has no landed, pushed or closed line (one in flight or blocked), or, with no
# card there yet, GitHub does not say it is closed. A card with no GitHub issue: its entry in the record of those cards
# (TACARDS, lib/testaction.sh) is there and not picked yet, or its card has no such line; one that `shut` took off that
# record before its pick has ended. Records that cannot be read, and a GitHub that does not answer, count as not
# ended, so no second card is filed on no answer.
relscanopen() { # <card>
  local l c st n=null tc=$TESTACTS/cards.json
  if [[ $1 =~ ^[0-9]+$ ]]; then
    n=$1; l=$(endedrecs && stdb ask issue cards "$1") || return 0
    if ! jq -es --argjson n "$n" 'any(.[]; objects | (.card | strings) and .issue == $n)' <<<"$l" > /dev/null 2>&1; then
      st=$(gh_run --timeout 20 issue view "$1" --json closed 2>/dev/null | jq -r '.closed' 2>/dev/null) || st=''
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
