# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# release-prep's diff scan (relscan()): tools/commitaudit.py on the commits from the newest vX.Y.Z tag to the commit
# release-prep tests, a read of git alone, with no model call. It gives patternWarnings, which release-prep keeps in
# the run's record (commands/release-prep.sh) and the snapshot gives as release.patternWarnings (lib/snapshot.sh,
# pylib/snapshot/release.py): {sha (the commit scanned), baseTag (the tag; null with none, which scans nothing), count
# (every warning), items (the first RELSCANMAX of them: {kind (trap: a pattern built into commitaudit.py; pattern: one
# of the patterns file; cascade: a file whose review findings came in a burst), id (the pattern's id; null for a
# cascade), severity (a cascade's P0 or P1 when it has findings of that severity, else null), file, line (null for a
# cascade), summary}), error (null, or why the scan gave no warnings, on one line)}. A warning stops nothing, and a
# scan that fails, or runs over RELSCANSECS seconds, stops nothing either: it gives its error, with count 0.
# The patterns file is $TESTACTS/patterns.json (lib/testaction.sh, which release-prep does not load: the same path
# here), passed only in the shape commitaudit.py reads (a JSON list of objects); the pattern scan's store at that path
# (lib/patternscan.sh) is an object, so the built-in patterns alone run then.
RELSCANSECS=15 RELSCANMAX=20
relscan() { # <commit> <newest vX.Y.Z tag, or empty>
  local sha=$1 base=$2 pats out err rc args=() ids='[]' w='' why=''
  [ -n "$base" ] || { jq -cn --arg s "$sha" '{sha: $s, baseTag: null, count: 0, items: [], error: null}'; return 0; }
  pats=${TESTACTS:-${STATE%/*}/testactions}/patterns.json
  if ids=$(jq -ce 'select(type == "array" and all(.[]; type == "object")) | [.[].id]' "$pats" 2>/dev/null); then args=(--patterns "$pats"); else ids='[]'; fi
  if ! out=$(mktemp) || ! err=$(mktemp); then why='a temporary file for the diff scan could not be made'
  else
    timeout "$RELSCANSECS" python3 "$CODE/tools/commitaudit.py" --repo "$MAIN" --diff "$base..$sha" "${args[@]}" --out "$out" < /dev/null > /dev/null 2> "$err"; rc=$?
    if [ $rc = 124 ]; then why="the diff scan of $base..${sha:0:12} ran over $RELSCANSECS seconds and was stopped"
    elif [ $rc != 0 ]; then why="the diff scan of $base..${sha:0:12} failed (exit $rc): $(grep -v '^[[:space:]]*$' "$err" | tail -n 1)"
    # Only the dossier's shape read here: its patternHits and cascades lists, each item an object.
    elif ! w=$(jq -ce --arg s "$sha" --arg b "$base" --argjson ids "$ids" --argjson max "$RELSCANMAX" '
        select((.patternHits | type) == "array" and (.cascades | type) == "array" and all(.patternHits[], .cascades[]; type == "object"))
        | [(.patternHits[] | {kind: (if .patternId | IN($ids[]) then "pattern" else "trap" end), id: .patternId, severity: null, file, line, summary: .reason}),
           (.cascades[] | {kind: "cascade", id: null, severity: (if .p0 > 0 then "P0" elif .p1 > 0 then "P1" else null end), file, line: null,
                           summary: "\(.findings) review findings in \(.days) days"})]
        | {sha: $s, baseTag: $b, count: length, items: .[:$max], error: null}' "$out" 2>/dev/null); then
      why="the diff scan of $base..${sha:0:12} wrote no list of warnings that reads"
    fi
  fi
  rm -f "${out:-}" "${err:-}"
  [ -z "$why" ] || w=$(jq -cn --arg s "$sha" --arg b "$base" --arg e "${why:0:300}" '{sha: $s, baseTag: $b, count: 0, items: [], error: ($e | gsub("[\\r\\n\\t]"; " "))}')
  printf '%s\n' "$w"
}
# The line release-prep prints of relscan()'s <patternWarnings>.
relscansaid() { # <patternWarnings>
  jq -r '"conveyor: release-prep: " + if .error then "no diff scan warnings: \(.error)" elif .baseTag == null then "no vX.Y.Z tag yet, so no diff scan"
    else "the diff scan of \(.baseTag)..\(.sha[0:12]) found \(.count) warning\(if .count == 1 then "" else "s" end)" + (if .count > 0 then ", which stop nothing" else "" end) end' <<<"$1"
}
