#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Where an entry of the self-heals list points, as a batch packs it into cards (healsgroups(), lib/heals.sh) and as the
# snapshot gives it to the Board, which counts those cards by the same rule (healssnap(), lib/snapshot.sh;
# .claude/dashboard/parts/heals-cards.js). One reading for both, so the Board's count is the number a batch files.
. "${BASH_SOURCE[0]%/*}/testmap.sh" || return 1 # mapread()

# The test map a batch reads, one JSON line: {sources: {<source>: [<test file>]}, shared: [<source>]} (mapread() in
# main's checkout); null when test.map is off, no map is made or it cannot be read: then no file is paired and no
# line clustered.
healsmap() {
  local tm
  tm=$(mapread "$MAIN" 2> /dev/null | jq -c 'objects | {sources: (.sources | objects // {}), shared: ([.shared | arrays | .[] | strings])}' 2> /dev/null) \
    && [ -n "$tm" ] || tm=null
  printf '%s\n' "$tm"
}
# jq, after AREAJQ (lib/areas.sh: fileof, repopath). healsnamed: the files the map <healsmap() json> names, as
# {<file>: true}: each source, each test file mapped to one and each shared source (a source of an area with tests
# all). healspos: of an entry, {file: fileof of its finding (null for none), line: the line of the finding's first
# file:line in that file, when the map names the file (else null), tests: the test files the map maps the file to
# ([] for none)}.
# shellcheck disable=SC2034 # read by healsgroups() in lib/heals.sh and healssnap() in lib/snapshot.sh
HEALSPOSJQ='
  def healsnamed: (objects // {}) as $t
    | [($t.sources | objects // {} | to_entries[] | .key, (.value | arrays | .[] | strings)), ($t.shared | arrays | .[] | strings)]
    | map({key: ., value: true}) | from_entries;
  def healspos($m; $c; $tm; $named): ((.finding // "") | tostring) as $t | ($t | fileof($m; $c)) as $f
    | {file: $f,
       line: (if $f == null or $named[$f] == null then null
         else first($t | scan("([A-Za-z0-9_./-]+):([0-9]{1,9})") | select([.[0] | repopath($c)] == [$f]) | .[1] | tonumber) // null end),
       tests: (if $f == null then [] else [$tm | objects | .sources | objects | .[$f] | arrays | .[] | strings] end)};'
