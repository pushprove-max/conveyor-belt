# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# release-prep's diff scan (relscan()): tools/commitaudit.py on the commits from the newest vX.Y.Z tag to the commit
# release-prep tests, a read of git alone, with no model call. It gives patternWarnings, which release-prep keeps in
# the run's record (commands/release-prep.sh) and the snapshot gives as release.patternWarnings (lib/snapshot.sh,
# pylib/snapshot/release.py): {sha (the commit scanned), baseTag (the tag; null with none, which scans nothing), count
# (every warning not dismissed), items (the first RELSCANMAX of them: {kind (trap: a pattern built into
# commitaudit.py; pattern: one of the patterns file; cascade: a file whose review findings came in a burst), id (the
# pattern's id; null for a cascade), severity (a cascade's P0 or P1 when it has findings of that severity, else null),
# file, line (null for a cascade), summary}), dismissed (how many warnings the store of dismissals left out),
# dismissedItems (every one of those, in the shape of items, so that keep finds any of them), dismissError (null, or why that store could not be read, so that none was left out), error (null, or why the scan
# gave no warnings, on one line)}. A warning stops nothing, and a scan that fails, or runs over RELSCANSECS seconds,
# stops nothing either: it gives its error, with count 0.
# The patterns file is $TESTACTS/patterns.json (lib/testaction.sh, which release-prep does not load: the same path
# here), passed only in the shape commitaudit.py reads (a JSON list of objects); the pattern scan's store at that path
# (lib/patternscan.sh) is an object, so the built-in patterns alone run then.
# The store of dismissals is $CARDS/$RELSCANSTORE, a JSON list of {id, file, text, why, time}, oldest first, at most
# RELSCANKEEP of them; its one writer is `conveyor.sh release-scan dismiss | keep` (commands/release-scan.sh). A
# warning is dismissed while an entry has its pattern id, its file and the text of its line at the commit scanned
# (relscanline()): the dismissal holds when the line moves and ends when the line changes. A cascade has no line, so
# none is dismissed.
. "${BASH_SOURCE[0]%/*}/testdebug.sh" || return 1 # tadebugline(): a line of a file at a commit
# shellcheck disable=SC2034 # RELSCANKEEP is read by commands/release-scan.sh
RELSCANSECS=15 RELSCANMAX=20 RELSCANSTORE=release/scan-dismissed.json RELSCANKEEP=500
relscan() { # <commit> <newest vX.Y.Z tag, or empty>
  local sha=$1 base=$2 pats out err rc args=() ids='[]' w='' why='' gone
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
    gone=$(relscangone "$sha" "$w")
    w=$(printf '%s\n%s\n' "$gone" "$w" | jq -cs --arg s "$sha" --arg b "$base" --argjson max "$RELSCANMAX" '.[0] as $g | .[1] | to_entries
      | [.[] | select(.key | IN($g.gone[]) | not) | .value] as $kept | [.[] | select(.key | IN($g.gone[])) | .value] as $out
      | {sha: $s, baseTag: $b, count: ($kept | length), items: $kept[:$max], dismissed: ($out | length), dismissedItems: $out, dismissError: $g.error, error: null}')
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
# {gone: [the indexes in <warnings> of the dismissed ones], error: null, or why the store could not be read, which
# dismisses nothing}. The store (up to RELSCANKEEP entries) and the warnings go to jq on its input, never as an
# argument, whose size the system limits.
relscangone() { # <commit> <warnings list>
  local s i f l t texts=''
  s=$(relscanstore) || { jq -cn --arg e "$s, so no warning is left out" '{gone: [], error: $e}'; return 0; }
  while IFS=$'\t' read -r i f l; do
    t=$(relscanline "$1" "$f" "$l") && texts+=$(jq -cn --argjson i "$i" --arg t "$t" '{i: $i, t: $t}')$'\n'
  done < <(printf '%s\n%s\n' "$s" "$2" | jq -rs '.[0] as $s | .[1] | to_entries[] | select(.value.id != null and (.value.line | type) == "number")
    | select(.value as $v | any($s[]; .id == $v.id and .file == $v.file)) | [.key, .value.file, .value.line] | @tsv')
  printf '%s\n%s\n%s' "$s" "$2" "$texts" | jq -cs '.[0] as $s | .[1] as $w
    | {gone: [.[2:][] | select(.i as $i | .t as $t | any($s[]; .id == $w[$i].id and .file == $w[$i].file and .text == $t)) | .i], error: null}'
}
# The line release-prep prints of relscan()'s <patternWarnings>.
relscansaid() { # <patternWarnings>
  jq -r '"conveyor: release-prep: " + if .error then "no diff scan warnings: \(.error)" elif .baseTag == null then "no vX.Y.Z tag yet, so no diff scan"
    else "the diff scan of \(.baseTag)..\(.sha[0:12]) found \(.count) warning\(if .count == 1 then "" else "s" end)" + (if .count > 0 then ", which stop nothing" else "" end)
      + (if (.dismissed // 0) > 0 then "; \(.dismissed) dismissed left out" else "" end) + (if .dismissError then "; \(.dismissError)" else "" end) end' <<<"$1"
}
