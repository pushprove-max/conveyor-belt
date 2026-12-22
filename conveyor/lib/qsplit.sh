# SPDX-License-Identifier: Apache-2.0
# Where each set-aside record goes when putback() (lib/views.sh, which sources this file) tests it again: a record the
# check accepts now whose card's lines have left the card records joins them, in the retried file or in the archive
# file that holds them; and the places put-back records take in the files they go to (qarchput(), qended(),
# timeplace()).
# $QUARANTINE's entries, in their order, each as `<what>\t<entry>`: keep (refused), or, accepted: back (to the card
# records), retried (its card's lines are in the retried file), cards-YYYY-MM (they are in that archive file: qarch())
# or moved (the ended list names its card, and no archive file holds its lines). It writes no file. The refused entries
# and the cards that left go to jq on its input, not as arguments: the ended list only grows, and an argument has a
# size limit.
qsplit() {
  local bad ret end s
  bad=$(jq -r .record "$QUARANTINE" | reccheck | cut -f1 | jq -Rsc 'split("\n") | map(select(. != "") | tonumber)') \
    && ret=$(stdb ask lines retried | qcards) && end=$({ [ ! -e "$ENDED" ] || cat -- "$ENDED"; } | qcards) \
    && s=$({ printf '%s\n%s\n%s\n' "$bad" "$ret" "$end" && cat -- "$QUARANTINE"; } | jq -nr 'input as $bad | input as $ret | input as $end | [inputs] | to_entries[]
      | (if (.key + 1) | IN($bad[]) then "keep" else (.value.record | fromjson | .card) as $c
        | if $ret[$c] then "retried" elif $end[$c] then "moved" else "back" end end) + "\t" + (.value | tojson)') && qarch "$s"
}
# The cards of the lines on stdin (a line that is not a JSON object with a card is skipped), as {<card>: true}.
qcards() { jq -Rnc '[inputs | fromjson? | .card? | strings | {key: ., value: true}] | from_entries'; }
# The split ($1), with each moved entry's kind made the name, with no .jsonl.gz, of the archive file (cards-YYYY-MM,
# ARCHIVE, lib/records.sh) that holds its card's lines: the newest one that holds a line whose card is that card. An
# entry whose card no archive file holds stays moved. The archive files are read only when a moved entry is set aside,
# and only their lines that name a moved card as jq -c writes it (cardall(), lib/records.sh) go to jq.
qarch() { # <split>
  local cs f m
  cs=$(jq -Rsc '[split("\n")[] | split("\t") | select(.[0] == "moved") | .[1] | fromjson | .record | fromjson | .card]' <<<"$1") || return 1
  [ "$cs" != '[]' ] || { printf '%s\n' "$1"; return 0; }
  m=$(for f in "$ARCHIVE"/cards-[0-9][0-9][0-9][0-9]-[0-9][0-9].jsonl.gz; do
      [ ! -e "$f" ] || gzip -dc -- "$f" | { grep -F -- "$(jq -r '.[] | "{\"card\":" + tojson + ","' <<<"$cs")" || [ $? = 1 ]; } \
        | jq -Rc --argjson cs "$cs" --arg f "${f##*/}" 'fromjson? | objects | .card as $c | select(IN($cs[]; $c)) | {key: $c, value: ($f | rtrimstr(".jsonl.gz"))}' || exit 1
    done | jq -sc from_entries) || return 1
  jq -Rr --argjson m "$m" 'split("\t") | if .[0] == "moved" then [$m[.[1] | fromjson | .record | fromjson | .card] // "moved", .[1]] else . end | join("\t")' <<<"$1"
}
# Under the records' lock (qputback(), lib/views.sh): the records of <file> (named for the archive file that holds
# their card's lines, cards-YYYY-MM) in that file, each before the first later line of its card (timeplace(): the rows
# read a card's lines in the file's order, rows.jq, and a step after a later one gets a negative time); the file is
# written whole beside itself, as one gzip member, and moved over it (a snapshot that noted its size before reads it
# whole: archrecs(), lib/records.sh), and their form goes in the ended list (qended()).
qarchput() { # <file of $QUARANTINE entries>
  local a=$ARCHIVE/${1##*/}.jsonl.gz
  gzip -dc -- "$a" | timeplace "$1" card | gzip -c > "$a.qput" && mv -f -- "$a.qput" "$a" && qended "$1" || { rm -f -- "$a.qput"; return 1; }
}
# Under the records' lock (qputback(), lib/views.sh): the records of <file> whose card's lines are in the archive, in
# the form the archive run keeps of each in the ended list (ENDSEL and ENDTEST, lib/archive.sh; TESTLINE,
# lib/testfiles.sh), so the readers of the ended list (the Tests page and `history test`: testlines()) read a test line
# put back. Each goes before the first later line of its card there (timeplace()); the list is written beside itself
# and moved over it.
qended() { # <file of $QUARANTINE entries>
  local e=${1%/*}/ended
  ( . "$HERE/lib/archive.sh" && . "$HERE/lib/testfiles.sh" || exit 1
    jq -r .record "$1" | jq -cR "(fromjson? | objects | select($ENDSEL)) // ($TESTLINE | $ENDTEST)" | jq -Rc '{record: .}' > "$e" || exit 1
    [ -s "$e" ] || exit 0
    { [ ! -e "$ENDED" ] || cat -- "$ENDED"; } | timeplace "$e" card > "$ENDED.qput" && mv -f -- "$ENDED.qput" "$ENDED" && { stdb pickindex ended rewrite || echo "conveyor: putback could not update the ended pick index in state.db" >&2; } || { rm -f -- "$ENDED.qput"; exit 1; }
  )
}
# The card records on stdin, with each entry's record of the file named put before the first record whose time is
# later than its own; a line with no time, or that is not JSON, keeps its place. With `card`, before the first later
# record of its own card (the rows read each card's lines in the file's order, rows.jq: a file whose cards' lines are
# not in time order with each other, as the retried file and the ended list, gets no line before an earlier one of its
# card); a record with no later one goes at the end.
timeplace() { # <file of $QUARANTINE entries> [card]
  jq -nRr --slurpfile b "$1" --arg by "${2:-}" 'def t: [try (fromjson | .time | strings) catch empty] | first;
    def c: [try (fromjson | .card) catch empty] | first;
    foreach ((inputs | {l: .}), {end: true}) as $x ({p: ($b | map({r: .record, t: (.record | t), c: (.record | c)}) | sort_by(.t)), o: []};
      if $x.end then .o = [.p[].r] | .p = []
      else ($x.l | t) as $t | ($x.l | c) as $c | def here: .t < $t and ($by == "" or .c == $c);
        if $t == null then .o = [$x.l] else .o = [(.p[] | select(here) | .r), $x.l] | .p |= map(select(here | not)) end end;
      .o[])'
}
