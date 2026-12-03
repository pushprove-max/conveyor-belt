# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh testaction pattern-scan [--since <sha|tag|Nd|all>] [--area <path>] [--diff <spec>] [--diffs
# <none|hotspots|all>] [--model <cli>:<model>:<effort>]` (README.md, Test actions): one headless session that reads the
# bug classes of the project's git history and proposes tiered prevention cards. It is a test action as a suite plan
# is (lib/suiteplan.sh): queued and started by taqueue(), run by tarun() with the judge's tools and read-only copy of
# main (tastart()), text file, time limit and stop (tastop(), by `testaction pattern-scan stop <id>`, which refuses any
# other action). Its model is the Tests seat (taseat(), lib/testdebug.sh), or --model for that run alone. At its start
# (psfacts()) tools/commitaudit.py writes the dossier of the range to $TESTACTS/<id>.facts, and the commits it read
# to $TESTACTS/<id>.shas, which a card's PROOF is checked against. Its record ($TESTACTS/<id>.json) has action
# "pattern-scan", file null, mode (history, or diff with --diff), since, area, diffSpec and diffs; at its end, the
# PATTERN lines and CARD blocks of its text (psparse()): patterns, cards and skipped. A scan that ended done keeps its
# patterns in $TESTACTS/patterns.json (psstore()), and pssnap() gives the store, with the scan that wrote it last, for the snapshot's
# tests.patternScan (lib/snapshot.sh; pylib/snapshot/suite.py psnap() makes the same).
. "${BASH_SOURCE[0]%/*}/issueform.sh" || return 1 # issueform(), which a card's text passes to be kept (psparse())
. "${BASH_SOURCE[0]%/*}/pitfalls.sh" || return 1  # pitfallnamed(), which a card's text passes to be kept (psparse())

# The six tiers of a prevention, cheapest to hold first.
PSTIERS='["LINT", "AREA-RULE", "BRIEF-HINT", "TEST-INVARIANT", "REFACTOR", "RULE-AUDIT"]'
# The most patterns and cards one scan keeps; the word cap of the core card rules a card may not add to.
PSMAXPATTERNS=25 PSMAXCARDS=15 PSCARDCORE=conveyor/rules/card-core.md PSCARDCOREMAX=1600
# The patterns store: {watermarkSha, lastScanId, lastScanAt, patterns: [{id, tier, severity, summary, target,
# signature, area, baselinePerWeek, status, dismissReason, filedIssue, landedSha, afterPerWeek}]}, written whole under
# its lock (psstore()). PSSTOREOK, of the file read whole (jq -s): the store when it reads, one object whose patterns
# are objects, each with an id; else nothing (psstore() and pssnap() read it so).
PSSTORE=patterns.json PSLOCK=patterns.lock
PSSTOREOK='if length == 1 then .[0] else null end | objects | select(.patterns | type == "array" and all(.[]; type == "object" and (.id | type) == "string"))'

# What the session is asked. The proposals are read from its PATTERN lines and CARD blocks (psparse()).
PSASK="You find the classes of bugs that come back in this project, and propose how to stop each one. Below is the dossier of the commits you scan, read from the git history (no test was run): the review findings and their severity, the files where findings come in bursts (cascades), the diff signatures that bug commits share, the hotspot files and the rules and lint commands the project has now (defenses). Read the repository as you need. Change nothing: do not write or edit a file, do not file an issue, do not change any state. Give your answer in two parts. First, each pattern on a line of its own:
PATTERN: <id> | <tier> | <severity> | <target> | <signature> | <per week> | <one-line summary>
The id is lower-case letters, digits and hyphens. The tier is one of LINT (a lint rule), AREA-RULE (a rule of one area), BRIEF-HINT (a hint in the build brief), TEST-INVARIANT (a test that holds an invariant), REFACTOR (a change of the code that removes the cause) or RULE-AUDIT (a rule to change or remove). The severity is P0, P1, P2 or P3. The target is the path in the repository of the file that the prevention changes. The signature is the id of the diff signature of the dossier that finds it, or none. The per week is how many bug commits of the pattern come each week, a number. The fields hold no |. Give at most 25 patterns. Then each card that adds a prevention, as a block of its own lines:
CARD: <the title, one line>
FOR: <the id of its pattern>
PROOF: <the SHAs of the commits of the range that show the pattern, comma-separated>
<the text of the issue: what to change and why, and a ## Done when section>
END CARD
Give at most 15 cards. Cite in PROOF only commits of the scanned range. Name no person, email address, link or home path in a card. Do not add to conveyor/rules/card-core.md when the dossier gives defenses.cardCoreWords of 1600 or more."

# `testaction pattern-scan` (testaction()): the ask, kept as queued (taask()). Each flag is checked before anything
# starts, and one that does not read refuses the ask (exit 2): each flag once, with a value that is not empty; --since
# all, <N>d (N from 1 to 3650), or a SHA or tag of a commit (a SHA found among the objects, a tag under refs/tags; a
# branch is refused); --diff <base>..<head> or <sha>, of the characters [A-Za-z0-9_./^~:-], not from -, each side a
# commit (not with --since). The record keeps each SHA, tag and --diff side as the full SHA it names at the ask, and
# commit, main's head then: a scan that waits in the queue reads what was asked, never a name that moved; --area a path of $BRANCH; --diffs none,
# hotspots or all; --model <cli>:<model>:<effort>, of a CLI the test actions run read-only (CLINAMES; tamodel()). Then
# the model: --model's, else the Tests seat (taseat()), which --model does not need. With neither --since nor --diff,
# the scan starts at the store's watermarkSha (psstore()) when it is a commit, else at all.
patternscan() { # [<flag> <value>]...
  local cli model effort since='' area='' diff='' diffs='' spec='' seen=' ' sha id w x usage pinned=()
  usage='usage: conveyor.sh testaction pattern-scan [--since <sha|tag|Nd|all>] [--area <path>] [--diff <spec>] [--diffs <none|hotspots|all>] [--model <cli>:<model>:<effort>]'
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] && [[ $1 =~ ^--(since|area|diff|diffs|model)$ ]] || { echo "$usage" >&2; return 2; }
    [[ $seen != *" $1 "* ]] || { echo "conveyor: $1 is given twice; no session started" >&2; return 2; }
    [ -n "$2" ] || { echo "conveyor: $1 has no value; no session started" >&2; return 2; }
    seen+="$1 "
    case $1 in --since) since=$2 ;; --area) area=$2 ;; --diff) diff=$2 ;; --diffs) diffs=$2 ;; *) spec=$2 ;; esac
    shift 2
  done
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) && [ -n "$sha" ] \
    || { echo "conveyor: $BRANCH has no commit; no session started" >&2; return 2; }
  [ -z "$since" ] || [ -z "$diff" ] || { echo "conveyor: give --since or --diff, not both; no session started" >&2; return 2; }
  if [[ $since =~ ^[0-9]+d$ ]]; then
    [[ $since =~ ^[1-9][0-9]{0,3}d$ ]] && [ "${since%d}" -le 3650 ] || { echo "conveyor: --since <N>d takes N from 1 to 3650, not \"$since\"; no session started" >&2; return 2; }
  elif [ -n "$since" ] && [ "$since" != all ]; then
    # A SHA is found among the objects alone (--disambiguate reads no ref, so a branch named as hex is no SHA); a tag
    # only under refs/tags. A branch, or any other name, is refused.
    if [[ $since =~ ^[0-9a-f]{4,64}$ ]] && x=$(git -C "$MAIN" rev-parse --disambiguate="$since" 2>/dev/null) && [[ $x =~ ^[0-9a-f]{40,64}$ ]] \
      && [ "$(git -C "$MAIN" cat-file -t "$x" 2>/dev/null)" = commit ]; then since=$x
    elif [[ $since =~ ^[A-Za-z0-9_./-]+$ && $since != -* ]] && git -C "$MAIN" check-ref-format "refs/tags/$since" 2>/dev/null \
      && x=$(git -C "$MAIN" rev-parse -q --verify "refs/tags/$since^{commit}" 2>/dev/null) && [ -n "$x" ]; then since=$x
    else echo "conveyor: --since \"$since\" is not all, <N>d, or the SHA or tag of a commit of $MAIN; no session started" >&2; return 2; fi
  fi
  if [ -n "$diff" ]; then
    [[ $diff =~ ^[A-Za-z0-9_./^~:-]+$ && $diff != -* && $diff != *...* ]] || { echo "conveyor: --diff \"$diff\" is not <base>..<head> or <sha> of the characters A-Z a-z 0-9 _ . / ^ ~ : -; no session started" >&2; return 2; }
    # Each side kept as its full SHA: a name moves before a queued scan starts.
    for x in "${diff%%..*}" "${diff#*..}"; do
      [[ -n $x && $x != -* ]] && w=$(git -C "$MAIN" rev-parse -q --verify "$x^{commit}" 2>/dev/null) && [ -n "$w" ] || { echo "conveyor: --diff \"$diff\": \"$x\" is not a commit of $MAIN; no session started" >&2; return 2; }
      pinned+=("$w")
    done
    [[ $diff == *..* ]] && diff=${pinned[0]}..${pinned[1]} || diff=${pinned[0]}
  fi
  [ -z "$area" ] || { [[ $area != /* && $area != -* && /$area/ != */../* && /$area/ != */./* && $area != *[$'\n\t']* ]] && git -C "$MAIN" cat-file -e "$sha:${area%/}" 2>/dev/null; } \
    || { echo "conveyor: --area \"$area\" is not a path of $BRANCH; no session started" >&2; return 2; }
  [[ -z $diffs || $diffs =~ ^(none|hotspots|all)$ ]] || { echo "conveyor: --diffs is none, hotspots or all, not \"$diffs\"; no session started" >&2; return 2; }
  if [ -n "$spec" ]; then tamodel "pattern scan" "$CLINAMES" "$spec" || return; else taseat || return; fi # lib/testdebug.sh
  if [ -z "$since$diff" ]; then
    w=$(jq -r 'objects | .watermarkSha | strings' "$TESTACTS/$PSSTORE" 2>/dev/null)
    if [[ $w =~ ^[0-9a-f]{40,64}$ ]] && git -C "$MAIN" cat-file -e "$w^{commit}" 2>/dev/null; then since=$w; else since=all; fi
  fi
  id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  mkdir -p "$TESTACTS" || { echo "conveyor: the test actions' folder could not be made; no session started" >&2; return 1; }
  taput "$TESTACTS/$id.json" "$(jq -cn --arg id "$id" --arg p "$REPO" --arg t "$(clock)" --arg c "$cli" --arg m "$model" --arg e "$effort" --argjson l "$TESTACTION_TIMEOUT" \
    --argjson q "${EPOCHREALTIME/[.,]/}" --arg h "$sha" --arg s "$since" --arg a "${area%/}" --arg d "$diff" --arg ds "${diffs:-hotspots}" 'def opt: if . == "" then null else . end;
    {id: $id, action: "pattern-scan", file: null, project: $p, commit: $h, start: $t, end: null, state: "queued", asked: $q, cli: $c, model: $m, effort: $e,
      limit: $l, verdict: null, mode: (if $d == "" then "history" else "diff" end), since: ($s | opt), area: ($a | opt), diffSpec: ($d | opt), diffs: $ds,
      patterns: null, cards: null, skipped: null}')" \
    || { echo "conveyor: the record of the test action could not be written; no session started" >&2; return 1; }
  taask "$id"
}

# A pattern scan's start (tastart(), which holds the queue's lock: commitaudit.py holds no descriptor of it): the
# dossier in $TESTACTS/<id>.facts and the commits it read (its --shas) in $TESTACTS/<id>.shas, and tastart()'s p (the
# prompt). A dossier that cannot be made fails the action, with why (return 1).
# shellcheck disable=SC2034,SC2154 # p: tastart()'s prompt, which it gives tarun(); r: tastart()'s record
psfacts() { # <id>
  local f=$TESTACTS/$1 since area diff diffs head args=() rng out
  jqget "$r" since since area area diffSpec diff diffs diffs commit head || { tafail "$1" "the record of the scan does not read"; return 1; }
  # A history scan reads up to the record's commit, the one its read-only copy of main holds (tastart()).
  [ "$diff" = null ] && args=(--since "$since" --head "$head") || args=(--diff "$diff")
  [ "$area" = null ] || args+=(--area "$area")
  out=$(python3 "$CODE/tools/commitaudit.py" --repo "$MAIN" "${args[@]}" --diffs "$diffs" --shas "$f.shas" --out "$f.facts" 2>&1 < /dev/null 8>&- {TALOCK}>&-) \
    || { tafail "$1" "the dossier of the commits could not be made: ${out:0:300}"; return 1; }
  rng=$(jq -r '.range | strings' "$f.facts" 2>/dev/null)
  p=$PSASK$'\n\n'"Commits scanned: $rng. A card cites $(psmin "$r") commit$([ "$(psmin "$r")" = 1 ] || echo s) of them or more in PROOF."$'\n\n'"The dossier:"$'\n'"$(cat "$f.facts")"
}
# How many commits of the range a card's PROOF cites at the least: 1 for a scan of one commit (--diff <sha>), else 2.
psmin() { if jq -e '.mode == "diff" and (.diffSpec | strings | contains("..") | not)' <<<"$1" > /dev/null 2>&1; then echo 1; else echo 2; fi; } # <the record>

# The proposals of a scan's text (tarun(), at its end, through psend()): {patterns: [{id, tier, severity, summary,
# target, signature, baselinePerWeek}], cards: [{n, title, pattern, tier, target, proof, body}], skipped: [{line, why}]},
# read as an allowlist. A PATTERN line reads when it has its 7 fields, none with a |: an id of lower-case letters,
# digits and hyphens (one PATTERN of an id), a tier of PSTIERS, a severity P0 to P3, a target that is a path in the
# repository in its one spelling (no . or .. part, no // and no / at its end), a signature id or none (null), a number
# per week and a summary; the first PSMAXPATTERNS that read are kept. A CARD block (numbered from 1 in the order of its
# CARD lines) reads when it ends with END CARD and has a title, one FOR line that names a kept pattern (whose tier and
# target it takes), one PROOF line of commit SHAs of which at least psmin() are commits of the range
# ($TESTACTS/<id>.shas; a SHA of none, or of more than one, does not count), and a text; when its target is
# PSCARDCORE (in any case: a file system of macOS names the same file so), the dossier's defenses.cardCoreWords is under
# PSCARDCOREMAX (a dossier with none refuses it); its title and text name no person, email, link or handle
# (pitfallnamed()) and hold nothing the privacy check refuses, as a home path or a token (privwords(), lib/issues.sh,
# as gh_write() checks an issue), and its text passes issueform(). The first PSMAXCARDS cards that read are kept. Each line or block that does not read is left out and named in skipped by
# its line in the text (a PROOF that cites too few commits, by its PROOF line), with why. A line may start with the
# marks of a list, quote, heading or emphasis.
PSPARSE='def tag: sub("^[\\s*`_>#-]+"; "") | sub("[\\s*`_]+$"; "");
  def skip($l; $w): .skipped += [{line: $l, why: $w}];
  def trimmed: until(length == 0 or (.[0] | test("\\S")); .[1:]) | until(length == 0 or (.[-1] | test("\\S")); .[:-1]);
  def bad($l; $w): if .cur.bad == null then .cur.bad = {line: $l, why: $w} else . end;
  def unended: skip(.cur.line; "CARD \(.cur.n) has no END CARD line") | .cur = null;
  def ended: .cur as $c | .cur = null
    | if $c.bad != null then skip($c.bad.line; "CARD \($c.n): \($c.bad.why)")
      elif $c.title == "" then skip($c.line; "CARD \($c.n) has no title")
      elif $c.for == null then skip($c.line; "CARD \($c.n) has no FOR line")
      elif $c.proof == null then skip($c.line; "CARD \($c.n) has no PROOF line")
      elif ($c.body | trimmed) == [] then skip($c.line; "CARD \($c.n) has no text")
      else .cards += [$c | {n, line, title, for, proof, proofLine, body: (.body | trimmed | join("\n"))}] end;
  def field($s; $l; $raw):
    if ($s | startswith("FOR:")) then
      if .cur.for != null then bad($l; "a second FOR line")
      else ([$s | capture("^FOR:\\s*(?<p>[a-z0-9][a-z0-9-]{0,63})$")][0]) as $m
        | if $m == null then bad($l; "FOR is not the id of a pattern") else .cur.for = $m.p end end
    elif ($s | startswith("PROOF:")) then
      if .cur.proof != null then bad($l; "a second PROOF line")
      else [$s | sub("^PROOF:"; "") | splits("[\\s,]+") | select(. != "") | ascii_downcase] as $t
        | if $t == [] or any($t[]; test("^[0-9a-f]{7,64}$") | not) then bad($l; "PROOF is not commit SHAs, comma-separated")
          else .cur.proof = $t | .cur.proofLine = $l end end
    else .cur.body += [$raw] end;
  def pattern($s; $l):
    ([$s | capture("^PATTERN:\\s*(?<id>[^|]*?)\\s*\\|\\s*(?<tier>[^|]*?)\\s*\\|\\s*(?<severity>[^|]*?)\\s*\\|\\s*(?<target>[^|]*?)\\s*\\|\\s*(?<signature>[^|]*?)\\s*\\|\\s*(?<per>[^|]*?)\\s*\\|\\s*(?<summary>[^|]*?)$")][0]
      | if . == null then null else map_values(gsub("`"; "")) end) as $m
    | if $m == null or any($m[]; . == "") then skip($l; "PATTERN does not read as PATTERN: <id> | <tier> | <severity> | <target> | <signature> | <per week> | <summary>")
      elif ($m.id | test("^[a-z0-9][a-z0-9-]{0,63}$") | not) then skip($l; "PATTERN id \"\($m.id)\" is not lower-case letters, digits and hyphens")
      elif ($tiers | index($m.tier)) == null then skip($l; "PATTERN \($m.id) has the tier \($m.tier), not one of \($tiers | join(", "))")
      elif ($m.severity | test("^P[0-3]$") | not) then skip($l; "PATTERN \($m.id) has the severity \($m.severity), not P0 to P3")
      elif ($m.target | test("^[A-Za-z0-9_.][A-Za-z0-9_./-]*$") | not) or ("/\($m.target)/" | test("/\\.\\.?/|//")) then skip($l; "PATTERN \($m.id) has the target \($m.target), not a path in the repository")
      elif ($m.signature | test("^([a-z0-9][a-z0-9-]{0,63}|none)$") | not) then skip($l; "PATTERN \($m.id) has the signature \($m.signature), not an id or none")
      elif ($m.per | test("^[0-9]{1,4}(\\.[0-9]+)?$") | not) then skip($l; "PATTERN \($m.id) has \($m.per) per week, not a number")
      elif any(.patterns[]; .id == $m.id) then skip($l; "a second PATTERN \($m.id)")
      elif (.patterns | length) >= $maxp then skip($l; "PATTERN \($m.id) is over the limit of \($maxp) patterns a scan")
      else .patterns += [{id: $m.id, tier: $m.tier, severity: $m.severity, summary: $m.summary, target: $m.target,
        signature: (if $m.signature == "none" then null else $m.signature end), baselinePerWeek: ($m.per | tonumber)}] end;
  [inputs] | to_entries
  | reduce .[] as {key: $i, value: $raw} ({patterns: [], cards: [], skipped: [], cur: null, n: 0};
      ($i + 1) as $l | ($raw | tag) as $s
      | if .cur != null and ($s | test("^(CARD|PATTERN):")) then unended else . end
      | if .cur != null then (if ($s | test("^END CARD$"; "i")) then ended else field($s; $l; $raw) end)
        elif ($s | startswith("PATTERN:")) then pattern($s; $l)
        elif ($s | startswith("CARD:")) then .n += 1 | .cur = {n: .n, line: $l, title: ($s | sub("^CARD:\\s*"; "")), for: null, proof: null, proofLine: null, body: [], bad: null}
        elif ($s | test("^(FOR|PROOF):")) or ($s | test("^END CARD$"; "i")) then skip($l; "\($s | sub(":.*"; "")) is outside a CARD block")
        else . end)
  | if .cur != null then unended else . end
  # Each card that read, held to its pattern, the commits of the range and the cap of the core card rules.
  | .patterns as $ps
  | reduce .cards[] as $c (.cards = [];
      (first($ps[] | select(.id == $c.for)) // null) as $p
      | [$c.proof[] as $t | [$shas[] | select(startswith($t))] | select(length == 1) | .[0]] as $ok | ($ok | unique) as $ok
      | if $p == null then skip($c.line; "CARD \($c.n) is for the pattern \($c.for), which no PATTERN line that was kept gives")
        elif ($ok | length) < $min then skip($c.proofLine; "CARD \($c.n) cites \($ok | length) commit\(if ($ok | length) == 1 then "" else "s" end) of the scanned range in PROOF, fewer than \($min)")
        elif ($p.target | ascii_downcase) == ($core | ascii_downcase) and (($ccw | type) != "number" or $ccw >= $coremax) then skip($c.line; "CARD \($c.n) adds to \($core), which has \($ccw // "an unknown number of") words: \($coremax) or more")
        else .cards += [$c | {n, line, title, pattern: $p.id, tier: $p.tier, target: $p.target, proof: $ok, body}] end)
  | {patterns, cards, skipped}'
psparse() { # <text file> <the record>
  local id f plan ccw n t b why x bad='{}'
  id=$(jq -r '.id | strings' <<<"$2") && [[ $id =~ ^[0-9a-f]{12}$ ]] || return 1
  f=$TESTACTS/$id
  ccw=$(jq -c '.defenses.cardCoreWords | numbers' "$f.facts" 2>/dev/null) && [ -n "$ccw" ] || ccw=null
  plan=$(jq -Rnc --argjson tiers "$PSTIERS" --argjson min "$(psmin "$2")" --argjson ccw "$ccw" --argjson maxp "$PSMAXPATTERNS" --arg core "$PSCARDCORE" --argjson coremax "$PSCARDCOREMAX" \
    --slurpfile shas <(jq -Rc 'select(test("^[0-9a-f]{40,64}$"))' "$f.shas" 2>/dev/null) "$PSPARSE" "$1") || return
  # A card whose text issueform() refuses (gh_write() files no such issue), whose title or text names a person, an
  # email, a link or a handle (pitfallnamed()), or holds what the privacy check refuses (privwords(): the name of its
  # first hit, never the text) is left out, named by its CARD line; one that cannot be checked is refused too.
  while IFS=$'\t' read -r n x t b; do
    t=$(jq -r . <<<"$t") b=$(jq -r . <<<"$b")
    if ! why=$(issueform "$b"); then
      [ "$why" = "$ISSUEFORM_WHY" ] && why="CARD $n has no ## Done when section with an item" || why="CARD $n: ${why#Not run: }"
    elif ! why=$(pitfallnamed "$t"$'\n'"$b"); then why="CARD $n could not be checked for names"
    elif [ -n "$why" ]; then why="CARD $n names a person, an email, a link or a handle"
    elif ! why=$(privwords "$t"$'\n'"$b"); then why="CARD $n could not be checked for private data"
    elif [ -n "$why" ]; then why="CARD $n holds a ${why%%$'\t'*}, which the privacy check refuses"
    else continue; fi
    bad=$(jq -c --arg n "$n" --argjson l "$x" --arg w "$why" '.[$n] = {line: $l, why: $w}' <<<"$bad")
  done < <(jq -r '.cards[] | "\(.n)\t\(.line)\t\(.title | tojson)\t\(.body | tojson)"' <<<"$plan")
  jq -c --argjson bad "$bad" --argjson maxc "$PSMAXCARDS" '.skipped += [.cards[] | $bad[.n | tostring] // empty]
    | .cards |= map(select($bad[.n | tostring] == null))
    | .skipped += [.cards[$maxc:][] | {line, why: "CARD \(.n) is over the limit of \($maxc) cards a scan"}]
    | .cards |= (.[:$maxc] | map(del(.line))) | .skipped |= sort_by(.line)' <<<"$plan"
}

# A scan's end (tarun()): its proposals (psparse()), and, when it ended done, its patterns kept in the store
# (psstore()). A scan that ended another way keeps what its text gives, or none when it does not read. A done one
# whose text does not read, or whose store cannot be written, prints why and fails: tarun() fails it, and the
# watermark does not pass commits that no scan read.
psend() { # <text file> <the record> <state>
  local hv
  if ! hv=$(psparse "$1" "$2"); then
    [ "$3" = "done" ] || { echo '{"patterns": [], "cards": [], "skipped": []}'; return 0; }
    echo "the text of the scan could not be read"; return 1
  fi
  [ "$3" != "done" ] || psstore "$2" "$hv" || { echo "the patterns of the scan could not be kept in $TESTACTS/$PSSTORE"; return 1; }
  printf '%s\n' "$hv"
}

# The store ($TESTACTS/patterns.json), read and written whole under its lock ($TESTACTS/patterns.lock), so two scans
# that end at once, or a scan and a later command that changes a pattern's status, never write over what the other
# kept: lastScanId and lastScanAt are this scan's; a pattern of a new id is added as proposed, and one of an id the
# store has is written again only while it is proposed (a filed, landed or dismissed one keeps its own). watermarkSha
# moves to the dossier's headSha only after a history scan of every file (no --area) that read each commit no scan had
# read: its dossier's range is all, or <from>..<head> where from is the watermark or a commit before it (a range of
# the last N days, or from a later commit, or one from a commit with no watermark to hold it to, leaves it). And only
# forward: never to a commit that does not hold the one it names (one that is no longer a commit is passed). A store
# that does not read (PSSTOREOK) is left as it is, and nothing is written (return 1).
psstore() { # <the record> <its proposals>
  local id f=$TESTACTS/$PSSTORE lock cur new head rng from='' old adv='' rc=1
  id=$(jq -r '.id | strings' <<<"$1") || return 1
  head=$(jq -r '.headSha | strings' "$TESTACTS/$id.facts" 2>/dev/null) rng=$(jq -r '.range | strings' "$TESTACTS/$id.facts" 2>/dev/null)
  if jq -e '.mode == "history" and .area == null' <<<"$1" > /dev/null 2>&1 && [[ $head =~ ^[0-9a-f]{40,64}$ ]]; then
    if [ "$rng" = all ]; then adv=$head; elif [[ $rng == *"..$head" && ${rng%..*} =~ ^[0-9a-f]{40,64}$ ]]; then adv=$head from=${rng%..*}; fi
  fi
  { exec {lock}>>"$TESTACTS/$PSLOCK"; } 2>/dev/null && flock "$lock" || return 1
  if [ ! -e "$f" ]; then cur='{"watermarkSha": null, "lastScanId": null, "lastScanAt": null, "patterns": []}'
  else cur=$(jq -cse "$PSSTOREOK" "$f" 2>/dev/null) || cur=''; fi
  if [ -n "$cur" ]; then
    old=$(jq -r '.watermarkSha | strings' <<<"$cur")
    [ -z "$from" ] || { [ -n "$old" ] && git -C "$MAIN" merge-base --is-ancestor "$from" "$old" 2>/dev/null; } || adv=''
    [ -z "$adv" ] || [ -z "$old" ] || ! git -C "$MAIN" cat-file -e "$old^{commit}" 2>/dev/null || git -C "$MAIN" merge-base --is-ancestor "$old" "$adv" 2>/dev/null || adv=''
    new=$(jq -c --argjson p "$2" --arg id "$id" --arg t "$(clock)" --arg w "$adv" --argjson area "$(jq -c '.area | if type == "string" then . else null end' <<<"$1" 2>/dev/null || echo null)" \
      '.lastScanId = $id | .lastScanAt = $t | (if $w != "" then .watermarkSha = $w else . end)
      | reduce $p.patterns[] as $n (.; (.patterns | map(.id) | index($n.id)) as $i
          | ($n | {id, tier, severity, summary, target, signature, area: $area, baselinePerWeek, status: "proposed", dismissReason: null, filedIssue: null, landedSha: null, afterPerWeek: null}) as $x
          | if $i == null then .patterns += [$x] elif .patterns[$i].status == "proposed" then .patterns[$i] = $x else . end)' <<<"$cur") \
      && taput "$f" "$new" && rc=0
  fi
  exec {lock}>&-
  return "$rc"
}

# The kind check of `testaction pattern-scan stop <id>` (commands/testaction.sh), before tastop(): it stops a pattern
# scan and refuses any other action (exit 2), with nothing stopped.
psstopok() { # <id>
  [[ $1 =~ ^[0-9a-f]{12}$ ]] && [ "$(jq -r 'objects | .action' "$TESTACTS/$1.json" 2>/dev/null)" = pattern-scan ] \
    || { echo "conveyor: there is no pattern scan $1; nothing stopped" >&2; return 2; }
}

# The snapshot's projection of the scans, all of it from the store (psstore()), whose lastScanId is the scan that wrote
# it last, so the scan and the store's keys are one scan's: {scan: the record of lastScanId when it is a pattern scan
# that ended done, {id, start, end, commit, cli, model, effort, mode, since, area, diffSpec, diffs, patterns, cards,
# skipped}, else null; watermarkSha, lastScanId, lastScanAt and patterns}; null when the store has no lastScanId, or
# is not there or does not read.
pssnap() {
  local s=null w id
  w=$(jq -cs "$PSSTOREOK"' | {watermarkSha, lastScanId, lastScanAt, patterns}' "$TESTACTS/$PSSTORE" 2>/dev/null) && [ -n "$w" ] || { echo null; return; }
  id=$(jq -r '.lastScanId | strings' <<<"$w")
  [[ $id =~ ^[0-9a-f]{12}$ ]] || { echo null; return; }
  s=$(jq -cs --arg id "$id" 'if length == 1 then .[0] else null end | objects | select(.id == $id and .action == "pattern-scan" and .state == "done")
    | {id, start, end, commit, cli, model, effort, mode, since, area, diffSpec, diffs,
      patterns: (.patterns // []), cards: (.cards // []), skipped: (.skipped // [])}' "$TESTACTS/$id.json" 2>/dev/null) && [ -n "$s" ] || s=null
  jq -cn --argjson s "$s" --argjson w "$w" '{scan: $s} + $w'
}
