# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh testaction pattern-scan [--since <sha|tag|Nd|all>] [--area <path>] [--diff <spec>] [--diffs
# <none|hotspots|all>] [--source <commits|selfheals|both>] [--model <cli>:<model>:<effort>]` (README.md, Test actions): headless sessions that read the
# bug classes of the project's git history and proposes tiered prevention cards. It is a test action as a suite plan
# is (lib/suiteplan.sh): queued and started by taqueue(), run by tarun() with the judge's tools and read-only copy of
# main (tastart()), text file, time limit and stop (tastop(), by `testaction pattern-scan stop <id>`, which refuses any
# other action). Its model is the Tests seat (taseat(), lib/testdebug.sh), or --model for that run alone. At its start
# (psfacts()) tools/commitaudit.py writes the dossier of the range to $TESTACTS/<id>.facts, and the commits it read
# to $TESTACTS/<id>.shas, which a card's PROOF is checked against. Its record ($TESTACTS/<id>.json) has action
# "pattern-scan", file null, mode (history, or diff with --diff), since, area, diffSpec, diffs and source; at its end,
# the PATTERN lines, CARD blocks and self-heal triage lines of its text (psparse()): patterns, cards, skipped,
# promoteHarm, dropStale and clusterBatches. The scan reads the self-heals lists, and never changes them. A scan that ended done keeps its
# patterns in $TESTACTS/patterns.json (psstore()), and pssnap() gives the store, with the scan running and the newest done, for the snapshot's
# tests.patternScan (lib/snapshot.sh; pylib/snapshot/suite.py psnap() makes the same). `conveyor.sh pattern-scan file
# <id>` files a scan's cards (psfile()), and `conveyor.sh pattern-scan dismiss <id> <pattern id> --why <reason>` sets
# one of its patterns dismissed (psdismiss()), each in the store (psmark()).
. "${BASH_SOURCE[0]%/*}/issueform.sh" || return 1 # issueform(), which a card's text passes to be kept (psparse())
. "${BASH_SOURCE[0]%/*}/pitfalls.sh" || return 1  # pitfallnamed(), which a card's text passes to be kept (psparse())

# The six tiers of a prevention, cheapest to hold first.
PSTIERS='["LINT", "AREA-RULE", "BRIEF-HINT", "TEST-INVARIANT", "REFACTOR", "RULE-AUDIT"]'
# Limits on cards per Board request, known patterns per page and words in the core card rules.
PSFILEMAX=15 PSMAXKNOWN=100 PSCARDCORE=conveyor/rules/card-core.md PSCARDCOREMAX=2560
# The patterns store: {watermarkSha, lastScanId, lastScanAt, patterns: [{id, tier, severity, summary, target,
# signature, match, matchGlob (a LINT pattern's MATCH that its test matched, psmatches()), area, baselinePerWeek,
# status (proposed, filed, landed, dismissed or closed), dismissReason, closedReason, closedAt (pslost()), writtenAt (the time a scan last wrote a proposed one, psstore()), filedIssue, filedIssues, filedEvidence: [{ref, signature, match, matchGlob, baselinePerWeek,
# healIds, area}], landedSha, afterPerWeek (the old rate, which no scan writes now), before, after
# ({hits, exposed}), outcome, signatureKnown (true for a matched match), healIds, baselineHealsPerWeek, afterHealsPerWeek}]}, written whole under
# its lock (psstore()). PSSTOREOK, of the file read whole (jq -s): the store when it reads, one object whose patterns
# are objects, each with an id; else nothing (psstore() and pssnap() read it so). PSSTOREONE, its first part: one
# object with a list of patterns, else nothing (willcheck(), lib/willcheck.sh, checks each pattern itself).
PSSTORE=patterns.json PSLOCK=patterns.lock
PSSTOREONE='if length == 1 then .[0] else null end | objects | select(.patterns | type == "array")'
PSSTOREOK="$PSSTOREONE"' | select(.patterns | all(.[]; type == "object" and (.id | type) == "string"))'
# The store before any scan wrote it; a pattern of a scan's proposals as the store first keeps it, proposed.
PSEMPTY='{"watermarkSha": null, "lastScanId": null, "lastScanAt": null, "patterns": []}'
PSENTRY='def psentry($area): {id, tier, severity, summary, target, signature, match: ((.match | strings) // null), matchGlob: ((.matchGlob | strings) // null), area: $area, baselinePerWeek, status: "proposed", dismissReason: null, closedReason: null, closedAt: null, filedIssue: null, filedIssues: [], filedEvidence: [], landedSha: null, afterPerWeek: null, signatureKnown: (if (.match | type) == "string" then true else null end),
  healIds: ((.healIds | arrays) // []), baselineHealsPerWeek: null, afterHealsPerWeek: null};'
# Shared jq helpers for psmark() and ca_mark(): parse a #<n> ref as a number (else keep the card id), and append a
# ref to .filedIssues (also folding a legacy .filedIssue) without duplicates.
PSMARK='def psref: if test("^#[0-9]+$") then .[1:] | tonumber else . end;
  def psaddissue($r): reduce (((.filedIssues | arrays) // [])[], (.filedIssue | values), $r) as $x ([]; if any(.[]; . == $x) then . else . + [$x] end);'

# What the session is asked. The proposals are read from its PATTERN lines and CARD blocks (psparse()).
PSASK="You find the classes of bugs that come back in this project, and propose how to stop each one. Below is the dossier of the commits you scan, read from the git history (no test was run): the review findings and their severity, the files where findings come in bursts (cascades), the diff signatures that bug commits share, the hotspot files and the rules and lint commands the project has now (defenses). Read the repository as you need. Read the commits' diffs and messages before you name a cause. Change nothing: do not write or edit a file, do not file an issue, do not change any state. Give a pattern only when you can propose a card that prevents it, and give one card or more for each pattern. A file that only has many findings, with no prevention to propose, is not a pattern. Give your answer in two parts. First, each pattern on a line of its own:
PATTERN: <id> | <tier> | <severity> | <target> | <signature> | <per week> | <one-line summary>
The id is lower-case letters, digits and hyphens. The tier is one of LINT (a lint rule), AREA-RULE (a rule of one area), BRIEF-HINT (a hint in the build brief), TEST-INVARIANT (a test that holds an invariant), REFACTOR (a change of the code that removes the cause) or RULE-AUDIT (a rule to change or remove). When commits or self-heals repeat a reuse/SSOT violation (code bypassing or copying an existing canonical helper, parser, formatter or UI primitive) that a deterministic check can reliably detect, prefer proposing a LINT pattern and card (through the project's linter config, ast-grep or a pack lint command) banning the raw or duplicate pattern and naming the canonical replacement, while keeping the other tiers for patterns a lint check cannot reliably detect. The severity is P0, P1, P2 or P3. The target is the path in the repository of the file that the prevention changes. The signature is the id of the diff signature of the dossier that finds it, or none. The per week is how many bug commits of the pattern come each week, a number. The fields hold no |. On the line under a PATTERN line of the tier LINT whose signature is none, you may give the code that the lint must find:
MATCH: <a file glob, or *> | <a Python regular expression>
The line is cut at its first |, so the expression may hold |. It is at most 200 characters. It is tested on the commits that the pattern's cards cite in PROOF: it must fit a line that a fix commit removed, or a line that another commit added, in 2 or more of them, and 5% or less of the lines of its files now. Files under a folder named fixtures, and test files (unless the glob fits only test files), are not read. Then each card that adds a prevention, as a block of its own lines (a pattern that no card names is left out):
CARD: <the title, one line>
FOR: <the id of its pattern>
PROOF: <the SHAs of the commits of the range that show the pattern, comma-separated>
RULE: <what the card makes sessions do or not do, as one sentence>
<the text of the issue: what to change and why, and a ## Done when section>
END CARD
Give a card for each pattern worth preventing. Give no card for any other pattern. Name no person, email address, link or home path in a card. Do not add to $PSCARDCORE when the dossier gives defenses.cardCoreWords of $PSCARDCOREMAX or more."
# The id of a self-heal (h or d, then 12 hexadecimal digits); the most ids of one CLUSTER-BATCH line.
PSHEALID='^[hd][0-9a-f]{12}$' PSMAXBATCH=25
# What a scan of the self-heals (--source selfheals or both) is asked too, after PSASK. The triage lines are read
# (psparse()) only with ids that the dossier's selfHeals gives.
PSASKHEALS="The dossier's selfHeals part reads the self-heals list of the project: the review findings kept to fix later. The id of a self-heal is h or d and 12 hexadecimal digits. A card's PROOF may cite the ids of the self-heals that the dossier gives, with the commits. Put first the patterns of the areas, files and families of the escalation radar in selfHeals.escalationRadar (self-heals that were moved up to harm), before P3 cleanup. Then give each triage of a self-heal on a line of its own, outside a CARD block:
PROMOTE-HARM: <self-heal id> | <severity> | <one-line reason>
DROP-STALE: <self-heal id> | <kind: missing-file, line-gone or duplicate> | <one-line reason>
CLUSTER-BATCH: <cluster id> | <area, or multi> | <count> | <self-heal ids, comma-separated> | <one-line root cause>
The severity is P0, P1, P2 or P3. The cluster id is lower-case letters, digits and hyphens. Cite only self-heal ids that the dossier gives, at most 25 in a CLUSTER-BATCH line. The fields hold no |. Change no self-heal: the owner acts on these lines."

# `testaction pattern-scan` (testaction()): the ask, kept as queued (taask()). Each flag is checked before anything
# starts, and one that does not read refuses the ask (exit 2): each flag once, with a value that is not empty; --since
# all, <N>d (N from 1 to 3650), or a SHA or tag of a commit (a SHA found among the objects, a tag under refs/tags; a
# branch is refused); --diff <base>..<head> or <sha>, of the characters [A-Za-z0-9_./^~:-], not from -, each side a
# commit (not with --since). The record keeps each SHA, tag and --diff side as the full SHA it names at the ask, and
# commit, main's head then: a scan that waits in the queue reads what was asked, never a name that moved; --area a path of $BRANCH; --diffs none,
# hotspots or all; --source commits, selfheals or both (both when it is not given, or commits with --diff); --model
# <cli>:<model>:<effort>, of a CLI the test actions run read-only (CLINAMES; tamodel()). Then
# the model: --model's, else the Tests seat (taseat()), which --model does not need. With neither --since nor --diff,
# the scan starts at the store's watermarkSha (psstore()) when it is a commit, else at all.
patternscan() { # [<flag> <value>]...
  local cli model effort since='' area='' diff='' diffs='' spec='' src='' seen=' ' sha id w x usage pinned=()
  usage='usage: conveyor.sh testaction pattern-scan [--since <sha|tag|Nd|all>] [--area <path>] [--diff <spec>] [--diffs <none|hotspots|all>] [--source <commits|selfheals|both>] [--model <cli>:<model>:<effort>]'
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] && [[ $1 =~ ^--(since|area|diff|diffs|source|model)$ ]] || { echo "$usage" >&2; return 2; }
    [[ $seen != *" $1 "* ]] || { echo "conveyor: $1 is given twice; no session started" >&2; return 2; }
    [ -n "$2" ] || { echo "conveyor: $1 has no value; no session started" >&2; return 2; }
    seen+="$1 "
    case $1 in --since) since=$2 ;; --area) area=$2 ;; --diff) diff=$2 ;; --diffs) diffs=$2 ;; --source) src=$2 ;; *) spec=$2 ;; esac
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
  [[ -z $src || $src =~ ^(commits|selfheals|both)$ ]] || { echo "conveyor: --source is commits, selfheals or both, not \"$src\"; no session started" >&2; return 2; }
  [ -n "$src" ] || { [ -n "$diff" ] && src=commits || src=both; }
  if [ -n "$spec" ]; then tamodel "pattern scan" "$CLINAMES" "$spec" || return; else taseat || return; fi # lib/testdebug.sh
  if [ -z "$since$diff" ]; then
    w=$(jq -r 'objects | .watermarkSha | strings' "$TESTACTS/$PSSTORE" 2>/dev/null)
    if [[ $w =~ ^[0-9a-f]{40,64}$ ]] && git -C "$MAIN" cat-file -e "$w^{commit}" 2>/dev/null; then since=$w; else since=all; fi
  fi
  id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  mkdir -p "$TESTACTS" || { echo "conveyor: the test actions' folder could not be made; no session started" >&2; return 1; }
  taput "$TESTACTS/$id.json" "$(jq -cn --arg resume "${continuation:-}" --arg id "$id" --arg p "$REPO" --arg t "$(clock)" --arg c "$cli" --arg m "$model" --arg e "$effort" --argjson l "$TESTACTION_TIMEOUT" \
    --argjson q "${EPOCHREALTIME/[.,]/}" --arg h "$sha" --arg s "$since" --arg a "${area%/}" --arg d "$diff" --arg ds "${diffs:-hotspots}" --arg src "$src" 'def opt: if . == "" then null else . end;
    {id: $id, action: "pattern-scan", file: null, project: $p, commit: $h, start: $t, end: null, state: "queued", asked: $q, cli: $c, model: $m, effort: $e,
      limit: $l, verdict: null, mode: (if $d == "" then "history" else "diff" end), since: ($s | opt), area: ($a | opt), diffSpec: ($d | opt), diffs: $ds,
      source: $src, patterns: null, cards: null, skipped: null, promoteHarm: null, dropStale: null, clusterBatches: null, closed: null}
    + (if $resume=="" then {} else {continueId:$resume} end)')" \
    || { echo "conveyor: the record of the test action could not be written; no session started" >&2; return 1; }
  taask "$id"
}

# A pattern scan's start (tastart(), which holds the queue's lock: commitaudit.py holds no descriptor of it): the
# dossier in $TESTACTS/<id>.facts and the commits it read (its --shas) in $TESTACTS/<id>.shas, and tastart()'s p (the
# prompt, which names the dismissed patterns and the store's proposed, filed and closed ones, and, for a scan of the self-heals, PSASKHEALS and the dossier's
# selfHeals.escalationRadar). commitaudit.py reads the record's source (commits for a record with none) and the state
# folder (--state), read only. The store's landed patterns, with their healIds, go to $TESTACTS/<id>.landed
# (commitaudit.py --landed), and the ids of the known patterns the prompt names to $TESTACTS/<id>.known (psstore()). A dossier that cannot be made fails the action, with why (return 1).
# shellcheck disable=SC2034,SC2154 # p: tastart()'s prompt, which it gives tarun(); r: tastart()'s record
psfacts() { # <id>
  local f=$TESTACTS/$1 since area diff diffs head src args=() out st
  local psid='select(.id | test("^[a-z0-9][a-z0-9-]{0,63}$"))'
  jqget "$r" since since area area diffSpec diff diffs diffs commit head source src || { tafail "$1" "the record of the scan does not read"; return 1; }
  # A history scan reads up to the record's commit, the one its read-only copy of main holds (tastart()).
  [ "$diff" = null ] && args=(--since "$since" --head "$head") || args=(--diff "$diff")
  [ "$area" = null ] || args+=(--area "$area")
  # The self-heals of the state folder, read only (a record asked before --source is a scan of the commits alone).
  [[ $src =~ ^(commits|selfheals|both)$ ]] || src=commits
  args+=(--source "$src" --state "${STATE%/*}" --prompt)
  # The filed patterns whose cards landed since the last scan are set landed first (psland()).
  psland
  # Keep all topics in the review copy for lookup, and page their summaries alongside evidence.
  st=$PSEMPTY
  if [ -e "$TESTACTS/$PSSTORE" ]; then
    st=$(jq -cse "$PSSTOREOK" "$TESTACTS/$PSSTORE") || { tafail "$1" "the patterns store does not read"; return 1; }
  fi
  jq -c '{known: [.patterns[] | select(.status | IN("proposed", "filed")) | '"$psid"' | {id, tier, target, summary}],
    closed: [.patterns[] | select(.status == "closed") | '"$psid"'] | sort_by(.closedAt) | map({id, tier, target, summary}),
    dismissed: [.patterns[] | select(.status == "dismissed") | '"$psid"' | .id]}' <<<"$st" > "$f.topics" &&
    jq -c '[.known[].id]' "$f.topics" > "$f.known" || { tafail "$1" "the known patterns could not be written"; return 1; }
  args+=(--topics "$f.topics" --topic-page "$PSMAXKNOWN")
  if [ "$diff" = null ]; then
    jq -c --arg hid "$PSHEALID" '[.patterns[] | select(.status == "landed" and (.landedSha | type) == "string")
      | {id, landedSha, signature, area, healIds: [.healIds | arrays | .[] | strings | select(test($hid))]}
        + if (.match | type) == "string" and (.matchGlob | type) == "string" then {match, matchGlob} else {} end]' <<<"$st" > "$f.landed" \
      || { tafail "$1" "the landed patterns could not be written to $f.landed"; return 1; }
    # A landed pattern's match counts no test file unless its glob fits test files only (TESTRX, names()).
    [ -n "${TESTRX:-}" ] || names > /dev/null 2>&1 || :
    args+=(--landed "$f.landed" --tests "${TESTRX:-}")
  fi
  out=$(python3 "$CODE/tools/commitaudit.py" --repo "$MAIN" "${args[@]}" --diffs "$diffs" --shas "$f.shas" --out "$f.facts" 2>&1 > "$f.pages" < /dev/null 8>&- {TALOCK}>&-) \
    || { tafail "$1" "the dossier of the commits could not be made: ${out:0:300}"; return 1; }
  local total key
  total=$(wc -l < "$f.pages") && (( total > 0 )) &&
    key=$({ jq -c '[.project,.commit,.since,.area,.diffSpec,.diffs,.source,.cli,.model,.effort]' <<<"$r" && cat "$f.pages" "$f.shas"; } | p_sha256) &&
    r=$(jq -c --arg k "$key" --argjson n "$total" --argjson c "$(jq .scannedCommits "$f.facts")" \
      '. + {checkpoint:$k, scannedCommits:$c, total:$n, reviewed:0, remaining:$n, activeWindow:null, partialReason:null, canContinue:false}' <<<"$r") &&
    IFS= read -r out < "$f.pages" && pswindow "$out" 1 || { tafail "$1" "the review windows could not be prepared"; return 1; }
}

pswindow() { # <page> <number>, sets p for tasess
  local psline='[.id, .tier, .target, .summary] | map(strings // "" | gsub("\\s+"; " ")) | join(" | ")'
  local out=$1 rng src known closed dis total
  jqget "$out" range rng || return
  jqget "$r" source src total total || return
  known=$(jq -r '.known[]? | '"$psline" <<<"$out") &&
    closed=$(jq -r '.closed[]? | '"$psline" <<<"$out") &&
    dis=$(jq -er --argjson limit "$PSMAXKNOWN" '.dismissed | arrays |
      if length > $limit then "all IDs in the dismissed list in topics.json" else join(", ") end' "$f.topics") || return
  p=$PSASK$'\n\n'"Commits scanned: $rng. A card cites $(psmin "$r") commit$([ "$(psmin "$r")" = 1 ] || echo s) of them or more in PROOF."
  # A scan of the commits alone is told PROOF cites only them; a scan of the self-heals is told (PSASKHEALS, below) it
  # may cite self-heal ids too. Bug: both were told, two rules that conflict.
  [ "$src" != commits ] || p+=" Cite in PROOF only commits of the scanned range."
  [ -z "$dis" ] || p+=" The owner dismissed these patterns as accepted limits: do not propose them, or a card for them, again: $dis."
  # Then the ask for a GONE line for each known pattern that no longer holds (issue 3258), which psstore() closes.
  [ -z "$known" ] || p+=$'\n\n'"These patterns are known. For the same topic, use the same id. Do not give a new id to a topic of this list. Each is <id> | <tier> | <target> | <summary>:"$'\n'"$known"$'\n'"For each known pattern that no longer holds (its target is gone, the part of the product it is for is turned off, or its counts are no longer true), give a line of its own, outside a CARD block: GONE: <id> | <one-line reason>"
  [ -z "$closed" ] || p+=$'\n\n'"These patterns were closed earlier. If the same topic comes back, use the same id. Do not give a new id to a topic of this list, and do not give GONE for it. Each is <id> | <tier> | <target> | <summary>:"$'\n'"$closed"
  [ "$src" = commits ] || p+=$'\n\n'"$PSASKHEALS"
  p+=$'\n\n'"Review window $2 of $total. Counts cover the full range. Look up related evidence in the read-only records (pages.jsonl, one JSON window per line, including ordered JSON fragments for oversized rows). Check topics.json and the earlier windows' proposals in reviewed.jsonl. Reuse the same id for the same topic. Never infer GONE from absence on a page."
  out=$(jq -c 'del(.known,.closed)' <<<"$out") || return
  p+=$'\n\n'"The dossier:"$'\n'"$out"
}
# The ids of the store's dismissed patterns, a JSON list ([] when there is no store); fails when the store does not
# read (PSSTOREOK). psfacts(), psparse() and `pattern-scan file` (psheld()) read them so.
psgone() {
  [ -e "$TESTACTS/$PSSTORE" ] || { echo '[]'; return 0; }
  jq -cse "$PSSTOREOK"' | [.patterns[] | select(.status == "dismissed") | .id] | unique' "$TESTACTS/$PSSTORE" 2>/dev/null
}
# The store's closed patterns (pslost()), {<id>: <closedReason>} ({} when there is no store); fails when the store does
# not read (PSSTOREOK). psheld() reads them so.
psclosed() {
  [ -e "$TESTACTS/$PSSTORE" ] || { echo '{}'; return 0; }
  jq -cse "$PSSTOREOK"' | [.patterns[] | select(.status == "closed") | {key: .id, value: ((.closedReason | strings) // "no reason given")}] | from_entries' "$TESTACTS/$PSSTORE" 2>/dev/null
}
# Why the cards <cards> (a JSON list of a scan's cards, each {n, pattern}) may not be filed, joined by "; ": the
# pattern of a card the owner dismissed (psgone()), or a scan closed (psclosed(), with its reason); nothing when each
# may. Fails when the store does not read. `pattern-scan file` (spfile(), lib/suiteplan.sh) checks the cards to file
# so before it files any, and each card again just before it files it.
psheld() { # <cards>
  local g c
  g=$(psgone) && c=$(psclosed) && [ -n "$g" ] && [ -n "$c" ] || return 1
  jq -r --slurpfile g <(printf '%s' "$g") --slurpfile c <(printf '%s' "$c") '$g[0] as $g | $c[0] as $c | [.[] | (.pattern | tostring) as $p
    | if $p | IN($g[]) then "card \(.n) is for the pattern \($p), which the owner dismissed"
      elif $c[$p] != null then "card \(.n) is for the pattern \($p), which a scan closed: \($c[$p])" else empty end] | join("; ")' <<<"$1"
}
# The check of one card or a JSON list of cards <card or cards> of `pattern-scan file` or `ssot-audit file` (via
# ca_cardok()) just before it is filed (spfile() in lib/suiteplan.sh or ca_filebatch() in lib/codeaudit.sh, of
# <what>, such as "pattern scan <id>" or "SSOT audit <id>"): the store's lock taken on the caller's pslockfd, which
# closes the one of the item before, and held until the next check or the caller's end; then <held fn> (default
# psheld) on the cards. So no scan closes or updates an entry and no dismissal or filing is written between this check
# and marking it filed, and the mark helper takes the lock no second time. Fails, with why on stderr, when a card may
# not be filed or the store's lock cannot be taken or its store does not read. Not run in a subshell: the lock is held
# on the caller's descriptor.
pscardok() { # <card or cards json> <what> [<store> <lock> <held fn> <label> <plural>]
  local out='' cards=$1 store=${3:-$PSSTORE} lock=${4:-$PSLOCK} held=${5:-psheld} label=${6:-} plural=${7:-cards}
  [[ $cards == \[* ]] || cards="[$cards]"
  [ -z "${pslockfd:-}" ] || exec {pslockfd}>&-
  pslockfd=''
  [[ $lock != */* ]] || mkdir -p "$TESTACTS/${lock%/*}" 2>/dev/null
  { exec {pslockfd}>>"$TESTACTS/$lock"; } 2>/dev/null && flock "$pslockfd" || out="the lock of $TESTACTS/$store could not be taken"
  [ -n "$out" ] || out=$("$held" "$cards") || out="$TESTACTS/$store does not read, so ${label:-card $(jq -r '.[0].n' <<<"$cards")} cannot be checked"
  [ -n "$out" ] || return 0
  echo "conveyor: the $2: $out: it and the $plural after it were not filed" >&2
  return 1
}
# Each filed pattern whose card landed, set landed in the store under its lock, as psmark() writes it: landedSha is the
# SHA of the newest landed line (by its time, then its card: step landed, result ok, a full SHA) of the card records of any of its filedIssues (or
# its filedIssue, in a store written before filedIssues), each an issue's number; or, for a card with no GitHub issue,
# of the Tests page's card it names ($TESTACTS/cards.json: its id, the card it started as, or one it was before). The
# pattern takes the signature, baselinePerWeek, healIds, area and match (the scan's) that filedEvidence keeps for the link of
# that landed line, so its counts before and after landedSha measure the card that landed over the area of that scan
# (evidence kept before it held the area keeps the pattern's), and with a match signatureKnown true (null with none, as
# psentry() sets it, which the next history scan sets). A pattern of a card that has not landed stays filed.
# The landed lines are those of the ended list (endedrecs(), lib/records.sh: a card the archive run moved out) and of
# the card records, each only while main (refs/heads/$BRANCH, which commitaudit.py measures) holds its commit
# (offmain(), lib/lane.sh): a landing off main sets nothing, and a pattern set landed at a commit main does not hold
# (by an engine before this rule) takes a landing on main as a filed one does. Bugs: a landing archived before the next scan was never
# seen, so its pattern stayed filed; a landing off main set the pattern landed at a commit no count is measured from,
# and its later landing on main was never read; a pattern filed by two scans of other areas paired one's baseline
# with the other's area; the landed lines, which grow with each archive run, went to jq as an argument, which Linux
# refuses over 128 KiB, so no pattern was set landed again (they go as files now). Card records, main or a store that
# do not read change nothing: the scan goes on with the store as it is.
# Also shared by ca_land() (lib/codeaudit.sh), passing its store, lock, validator, array key, status words and landing jq.
psland() { # [<store> <lock> <ok jq> <key> <filed> <landed> <apply jq>]
  local store=${1:-$PSSTORE} lockf=${2:-$PSLOCK} ok=${3:-$PSSTOREOK} key=${4:-patterns} stf=${5:-filed} stl=${6:-landed}
  local apply=${7:-'([.filedEvidence | arrays | .[] | objects | select(((.ref | type) == "number" and .ref == $x.issue) or ((.ref | type) == "string" and (tcids(.ref) | any(.[]; . == $x.card))))] | .[-1]) as $e | if $e == null then . else .signature = $e.signature | .baselinePerWeek = $e.baselinePerWeek | .healIds = $e.healIds | if $e | has("area") then .area = $e.area else . end | if $e | has("match") then .match = $e.match | .matchGlob = $e.matchGlob | .signatureKnown = (if ($e.match | type) == "string" then true else null end) else . end end'}
  local f=$TESTACTS/$store lock cur new lines tc b off
  [ -e "$f" ] || return 0
  lines=$({ endedrecs && echo && stdb ask lines cards; } 2>/dev/null | jq -cs '[.[] | objects | select(.step == "landed" and .result == "ok" and (.sha | type) == "string") | select(.sha | test("^[0-9a-f]{40,64}$"))]' 2>/dev/null) || return 0
  [ -n "$lines" ] && [ "$lines" != '[]' ] || return 0
  b=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) && [ -n "$b" ] || return 0
  tc=$(jq -c '[.cards | arrays | .[] | objects | {id, ids: ([.id, .card, (.was | arrays | .[])] | map(strings))}]' "${TACARDS:-$TESTACTS/cards.json}" 2>/dev/null) && [ -n "$tc" ] || tc='[]'
  { exec {lock}>>"$TESTACTS/$lockf"; } 2>/dev/null && flock "$lock" || return 0
  if cur=$(jq -cse "$ok" "$f" 2>/dev/null) \
    && off=$({ jq -r '.[].sha' <<<"$lines" && jq -r --arg k "$key" --arg sl "$stl" '.[$k][] | select(.status == $sl) | .landedSha | strings' <<<"$cur"; } | (cd "$MAIN" && offmain "$b")) \
    && new=$(jq -c --arg k "$key" --arg sf "$stf" --arg sl "$stl" --slurpfile l <(printf '%s\n' "$lines") --slurpfile tc <(printf '%s\n' "$tc") --rawfile off <(printf '%s' "$off") \
      '($off | split("\n") - [""]) as $off | $tc[0] as $tc | [$l[0][] | select(.sha | IN($off[]) | not)] as $l
      | def tcids($v): first($tc[] | select(.id == $v) | .ids) // [$v];
      .[$k] |= map(if .status != $sf and (.status != $sl or (.landedSha | IN($off[]) | not)) then . else
      [((.filedIssues | arrays) // [])[], .filedIssue] as $vs
      | [$vs[] | numbers] as $nums
      | [$vs[] | strings | tcids(.)[]] as $ids
      | [$l[] | select((.issue | IN($nums[])) or (.card | IN($ids[])))] as $m
      | if $m == [] then . else ($m | sort_by((.time | strings) // "", (.card | strings) // "") | .[-1]) as $x
        | .status = $sl | .landedSha = $x.sha | '"$apply"' end end)' <<<"$cur") && [ "$new" != "$cur" ]; then
    taput "$f" "$new"
  fi
  exec {lock}>&-
  return 0
}
# How many commits of the range a card's PROOF cites at the least: 1 for a scan of one commit (--diff <sha>), else 2.
psmin() { if jq -e '.mode == "diff" and (.diffSpec | strings | contains("..") | not)' <<<"$1" > /dev/null 2>&1; then echo 1; else echo 2; fi; } # <the record>

# The proposals of a scan's text (tarun(), at its end, through psend()): {patterns: [{id, tier, severity, summary,
# target, signature, baselinePerWeek, healIds, alsoFits (psmatches()), and match, matchGlob and matchProof when matched}], cards: [{n, title, pattern, tier, target, proof, rule, body, note}], skipped:
# [{line, why}], promoteHarm: [{id, severity, reason}], dropStale: [{id, kind, reason}], clusterBatches: [{id, area,
# count, ids, cause}]}, read as an allowlist. A known self-heal id is one of PSHEALID that the dossier's selfHeals
# gives (in promoteHarm, dropStale or a cluster's sampleIds). A PROMOTE-HARM line (<id> | <severity P0 to P3> |
# <reason>), a DROP-STALE line (<id> | <missing-file, line-gone or duplicate> | <reason>) and a CLUSTER-BATCH line
# (<cluster id> | <area> | <count> | <1 to PSMAXBATCH known ids, comma-separated, each once> | <cause>) read when each
# field is given and each id is known; one of each id or cluster id. A CLUSTER-BATCH area is multi or one of the area
# names of the dossier's selfHeals (its byArea, psparse()). A pattern's healIds are the self-heal ids its kept
# cards cite. A PATTERN line reads when it has its 7 fields, none with a |: an id of lower-case letters,
# digits and hyphens (one PATTERN of an id) that the owner has not dismissed (psgone()), a tier of PSTIERS, a severity P0 to P3, a target that is a path in the
# repository in its one spelling (no . or .. part, no // and no / at its end), the id of a diff signature that the
# dossier gives (its diffSignatures: one it does not give, such as a misspelling, is never measured once landed) or
# none (null), a number
# per week and a summary; only those that a kept card names
# (each other is skipped, "PATTERN <id> has no card", psparse()). A CARD block (numbered from 1 in the order of its
# CARD lines) reads when it ends with END CARD and has a title, one FOR line that names a kept pattern (whose tier and
# target it takes), one PROOF line of commit SHAs and self-heal ids of which at least psmin() are commits of the range
# ($TESTACTS/<id>.shas; a SHA of none, or of more than one, does not count) or known self-heal ids (an id of PSHEALID
# that is neither refuses the card), at most one RULE line with a sentence (rule, null with none; not part of the text,
# and its note: psnotes()), and a text (a line in a code block, as the one fence reader, pylib/fences.py, reads it, is
# text, as an example of a FOR, PROOF, RULE, CARD, END CARD, PATTERN, MATCH or triage line; outside a card it is left
# out; a scan's text that reader refuses keeps no card, each skipped with
# the refusal, which names the line); when its target is
# PSCARDCORE (in any case: a file system of macOS names the same file so), the dossier's defenses.cardCoreWords is under
# PSCARDCOREMAX (a dossier with none refuses it); its title and text pass psprivate() (no person, email, link, handle,
# home path or token), as does its RULE, and its text passes issueform(). Each line or block that does not read is left out and named in skipped by
# its line in the text (a PROOF that cites too few commits, by its PROOF line), with why. A line may start with the
# marks of a list, quote, heading or emphasis. A MATCH line (`MATCH: <glob> | <regular expression>`, cut at its first |)
# reads on the line under a kept PATTERN line (blank lines between) of the tier LINT with no signature, one a pattern;
# one under another tier or a signature is skipped with why, and its pattern keeps what it has. Its match is tested
# then (psmatches()). A GONE line (`GONE: <id> | <reason>`, outside a CARD block, where it is the card's text; one of an id; none
# from a text the fence reader refuses) adds {id, reason} to
# gone, the reason cut at 200 characters; psstore() reads it, and psend() leaves it out of the record. fenceRefused is
# the fence reader's refusal of the text (null when it read it), so psstore() closes no pattern as stale on a scan
# whose text the fence reader refused; psend() leaves it out of the record too.
PSPARSE='def lead: sub("^[\\s*`_>#-]+"; ""); def tag: lead | sub("[\\s*`_]+$"; "");
  def skip($l; $w): .skipped += [{line: $l, why: $w}];
  def trimmed: until(length == 0 or (.[0] | test("\\S")); .[1:]) | until(length == 0 or (.[-1] | test("\\S")); .[:-1]);
  def bad($l; $w): if .cur.bad == null then .cur.bad = {line: $l, why: $w} else . end;
  def unended: skip(.cur.line; "CARD \(.cur.n) has no END CARD line") | .cur = null;
  def ended: .cur as $c | .cur = null
    | if $fr != "" then skip($c.line; "CARD \($c.n): the fence reader cannot read the text of the scan (\($fr))")
      elif $c.bad != null then skip($c.bad.line; "CARD \($c.n): \($c.bad.why)")
      elif $c.title == "" then skip($c.line; "CARD \($c.n) has no title")
      elif $c.for == null then skip($c.line; "CARD \($c.n) has no FOR line")
      elif $c.proof == null then skip($c.line; "CARD \($c.n) has no PROOF line")
      elif ($c.body | trimmed) == [] then skip($c.line; "CARD \($c.n) has no text")
      else .cards += [$c | {n, line, title, for, proof, proofLine, rule, body: (.body | trimmed | join("\n"))}] end;
  def field($s; $l; $raw; $in):
    if $in then .cur.body += [$raw]
    elif ($s | startswith("FOR:")) then
      if .cur.for != null then bad($l; "a second FOR line")
      else ([$s | capture("^FOR:\\s*(?<p>[a-z0-9][a-z0-9-]{0,63})$")][0]) as $m
        | if $m == null then bad($l; "FOR is not the id of a pattern") else .cur.for = $m.p end end
    elif ($s | startswith("PROOF:")) then
      if .cur.proof != null then bad($l; "a second PROOF line")
      else [$s | sub("^PROOF:"; "") | splits("[\\s,]+") | select(. != "") | ascii_downcase] as $t
        | if $t == [] or any($t[]; test("^[0-9a-f]{7,64}$") or test($hid) | not) then bad($l; "PROOF is not commit SHAs or self-heal ids, comma-separated")
          else .cur.proof = $t | .cur.proofLine = $l end end
    elif ($s | startswith("RULE:")) then
      if .cur.rule != null then bad($l; "a second RULE line")
      else ($s | sub("^RULE:\\s*"; "")) as $r | if $r == "" then bad($l; "RULE has no sentence") else .cur.rule = $r end end
    else .cur.body += [$raw] end;
  def pattern($s; $l):
    ([$s | capture("^PATTERN:\\s*(?<id>[^|]*?)\\s*\\|\\s*(?<tier>[^|]*?)\\s*\\|\\s*(?<severity>[^|]*?)\\s*\\|\\s*(?<target>[^|]*?)\\s*\\|\\s*(?<signature>[^|]*?)\\s*\\|\\s*(?<per>[^|]*?)\\s*\\|\\s*(?<summary>[^|]*?)$")][0]
      | if . == null then null else map_values(gsub("`"; "")) end) as $m
    | if $m == null or any($m[]; . == "") then skip($l; "PATTERN does not read as PATTERN: <id> | <tier> | <severity> | <target> | <signature> | <per week> | <summary>")
      elif ($m.id | test("^[a-z0-9][a-z0-9-]{0,63}$") | not) then skip($l; "PATTERN id \"\($m.id)\" is not lower-case letters, digits and hyphens")
      elif ($gone | index($m.id)) != null then skip($l; "PATTERN \($m.id) was dismissed by the owner")
      elif ($tiers | index($m.tier)) == null then skip($l; "PATTERN \($m.id) has the tier \($m.tier), not one of \($tiers | join(", "))")
      elif ($m.severity | test("^P[0-3]$") | not) then skip($l; "PATTERN \($m.id) has the severity \($m.severity), not P0 to P3")
      elif ($m.target | test("^[A-Za-z0-9_.][A-Za-z0-9_./-]*$") | not) or ("/\($m.target)/" | test("/\\.\\.?/|//")) then skip($l; "PATTERN \($m.id) has the target \($m.target), not a path in the repository")
      elif ($m.signature | test("^([a-z0-9][a-z0-9-]{0,63}|none)$") | not) then skip($l; "PATTERN \($m.id) has the signature \($m.signature), not an id or none")
      elif $m.signature != "none" and ($sigs | index($m.signature)) == null then skip($l; "PATTERN \($m.id) has the signature \($m.signature), which no diff signature of the dossier gives")
      elif ($m.per | test("^[0-9]{1,4}(\\.[0-9]+)?$") | not) then skip($l; "PATTERN \($m.id) has \($m.per) per week, not a number")
      elif any(.patterns[]; .id == $m.id) then skip($l; "a second PATTERN \($m.id)")
      else .patterns += [{id: $m.id, tier: $m.tier, severity: $m.severity, summary: $m.summary, target: $m.target,
        signature: (if $m.signature == "none" then null else $m.signature end), baselinePerWeek: ($m.per | tonumber), line: $l}] end;
  # A MATCH line, read from the raw line less its leading marks (tag would cut a regular expression that ends in * or
  # _), cut at its first |; .last is the id of the pattern of the PATTERN line above it, false when that line was not
  # kept, null when there is none.
  def match($r; $l):
    ([$r | lead | sub("\\s+$"; "") | capture("^MATCH:\\s*(?<glob>[^|]*?)\\s*\\|\\s*(?<rx>.*)$")][0]) as $m | .last as $p
    | (if ($p | type) == "string" then first(.patterns[] | select(.id == $p)) else null end) as $q
    | if $p == null then skip($l; "MATCH is not on the line under a PATTERN line")
      elif $p == false then skip($l; "MATCH is under a PATTERN line that was not kept")
      elif $m == null or $m.glob == "" or $m.rx == "" then skip($l; "MATCH of PATTERN \($p) does not read as MATCH: <glob> | <regular expression>")
      elif $q.tier != "LINT" then skip($l; "MATCH of PATTERN \($p) is skipped: only a LINT pattern takes one, not one of the tier \($q.tier)")
      elif $q.signature != null then skip($l; "MATCH of PATTERN \($p) is skipped: the pattern has the fixed signature \($q.signature)")
      elif $q.match != null then skip($l; "a second MATCH of PATTERN \($p)")
      else .patterns |= map(if .id == $p then . + {match: $m.rx, matchGlob: $m.glob, matchLine: $l} else . end) end;
  def count($w): "\(.) \($w)\(if . == 1 then "" else "s" end)";
  def known($x): ($x | test($hid)) and ($heals | index($x)) != null;
  def triage($s; $l):
    ($s | capture("^(?<k>[A-Z-]+):") | .k) as $k
    | [$s | sub("^[A-Z-]+:"; "") | splits("\\|") | gsub("`"; "") | sub("^\\s+"; "") | sub("\\s+$"; "")] as $f
    | {"PROMOTE-HARM": "<id> | <severity> | <reason>", "DROP-STALE": "<id> | <kind> | <reason>", "CLUSTER-BATCH": "<cluster id> | <area> | <count> | <ids> | <root cause>"}[$k] as $form
    | if ($f | length) != ($form | split("|") | length) or any($f[]; . == "") then skip($l; "\($k) does not read as \($k): \($form)")
      elif $k == "CLUSTER-BATCH" then
        [$f[3] | splits("\\s*,\\s*")] as $ids | ([$ids[] | select(known(.) | not)] | .[0]) as $u
        | if ($f[0] | test("^[a-z0-9][a-z0-9-]{0,63}$") | not) then skip($l; "CLUSTER-BATCH id \"\($f[0])\" is not lower-case letters, digits and hyphens")
          elif $f[1] != "multi" and ($areas | index($f[1])) == null then skip($l; "CLUSTER-BATCH \($f[0]) has the area \($f[1]), not multi or an area of the dossier'"'"'s self-heals")
          elif ($f[2] | test("^[1-9][0-9]{0,5}$") | not) then skip($l; "CLUSTER-BATCH \($f[0]) has the count \($f[2]), not a number")
          elif ($ids | length) > $maxb then skip($l; "CLUSTER-BATCH \($f[0]) has \($ids | length) self-heal ids, over the limit of \($maxb)")
          elif $u != null then skip($l; "CLUSTER-BATCH \($f[0]) cites \"\($u)\", not a self-heal id that the dossier gives")
          elif ($ids | unique | length) != ($ids | length) then skip($l; "CLUSTER-BATCH \($f[0]) cites a self-heal id twice")
          elif any(.clusterBatches[]; .id == $f[0]) then skip($l; "a second CLUSTER-BATCH \($f[0])")
          else .clusterBatches += [{id: $f[0], area: $f[1], count: ($f[2] | tonumber), ids: $ids, cause: $f[4]}] end
      elif known($f[0]) | not then skip($l; "\($k) cites \"\($f[0])\", not a self-heal id that the dossier gives")
      elif $k == "PROMOTE-HARM" and ($f[1] | test("^P[0-3]$") | not) then skip($l; "PROMOTE-HARM \($f[0]) has the severity \($f[1]), not P0 to P3")
      elif $k == "DROP-STALE" and ($f[1] | IN("missing-file", "line-gone", "duplicate") | not) then skip($l; "DROP-STALE \($f[0]) has the kind \($f[1]), not missing-file, line-gone or duplicate")
      elif $k == "PROMOTE-HARM" then (if any(.promoteHarm[]; .id == $f[0]) then skip($l; "a second PROMOTE-HARM \($f[0])") else .promoteHarm += [{id: $f[0], severity: $f[1], reason: $f[2]}] end)
      elif any(.dropStale[]; .id == $f[0]) then skip($l; "a second DROP-STALE \($f[0])")
      else .dropStale += [{id: $f[0], kind: $f[1], reason: $f[2]}] end;
  # A GONE line (`GONE: <id> | <reason>`, the reason as given, | and all, cut at 200 characters): a known pattern that
  # the scan says no longer holds, which psstore() closes when the store holds it as proposed. It is read from the raw
  # line less its leading marks (tag would cut a closing backtick of the reason), and less the closing marks that
  # mirror the * ` _ marks just before GONE (`**GONE: ...**`); when those marks hold a backtick, only if the backticks left pair up. A text that the fence
  # reader refuses keeps no GONE line: one in a block that reader cannot read (a comment) may be an example.
  def goneline($r; $l):
    ($r | sub("\\s+$"; "")) as $t | ([$t | capture("^[\\s*`_>#-]*?(?<p>[*`_]*)GONE:")][0].p // "" | explode | reverse | implode) as $q
    | ($t | lead) as $u
    | (if $q != "" and ($u | endswith($q)) and (($q | contains("`") | not) or (($u[:-($q | length)] | [scan("`")] | length) % 2 == 0))
       then $u[:-($q | length)] | sub("\\s+$"; "") else $u end) as $s
    | if $fr != "" then skip($l; "GONE: the fence reader cannot read the text of the scan (\($fr))") else
    ([$s | capture("^GONE:\\s*(?<id>[^|]*?)\\s*\\|\\s*(?<reason>.*?)\\s*$")][0] | if . == null then null else .id |= gsub("`"; "") end) as $m
    | if $m == null or $m.id == "" or $m.reason == "" then skip($l; "GONE does not read as GONE: <id> | <reason>")
      elif ($m.id | test("^[a-z0-9][a-z0-9-]{0,63}$") | not) then skip($l; "GONE id \"\($m.id)\" is not lower-case letters, digits and hyphens")
      elif any(.gone[]; .id == $m.id) then skip($l; "a second GONE \($m.id)")
      else .gone += [{id: $m.id, reason: $m.reason[:200]}] end end;
  ($text | split("\n")) | to_entries
  | reduce .[] as {key: $i, value: $mk} ({patterns: [], cards: [], skipped: [], promoteHarm: [], dropStale: [], clusterBatches: [], gone: [], cur: null, n: 0, last: null};
      ($i + 1) as $l | ($mk | test("^[\u0001\u0002]")) as $in | ($mk | sub("^[\u0001\u0002]"; "")) as $raw | ($raw | tag) as $s | (.patterns | length) as $np
      | if .cur != null and ($in | not) and ($s | test("^(CARD|PATTERN|PROMOTE-HARM|DROP-STALE|CLUSTER-BATCH):")) then unended else . end
      | if .cur != null then (if ($in | not) and ($s | test("^END CARD$"; "i")) then ended else field($s; $l; $raw; $in) end)
        elif $in then .
        elif ($s | startswith("PATTERN:")) then pattern($s; $l)
        elif ($s | startswith("MATCH:")) then match($raw; $l)
        elif ($s | test("^(PROMOTE-HARM|DROP-STALE|CLUSTER-BATCH):")) then triage($s; $l)
        elif ($s | startswith("GONE:")) then goneline($raw; $l)
        elif ($s | startswith("CARD:")) then .n += 1 | .cur = {n: .n, line: $l, title: ($s | sub("^CARD:\\s*"; "")), for: null, proof: null, proofLine: null, rule: null, body: [], bad: null}
        elif ($s | test("^(FOR|PROOF|RULE):")) or ($s | test("^END CARD$"; "i")) then skip($l; "\($s | sub(":.*"; "")) is outside a CARD block")
        else . end
      | .last = (if $in then null elif ($s | startswith("PATTERN:")) then (if (.patterns | length) > $np then .patterns[-1].id else false end)
          elif .cur == null and ($s == "" or ($s | startswith("MATCH:"))) then .last else null end))
  | if .cur != null then unended else . end
  # Each card that read, held to its pattern, the commits of the range and the cap of the core card rules.
  | .patterns as $ps
  # Resolve only cited prefixes, counting ambiguity across the entire pinned range.
  | ([.cards[].proof[] | select(known(.) | not)] | unique) as $tokens
  | ([$tokens[] | length] | unique) as $lengths
  | (reduce $tokens[] as $t ({}; .[$t] = null)) as $wanted
  | (if $tokens == [] then {} else
       reduce inputs as $sha ($wanted;
         reduce $lengths[] as $n (.; ($sha[:$n]) as $t
           | if has($t) and ($sha | test("^[0-9a-f]{40,64}$")) then
               .[$t] = (if .[$t] == null then $sha else false end)
             else . end))
     end) as $shas
  | reduce .cards[] as $c (.cards = [];
      (first($ps[] | select(.id == $c.for)) // null) as $p
      # A self-heal id the dossier gives counts as one; any other token, as the prefix of one commit of the range.
      | ([$c.proof[] | select(known(.))] | unique) as $hs
      | [$c.proof[] | select(known(.) | not) as $t | $shas[$t] | strings] as $ok | ($ok | unique) as $ok
      | ([$c.proof[] | select(test($hid) and (known(.) | not)) as $t | select(($shas[$t] | type) != "string")] | .[0]) as $u
      | (($ok | length) + ($hs | length)) as $k
      | if $p == null then skip($c.line; "CARD \($c.n) is for the pattern \($c.for), which no PATTERN line that was kept gives")
        elif $u != null then skip($c.proofLine; "CARD \($c.n) cites \"\($u)\" in PROOF, not a self-heal id that the dossier gives")
        elif $k < $min then skip($c.proofLine; "CARD \($c.n) cites \($ok | length | count("commit"))\(if $hs == [] then "" else " and \($hs | length | count("self-heal"))" end) of the scanned range in PROOF, fewer than \($min)")
        elif ($p.target | ascii_downcase) == ($core | ascii_downcase) and (($ccw | type) != "number" or $ccw >= $coremax) then skip($c.line; "CARD \($c.n) adds to \($core), which has \($ccw // "an unknown number of") words: \($coremax) or more")
        else .cards += [$c | {n, line, title, pattern: $p.id, tier: $p.tier, wave: (($tiers | index($p.tier)) + 1), target: $p.target, proof: ($ok + $hs), rule, body}] end)
  | {patterns, cards, skipped, promoteHarm, dropStale, clusterBatches, gone, fenceRefused: (if $fr == "" then null else $fr end)}'
psparse() { # <text file> <the record>
  local id f plan ccw gone heals areas sigs n t b why x bad='{}' mk fr
  id=$(jq -r '.id | strings' <<<"$2") && [[ $id =~ ^[0-9a-f]{12}$ ]] || return 1
  f=$TESTACTS/$id
  ccw=$(jq -c '.defenses.cardCoreWords | numbers' "$f.facts" 2>/dev/null) && [ -n "$ccw" ] || ccw=null
  # The self-heal ids the dossier gives (its selfHeals: promoteHarm, dropStale and the clusters' samples); none from a
  # dossier with no selfHeals, or one that does not read.
  heals=$(jq -c --arg hid "$PSHEALID" '[.selfHeals | objects | ((.promoteHarm[:.promoteHarmShown], .dropStale[:.dropStaleShown]) | arrays | .[] | objects | .id, .keptId),
    ((.clustersShown // .clusters) | arrays | .[] | objects | .sampleIds | arrays | .[]) | strings | select(test($hid))] | unique' "$f.facts" 2>/dev/null) && [ -n "$heals" ] || heals='[]'
  # The area names of the dossier's selfHeals (the keys of its byArea, less none: an entry with no area), which a
  # CLUSTER-BATCH line's area must be one of, or multi; none from a dossier with none, or one that does not read.
  areas=$(jq -c '[.selfHeals | objects | .byArea | objects | keys[] | select(. != "none")]' "$f.facts" 2>/dev/null) && [ -n "$areas" ] || areas='[]'
  # The ids of the dossier's diffSignatures, which a PATTERN's signature must be one of; none from a dossier with none.
  sigs=$(jq -c '[.diffSignatures | arrays | .[] | objects | .id | strings]' "$f.facts" 2>/dev/null) && [ -n "$sigs" ] || sigs='[]'
  # The patterns dismissed when the scan ends (psgone()); none from a store that does not read, which psstore() then
  # does not write.
  gone=$(psgone) && [ -n "$gone" ] || gone='[]'
  # The text's code blocks as the one fence reader reads them (unfenced(), lib/issueform.sh): \001 before each line in
  # a block, \002 before its opening fence. A text it refuses keeps its lines unmarked, and fr holds the refusal.
  t=$(cat -- "$1") || return 1
  if mk=$(unfenced 0 "" "$t" 1 2> /dev/null); then fr=''
  elif [ $? = 2 ]; then mk=$t fr=$(unfenced 0 "" "$t" 2> /dev/null); [ -n "$fr" ] || fr='a shape it does not read'
  else return 1; fi
  local proofs=/dev/null
  [[ $mk != *PROOF:* ]] || proofs=$f.shas
  plan=$(jq -Rnc --rawfile text <(printf '%s' "$mk") --arg fr "$fr" --argjson tiers "$PSTIERS" --argjson min "$(psmin "$2")" --argjson ccw "$ccw" --arg core "$PSCARDCORE" --argjson coremax "$PSCARDCOREMAX" \
    --slurpfile gone <(printf '%s' "$gone") --slurpfile heals <(printf '%s' "$heals") --slurpfile areas <(printf '%s' "$areas") --slurpfile sigs <(printf '%s' "$sigs") --arg hid "$PSHEALID" --argjson maxb "$PSMAXBATCH" '$gone[0] as $gone | $heals[0] as $heals | $areas[0] as $areas | $sigs[0] as $sigs | '"$PSPARSE" "$proofs") || return
  # A card whose text issueform() refuses (gh_write() files no such issue), or that psprivate() refuses, is left out,
  # named by its CARD line.
  while IFS=$'\t' read -r n x t b r; do
    t=$(jq -r . <<<"$t") b=$(jq -r . <<<"$b") r=$(jq -r . <<<"$r")
    if ! why=$(issueform "$b"); then
      [ "$why" = "$ISSUEFORM_WHY" ] && why="CARD $n has no ## Done when section with an item" || why="CARD $n: ${why#Not run: }"
    else why=$(psprivate "$t" "$b"$'\n'"$r"); [ -n "$why" ] || continue; why="CARD $n $why"; fi
    bad=$(jq -c --arg n "$n" --argjson l "$x" --arg w "$why" '.[$n] = {line: $l, why: $w}' <<<"$bad")
  done < <(jq -r '.cards[] | "\(.n)\t\(.line)\t\(.title | tojson)\t\(.body | tojson)\t\(.rule // "" | tojson)"' <<<"$plan")
  # Each pattern keeps the self-heal ids that its kept cards cite (healIds), whose rate psstore() keeps once it lands.
  # A pattern that no kept card names is left out, named by its PATTERN line (issue 3257: such a pattern offered
  # nothing to file, and the store kept it).
  plan=$(jq -c --slurpfile bad <(printf '%s' "$bad") --arg hid "$PSHEALID" '$bad[0] as $bad | .skipped += [.cards[] | $bad[.n | tostring] // empty]
    | .cards |= map(select($bad[.n | tostring] == null) | del(.line))
    | [.cards[].pattern] as $named
    | .skipped += [.patterns[] | select(.id | IN($named[]) | not) | {line, why: "PATTERN \(.id) has no card"}]
    | .patterns |= map(select(.id | IN($named[])) | del(.line)) | .skipped |= sort_by(.line)
    | .cards as $cs | .patterns |= map(.id as $p | .healIds = ([$cs[] | select(.pattern == $p) | .proof[] | select(test($hid))] | unique))' <<<"$plan") || return
  plan=$(psnotes "$plan") || return
  psmatches "$plan" "$f"
}
# The note of each card of a scan's proposals <plan> whose RULE is like a rule of the project's rule files
# (tools/commitaudit.py --similar, read on $MAIN): note, the text, or null. A comparison that cannot be run, or whose
# answer does not read, gives each card null, and the scan goes on: the note leaves out no card and changes no text.
psnotes() { # <plan>
  local in out
  in=$(jq -c '[.cards[] | {n, tier, target, proof, rule}]' <<<"$1") || return
  out=$(python3 "$CODE/tools/commitaudit.py" --similar --repo "$MAIN" <<<"$in" 2>/dev/null) \
    && jq -e 'objects | all(.[]; type == "string")' <<<"$out" > /dev/null 2>&1 || out='{}'
  jq -c --slurpfile s <(printf '%s' "$out") '$s[0] as $s | .cards |= map(.note = ($s[.n | tostring] // null))' <<<"$1"
}
# The MATCH of each pattern of a scan's proposals <plan>, tested (tools/detectors.py) on the commits that the pattern's
# kept cards cite in PROOF (its self-heal ids are no commits), at the dossier's head (<facts file prefix>.facts
# headSha), with the pack's test files' expression (TESTRX, names(), lib/prompts.sh). A matched pattern keeps match and
# matchGlob, and matchProof {shows, of}: how many of its proof commits show it; any other drops them, and skipped
# names its MATCH line with why it is not matched. Each pattern takes alsoFits (issue 3093): for a matched match or a
# fixed signature, the recent commits outside its proof commits that it fits, {hits, commits, days, partial, head,
# sample: [{sha, file, line}]} (tools/detectors.py also()); null for a pattern with neither, or a pass that read no
# commit. A test that cannot be run, or whose answer does not read, gives each match not matched with why and each
# alsoFits null, and the scan goes on. A plan with neither a MATCH nor a signature runs no test.
psmatches() { # <plan> <facts file prefix>
  local in head out='' err
  in=$(jq -c --arg hid "$PSHEALID" '.cards as $cs | [.patterns[] | select(.match != null or (.signature | type) == "string") | .id as $p
    | {id, proofs: ([$cs[] | select(.pattern == $p) | .proof[] | select(test($hid) | not)] | unique)}
      + if .match != null then {match, glob: .matchGlob} else {signature} end]' <<<"$1") || return
  if [ "$in" != '[]' ]; then
    head=$(jq -r '.headSha | strings' "$2.facts" 2>/dev/null)
    [ -n "${TESTRX:-}" ] || names > /dev/null 2>&1 || :
    if err=$(python3 "$CODE/tools/detectors.py" --repo "$MAIN" --head "$head" --tests "${TESTRX:-}" <<<"$in" 2>&1 > "$2.matches"); then
      out=$(jq -ce 'def fits: . == null or (type == "object" and keys == ["commits", "days", "head", "hits", "partial", "sample"]
          and all(.hits, .commits, .days; type == "number") and (.partial | type) == "boolean" and (.head | type) == "string"
          and (.sample | type == "array" and all(.[]; type == "object" and all(.sha, .file; type == "string") and (.line | type) == "number")));
        select(type == "array" and all(.[]; type == "object" and (.id | type) == "string" and (.alsoFits | fits) and ((has("matched") | not) or ((.matched | type) == "boolean"
        and (.shows | type | IN("number", "null")) and (.proofs | type) == "number" and (.why | type | IN("string", "null"))))))' "$2.matches" 2>/dev/null) || err="its answer does not read"
    fi
    rm -f "$2.matches"
    [ -n "$out" ] || out=$(jq -c --arg w "the match could not be tested: ${err:0:200}" 'map({id, matched: false, shows: null, proofs: (.proofs | length), why: $w})' <<<"$in") || return
  fi
  jq -c --slurpfile r <(printf '%s' "${out:-[]}") '$r[0] as $r | ($r | map({key: .id, value: .}) | from_entries) as $r
    | .skipped += [.patterns[] | select(.match != null) | select($r[.id].matched != true)
      | {line: .matchLine, why: "MATCH of PATTERN \(.id) is not matched: \($r[.id].why // "it was not tested")"}]
    | .patterns |= map(.alsoFits = ($r[.id].alsoFits // null) | if .match == null then . elif $r[.id].matched == true then .matchProof = {shows: $r[.id].shows, of: $r[.id].proofs}
        else del(.match, .matchGlob) end | del(.matchLine))
    | .skipped |= sort_by(.line)' <<<"$1"
}
# Why a card's title and text may not be filed (nothing when they may): they name a person, an email, a link or a
# handle (pitfallnamed()), or hold what the privacy check refuses (privwords(), lib/issues.sh: the name of its first
# hit, never the text); text that cannot be checked is refused too. psparse() holds each card of a scan to it, and
# `pattern-scan file --edit` each edited card (spfile(), lib/suiteplan.sh).
psprivate() { # <title> <text>
  local why
  if ! why=$(pitfallnamed "$1"$'\n'"$2"); then echo "could not be checked for names"
  elif [ -n "$why" ]; then echo "names a person, an email, a link or a handle"
  elif ! why=$(privwords "$1"$'\n'"$2"); then echo "could not be checked for private data"
  elif [ -n "$why" ]; then echo "holds a ${why%%$'\t'*}, which the privacy check refuses"; fi
}

# tarun owns the deadline, the stop trap and the running record. Serialize matching
# requests separately so the store remains available during a review.
psreview() {
  local key page p total n=0 done=0 left plan lock cause
  jqget "$r" checkpoint key total total || return 1
  [[ $key =~ ^[0-9a-f]{64}$ && $total =~ ^[1-9][0-9]*$ ]] || return 1
  psdir=$TESTACTS/pattern-$key
  mkdir -p "$psdir" && exec {psfd}>>"$psdir/lock" && flock -n "$psfd" || {
    echo "cannot take the review lock for $psdir" >&2
    return 1
  }
  local prior count j
  if prior=$(jq -er '.continueId' <<<"$r"); then
    count=$(jq -er --arg k "$key" 'select(.checkpoint==$k and .canContinue) | .reviewed' "$TESTACTS/$prior.json")
    if [[ $count =~ ^[0-9]+$ ]]; then
      for ((j=1; j<=count; j++)); do [ -s "$psdir/$j" ] || break; done
    fi
    if [[ ! $count =~ ^[0-9]+$ ]] || (( j <= count )); then
      echo "Checkpoint missing or evidence changed. Start a new scan." >> "$f.err"
      return 1
    fi
  fi
  : > "$f.reviewed" || return 1
  while IFS= read -r page; do
    if (( done )); then
      jq -c '.patterns[] | {id,tier,target,summary}' "$psdir/$done" >> "$f.reviewed" || return 1
    fi
    n=$((n + 1))
    if [ -f "$psdir/$n" ]; then
      done=$n
      continue
    fi
    psprogress "$done" "$n" && pswindow "$page" "$n" || return 1
    left=$((lim - (EPOCHSECONDS - t0)))
    (( left > 0 )) || return 124
    [ -z "$stopped" ] || return 1
    : > "$f.window" || return 1
    : > "$f.window-events" || return 1
    tasess "$cli" "$model" "$effort" "$acct" "$wt" "$p" "$f.window" "$f.window-events" "$f.err" "$left" "$f.txt"
    cat "$f.window-events" >> "$f.events" || return 1
    [ -z "$stopped" ] && [ "$rc" = 0 ] || return "$rc"
    cause=$(ta_classify_events "$cli" "$f.window-events" "$f.err" "$rc") || return 1
    [ -z "$cause" ] || { echo "review window $n: $cause" >&2; return 1; }
    plan=$(psparse "$f.window" "$r") && [ -n "$plan" ] || { echo "cannot read review window $n" >&2; return 1; }
    [ -z "$stopped" ] || return 1
    exec {lock}>>"$TESTACTS/$PSLOCK" && flock "$lock" || return 1
    taput "$psdir/$n" "$plan" || { exec {lock}>&-; return 1; }
    exec {lock}>&-
    done=$n
    if (( done < total )); then psprogress "$done" null || return 1; fi
  done < "$f.pages"
  (( done == total )) || { echo "expected $total review windows, read $done" >&2; return 1; }
  psprogress "$done" null || return 1
  (( EPOCHSECONDS - t0 < lim )) || return 124
}

psprogress() { # <reviewed> <active window or null>
  r=$(jq -c --argjson n "$1" --argjson a "$2" --argjson pid "$me" \
    '. + {pid:$pid, reviewed:$n, remaining:(.total-$n), activeWindow:$a}' <<<"$r") &&
    taput "$f.json" "$r"
}

# Combine validated proposals in review order. A repeated card can cite further
# evidence. Preserve distinct preventions and give each one a single filing number.
pscombine() {
  local n total
  total=$(jq -r .total <<<"$r") || return
  for ((n=1; n<=total; n++)); do
    cat "$psdir/$n" || return 1
  done | jq -ces --arg hid "$PSHEALID" --argjson total "$total" '
    if length != $total then error("missing review window") else . end
    | def distinct: reduce .[] as $x ({}; .[$x.id] //= $x) | [.[]];
    {patterns: ([.[].patterns[]] | distinct),
     cards: ([.[].cards[]] | reduce .[] as $c ({};
       ([$c.pattern,$c.title,$c.body,$c.rule] | tojson) as $k
       | if .[$k] then .[$k].proof = ((.[$k].proof + $c.proof) | unique) else .[$k] = $c end)
       | [.[]] | to_entries | map(.value + {n:(.key+1)})),
     skipped: [.[].skipped[]], promoteHarm: ([.[].promoteHarm[]] | distinct),
     dropStale: ([.[].dropStale[]] | distinct), clusterBatches: ([.[].clusterBatches[]] | distinct),
     gone: ([.[].gone[]] | distinct), fenceRefused: ([.[].fenceRefused | strings][0])}
    | .cards as $cards | .patterns |= map(.id as $id | .healIds = ([$cards[] | select(.pattern == $id) | .proof[] | select(test($hid))] | unique))'
}

# A scan's end (tarun()): its proposals (psparse()), and, when it ended done, its patterns kept in the store
# (psstore()), with closed, the patterns it closed ([{id, reason}], pslost(), its GONE lines, the stale ones and the known ones it did not give again; [] when it did not end done, and no
# closed at all, so the record keeps its null, when a stop came while its text was read and the text reads). A scan that ended another way keeps what its text gives, or none when it does not read. A done one
# whose text does not read, or whose store cannot be written, prints why and fails: tarun() fails it, and the
# watermark does not pass commits that no scan read. tarun() runs it in its own shell, so a stop (its TERM trap sets
# its stopped) during parsing or while waiting for the store lock is seen before the store is written: then nothing
# is kept, and it prints what the text gives (none when it does not read) and returns 3, so tarun() saves the scan stopped.
psend() { # <text file> <the record> <state>
  local hv ok=1 cl='[]' none='{"patterns": [], "cards": [], "skipped": [], "promoteHarm": [], "dropStale": [], "clusterBatches": [], "closed": []}'
  if [ -n "${psdir:-}" ]; then
    [ "$3" = done ] || { echo "$none"; return 0; }
    hv=$(pscombine) || ok=''
  else
    hv=$(psparse "$1" "$2") || ok=''
  fi
  [ -z "${stopped:-}" ] || { if [ -n "$ok" ]; then jq -c 'del(.gone, .fenceRefused)' <<<"$hv"; else echo "$none"; fi; return 3; }
  if [ -z "$ok" ]; then
    [ "$3" = "done" ] || { echo "$none"; return 0; }
    echo "the text of the scan could not be read"; return 1
  fi
  if [ "$3" = "done" ]; then
    psstore "$2" "$hv" || { echo "the patterns of the scan could not be kept in $TESTACTS/$PSSTORE"; return 1; }
    [ -n "$cl" ] || { jq -c 'del(.gone, .fenceRefused)' <<<"$hv"; return 3; }
  fi
  jq -c --slurpfile c <(printf '%s' "$cl") '$c[0] as $c | . + {closed: $c} | del(.gone, .fenceRefused)' <<<"$hv"
}

# The store ($TESTACTS/patterns.json), read and written whole under its lock ($TESTACTS/patterns.lock), so two scans
# that end at once, or a scan and a later command that changes a pattern's status, never write over what the other
# kept: lastScanId and lastScanAt are this scan's; a pattern of a new id is added as proposed, and one of an id the
# store has is written again only while it is proposed or closed (a closed one is proposed again, with no closedReason
# or closedAt; a filed, landed or dismissed one keeps its own), and moves to
# the end of the list, so the list is in the order the scans last wrote its patterns (psfacts() names the newest). watermarkSha
# moves to the dossier's headSha only after a history scan of every file (no --area) that read each commit no scan had
# read: its dossier's range is all, or <from>..<head> where from is the watermark or a commit before it (a range of
# the last N days, or from a later commit, or one from a commit with no watermark to hold it to, leaves it). And only
# forward: never to a commit that does not hold the one it names (one that is no longer a commit is passed). Each
# landed pattern that the dossier measured (its landed list, psfacts()) takes its before, after and outcome (the hits
# and exposed commits before and after landedSha, and their state, commitaudit.py landed()), while it is still landed
# at that landedSha (each null for one with no known signature, which clears a count kept from before), signatureKnown
# (false when the dossier counts no commits of its signature: none, or one no scan counts, which no later scan
# measures, so the Board shows it Not measured, not Waiting for commits; true when it counts them), and its
# baselineHealsPerWeek and afterHealsPerWeek (the self-heals a week on the files of its healIds, before and after
# landedSha; null for one with none). A pattern the scan writes takes writtenAt, this write's time; a proposed one with
# no writtenAt that reads as a time takes the end of the newest done scan record ($TESTACTS/*.json) that gives its id,
# or this write's time when none does. Each
# proposed pattern that pslost() finds gone, then each that a GONE line of the scan names (its reason), then, after a
# history scan of every file (no --area, no --diff) of the whole history (since all) and both sources (source both) whose text the fence reader read, each whose writtenAt is 14 days or
# more before (reason "not found again by the scan of <date>"), then, after a history scan of every file of any
# source that read the whole history (since all), each of the known list its prompt got (<id>.known, psfacts(); reason "the newest scan did not find it
# again"), each not one the scan gives
# again, is set closed, with closedReason
# and closedAt this write's time (a filed, landed or dismissed one keeps its status). Set psend's cl to what it
# closed, [{id, reason}], or empty on stop. Leave an unreadable store (PSSTOREOK) alone and return 1.
psstore() { # <the record> <its proposals>
  local id f=$TESTACTS/$PSSTORE lock cur new head rng from='' old adv='' eff lost said stale kn told seen now scope rc=1
  id=$(jq -r '.id | strings' <<<"$1") || return 1
  now=$(clock)
  head=$(jq -r '.headSha | strings' "$TESTACTS/$id.facts" 2>/dev/null) rng=$(jq -r '.range | strings' "$TESTACTS/$id.facts" 2>/dev/null)
  # history: a history scan of every file (no --area, no --diff); all: one of both sources too (source both, which
  # pattern-scan sets when no --source is given; a record with none, asked before --source, is one of the commits alone,
  # as psfacts() reads it); empty: any other scan.
  scope=$(jq -r 'if .mode == "history" and .area == null then (if .source == "both" then "all" else "history" end) else "" end' <<<"$1" 2>/dev/null)
  if [ -n "$scope" ] && [[ $head =~ ^[0-9a-f]{40,64}$ ]]; then
    if [ "$rng" = all ]; then adv=$head; elif [[ $rng == *"..$head" && ${rng%..*} =~ ^[0-9a-f]{40,64}$ ]]; then adv=$head from=${rng%..*}; fi
  fi
  { exec {lock}>>"$TESTACTS/$PSLOCK"; } 2>/dev/null && flock "$lock" || return 1
  # The hits and exposed commits before and after landedSha, and their outcome, of each landed pattern that the dossier
  # has (psfacts()): a pattern whose count the time limit ended keeps its outcome and no numbers; none when it has none.
  eff=$(jq -c '.landed // [] | arrays' "$TESTACTS/$id.facts" 2>/dev/null) && [ -n "$eff" ] || eff='[]'
  if [ ! -e "$f" ]; then cur=$PSEMPTY
  else cur=$(jq -cse "$PSSTOREOK" "$f" 2>/dev/null) || cur=''; fi
  if [ -n "$cur" ]; then
    old=$(jq -r '.watermarkSha | strings' <<<"$cur")
    [ -z "$from" ] || { [ -n "$old" ] && git -C "$MAIN" merge-base --is-ancestor "$from" "$old" 2>/dev/null; } || adv=''
    [ -z "$adv" ] || [ -z "$old" ] || ! git -C "$MAIN" cat-file -e "$old^{commit}" 2>/dev/null || git -C "$MAIN" merge-base --is-ancestor "$old" "$adv" 2>/dev/null || adv=''
    lost=$(pslost "$head" "$cur" "$2") && [ -n "$lost" ] || lost='[]'
    # Then the scan's GONE lines (psparse()), after the target check: each of an id the store holds as proposed, that
    # the scan does not give again and the target check did not close. A list that does not read closes none of them.
    said=$(jq -c --slurpfile p <(printf '%s' "$2") --slurpfile l <(printf '%s' "$lost") '$p[0] as $p | $l[0] as $l | [$p.patterns[]?.id] as $own | [.patterns[] | select(.status == "proposed") | .id] as $pr
      | $l + [$p.gone | arrays | .[] | objects | select((.id | type) == "string" and (.reason | type) == "string")
        | select((.id | IN($pr[])) and (.id | IN($own[]) | not) and (.id | IN($l[].id) | not)) | {id, reason: .reason[:200]}]' <<<"$cur" 2>/dev/null) && [ -n "$said" ] && lost=$said
    # A proposed pattern's writtenAt is only ever the time a done scan wrote it. One with none that reads as a time (a
    # store an older scan wrote) takes the end of the newest done scan record that gives its id, or this write's time
    # when no record does, so its 14 days start now.
    if jq -e 'any(.patterns[]; .status == "proposed" and ((.writtenAt | strings | fromdateiso8601?) // null) == null)' <<<"$cur" > /dev/null 2>&1; then
      seen=$(cat "$TESTACTS"/*.json 2>/dev/null | jq -cR 'fromjson? | objects | select(.action == "pattern-scan" and .state == "done")
        | (.end | strings) as $e | ($e | fromdateiso8601?) as $n | .patterns | arrays | .[] | objects | .id | strings | {id: ., e: $e, n: $n}' \
        | jq -cs 'group_by(.id) | map(max_by(.n) | {(.id): .e}) | add // {}') && [ -n "$seen" ] || seen='{}'
      seen=$(jq -c --slurpfile s <(printf '%s' "$seen") --arg t "$now" '$s[0] as $s | .patterns |= map(if .status == "proposed"
        and ((.writtenAt | strings | fromdateiso8601?) // null) == null then .writtenAt = ($s[.id] // $t) else . end)' <<<"$cur") && cur=$seen
    fi
    # Then, after a history scan of every file (no --area, no --diff) of the whole history (since "all": an incremental
    # or windowed scan cannot keep an older commit-backed pattern without new proof in its range) and both sources
    # (source both, not commits, selfheals or none: a scan of one source cannot give again a pattern the other one
    # shows), whose text the fence reader read (a text it refuses keeps no card, so gives no pattern again): each
    # proposed pattern that the scan does not give again and that no check above closed, whose writtenAt is 14 days or
    # more before this scan.
    if [ "$scope" = all ] && [ "$(jq -r '.since' <<<"$1" 2>/dev/null)" = all ] && jq -e '.fenceRefused == null' <<<"$2" > /dev/null 2>&1; then
      stale=$(jq -c --slurpfile p <(printf '%s' "$2") --slurpfile l <(printf '%s' "$lost") --arg t "$now" '$p[0] as $p | $l[0] as $l | ($t | fromdateiso8601) as $n | [$p.patterns[]?.id] as $own
        | $l + [.patterns[] | select(.status == "proposed" and (.id | IN($own[]) | not) and (.id | IN($l[].id) | not))
          | select(((.writtenAt | strings | fromdateiso8601?) // null) as $w | $w != null and $n - $w >= 14 * 86400)
          | {id, reason: "not found again by the scan of \($t[:10])"}]' <<<"$cur" 2>/dev/null) && [ -n "$stale" ] && lost=$stale
    fi
    # Then (issue 3261), after a history scan of every file (no --area, no --diff) of any source, of the whole history
    # (since "all"; issue 3264: a scan of the commits since a SHA or a day count cannot find a pattern whose proof is
    # older, so it closes none so), also one whose text the fence reader refused (a pattern the reader skips counts as
    # not given): each proposed pattern of the known list this scan's prompt got (psfacts(), <id>.known) that it does
    # not give again and no check above closed. A scan with no list that reads (one queued before the list was kept)
    # closes none so.
    if [ -n "$scope" ] && [ "$(jq -r '.since' <<<"$1" 2>/dev/null)" = all ] && kn=$(jq -ce 'arrays | map(strings)' "$TESTACTS/$id.known" 2>/dev/null); then
      told=$(jq -c --slurpfile p <(printf '%s' "$2") --slurpfile l <(printf '%s' "$lost") --slurpfile k <(printf '%s' "$kn") '$p[0] as $p | $l[0] as $l | $k[0] as $k | [$p.patterns[]?.id] as $own
        | $l + [.patterns[] | select(.status == "proposed" and (.id | IN($k[])) and (.id | IN($own[]) | not) and (.id | IN($l[].id) | not))
          | {id, reason: "the newest scan did not find it again"}]' <<<"$cur" 2>/dev/null) && [ -n "$told" ] && lost=$told
    fi
    # A measure is kept only on a pattern that is still landed at the commit it was measured from (a pattern landed again
    # while the scan ran keeps its own).
    if new=$(jq -c --slurpfile p <(printf '%s' "$2") --arg id "$id" --arg t "$now" --arg w "$adv" --slurpfile eff <(printf '%s' "$eff") --slurpfile lost <(printf '%s' "$lost") --argjson area "$(jq -c '.area | if type == "string" then . else null end' <<<"$1" 2>/dev/null || echo null)" \
      "$PSENTRY"'$p[0] as $p | $eff[0] as $eff | $lost[0] as $lost | .lastScanId = $id | .lastScanAt = $t | (if $w != "" then .watermarkSha = $w else . end)
      | reduce $p.patterns[] as $n (.; (.patterns | map(.id) | index($n.id)) as $i
          | ($n | psentry($area) | .writtenAt = $t) as $x
          | if $i == null then .patterns += [$x] elif .patterns[$i].status | IN("proposed", "closed") then .patterns |= (del(.[$i]) + [$x]) else . end)
      | reduce $eff[] as $e (.; .patterns |= map(if .id == $e.id and .status == "landed" and .landedSha == $e.landedSha then .before = $e.before | .after = $e.after
        | .outcome = $e.outcome | .signatureKnown = (($e.outcome | type) == "string") | .baselineHealsPerWeek = $e.baselineHealsPerWeek | .afterHealsPerWeek = $e.afterHealsPerWeek else . end))
      | .patterns |= map(.id as $i | (first($lost[] | select(.id == $i)) // null) as $l
          | if $l == null or .status != "proposed" then . else .status = "closed" | .closedReason = $l.reason | .closedAt = $t end)' <<<"$cur"); then
      if [ -n "${stopped:-}" ]; then cl='' rc=0
      elif taput "$f" "$new"; then
        cl=$lost rc=0
        if [ -n "${psdir:-}" ]; then
          local n total
          total=$(jq -r .total <<<"$1")
          for ((n=1; n<=total; n++)); do
            rm -f "$psdir/$n" || { exec {lock}>&-; return 1; }
          done
        fi
      fi
    fi
  fi
  exec {lock}>&-
  return "$rc"
}

# The proposed patterns of the store <store> (read under its lock, psstore()) that the scan's proposals <proposals> do
# not give again, whose target is a path that the scan's head commit <head> (its dossier's headSha) does not have:
# [{id, reason}], the reason "its target <path> is no longer in the project", cut at 200 characters. A target that is
# no string, or not one line, is not read. A head that is not a commit of main, or a check that does not read (an answer
# line for each target), gives none: no target is known to be gone.
pslost() { # <head> <store> <proposals>
  local ps out
  [[ $1 =~ ^[0-9a-f]{40,64}$ ]] && git -C "$MAIN" cat-file -e "$1^{commit}" 2>/dev/null || { echo '[]'; return 0; }
  ps=$(jq -c --slurpfile p <(printf '%s' "$3") '$p[0] as $p | [$p.patterns[]?.id] as $own | [.patterns[] | select(.status == "proposed" and (.id | IN($own[]) | not)
    and (.target | type) == "string" and (.target | test("^[^\\n\\r]+$"))) | {id, target}]' <<<"$2" 2>/dev/null) || { echo '[]'; return 0; }
  [ "$ps" != '[]' ] || { echo '[]'; return 0; }
  out=$(jq -r --arg h "$1" '.[] | "\($h):\(.target)"' <<<"$ps" | git -C "$MAIN" cat-file --batch-check 2>/dev/null) || { echo '[]'; return 0; }
  jq -c --rawfile o <(printf '%s' "$out") '($o | split("\n")) as $o | if ($o | length) != length then [] else
    [to_entries[] | select($o[.key] | endswith(" missing")) | .value | {id, reason: ("its target \(.target) is no longer in the project" | .[:200])}] end' <<<"$ps" 2>/dev/null \
    || echo '[]'
}

# The kind check of `testaction pattern-scan stop <id>` (commands/testaction.sh), before tastop(): it stops a pattern
# scan and refuses any other action (exit 2), with nothing stopped.
psstopok() { # <id>
  [[ $1 =~ ^[0-9a-f]{12}$ ]] && [ "$(jq -r 'objects | .action' "$TESTACTS/$1.json" 2>/dev/null)" = pattern-scan ] \
    || { echo "conveyor: there is no pattern scan $1; nothing stopped" >&2; return 2; }
}

# Locked store update frame shared by psmark() and ca_mark(): skips taking the lock when spfile() (lib/suiteplan.sh)
# already holds it on pslockfd (a second open of the lock file would wait for that one for good), reads <store> or
# falls back to <empty>, validates with <storeok>, runs jq -ce with any extra jq args before <jq program>, writes the
# result with taput, and closes any lock descriptor it opened. An unreadable store is left untouched (return 1).
psstoreupdate() { # <store> <lock> <empty> <storeok> <jq program> [jq args...]
  local f=$TESTACTS/$1 lockf=$TESTACTS/$2 empty=$3 ok=$4 prog=$5 lock='' cur new rc=1
  shift 5
  [ -n "${pslockfd:-}" ] || { { exec {lock}>>"$lockf"; } 2>/dev/null && flock "$lock"; } || { [ -z "$lock" ] || exec {lock}>&-; return 1; }
  if [ ! -e "$f" ]; then cur=$empty; else cur=$(jq -cse "$ok" "$f" 2>/dev/null) || cur=''; fi
  if [ -n "$cur" ] && new=$(jq -ce "$@" "$prog" <<<"$cur"); then
    taput "$f" "$new" && rc=0
  fi
  [ -z "$lock" ] || exec {lock}>&-
  return "$rc"
}

# One pattern's status set in the store, under its lock, as psstore() writes it: filed, with filedIssue the issue's
# number of a ref #<n>, else the card id of a card with no GitHub issue, added to filedIssues, which keeps each card
# filed for the pattern so that psland() finds the landing of any of them, and to filedEvidence, which keeps the
# signature, match, matchGlob, baselinePerWeek, healIds and area of the scan <id> for that link (a landed pattern keeps its status, and its
# measure; a dismissed one, dismissed while its card was filed, keeps the owner's dismissal and its reason); or
# dismissed, with dismissReason. A pattern the store lacks is added from the record of the scan <id>, and a proposed
# one set filed takes that record's entry (a later scan's proposal held there would drop this card's evidence). A
# store that does not read is left as it is, and so is one that lacks the pattern when the scan has none (return 1).
psmark() { # <id> <pattern id> filed|dismissed <ref | reason>
  local p
  p=$(jq -c --arg p "$2" '(.area | if type == "string" then . else null end) as $a | first(.patterns | arrays | .[] | objects | select(.id == $p) | {p: ., a: $a}) // null' "$TESTACTS/$1.json" 2>/dev/null) && [ -n "$p" ] || p=null
  psstoreupdate "$PSSTORE" "$PSLOCK" "$PSEMPTY" "$PSSTOREOK" "$PSENTRY$PSMARK"'
    any(.patterns[]; .id == $id) as $had
    | if $had then . elif $p == null then null else .patterns += [$p.p | psentry($p.a)] end
    | objects | .patterns |= map(if .id != $id then .
      elif $s == "dismissed" then .status = "dismissed" | .dismissReason = $v
      else (if $had and .status == "proposed" and $p != null then $p.p | psentry($p.a) else . end)
        | ($v | psref) as $r
        | (if .status == "landed" or .status == "dismissed" then . else .status = "filed" end)
        | .filedIssues = psaddissue($r)
        | .filedEvidence = ((.filedEvidence | arrays) // [])
        | (if any(.filedEvidence[]; .ref == $r) then . else .filedEvidence += [{ref: $r} + (if $p == null then . else $p.p + {area: $p.a} end | {signature, match, matchGlob, baselinePerWeek, healIds: ((.healIds | arrays) // []), area})] end)
        | .filedIssue = $r end)' \
    --arg id "$2" --arg s "$3" --arg v "$4" --argjson p "$p"
}

# `conveyor.sh pattern-scan file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]...` (README.md, Test actions):
# files the cards of the pattern scan <id>, a record that ended done, as `suite-plan file` files a suite plan's (spfile(),
# lib/suiteplan.sh), in wave order (the order of PSTIERS, then n), and sets each filed card's pattern filed in the store
# (psmark()). A card of a pattern dismissed (psgone()) or closed (psclosed(), with its reason) before the filing starts, or an edited one that psprivate()
# refuses, is refused before any card is filed. A dismissal or a closing made during the filing stops it at that
# pattern's card (exit 1): the cards filed before it stay filed.
# shellcheck disable=SC2034 # spact: read by spfile()
psfile() { local spact=pattern-scan; spfile "$@"; } # file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]...

# `conveyor.sh pattern-scan dismiss <id> <pattern id> --why <reason>` (README.md, Test actions): the owner's accepted
# limit. The pattern of the pattern scan <id> is set dismissed in the store with the reason, one line (psmark()), and a
# later scan passes its id to commitaudit.py and its prompt (psfacts()), leaves out a PATTERN of it and its cards
# (psparse()), and keeps its status (psstore()); `pattern-scan file` refuses its card (spfile()). Refused, with
# nothing set (exit 2): another shape of the command, or a scan with no such pattern; a store that cannot be written
# (exit 1).
psdismiss() { # dismiss <id> <pattern id> --why <reason>
  [ $# = 5 ] && [ "$1" = dismiss ] && [ "$4" = --why ] && [[ $2 =~ ^[0-9a-f]{12}$ && $3 =~ ^[a-z0-9][a-z0-9-]{0,63}$ && $5 =~ [^[:space:]] && $5 != *[$'\n\r']* ]] \
    || { echo "usage: conveyor.sh pattern-scan dismiss <id> <pattern id> --why <reason>" >&2; return 2; }
  jq -e --arg p "$3" 'objects | .action == "pattern-scan" and any(.patterns | arrays | .[] | objects; .id == $p)' "$TESTACTS/$2.json" > /dev/null 2>&1 \
    || { echo "conveyor: the pattern scan $2 has no pattern $3; nothing dismissed" >&2; return 2; }
  psmark "$2" "$3" dismissed "$5" || { echo "conveyor: the pattern $3 could not be set dismissed in $TESTACTS/$PSSTORE" >&2; return 1; }
  echo "Pattern $3: dismissed"
}

# The snapshot's tests.patternScan (lib/snapshot.sh): {running: of all the pattern scans' records (not only those
# testacts() lists), the one running now, else the queued one asked first, null when none; a record that says running
# whose runner is gone (as testacts() sets it failed) is none; latest: the pattern scan that ended done last (the
# greatest end), {id, start, end, commit, cli, model, effort, mode, since, area, diffSpec, diffs, source, patterns, cards,
# skipped, promoteHarm, dropStale, clusterBatches, filed (each card filed: {"<n>": its issue or card}, as spfile() writes it; {} with none),
# selfHeals (of its dossier, $TESTACTS/<id>.facts: {promoteHarm, dropStale, escalationRadar, clusters} of its selfHeals;
# null when the dossier has none or does not read as one object)}, else null: not the store's lastScanId, which a scan writes before its record says done; then from the
# store (psstore()): watermarkSha; commitsSinceWatermark, the commits on main after the watermark (null with no
# watermark, or one main does not hold); lastScanId, lastScanAt and patterns; tracked, the count of each landed
# pattern: [{id, landedSha, before, after, outcome, estimate}], of a pattern a scan counted (it has before, and an
# outcome: a timed-out one's before and after are null) with estimate null, or of a pattern kept with only the old rates
# a week (baselinePerWeek and afterPerWeek numbers, no before) with before, after and outcome null and estimate
# {baselinePerWeek, afterPerWeek}}. With no store, those of the empty store (PSEMPTY); with a store that does not read, each store key is null (`running` and `latest` still come from the scan records).
# The records are each $TESTACTS/*.json but the store (tarecords(), tadead(), lib/testaction.sh): when one of them does not read, none do, as in testacts().
pssnap() {
  local s=null w h m n=null a d r=null i hs=null status
  a=$(tarecords "$PSSTORE" 'map(select(.action == "pattern-scan"))')
  d=$(tadead "$a")
  status=$(jq -cs '[.[][] | select(.end != null)] | max_by([.end,.asked,.id])
    | if .total == null then {} else {status:{id,start,state,scannedCommits,total,reviewed,remaining,activeWindow,partialReason,canContinue}} end' <<<"$a") || return
  r=$(jq -c --argjson d "$d" '[.[] | select(.state == "running" and (.pid | IN($d[]) | not))]
    + ([.[] | select(.state == "queued")] | sort_by(.asked)) | .[0]' <<<"$a") && [ -n "$r" ] || r=null
  s=$(jq -c '[.[] | select(.state == "done")] | max_by(.end) | if . == null then null else {id, start, end, commit, cli, model, effort, mode, since, area, diffSpec, diffs, source,
    patterns: (.patterns // []), cards: (.cards // []), skipped: (.skipped // []),
    promoteHarm: (.promoteHarm // []), dropStale: (.dropStale // []), clusterBatches: (.clusterBatches // []),
    filed: ((.filed | objects | with_entries(select(.value | strings))) // {})} end' <<<"$a") && [ -n "$s" ] || s=null
  i=$(jq -r '.id? | strings' <<<"$s")
  if [[ $i =~ ^[0-9a-f]{12}$ ]]; then
    hs=$(jq -cs 'if length == 1 then .[0] | objects | .selfHeals | objects | {promoteHarm, dropStale, escalationRadar, clusters} else null end // null' \
      "$TESTACTS/$i.facts" 2>/dev/null) && [ -n "$hs" ] || hs=null
  fi
  [ "$s" = null ] || s=$(jq -c '.selfHeals = input' <<<"$s $hs")
  if [ ! -e "$TESTACTS/$PSSTORE" ]; then w=$PSEMPTY
  else w=$(jq -cs "$PSSTOREOK" "$TESTACTS/$PSSTORE" 2>/dev/null) && [ -n "$w" ] || w='{"watermarkSha": null, "lastScanId": null, "lastScanAt": null, "patterns": null}'; fi
  h=$(jq -r '.watermarkSha | strings' <<<"$w")
  if [[ $h =~ ^[0-9a-f]{40,64}$ ]] && m=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) \
    && git -C "$MAIN" merge-base --is-ancestor "$h" "$m" 2>/dev/null; then
    n=$(git -C "$MAIN" rev-list --count "$h..$m" 2>/dev/null) && [[ $n =~ ^[0-9]+$ ]] || n=null
  fi
  jq -c --slurpfile r <(printf '%s' "$r") --argjson n "$n" --slurpfile w <(printf '%s' "$w") --argjson status "$status" '$r[0] as $r | $w[0] as $w | . as $s | $w | $status + {running: $r, latest: $s, watermarkSha, commitsSinceWatermark: $n, lastScanId, lastScanAt, patterns,
    tracked: (.patterns | if . == null then null else [.[] | select(.status == "landed")
      | if has("before") then select((.outcome | type) == "string") | {id, landedSha, before, after, outcome, estimate: null}
        elif (.baselinePerWeek | type) == "number" and (.afterPerWeek | type) == "number" then {id, landedSha, before: null, after: null, outcome: null, estimate: {baselinePerWeek, afterPerWeek}}
        else empty end] end)}' <<<"$s"
}
