# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# The rule Split large issues (the control record's rules.split: off, shadow or on; on by default). card() asks
# splitcheck() once, after the card takes up any kept patch (resumeplan(), lib/card.sh), and before the build, for an issue of its own (not a main-red fix
# card, issue 0, nor a branch). Its issue is left out when it is a follow-up (the pack's follow-up label: the slices of
# a split issue have it too), or when a split line of the card records or the retried lines already holds the same
# text of it (hash: the git hash of its title, a newline and its body): an issue is checked again only once it has
# been edited, or when it has SPLIT_TRIES blocked cards or more, once for each text of the issue (a forced check, below).
# Code first: the issue's size (SPLITSIZE: the items of its Done when section, the file paths and area labels it names,
# its characters) against the pack's split thresholds (split.doneWhen, split.files, split.areas, split.chars). An issue
# under all of them is kept with no model call, unless a forced check (below) is made. One at or over one of them is given to the judge (the Rules tab's
# Judge, the seat judgeseat() names), with no tools, up to twice and SPLIT_TIMEOUT at most for each call: its title and body with the owner's decisions (splitprompt()), its Done-when
# items numbered D1, D2 and so on, and the files it names as they are on main (the first SPLIT_FILE characters of each,
# SPLIT_FILES files at most). The judge answers keep, or split into 2 to 6 slices (SPLITASK), told to keep each to the pack's split.partFiles files (no file count is checked). An answer is used only
# when it holds to the rules (SPLITREAD): each slice has a title, Done-when items of its own and the parent's items it
# covers; every item of the parent is covered by exactly one slice; a slice depends only on slices before it.
# A one-item slice shares no planned file with a dependency. Only the judge's answer needs file lists. An answer
# that breaks the rules (or holds no JSON object) is sent back once with the reason and its text (splitask()); a second
# invalid answer, a keep or a call that fails keeps the issue whole, and the line says why.
# A slice over split.doneWhen also gets one retry. A valid second split stands with the excess in its reason.
# A forced check (splitforce()): an issue with SPLIT_TRIES blocked cards or more, given back by `retry`, is given to the
# judge whatever its hash line and its size say, with the block reason of its last two blocked cards in the prompt (and that
# their work is gone, if `retry --fresh` dropped it after them), and its line holds forced: true. It is made once for each text of the issue, and not when the kept patch of the last
# blocked card waits only for the owner's yes (yeskept(), lib/issues.sh) or was given back by review-land. Any answer
# but a valid split builds the issue whole, as the rest of this rule does. One whose card lands a yeskept() patch is not checked.
# An applied patch skips the check (verdict kept, with no hash or size).
# The card's split line records a check: result kept or split, and split {mode (the rule: shadow or on), hash, verdict
# (under: under the thresholds; keep; split; invalid: an answer that broke the rules; failed: the call failed), why,
# size, slices ({title, doneWhen, covers, dependsOn}, each slice's number from 1), filed (the issues filed, On only),
# held (On only: whether they started held, as the issue was, or queued), resumed (the card whose plan this card
# finished or ended: splitplan()), answer (the start of an answer that broke the rules), first ({why, answer} of the
# first answer when the judge was asked twice)}, and model (the judge's) when
# the judge was asked. Before the first slice is filed, the start line of the filing holds the plan: {split, cards
# (whether the slices are cards with no GitHub issue)}. A card that stops after that and before its split line leaves
# the plan unrecorded, and the pick holds its slices until each waits as it should (splitwait, snapshot/upnext/). While the
# rule is On and the issue's text is the plan's, the next card of the issue files the slices it lacks (splitmade()),
# keeps those it filed, picked or not, where they are, and records the split as its own line with resumed, with no new
# judge call. Else (the rule is Shadow, or the issue was edited) it ends the plan: it gives the issue back the slices'
# place in the pick order, withdraws the slices filed for it, and checks the issue as any other. With the rule Off the
# issue is built whole. A withdrawal without a check records result and verdict ended, resumed and why (splitretire()).
# A card whose plan cannot be read from the records, whose plan's slices cannot be read, or not
# all withdrawn (a close GitHub did not confirm, a slice that a card took: a close does not stop that card), is blocked: built whole, it could build their work twice.
# In shadow the card goes on and builds the issue whole, as with the rule off. On, with a split verdict, the slices are
# filed as follow-ups of the issue (splitfile()), held or queued as the issue is, and in its place in the pick order
# when the order names it; the issue becomes their umbrella: it is held (`control hold`), the
# slices are attached as its GitHub sub-issues (attachparts()), it gets a comment naming the slice that covers each of
# its Done-when items, and the card ends with a closed line whose followups are the slices (so a run limited by --only
# to the issue takes its slices too, ups() in DEPS); the issue stays open. umbrellas() closes it once each of its sub-issues
# is closed or landed, push on or off (or, when they could not be attached, once each slice has a card that landed or closed it as done). A slice that cannot be filed holds and withdraws the
# others filed or kept (splitback()), and the issue is built whole, unless it was sent to GitHub and no open issue shows it (GitHub
# may still save it), so the card is blocked (splitfile()). So is an issue with a slice open that an earlier card of it filed
# for its grown change (growopen(), one you opened), or whose open follow-ups cannot be read: nothing is filed, as a slice of this
# split could build that slice's work a second time.
SPLIT_TIMEOUT=300 SPLIT_FILE=6000 SPLIT_FILES=10
GROW_KEEP=3 # A new build and review cost too much for a few files.
# The blocked cards of an issue (given back by `retry`) at which splitcheck() asks the judge again, whatever the hash
# check and the limits say (splitforce()). Its one reader is splitcheck().
SPLIT_TRIES=2
# The issue (its input, as gh issue view gives it) as the split check measures it. $area is the pack's area prefix.
# The Done when section: a heading or line "Done when", "Acceptance criteria" or "Definition of done" (bold or with a
# colon too; the first one) up to the next heading; its items are its bullets at the least indent (a nested bullet is
# part of its item); with none, the inline form "Done when: <text>" (dwinline, lib/issueform.sh). A file path is a word
# with a dot and an extension that starts with a letter, 2 characters or more before it (not e.g. or 4.7M; .claude/x.js).
. "${BASH_SOURCE[0]%/*}/issueform.sh" || return 1
SPLITSIZE="$DWINLINE"'def dwsect: [splits("\r?\n")] as $l
    | ([range($l | length) | select($l[.] | test("^\\s*(#{1,6}\\s*)?(\\*\\*)?(Done when|Acceptance criteria|Definition of done)(\\*\\*)?\\s*:?\\s*(\\*\\*)?\\s*:?\\s*$"; "i"))] | first) as $i
    | if $i == null then [] else $l[($i + 1):] | (map(test("^\\s*#{1,6}\\s")) | index(true)) as $e | if $e == null then . else .[:$e] end end;
  def items: map(select(test("^\\s*[-*+]\\s+\\S"))) | (map(capture("^(?<i>\\s*)").i | length) | min) as $m
    | map(select((capture("^(?<i>\\s*)").i | length) == $m) | sub("^\\s*[-*+]\\s+"; "") | sub("\\s+$"; ""));
  (.body // "") as $b
  | {doneWhen: ($b | dwsect | items | if . == [] then $b | dwinline else . end),
     files: ([$b | scan("(?<![A-Za-z0-9_./-])\\.?[A-Za-z0-9_][A-Za-z0-9_./-]*[A-Za-z0-9_]\\.[A-Za-z][A-Za-z0-9]{0,7}(?![A-Za-z0-9_/-])")] | unique),
     areas: (if $area == "" then 0 else [((.labels // [])[] | .name), ($b | splits("[\\s`\"'"'"'(),;<>]+") | sub("[.:]+$"; ""))]
       | map(select(startswith($area) and length > ($area | length))) | unique | length end),
     chars: ((.title // "") + "\n" + $b | length)}'
SPLITASKMOCKUP='# Approved mockup
The slices inherit the approved mockup of the parent issue as <worktree>.mockup.html.
For every UI slice, include an explicit visual parity item in doneWhen that checks the layout, cards and sections,
spacing, hierarchy and formatting against <worktree>.mockup.html. Keep the visual requirements alongside the functional checks.'
SPLITASKDONE='- Every slice doneWhen item must be verifiable during build and test. Use code behavior, tests, docs or checks.
  Never add or copy external, post-build, or full-suite certification gates into doneWhen. These include
  live owner approval of protected-file or lint-policy changes, review sign-off, merge or landing, release and
  deployment, and repo-wide full-suite commands (such as test.full or local-checks.sh --full). Conveyor runs its own
  out-of-sandbox Test and Push-check stages and enforces approval, policy and review separately after the build.
  Tests of approval behavior and targeted unit tests are fine.'
SPLITASK='One coding session is about to build the issue below as one change. Large issues often go wrong when they are
built as one change. Decide whether this issue is better built as 2 to 6 smaller issues (slices), each built,
reviewed and landed on its own, one after the other.
The rules of a split:
- Each slice is a complete change that works on its own. Never half a feature, and never code that works only when a
  later slice lands.
- Each slice has a title, at most <doneWhen> Done-when items of its own, and the numbers of the issue items that it
  covers (D1, D2 and so on, as they are numbered below).
- Each Done-when item of the issue (except Conveyor-owned full-suite items) is covered by exactly one slice.
'"$SPLITASKDONE"'
- List every file each slice will change by its exact path from the repository root, without a leading ./.
- Merge a small dependent slice into the slice it needs. This includes a single file, 150 changed lines or fewer,
  or one or two tightly coupled Done-when items. Never give a slice with one item a file its dependency changes.
- Return keep when all slices would have to run in sequence on the same files.
- A slice that changes the same code as an earlier slice depends on it: give the numbers of the earlier slices it
  depends on (1 is the first slice).
- When the issue gives an order for its work, the slices follow that order (slice 1 does the first step): the
  numbered steps of the newest owner decision (of the headings "The owner'"'"'s decision of <time>" below, the one with
  the latest time, wherever it stands), or else the "Depends on" between its items. A slice never comes before a step
  it follows in that order, and the slice of each later step depends on the slice of the step before it, even when
  they change different code.
- Each slice changes at most <partFiles> files, documentation (*.md) left out.
- When the issue replaces existing code, keep the replacement together if it fits in one slice under that limit.
  Otherwise, move all callers to the new code in one slice. Only the new code runs as soon as that slice lands.
  Leave the old code in place with no callers and no fallback. A later slice must depend on the first and remove
  the old code and its tests. Give that later slice the Done-when items about the old code.
- 2 to 6 slices, never more.
Keep the issue whole when its parts cannot each work on their own, or when a split does not make each part clearly
smaller. When you are not sure, keep it.
Answer with exactly one JSON object and nothing else, one of:
{"verdict": "keep", "why": "<one line>"}
{"verdict": "split", "why": "<one line>", "slices": [{"title": "<title>", "files": ["<path>"], "doneWhen": ["<item>"], "covers": [<item number of the issue>], "dependsOn": [<number of an earlier slice>]}]}'
SPLITTYPES="$DWFULLSUITE"'def nums: type == "array" and all(.[]; type == "number" and . == floor);
  def strs: type == "array" and length > 0 and all(.[]; type == "string" and test("\\S"));'
# The judge's answer (its input, raw) against the rules of a split, for an issue of $n Done-when items: {verdict, why}
# with slices for a split; {verdict: "invalid", why, answer} for an answer that breaks them; nothing when no JSON
# object can be read from it. Its first `{` to its last `}` is the object (a fence or a line around it is dropped).
SPLITREAD="$SPLITTYPES"'
  def active: map(gsub("\\s+"; " ") | select(fullsuiteitem($ARGS.named.fullcmds // []) | not));
  def ds($x): $x | map("D\(.)") | join(", ");
  ($ARGS.named.owned // []) as $owned
  | . as $raw | (index("{")) as $s | (rindex("}")) as $e | select($s != null and $e != null and $s < $e) | .[$s:$e + 1] | fromjson? | objects
  | (.why | if type == "string" then .[0:300] else "" end) as $why
  | (if .verdict == "keep" then null
     elif .verdict != "split" then "the verdict is neither keep nor split"
     elif (.slices | type) != "array" then "a split with no list of slices"
     elif (.slices | length) < 2 or (.slices | length) > 6 then "\(.slices | length) slices, not 2 to 6"
     elif any(.slices[]; (.title | type) != "string" or (.title | test("\\S") | not)) then "a slice has no title"
     elif any(.slices[]; .doneWhen | strs | not) then "a slice has no Done-when items of its own"
     elif any(.slices[]; (.covers | nums | not) or (.covers | length) == 0) then "a slice covers none of the Done-when items of the issue"
     elif any(.slices | to_entries[]; .key as $k | .value.dependsOn // [] | (nums | not) or any(.[]; . < 1 or . > $k)) then "a slice depends on a slice that is not before it"
     elif ([.slices[].covers[]] - [range(1; $n + 1)]) != [] then "a slice covers \(ds([.slices[].covers[]] - [range(1; $n + 1)] | unique)), which the issue does not have"
     elif any(.slices[]; (.doneWhen | active) == []) then "a slice has no Done-when items of its own after dropping Conveyor-owned full-suite checks"
     elif any(.slices[]; (.covers | unique | map(select(IN($owned[]) | not))) == []) then "a slice covers only Conveyor-owned full-suite items"
     else [.slices[].covers[] | select(IN($owned[]) | not)] as $c | (([range(1; $n + 1)] - $owned) - $c) as $miss
       | ($c | group_by(.) | map(select(length > 1) | .[0])) as $twice
       | if $miss != [] then "no slice covers \(ds($miss))"
         elif $twice != [] then "more than one slice covers \(ds($twice))"
         elif any(.slices[]; .files | (strs | not) or any(.[]; any(split("/")[]; IN("", ".", ".."))))
         then "each slice must list the files it changes by path from the repository root"
         else .slices as $parts | first($parts | to_entries[] | select((.value.doneWhen | active | length) == 1)
           | .key as $i | .value as $part | $part.dependsOn[]? as $dep
           | $parts[$dep - 1].files[] as $file | select($part.files | index($file))
           | "slice \($i + 1) has one Done-when item and changes \($file) with slice \($dep). Merge them or keep the issue whole.") // null end end) as $bad
  | if $bad != null then {verdict: "invalid", why: $bad, answer: $raw[0:2000]}
    elif .verdict == "keep" then {verdict: "keep", why: $why}
    else {verdict: "split", why: $why, slices: [.slices[] | {title: (.title | gsub("\\s+"; " ") | .[0:200]),
      doneWhen: (.doneWhen | active),
      covers: (.covers | unique | map(select(IN($owned[]) | not))), dependsOn: (.dependsOn // [] | unique)}]}
    | ([.slices | to_entries[] | select((.value.doneWhen | length) > $limit)
       | "slice \(.key + 1) (\(.value.title)) has \(.value.doneWhen | length) Done-when items, the limit is \($limit)"] | join("; ")) as $over
    | if $over == "" then .
      elif $retry then .why = ([.why, $over] | map(select(length > 0)) | join(". "))
      else {verdict: "invalid", why: $over, answer: $raw[0:2000]} end end'
# One call of the judge (the seat judgeseat() names; CONVEYOR_SPLIT_CMD in the cases), no tools, SPLIT_TIMEOUT at
# most: sets the caller's ans to its answer, model to the judge's model (a Codex family name's model id: askmodel()'s
# model file) and use to the call's usage (askuse(), lib/control.sh; "" from the stand-in); fails with why in ans.
splitcall() { # <the control record> <prompt>
  local s effort=medium agent='' d rc t0
  # The seat's effort as it gives it: "" only for an Antigravity judge, agy's default for the model; medium with no seat.
  use='' model=''; s=$(seat judge "$1" 2>/dev/null) && jqget "$s" model model effort effort agent agent || { model='' effort=medium agent=''; }
  d=$(mktemp -d) || { ans="the judge call failed (no folder for it)"; return 1; }
  if [ -n "${CONVEYOR_SPLIT_CMD:-}" ]; then
    (cd "$d" && exec timeout --kill-after=10 "$SPLIT_TIMEOUT" bash -c "$CONVEYOR_SPLIT_CMD" <<<"$2" > "$d/answer" 2>/dev/null 8>&- 9>&-); rc=$?; s=''
  else t0=$SECONDS; s=$(ASKSEAT=judge askmodel "$d" "$SPLIT_TIMEOUT" "$effort" "$1" "$2"); rc=$?
    [ ! -s "$d/model" ] || model=$(head -n 1 "$d/model"); use=$(askuse "$agent" "$d" "$model" "$effort" $((SECONDS - t0))); fi
  ans=$(cat "$d/answer" 2>/dev/null); rm -rf "$d"
  [ "$rc" = 0 ] && [ -z "$s" ] || { ans="the judge call failed (${s:-exit $rc; 124 is the ${SPLIT_TIMEOUT}s timeout})"; return 1; }
}
# The judge's prompt: SPLITASK (with the pack's split.partFiles), the issue with the owner's decisions as the brief has
# them (the answers kept by `retry` and the owner's comments on it, which splitread() reads: saidbody(), lib/lane.sh,
# and the decisions kept for it, decidedpart(), lib/decision.sh), its Done-when items and the files it names, as main
# has them. Fails, with a line, when those decisions cannot be read: bug: the judge never saw the owner's decision, so
# it put its numbered steps in the reverse order. The decisions and the Done-when items go to jq as files of a process
# substitution, never as arguments: the process list shows arguments to other local accounts, and a private issue's
# decisions are not theirs to read.
splitprompt() { # <issue json> <size json> <force> <split.doneWhen> [<fullcmds json>]
  local f n=0 t p pf i d parent fc=${5:-}
  parent=$(jq -r .number <<<"$1") && i=$(saidbody "$parent" "$1" "${who:-}") && d=$(decidedpart "$1") || return 1
  packget split.partFiles pf || pf=split.partFiles
  [ -n "$fc" ] || fc=$(fullsuitecmds) || return 1
  p=${SPLITASK//'<partFiles>'/$pf}
  p=${p//'<doneWhen>'/$4}$'\n\n'$(jq -r --rawfile s <(printf '%s' "$2") --rawfile d <(printf '%s' "$d") --argjson fullcmds "$fc" "$DWFULLSUITE"'($s | fromjson) as $s
    | ($s.doneWhen | dwfullsuite) as $owned
    | "# The issue: #\(.number) \(.title // "")\n\n\(.body // "")\($d)\n\n# Its Done-when items\n"
    + ($s.doneWhen | to_entries | map("D\(.key + 1): \(.value)" + (if IN($owned[]; .key + 1) then " [Conveyor-owned: verified by Conveyor'\''s Test and Push-check stages; do not copy into any slice'\''s doneWhen or cover as a standalone slice]" else "" end)) | join("\n") | if . == "" then "(none)" else . end)' <<<"$i")
  p+=$(splitmockup "$parent" prompt)
  p+=$'\n\n# The files it names, as they are on main'
  while IFS= read -r f && [ "$n" -lt "$SPLIT_FILES" ]; do
    t=$(git -C "$MAIN" show "refs/heads/$BRANCH:${f#./}" 2>/dev/null) || continue
    n=$((n + 1)); p+=$'\n\n## '"$f ($(wc -l <<<"$t" | tr -d ' ') lines)"$'\n'"${t:0:$SPLIT_FILE}"
  done < <(jq -r '.files[]' <<<"$2")
  [ "$n" != 0 ] || p+=$'\n\n(none of them is a file on main)'
  [ -z "${3:-}" ] || p+=$'\n\n# This issue was built twice and nothing landed\nAnswer with a split into 2 to 6 slices. Why each of its last blocked cards stopped:\n'$(jq -r '.reasons | map("- " + .) | join("\n")' <<<"$3")
  [ "$(jq -r '.dropped' <<<"${3:-null}")" != true ] || p+=$'\n\nThe work of these blocked cards was dropped by a fresh retry: it is on no branch and in no worktree. Each slice names only files as they are on main and what that slice builds itself. Use the reasons above only to learn why each card stopped.'
  printf '%s' "$p"
}
# Reads <issue> into splitcheck()'s issue, size, h and who. Fails with 1 when it cannot be read, 2 when it is not split (relbody(), a follow-up, or no size or hash).
# Its comments too, for the owner's among them (saidbody()): bug, an owner's comment that gave the order of the steps
# before the first split never reached the judge, as only the answers `retry` kept did. who: the owner's logins as
# `retry` reads them (ownwho(), lib/paths.sh), read only when the issue has a comment.
splitread() { # <issue>
  local r
  if [ -n "${CARDISSUE:-}" ]; then issue=$CARDISSUE
  else issue=$(gh_run issue view "$1" --json number,title,body,labels,milestone,comments 2>/dev/null) && jq -e 'objects | .number' <<<"$issue" >/dev/null 2>&1 || return 1
  fi
  who=${PACKOWNERS:-[]}
  if [ -n "${CARDISSUE:-}" ]; then who=$(jq -c --argjson ow "$who" '.commentOwners // $ow' <<<"$issue") || return 1
  else ! jq -e '.comments | arrays | length > 0' <<<"$issue" >/dev/null 2>&1 || { r=$(relhist "$1") && who=$(jq -c --argjson ow "$who" "$OWNCOMMENTS"'ownwho($ow)' <<<"$r"); } || return 1
  fi
  issue=$(relbody "$1" "$issue") && ! jq -e --arg fu "$FOLLOWUP" 'any(.labels[]?; .name == $fu)' <<<"$issue" >/dev/null 2>&1 && size=$(jq -c --arg area "$AREA" "$SPLITSIZE" <<<"$issue") \
    && h=$(jq -j '.title // "", "\n", .body // ""' <<<"$issue" | git hash-object --stdin) && [ -n "$h" ] || return 2
}
# Whether splitcheck() is made to ask the judge for <issue> (text hash <hash>): SPLIT_TRIES blocked cards or more (distinct cards of its blocked lines that
# `retry` gave back), no forced check of this text on record, and the kept patch of its last blocked card not yeskept() nor given back by review-land. Prints
# {reasons: the block reasons of the last two blocked cards (300 characters each), dropped: whether a folder kept-dropped/<time>-<issue> (`retry --fresh`,
# retry(), lib/issues.sh; not a card id's, testcardact()) is later than the older of those two} and succeeds. Bug: without dropped, a slice kept their tests and blocked; fails when no check is forced or the blocked cards cannot be read;
# fails with 2 when the card lands the yeskept() patch (keptway() land: <issue json> is its kept body with approval lines added): its approval line changed the hash, and a split would leave that patch.
splitforce() { # <issue> <hash> <issue json>
  local b prev c d t dr=false; prev=$(prior "$1") || prev=''
  [ -n "$prev" ] && yeskept "$prev" && c=$(jq -r .card <<<"$prev") && d=$(jq -r .kept <<<"$prev")/$c.body && { [ -e "$d" ] || d=$CARDS/$c.body; [ "$(keptway "$3" "$d")" = land ]; } && return 2
  b=$(stdb ask issue retried "$1" 2>/dev/null | jq -sc --argjson n "$1" 'map(select(.issue == $n and .step == "blocked")) | sort_by(.time) | group_by(.card) | map(last) | sort_by(.time)' 2>/dev/null) || return 1
  [ "$(jq 'length' <<<"$b" 2>/dev/null)" -ge "$SPLIT_TRIES" ] 2>/dev/null || return 1
  [ -z "$prev" ] || ! { yeskept "$prev" || [[ $(jq -r '.by' <<<"$prev") =~ ^(owner|review)-land$ ]]; } || return 1
  [ "$({ recs; olds; } 2>/dev/null | grep -F "\"$2\"" | jq -Rn --argjson n "$1" --arg h "$2" \
    'any(inputs | fromjson? | objects; .step == "split" and .issue == $n and .split.hash == $h and .split.forced == true)' 2>/dev/null)" != true ] || return 1
  t=$(jq -r '.[-2:][0].time // "" | gsub("[-:]"; "")' <<<"$b") || return 1 # the folder name's form, 20261202T181200Z
  for d in "$ST"/kept-dropped/*-"$1"; do [[ -d "$d" && "${d##*/}" =~ ^([0-9]{8}T[0-9]{6}Z)-$1$ && -n "$t" && "${BASH_REMATCH[1]}" > "$t" ]] && { dr=true; break; }; done
  jq -c --argjson dr "$dr" '{reasons: (.[-2:] | map((.reason // "")[0:300])), dropped: $dr}' <<<"$b"
}
# <card> <issue>: the split check's start line names the card's process (pid, started) for revive(), `shut`, `retry` (stuckcard()), on disk (RECSYNC). Bug: lost in a power cut, #<issue> stayed taken.
# cardopen() writes it before the issue read for resumeplan(). When called alone or finishing a plan
# with the rule off, splitcheck() writes it before splitmade() reads its slices or before the read of the issue
# (splitread()) and the judge call (SPLIT_TIMEOUT). Bugs: a card that waited or died in the judge
# call could not be ended; `shut` during the read of the issue found no pid and changed nothing.
splitpid() { local me=$BASHPID; RECSYNC=1 record "$1" "$2" start ok "$(jq -cn --argjson f "$(pidfields "$me")" '{of: "split"} + $f')"; }
# The size json (size) holds the issue's Done-when item texts: splitcheck() gives it to jq as a file of a process
# substitution, never as an argument, as splitprompt() does: the process list shows arguments to other local accounts.
splitowned() { jq -c --argjson fullcmds "$1" "$DWFULLSUITE"'.doneWhen | dwfullsuite' <<<"$2"; } # <fullcmds json> <size json>
splitcomment() { # <size json> <split json> <note> <owned json>
  jq -r --rawfile s <(printf '%s' "$1") --arg w "$3" --argjson ow "$4" '($s | fromjson) as $s | "Conveyor split this issue under the rule Split large issues. Its follow-ups below \($w); then Conveyor closes it.\n\nEach Done-when item and the follow-up that covers it:\n"
    + (([(.cards // (.filed | map("#\(.)"))) as $f | .slices | to_entries[] | .key as $k | .value.covers[] | {d: ., n: $f[$k]}] + [$ow[] | {d: ., n: "Conveyor-owned (verified by Conveyor'\''s Test and Push-check stages)"}]) | unique_by(.d) | sort_by(.d)
       | map("- D\(.d) (\($s.doneWhen[.d - 1] | .[0:160])): \(.n)") | join("\n"))' <<<"$2"
}
SPLITRETRY='Answer again with one JSON object. Correct that fault and keep what was right. A slice that covers no Done-when item of the issue is not allowed: put its work in the slice that needs it.'
# Sums two askuse() objects ($1: first, caller's use: second) into the caller's use, reusing jq/tryfold.jq's
# add2() and addusage() so usage.cost is kept only when both calls report a cost.
splituseadd() {
  local defs
  [ -n "$1" ] || return 0
  [ -n "$use" ] || { use=$1; return 0; }
  defs=${TRYFOLD:-$(<"${BASH_SOURCE[0]%/*}/../jq/tryfold.jq")}
  use=$(jq -cn --argjson a "$1" --argjson b "$use" "$defs"'
    ($b + (if ($a.model // "") != "" and ($b.model // "") == "" then {model: $a.model} else {} end))
      | .sec = (($a.sec // 0) + ($b.sec // 0))
      | if [$a.tokens, $b.tokens] | any(type == "object") then .tokens = add2($a.tokens; $b.tokens) else . end
      | if [$a.usage, $b.usage] | any(type == "object") then addusage($a) else . end
      | if ($a.unread? != null) and (.unread? == null) then .unread = $a.unread else . end')
}
# Reads one splitcall() answer ($ans) with SPLITREAD into the caller's v (invalid when no JSON object can be read).
splitverdict() { # <size json> <owned json> <fullcmds json> <split.doneWhen> <retry>
  v=$(printf '%s' "$ans" | jq -Rsc --argjson n "$(jq '.doneWhen | length' <<<"$1")" --argjson owned "$2" --argjson fullcmds "$3" \
    --argjson limit "$4" --argjson retry "$5" "$SPLITREAD" 2>/dev/null)
  [ -n "$v" ] || v=$(printf '%s' "${ans:0:2000}" | jq -Rsc '{verdict: "invalid", why: "the answer held no JSON object", answer: .}')
}
# Asks the split judge for <issue>, retrying once with the reason and first answer when SPLITREAD returns invalid
# (including no JSON object). Sets the caller's v, model and use (summed across both calls when asked twice).
splitask() { # <control json> <issue json> <size json> <force> <owned json> <fullcmds json> <split.doneWhen>
  local p p2 v1 m1 u1
  if ! p=$(splitprompt "$2" "$3" "$4" "$7" "$6"); then v='{"verdict":"failed","why":"the owner'"'"'s decisions on the issue could not be read for the judge"}'; return 0; fi
  if ! splitcall "$1" "$p"; then v=$(jq -cn --arg r "$ans" '{verdict: "failed", why: $r}'); return 0; fi
  splitverdict "$3" "$5" "$6" "$7" false
  [ "$(jq -r .verdict <<<"$v")" = invalid ] || return 0
  v1=$v m1=$model u1=$use
  p2="$p"$'\n\n# Your last answer broke a rule\n'"$(jq -r .why <<<"$v1")"$'\n\n'"${ans:0:6000}"$'\n\n'"$SPLITRETRY"
  if ! splitcall "$1" "$p2"; then v=$(jq -cn --arg r "$ans" '{verdict: "failed", why: $r}')
  else splitverdict "$3" "$5" "$6" "$7" true; fi
  model=${model:-$m1}
  splituseadd "$u1"
  v=$(jq -c --rawfile f <(printf '%s' "$v1") '($f | fromjson) as $f | . + {first: {why: $f.why, answer: $f.answer}}' <<<"$v")
}
splitcheck() { # <card> <issue> [resume mode] [prior card]: 0 to build, 1 when split or blocked
  local c=${CARDCTL:-} rule issue h size who t1 t2 t3 t4 p ans v model='' use='' nums x w split sf by res made old gone force='' fc='[]' ow='[]'
  [ -n "$c" ] || c=$(ctl 2>/dev/null) || return 0
  rule=$(jq -r '.rules.split // "off"' <<<"$c" 2>/dev/null)
  # A grown filing that a card of the issue stopped in (growresume()), under each rule; one not finished blocks the card.
  x=$(growresume "$1" "$2") || { block "$1" "$2" "$CARDS/$1" "grown: an earlier card stopped as it filed slices of #$2 in place of others, and $x"; return 1; }; [ -z "$x" ] || record "$1" "$2" start ok "$x"
  # A split a card of the issue planned, not recorded (splitplan()), any rule; records not read block. Bug: filed twice.
  by=$1 res='' gone='' made='[]' sf=splitfile
  x=$(splitplan "$2") || { splitstop "$1" "$2" "the records could not be read, so a split that an earlier card planned for #$2 and did not record is not known, and its slices may be queued"; return 1; }
  if [ -n "$x" ]; then
    old=${x%%$'\t'*} x=${x#*$'\t'}
    [ "$(jq -r .cards <<<"$x")" != true ] || sf=splitcards
    # Each rule, before its first GitHub call (splitpid()). Bug: a card stopped here was not revived; #<issue> stayed taken.
    [ -n "${splitstarted:-}" ] || splitpid "$1" "$2"
    # Slices not read, or not all withdrawn (splitend()), may stay queued: the card is blocked. Bug: built whole beside them.
    made=$(splitmade "$old" "$2" "$sf") || { splitstop "$1" "$2" "card $old planned a split of #$2 and stopped before it was recorded, and $made"; return 1; }
    if [ "$rule" != shadow ] && [ "$rule" != on ]; then
      splitretire "$1" "$2" "$old" "$sf" "$made" "the rule Split large issues is Off"
      return
    fi
  fi
  [ "$rule" = shadow ] || [ "$rule" = on ] || return 0
  # A port still needs a session to recover the work. Only an applied patch keeps the issue whole.
  # Leave out the hash so a later fresh retry can still split the same text.
  if [[ ${3:-} =~ ^(session|land|review|merge)$ ]]; then
    if [ -n "$x" ]; then
      gone=$(splitend "$old" "$2" "$sf" "$made") || { splitstop "$1" "$2" "${gone#. }"; return 1; }
    fi
    RECSYNC=1 record "$1" "$2" split kept "$(jq -cn --arg m "$rule" --arg c "$4" --arg old "${old:-}" --arg g "$gone" \
      '{split: ({mode: $m, verdict: "kept", why: ("starts from the work of " + $c + $g)} + (if $old == "" then {} else {resumed: $old} end))}')"
    return 0
  fi
  [ -n "$x${splitstarted:-}" ] || splitpid "$1" "$2"
  # An issue that cannot be read is built as it is, with no line (with no plan): its card reads it again (card()). A released issue is split from the body the owner said yes to, or not at all (relbody(), lib/pick.sh). A follow-up is not split.
  # With a plan (x), an issue not read blocks the card; one not split ends the plan (splitend()), as under Off. Bug: built whole beside its slices, and the follow-up label added to the parent, or a failed read of it, left the plan's slices queued beside it.
  splitread "$2" || { p=$?; [ -n "$x" ] || return 0; [ "$p" = 2 ] || { splitstop "$1" "$2" "card $old planned a split of #$2 and stopped before it was recorded, and #$2 could not be read"; return 1; }
    splitretire "$1" "$2" "$old" "$sf" "$made" "#$2 is a follow-up or is not split"
    return; }
  if [ -n "$x" ]; then
    if [ "$rule" = on ] && [ "$(jq -r .split.hash <<<"$x")" = "$h" ]; then
      # Rule On and the plan's text: this card files the slices the plan lacks, with no new judge call.
      by=$old res=1 split=$(jq -c --arg b "$old" '.split + {resumed: $b}' <<<"$x") || return 0
    else
      # Shadow, or an edited issue (the plan's slices cover its old items): the plan is ended (splitend()), and the issue
      # checked anew. Bug: the next card filed the plan's missing slices under Shadow, or with an edited issue's new items.
      gone=$(splitend "$old" "$2" "$sf" "$made") || { splitstop "$1" "$2" "${gone#. }"; return 1; }
      made='[]' sf=splitfile
    fi
  fi
  [ -n "$res$gone" ] || force=$(splitforce "$2" "$h" "$issue") || { [ $? = 2 ] && return 0; force=''; } # a forced check passes over the hash check and the limits; 2: no check
  [ -n "$res$gone$force" ] || [ "$({ recs; olds; } 2>/dev/null | grep -F "\"$h\"" | jq -Rn --argjson n "$2" --arg h "$h" \
    'any(inputs | fromjson? | objects; .step == "split" and .issue == $n and .split.hash == $h)' 2>/dev/null)" != true ] || return 0
  [ -n "$res" ] || packget split.doneWhen t1 split.files t2 split.areas t3 split.chars t4 || return 0
  fc=$(fullsuitecmds) && ow=$(splitowned "$fc" "$size") || { [ -n "$res" ] || return 0; splitstop "$1" "$2" "the project pack could not be read for the planned split of #$2"; return 1; }
  if [ -n "$res" ]; then : # the plan's split
  elif [ -z "$force" ] && jq -e --argjson t "[$t1,$t2,$t3,$t4]" --argjson o "$ow" '((.doneWhen | length) - ($o | length)) < $t[0] and (.files | length) < $t[1] and .areas < $t[2] and .chars < $t[3]' <<<"$size" >/dev/null; then
    v=$(jq -c --argjson o "$ow" '{verdict: "under", why: "under the pack'\''s split thresholds: \((.doneWhen | length) - ($o | length)) Done-when items, \(.files | length) files, \(.areas) areas, \(.chars) characters"}' <<<"$size")
  else
    splitask "$c" "$issue" "$size" "$force" "$ow" "$fc" "$t1"
  fi
  [ -n "$res" ] || split=$(jq -c --arg m "$rule" --arg h "$h" --rawfile s <(printf '%s' "$size") '($s | fromjson) as $s | {mode: $m, hash: $h, size: ($s | .doneWhen |= length | .files |= length)} + (if $f then {forced: true} else {} end) + .' --argjson f "$([ -n "$force" ] && echo true || echo false)" <<<"$v") || return 0
  [ -z "$gone" ] || split=$(jq -c --arg b "$old" --arg w "$gone" '. + {resumed: $b} | .why += $w' <<<"$split") || return 0
  [ -n "$res" ] || [ "$(jq -r '.rules.splitissues' <<<"$c" 2>/dev/null)" != false ] || sf=splitcards # Cards with no GitHub issue: Split parts On
  # On, a split is filed; one that cannot be filed is recorded as a split not filed, and the issue is built whole (the
  # card is blocked when a slice it filed may stay open). Not while a slice that an earlier card filed for its grown
  # change is open (growopen(); one you opened, own, as for its other readers): a slice of this split could build its
  # work twice. A plan this card was to finish is then ended (splitend()). Bugs: a second copy of an open grown slice;
  # the plan's slices queued beside the issue; an issue someone else opened with a slice's note stopped the split.
  if [ "$rule" = on ] && [ "$(jq -r .verdict <<<"$split")" = split ]; then
    if ! x=$(growopen "$2") || ! x=$(jq -ce 'map(select(.own))' <<<"$x"); then x="the open follow-ups of #$2 could not be read"
    elif [ "$x" != '[]' ]; then x=$(jq -r '"\(map("#\(.n)") | join(", ")), " + if length == 1 then "a slice that an earlier card filed for a grown change, is still open"
      else "slices that earlier cards filed for its grown changes, are still open" end' <<<"$x")
    else x=''; fi
    if [ -n "$x" ]; then
      w=''; [ -z "$res" ] || w=$(splitend "$old" "$2" "$sf" "$made") || { splitstop "$1" "$2" "${w#. }"; return 1; }
      split=$(jq -c --arg r "$x" --arg w "$w" '.why += ". \($r[0:1] | ascii_upcase)\($r[1:]), so no slice is filed and the issue is built whole\($w)"' <<<"$split")
    else
      # stop (halt(), lib/runjobs.sh) leaves the card to finish from here: its slices are being filed. Its start line holds
      # the plan (the split and whether its slices are cards) before the first slice is filed, for splitplan(), on disk
      # (RECSYNC, append(), lib/records.sh: a line that is not ends the card). Bug: a power cut after a slice was
      # filed could lose the plan, and the next card filed that slice again. First, a `Depends on:` line the issue got after the pick gives the card back (depsback(), lib/pick.sh, as cardbuild() does): a slice names only the slices before it. Bug: with #6 added as the judge split the issue, the first slice built while #6 was open. Again once they are filed, before the split line: a card given back leaves its plan unrecorded, which holds its slices until the issue's next card (snapshot/upnext/). Bug: #6 added as the first slice was filed let it build. The judge's usage (w) goes on a judge line then. Bug: it was on no line.
      w=''; [ -z "$use" ] || w=$(jq -c --arg m "$model" '{of: "split"} + del(.model) + (if $m != "" then {model: $m} else {} end)' <<<"$use") || w=''; depsback "$1" "$2" "$CARDS/$1" "$w" || return 1; x=''; [ -n "$res" ] || x=$(jq -c --arg sf "$sf" '{plan: {split: ., cards: ($sf == "splitcards")}}' <<<"$split")
      RECSYNC=1 began "$1" "$2" file "$x" || { made='' nums='the plan of the split could not be recorded'; }
      if [ -z "$made" ]; then :
      elif nums=$($sf "$by" "$issue" "$(jq -c .slices <<<"$split")" 1 "$made"); then split=$(jq -c --argjson f "$nums" '. + $f' <<<"$split") nums=''
      elif [ $? = 2 ]; then splitstop "$1" "$2" "the slices of the split could not be filed whole: $nums"; return 1; fi # some may stay in the queue
      [ -z "$nums" ] || split=$(jq -c --arg r "$nums" '.why += "; the slices could not be filed, so the issue is built whole: \($r)"' <<<"$split"); ! jq -e '.filed' <<<"$split" >/dev/null || depsback "$1" "$2" "$CARDS/$1" "$w" || return 1
    fi
  fi
  # The split line ends the plan: with slices filed, on disk (RECSYNC) before the hold; revive() holds the umbrella of a card stopped between the two. Bugs: held first, a stop between left it held with its plan unrecorded, which no card took up; held after a line a power cut could lose, or not held by revive(), it was built whole beside its slices. A judge asked (splitcall()) puts its call's usage on the line, which the Board prices as the step split. Bug: its tokens were on no line, priced at $0.
  RECSYNC=$(jq -r 'if .filed then 1 else "" end' <<<"$split") record "$1" "$2" split "$(jq -r 'if .verdict == "split" then "split" else "kept" end' <<<"$split")" \
    "$(jq -c --arg k split --arg m "$model" --argjson u "${use:-null}" "$JUDGELINE" <<<"$split")"
  jq -e '.filed' <<<"$split" >/dev/null || return 0
  # The umbrella: held, told which slice covers each Done-when item, and its card closed; the issue stays open. Its slices become its parts (GitHub sub-issues): umbrellas() closes it once each is closed or landed.
  # On disk too (CTLSYNC, control() and ctlsync(), lib/control.sh): a power cut keeps the synced split line, and the hold with it. The hold keeps the umbrella's released entry (CONVEYOR_HOLDBY=split), so its parts read the text of the yes (relbody()).
  x=$(CONVEYOR_HOLDBY=split CTLSYNC=1 locked control hold "$2" 2>&1 >/dev/null) || echo "conveyor: card $1: #$2 was split, and could not be held: ${x:0:300}" >&2
  # shellcheck disable=SC2046 # one issue number a word
  if jq -e '.cards' <<<"$split" >/dev/null; then x='are cards with no GitHub issue and build it, and this issue is not built itself. It stays open and held until each of them lands, is already done on main or has its current card shut by you (a slice cut from a grown slice must land)'
  elif x=$(attachparts "$2" $(jq -r '.filed[]' <<<"$split")); then x='are its sub-issues and build it, and this issue is not built itself. It stays open and held until each of them is closed or lands'
  else echo "conveyor: card $1: #$2 was split; its slices could not all be made its sub-issues: $x" >&2
    x='build it, and this issue is not built itself. It stays open and held until each of them lands or is already done on main'; fi
  x=$(splitcomment "$size" "$split" "$x" "$ow")
  printf '%s' "$x" | gh_write issue comment "$2" --body-file - >/dev/null 2>&1 || echo "conveyor: card $1: #$2 was split; no comment could be added to it" >&2
  record "$1" "$2" closed ok "$(jq -c '{followups: .filed, reason: "split into \((.cards // (.filed | map("#\(.)"))) | join(", ")) under the rule Split large issues: this issue is their umbrella, held, and Conveyor closes it when each of them lands or is already done on main\(if .cards then ", or has its current card shut by you (a slice cut from a grown slice must land)" else "" end)"}' <<<"$split")"
  return 1
}
# splitfile()'s GHGATE for gh_write() (lib/issues.sh): it runs after the privacy check, just before gh, so the line it
# prints shows that a slice's create was sent and GitHub may have saved it, though gh failed.
SPLITSENT='conveyor: the slice was sent to GitHub'
splitsent() { echo "$SPLITSENT"; }
splitmockup() { # <parent number> <prompt|stored>
  if [ -f "$MOCKUPS/$1.html" ]; then
    if [ "$2" = prompt ]; then printf '\n\n%s' "$SPLITASKMOCKUP"
    else printf 'Mockup: stored (inherited from #%s)\n\n' "$1"; fi
  fi
}
splitfrom() { # <parent number>
  splitmockup "$1" stored
  fromtext "$1"
}
# The slices of a split, filed as follow-ups of <issue>: its priority, area and type labels and milestone, the follow-up
# label, a body opening "Follow-up of #<issue>", its Done-when items, the items of the parent it covers, and a `Depends
# on: #N` line for each slice it depends on. A slice of a grown change (growcheck()) names the files it builds again in
# place of the items it covers, and depends on <issue> too, as it builds on its change. They start held when the control
# record holds the parent (splitplace()), else queued. Prints {filed: their numbers, held: whether held}; when one
# cannot be filed or they cannot be placed, prints why and fails, the ones filed before it, the kept ones of <made> after
# it, and one GitHub saved though its create failed (splitlost()) held and withdrawn (splitback()): when a card took
# one, one could not be held or a close is not confirmed, the exit is 2, the reason naming each that may still be open. A failed
# create sent to gh (splitsent()) that no open issue shows is not known to be unsaved (GitHub may still be saving it),
# so its exit is 2 as well; one found and withdrawn, or one never sent (refused by the privacy check, say), gives 1.
# Bug: a lookup run before the slice showed let the parent be built whole. <made>
# (splitmade()) gives the slices <card> filed before it stopped: they are kept, only the others filed. A kept open one
# waits on each slice now in a place it depends on that its `Depends on:` does not name (`control depends`: filed for a
# withdrawn one, by this card or one that stopped first); else it prints why, nothing withdrawn, and the exit is 2. Bug:
# a kept slice that named only the closed one could start before the one in that place landed, also after a restart.
splitfile() { # <card> <issue json> <slices json> <1: the slices take the parent's place in the pick order; 0: not> [<made json>]
  local n k i out num nums=() add open='' more=() body held w r=1 pa sa t lost from
  n=$(jq -r .number <<<"$2") && k=$(jq length <<<"$3") || { echo "the slices could not be read"; return 1; }
  from=$(splitfrom "$n") || return 1
  mapfile -t more < <(jq -r --arg a "$AREA" --arg t "$TYPE" --argjson p "$PRIOS" '(.labels // [] | map(.name)
      | map(select(($a != "" and startswith($a)) or . == $t or IN($p[]))) | unique[] | "--label", .), (.milestone.title // empty | "--milestone", .)' <<<"$2")
  pa=$(jq -r --arg a "$AREA" '.labels // [] | map(.name | select(startswith($a))) | .[0] // empty' <<<"$2")
  for ((i = 0; i < k; i++)); do
    num=$(jq -r --argjson i "$i" '.[$i] // empty' <<<"${5:-[]}") || { echo "the slices filed before could not be read"; return 1; }
    if [ -n "$num" ]; then
      # The slices now in the places it depends on that its `Depends on:` lines do not name (an open one; a closed one
      # is done), read from the open issues (DEPS needs).
      out='the open issues could not be read'
      # shellcheck disable=SC2086 # one issue number a word
      add=$(jq -c --argjson i "$i" --argjson s "$(jq -cn '$ARGS.positional | map(tonumber)' --args "${nums[@]}")" '[.[$i].dependsOn // [] | .[] | $s[. - 1]]' <<<"$3") \
        && { [ "$add" = '[]' ] || { { [ -n "$open" ] || open=$(openissues number,body); } \
          && add=$(jq -r --argjson x "$num" --argjson a "$add" "$DEPS"'.[] | select(.number == $x) | $a - needs | .[]' <<<"$open") \
          && { [ -z "$add" ] || out=$(depends "$num" add $add 2>&1 >/dev/null); }; }; } \
        || { out=${out//$'\n'/; }; echo "slice $((i + 1)), #$num, filed before, could not be made to wait on the slices in the places it depends on: ${out:0:300}"; return 2; }
      nums+=("$num"); continue
    fi
    # A parent with no area label: each slice has the area of the first file it builds again, else of the file its body
    # names, else the map's other (filearea(), lib/areas.sh).
    out='' sa='' t=$(jq -r --argjson i "$i" '.[$i].files[0]? // empty' <<<"$3")
    body=$(jq -r --argjson i "$i" --argjson k "$k" --arg c "$1" --arg area "$AREA" --argjson sl "$3" --argjson nums "$(jq -cn '$ARGS.positional | map(tonumber)' --args "${nums[@]}")" --arg from "$from" \
      '. as $iss | ('"$SPLITSIZE"' | .doneWhen) as $dw | $iss | .number as $n | $sl[$i] as $s | (if $from == "" then "" else $from + "\n\n" end) as $from
      | if $s.files == null then
          "Follow-up of #\($n): slice \($i + 1) of \($k). Conveyor card \($c) split #\($n) under the rule Split large issues. #\($n) stays open and held until each of its slices lands or is already done on main.\n\n"
          + $from + "## The Done-when items of #\($n) this slice covers\n" + ($s.covers | map("- D\(.): \($dw[. - 1])") | join("\n"))
          + (if $s.dependsOn == [] then "" else "\n\n" + ($s.dependsOn | map("Depends on: #\($nums[. - 1])") | join("\n")) end)
        else
          "Follow-up of #\($n): slice \($i + 1) of \($k). Conveyor card \($c) moved this part out of its change for #\($n), which grew past the pack'"'"'s split.growFiles files, under the rule Split grown changes: #\($n) lands without it.\n\n"
          + $from + "## The files of that change this slice builds again\n" + ($s.files | map("- " + .) | join("\n"))
          + "\n\nDepends on: #\($n)" + ($s.dependsOn | map("\nDepends on: #\($nums[. - 1])") | join(""))
        end
        + "\n\n## Done when\n" + ($s.doneWhen | map("- " + .) | join("\n"))' <<<"$2") \
      && { [ -n "$pa" ] || sa=$(filearea "" "${t:-$body}") || sa=''; } \
      && out=$(printf '%s' "$body" | GHGATE=splitsent gh_write issue create --title "$(jq -r --argjson i "$i" '.[$i].title' <<<"$3")" --label "$FOLLOWUP" "${more[@]}" ${sa:+--label "$sa"} --body-file - 2>&1) \
      && num=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1) && num=${num##*/} && [ -n "$num" ] \
      || { if [[ $out != *"$SPLITSENT"* ]]; then lost='' w=''
           elif ! lost=$(splitlost "$1" "$n" "$((i + 1))"); then lost='' w=". Whether GitHub saved slice $((i + 1)) all the same could not be read: it may be open" r=2
           elif [ -z "$lost" ]; then w=". No open issue shows slice $((i + 1)) yet, but GitHub may still save it: it may be open" r=2; else w=''; fi
           out=${out//"$SPLITSENT"$'\n'/}
           # The kept slices at later places of <made> too, held before they close (splitback()). Bugs: a kept one not
           # reached yet stayed open beside the whole issue; a pick from a list asked before the close took one.
           t=$(jq -r --argjson i "$i" '.[$i + 1:][] | values' <<<"${5:-[]}") || { t='' w+=". The slices filed before could not be read: they may still be open" r=2; }
           # shellcheck disable=SC2086 # one issue number a word
           t=$(splitback "$n" 'filed before it' "${nums[@]}" $lost $t) || r=2; echo "slice $((i + 1)) was not filed: ${out:0:300}$w$t"; return "$r"; }
    nums+=("$num")
  done
  held=$(locked splitplace "$n" "$4" "${5:-[]}" "${nums[@]}") && [[ $held =~ ^(true|false)$ ]] \
    || { w=$(splitback "$n" filed "${nums[@]}") || r=2
         echo "the control record could not be read or written, so the slices could not be held or queued as their issue is$w"; return "$r"; }
  jq -cn --argjson h "$held" '{filed: ($ARGS.positional | map(tonumber)), held: $h}' --args "${nums[@]}"
}
# The slices of a split as cards with no GitHub issue (rules.splitissues false: tcadd(), lib/testaction.sh), in the
# place of splitfile()'s issues: the same bodies, each `Depends on:` line naming the card id of an earlier slice, the
# parent's priority, area and type labels and the follow-up label as the stand-in issue's, held when the control record
# holds <issue>. Prints {filed: [], cards: their ids, held: whether they start held, labels: {<id>: the labels of its
# entry}} (an entry the record does not hold left out), which the split line keeps: partrestore() (lib/partwait.sh) puts
# a part's entry back with them once the parent is closed and so in no open-issue list. When one cannot be made, prints
# why and fails, the ones made before it and the kept ones of <made> after it taken out again (splitdrop(): when one
# stays, the exit is 2). <made>: as
# splitfile()'s.
splitcards() { # <card> <issue json> <slices json> <unused: 1 or 0, as splitfile()> [<made json>]
  local n k i body held ids=() id x labels later=() from
  n=$(jq -r .number <<<"$2") && k=$(jq length <<<"$3") || { echo "the slices could not be read"; return 1; }
  from=$(splitfrom "$n") || return 1
  held=$(jq -r --argjson n "$n" 'if .held | index($n) != null then "held" else "" end' <<<"$(ctl 2>/dev/null)") || held=''
  labels=$(jq -c --arg a "$AREA" --arg t "$TYPE" --arg f "$FOLLOWUP" --argjson p "$PRIOS" '(.labels // [] | map(.name) | map(select(($a != "" and startswith($a)) or . == $t or IN($p[]))) | unique) + [$f]' <<<"$2") \
    || { echo "the labels of #$n could not be read"; return 1; }
  for ((i = 0; i < k; i++)); do
    id=$(jq -r --argjson i "$i" '.[$i] // empty' <<<"${5:-[]}") || { echo "the slices made before could not be read"; return 1; }
    [ -z "$id" ] || { ids+=("$id"); continue; }
    body=$(jq -r --argjson i "$i" --argjson k "$k" --arg c "$1" --arg area "$AREA" --argjson sl "$3" --argjson ids "$(jq -cn '$ARGS.positional' --args "${ids[@]}")" --arg from "$from" \
      '. as $iss | ('"$SPLITSIZE"' | .doneWhen) as $dw | .number as $n | $sl[$i] as $s | (if $from == "" then "" else $from + "\n\n" end) as $from
      | "Follow-up of #\($n): slice \($i + 1) of \($k). Conveyor card \($c) split #\($n) under the rule Split large issues. #\($n) stays open and held until each of its slices lands, is already done on main or has its current card shut by you (a slice cut from a grown slice must land).\n\n"
        + $from + "## The Done-when items of #\($n) this slice covers\n" + ($s.covers | map("- D\(.): \($dw[. - 1])") | join("\n"))
        + (if $s.dependsOn == [] then "" else "\n\n" + ($s.dependsOn | map("Depends on: \($ids[. - 1])") | join("\n")) end)
        + "\n\n## Done when\n" + ($s.doneWhen | map("- " + .) | join("\n"))' <<<"$2") \
      && id=$(tcadd "" "$(jq -r --argjson i "$i" '.[$i].title' <<<"$3")" "$body" "$held" "Split part of #$n" "$labels" "$n") \
      || { # The kept cards at later places of <made> too. Bug: one not reached yet stayed queued beside the whole issue.
           mapfile -t later < <(jq -r --argjson i "$i" '.[$i + 1:][] | values' <<<"${5:-[]}") && jq -e . <<<"${5:-[]}" >/dev/null \
             || { echo "slice $((i + 1)) was not made a card, and the cards made before could not be read, so they may stay in the queue"; return 2; }
           x=$(splitdrop "${ids[@]}" "${later[@]}") || { echo "slice $((i + 1)) was not made a card, and of the cards made before it, $x"; return 2; }
           echo "slice $((i + 1)) was not made a card"; return 1; }
    ids+=("$id")
  done
  x=$(jq -c '[.cards[]? | select((.id | IN($ARGS.positional[])) and (.labels | type == "array" and all(type == "string"))) | {(.id): .labels}] | add // {}' "$TACARDS" --args "${ids[@]}" 2>/dev/null) || x='{}'
  jq -cn --argjson h "$([ -n "$held" ] && echo true || echo false)" --argjson l "$x" '{filed: [], cards: $ARGS.positional, held: $h, labels: $l}' --args "${ids[@]}"
}
# Under the lock: the slices of <issue> start where it is now. The control record is read here, not taken from the
# card: the card's copy is the one the loop read before the pick, and an owner's release of the issue just
# before its pick is not in it (#782). Held when the record holds <issue>, dated as `control hold` dates them; and
# with <order> 1, when the pick order names <issue>, the slices stand in its place there, in their order. The kept
# slices <made> (splitmade(), the numbers in it) whose hold is still the one a withdrawal set (splitmine(), lib/grow.sh)
# are queued when <issue> is; a hold of anyone else stays. Prints whether they are held (true or false). Bugs: a kept
# slice that an earlier card held to withdraw it (splitback()), with a close GitHub did not confirm, stayed held after
# the split was filed whole, so its umbrella waited on a slice the loop could not pick; and a kept slice the owner held
# was queued.
splitplace() { # <issue> <order: 1 or 0> <made json> <slice>...
  local n=$1 o=$2 k=$3 c new h d; shift 3
  k=$(splitmine "$k" "$@") && c=$(ctl) && new=$(jq -c --argjson n "$n" --argjson o "$o" --argjson k "$k" '($ARGS.positional | map(tonumber)) as $s
    | (if .held | index($n) != null then .held = (.held + $s | unique) else .held -= $k end)
    | if $o == 1 and (.order | index($n) != null) then .order |= (index($n) as $i | .[:$i] + $s + (.[$i + 1:] - $s)) else . end' --args "$@" <<<"$c") \
    && h=$(jq -r --argjson n "$n" '.held | index($n) != null' <<<"$new") && d=$(jq -r --argjson c "$c" '$c.held - .held | .[]' <<<"$new") \
    && ctlput "$c" "$new" || return 1
  # shellcheck disable=SC2086 # one issue number a word
  if [ "$h" = true ]; then movedlocked movedhold hold "$new" "$@"; elif [ -n "$d" ]; then movedlocked movedhold release "$new" $d; fi
  # Filed whole, the slices' holds are no longer a withdrawal's: their notes go (splitunnote(), lib/control.sh).
  splitunnote "$@"
  echo "$h"
}
# Under the lock: when the pick order no longer names <issue> and names one of its <slice>s that splitend() withdraws
# (splitplace() put them in its place), <issue> takes the place of the first of them, and they leave the order. Bug: a plan ended after
# splitplace() left the slices' place to closed issues, so the slices of the next split could not take #<issue>'s place.
splitslot() { # <issue> <slice>...
  local n=$1 c new; shift
  c=$(ctl) && new=$(jq -c --argjson n "$n" '($ARGS.positional | map(tonumber)) as $s
    | if .order | index($n) != null then . else ([.order // [] | to_entries[] | select(.value | IN($s[])) | .key] | first) as $i
      | if $i == null then . else .order |= .[:$i] + [$n] + (.[$i:] - $s) end end' --args "$@" <<<"$c") && ctlput "$c" "$new"
}
# Takes each card <id> out of the queue (tcdrop()). When one stays in it (a card picked it first, or it could not be taken out), or the queue cannot be read
# after, prints which (or that) and fails; so too, with none taken out, when one (a landed part an older engine trimmed: splitgone(), lib/grow.sh) or the queue is not there before. Bug: Off built the issue whole beside it.
splitdrop() { # <id>...
  local x; [ $# != 0 ] || return 0
  x=$(jq -r --argjson s "$(jq -cn '$ARGS.positional' --args "$@")" '[.cards[].id] as $q | $s - $q | join(", ")' "$TACARDS" 2>/dev/null) || { echo "the queue could not be read before, so none is taken out"; return 1; }
  [ -z "$x" ] || { echo "$x left it before: a card picked it, so the split's work has started, and none is taken out"; return 1; }; for x; do tcdrop "$x"; done
  x=$(jq -r --argjson s "$(jq -cn '$ARGS.positional' --args "$@")" '[.cards[] | select(.id | IN($s[])) | .id] | join(", ")' "$TACARDS" 2>/dev/null) \
    || { echo "the queue could not be read after, so they may still be in it"; return 1; }
  [ -z "$x" ] || { echo "$x stays in it: a card picked it first, or it could not be taken out"; return 1; }
}
# Blocks card <card> of <issue> with no split line, as slices of a split may stay in the queue (<why>): built whole
# beside them, the issue could build their work twice. The plan stays unrecorded, so the next card reads it again.
splitstop() { # <card> <issue> <why>
  block "$1" "$2" "$CARDS/$1" "split: $3. Built whole beside them, #$2 could build their work twice"
}
# Ends the plan of card <card> for <issue> that no split line records (splitcheck()): the slices <made> (splitmade())
# it filed are held and give <issue> back their place in the pick order (splitfence()), then they are withdrawn
# (splitwithdraw()); or its cards with no GitHub issue are taken out of the queue (splitdrop()). Prints the end of the
# split line's why that says so. Fails when one may stay in the queue (GitHub did not confirm a close; a card picked
# it first, given back by `retry` or not; the queue could not be read; one left it, landed: none is taken out), or when a card took one of the issues
# (splitbusy(): none is closed then, as a close does not stop that card): the caller blocks the card (splitstop()).
# Bugs: the issue was built whole beside a slice left in the queue, or beside one whose card had started (also one a
# pick took after the last check, from an open list it asked before the close); the place was lost.
splitend() { # <card> <issue> <splitfile or splitcards> <made json>
  local s=() w x f r=0
  mapfile -t s < <(jq -r '.[] // empty' <<<"$4")
  w=". Card $1 stopped before it filed the whole split it planned for #$2"
  if [ ${#s[@]} = 0 ]; then w+=", and it had filed no slice"
  elif [ "$3" = splitfile ]; then
    f=$(locked splitfence "$2" "${s[@]}") || { f=${f:-the lock of the card records could not be taken, so whether a card took one of its slices is not known}; echo "$w. ${f^}, so none is withdrawn"; return 1; }
    printf -v x '#%s, ' "${s[@]}"; w+=", so its slices ${x%, } are withdrawn$f"
    x=$(splitwithdraw "$2" "${s[@]}") || { w+=". Conveyor could not confirm that GitHub closed $x: they may still be open"; r=1; }
  else
    printf -v f '%s, ' "${s[@]}"; if x=$(splitdrop "${s[@]}"); then w+=", so its cards ${f%, } are taken out of the queue"
    else w+=", so its cards ${f%, } were to be taken out of the queue, but $x"; r=1; fi # Bug: "are taken out" beside "none is".
  fi
  echo "$w"; return "$r"
}
# Off builds the issue whole. Bug: Off did not read the plan, and left its slices queued.
# End the plan without a hash: a later check of the same text still needs the judge.
splitretire() { # <card> <issue> <old card> <splitfile or splitcards> <made json> <why>
  local gone
  gone=$(splitend "$3" "$2" "$4" "$5") || { splitstop "$1" "$2" "${gone#. }"; return 1; }
  RECSYNC=1 record "$1" "$2" split ended "$(jq -cn --arg c "$3" --arg w "$6$gone" '{split: {verdict: "ended", resumed: $c, why: $w}}')"
  echo "conveyor: card $1: $6$gone" >&2
}
# The newest split that a card of <issue> planned (the plan on its start line of the filing, splitcheck()) and that no
# split line records: neither the card's own line nor that of a card that finished it (split.resumed). Prints
# "<card>\t<plan json>", nothing when there is none; fails when the records cannot be read.
splitplan() { # <issue>
  local m live=(issue cards "$1")
  # skipunknown needs the original line numbers, before the issue filter.
  if m=$(checkedunknown "$STATE.checked" "$(checkver)") && [ -n "${m##* }" ]; then
    live=(issuecards "$1" "${m##* }")
  fi
  stdb ask "${live[@]}" -- issue retried "$1" | jq -sr --argjson n "$1" '[.[] | objects | select(.issue == $n)]
    | [.[] | select(.step == "split") | .card, (.split.resumed // empty)] as $done
    | [.[] | select(.step == "start" and .plan != null and (.card | IN($done[]) | not))] | last // empty | "\(.card)\t\(.plan | tojson)"'
  # Kept at once: the first test replaces PIPESTATUS. Bug: the second read an unset item, and set -u failed the call.
  local s=("${PIPESTATUS[@]}"); [ "${s[0]}" = 0 ] && [ "${s[1]}" = 0 ]
}
# The slices of <issue> that card <card> filed or made for its plan before it stopped (splitfile(), splitcards()): the
# issues, open or closed, with the follow-up label or not, or the queue's cards with no GitHub issue, picked or not,
# with a line of their own text (BODYLINES) that names <card> as the card that split <issue>. Prints a JSON list with
# the issue number or card id of each slice by its place (null: not filed yet). A slice that is already picked or built
# is kept as it is, so no card builds a slice twice; one closed as not planned (splitwithdraw(): the card withdrew it
# when a later slice could not be filed) is not filed yet, as it was never built. Bugs: a withdrawn slice counted as
# filed, so the umbrella closed once the others landed, and its work was never built; the list stopped at the newest
# 1000 follow-ups, and a slice older than them was filed again; an owner's edit (the label taken off, a heading above
# that line) hid a slice, and it was filed again, or left in the queue. When they cannot be read, prints why and fails.
splitmade() { # <card> <issue> <splitfile or splitcards>
  local l s x d=()
  if [ "$3" = splitcards ]; then
    l='[]'; [ ! -s "${TACARDS:-}" ] || l=$(jq -ce '.cards | arrays | map({number: .id, body})' "$TACARDS") \
      || { echo "the queue of cards with no GitHub issue could not be read, so the slices that card $1 made for #$2 are not known"; return 1; }
  else
    l=$(ghissues all number,body,state) || { echo "the issues could not be read, so the slices that card $1 filed for #$2 are not known"; return 1; }
  fi
  l=$(ownbodied "$l") && l=$(jq -c --arg n "$2" --arg c "$1" "$BODYLINES$SLICENOTE"'[.[] | . as $e | [bodylines[] | slicenote? | select(.p == $n and .c != null and (.rest | startswith("split #\($n) under the rule Split large issues.")))] | .[0] // empty | select(.c == $c)
      | {i: (.i | tonumber), v: $e.number, closed: ($e.state == "CLOSED")}]' <<<"$l") \
    || { echo "the slices that card $1 filed for #$2 could not be read"; return 1; }
  # Why each closed one was closed: GitHub's list does not give it.
  for x in $(jq -r '.[] | select(.closed) | .v' <<<"$l"); do
    s=$(gh_run api graphql -F owner='{owner}' -F repo='{repo}' -F number="$x" -f query='query($owner: String!, $repo: String!, $number: Int!) {
      repository(owner: $owner, name: $repo) { issue(number: $number) { stateReason } } }' 2>/dev/null | jq -er '.data.repository.issue.stateReason | strings' 2>/dev/null) \
      || { echo "why #$x was closed could not be read, so whether card $1 withdrew it is not known"; return 1; }
    [ "$s" != NOT_PLANNED ] || d+=("$x")
  done
  l=$(jq -c --argjson d "$(jq -cn '$ARGS.positional | map(tonumber)' --args "${d[@]}")" 'reduce (.[] | select(.v | IN($d[]) | not)) as $s ([]; .[$s.i - 1] = $s.v)' <<<"$l") \
    || { echo "the slices that card $1 filed for #$2 could not be read"; return 1; }; [ "$3" != splitcards ] || l=$(splitgone "$1" "$2" "$l") || { echo "$l"; return 1; }; echo "$l" # with the picked parts gone from the queue (splitgone(), lib/grow.sh)
}
# A change that grew while it was built (#448). card() calls growcheck() before each review of a card of an issue of
# its own or of a split part (not a branch), until it has asked the judge once (it sets the caller's grown). With
# Split grown changes set to Shadow or On, a card whose issue is no follow-up, and whose staged change holds more files than the pack's
# split.growFiles (documentation, *.md, left out), the judge is given the issue, the files with their lines added and
# removed, and the change (its first GROW_DIFF characters), once and SPLIT_TIMEOUT at most. A split part (a card of
# issue 0 whose picked line has noIssue "Split part of #<n>", growpart()) is checked as well, follow-up label and all,
# against the pack's split.partFiles; every other card of issue 0 (a main-red fix card, say) is not. It answers keep, or the
# core files that stay on the card and 1 to 5 slices (6 parts at most, as a split), each a title, Done-when items and the files it takes (GROWASK).
# An answer is used only when it holds to the rules (GROWREAD): every file of the change is in exactly one part, the
# core holds one at least, and a slice depends only on slices before it.
# growcheck() keeps the change whole if the slices together would move GROW_KEEP files or fewer.
# The card's grown line records it (JUDGELINE, k grown): result split or kept, grown {mode, files (the count before), limit, verdict
# (keep, split, invalid, failed), why, core, slices ({title, doneWhen, files, dependsOn}), filed and after (On: the issues filed, and the count once their files are dropped),
# cards (On, a split part: the cards made for its slices, with filed []), withdrawn (On: the open slices of earlier cards of the issue closed in their place, growprior(); when one cannot be closed, those closed before it),
# answer}, model, and the judge call's effort, sec, tokens and usage (splitcall()'s use, as a split line holds them: spent() and the Board price it). In Shadow that is all.
JUDGELINE='{($k): .} + (if $m != "" and .verdict != "under" then {model: $m} else {} end) + ($u // {} | del(.model))' # a split or grown line ($k) with splitcall()'s model ($m) and use ($u); an under split asked no judge
# On, a split part's slices are cards with no GitHub issue (growparts()), with no growprior(), growwait(), growclose() nor
# growafter() (they read GitHub follow-ups, which a part has none of); its slices' files go back to HEAD and its fix
# session runs as below. A slice is a split part too, so it is checked again before its own review. On, for an issue, each open
# issue that waits on an earlier slice the new ones replace is made to wait on the issue too (growwait()), those earlier
# slices are closed (growclose()), then the slices are filed as follow-ups of the issue (splitfile(), held or
# queued as the issue is, and each held when one it replaces was; an open issue that waited on one of those waits on
# the new ones that take its files too, growafter(); a run limited by --only to the issue takes them too, snapshot/upnext/),
# their files are put back to what HEAD has (a file the change added is removed), and one fix session (GROWFIX) makes
# what is left work alone; the card then goes on to its review, unless open slices a stopped filing left take files of
# what is left (growbeside(), lib/grow.sh): then it is blocked. Slices that cannot be filed, earlier slices that cannot
# be read or closed, or a hold or `Depends on:` that cannot be put on the new slices (they are withdrawn), leave the
# change whole, and the line says why. When GitHub does not confirm the close of a slice it filed, or a slice sent to
# GitHub whose create failed is not in the open issues (GitHub may still save it, splitfile()), the card is blocked
# (growstop()).
GROW_DIFF=60000
GROWASK='A coding session built the change below for the issue below. The change has grown to <files> files (documentation
left out), past the <limit> files the project allows one change: a change this large is slow to review and to test.
Decide whether to keep only its core on this card, and move the rest into 1 to 5 follow-up issues (slices), each
built later as a change of its own.
The rules of a split:
- The core is the part the issue needs. It stays a complete change that works on its own and meets every Done-when
  item of the issue.
- A slice is a part the issue does not need: a complete change that works on its own once the core has landed. It
  has a title, Done-when items of its own, and the files of the change it takes (those files go back to what main
  has on this card, and the slice builds them again).
'"$SPLITASKDONE"'
- Each file of the change is in exactly one part: the core or one slice. The core has one file at least.
- A slice that changes the same code as an earlier slice depends on it: give the numbers of the earlier slices it
  depends on (1 is the first slice).
Keep the change whole when its parts cannot each work on their own. When you are not sure, keep it.
Answer with exactly one JSON object and nothing else, one of:
{"verdict": "keep", "why": "<one line>"}
{"verdict": "split", "why": "<one line>", "core": ["<file>"], "slices": [{"title": "<title>", "doneWhen": ["<item>"], "files": ["<file>"], "dependsOn": [<number of an earlier slice>]}]}'
# The judge's answer (its input, raw) against those rules, $files the change's files: as SPLITREAD reads one.
GROWREAD="$SPLITTYPES"'
  def twice: group_by(.) | map(select(length > 1) | .[0]);
  ($ARGS.named.fullcmds // []) as $fullcmds
  | . as $raw | (index("{")) as $s | (rindex("}")) as $e | select($s != null and $e != null and $s < $e) | .[$s:$e + 1] | fromjson? | objects
  | (.why | if type == "string" then .[0:300] else "" end) as $why
  | (if .verdict == "keep" then null
     elif .verdict != "split" then "the verdict is neither keep nor split"
     elif (.slices | type) != "array" or (.slices | length) < 1 or (.slices | length) > 5 then "not 1 to 5 slices"
     elif (.core | strs | not) then "the core has no files"
     elif any(.slices[]; (.title | type) != "string" or (.title | test("\\S") | not)) then "a slice has no title"
     elif any(.slices[]; .doneWhen | strs | not) then "a slice has no Done-when items of its own"
     elif any(.slices[]; .files | strs | not) then "a slice takes no files"
     elif any(.slices | to_entries[]; .key as $k | .value.dependsOn // [] | (nums | not) or any(.[]; . < 1 or . > $k)) then "a slice depends on a slice that is not before it"
     elif any(.slices[]; (.doneWhen | map(gsub("\\s+"; " ") | select(fullsuiteitem($fullcmds) | not))) == []) then "a slice has no Done-when items of its own after dropping Conveyor-owned full-suite checks"
     else [.core[], .slices[].files[]] as $all
       | if ($all - $files) != [] then "it names \(($all - $files) | unique | join(", ")), which the change does not hold"
         elif ($files - $all) != [] then "no part holds \(($files - $all) | join(", "))"
         elif ($all | twice) != [] then "more than one part holds \($all | twice | join(", "))" else null end end) as $bad
  | if $bad != null then {verdict: "invalid", why: $bad, answer: $raw[0:2000]}
    elif .verdict == "keep" then {verdict: "keep", why: $why}
    else {verdict: "split", why: $why, core: (.core | unique), slices: [.slices[] | {title: (.title | gsub("\\s+"; " ") | .[0:200]),
      doneWhen: (.doneWhen | map(gsub("\\s+"; " ") | select(fullsuiteitem($fullcmds) | not))),
      files: (.files | unique), dependsOn: (.dependsOn // [] | unique)}]} end'
GROWFIX='# The change was split for its size
The change grew past the files the project allows one change. The judge kept its core on this card and moved the
parts below into follow-up issues, and the engine put their files back to what main has. Make the change that is left
complete and working on its own: fix what still uses the parts moved out. Do not build those parts again here; their
issues build them. Change nothing else.'
# The earlier slices of an issue's grown change (growprior(), growgone()) and a split part's side of the check
# (growpart(), growparts()).
. "${BASH_SOURCE[0]%/*}/grow.sh" || return 1 # by its own path: a test sources this file alone, with no HERE
. "${BASH_SOURCE[0]%/*}/whole.sh" || return 1 # wrgate(): the whole-feature review before a parent with parts closes (umbrellas())
# The files of the staged change of <worktree>, documentation (*.md) left out, as a JSON list.
growfiles() { git -C "$1" add -A && git -C "$1" diff --cached --no-renames --name-only HEAD -- . ':!*.md' | jq -Rsc 'split("\n") | map(select(. != ""))'; }
growcheck() { # <card> <issue> <worktree> <issue json> <the sessions' prompt>: 0 when the card goes on as it was; 2 when it goes on split; 1 when it blocked
  local c=${CARDCTL:-} rule lim files k p d ans model='' use='' v g nums f t after u o x w part='' ids sn fc
  [ "$2" != 0 ] || { part=$(growpart "$1") && [ -n "$part" ]; } || return 0
  [ -n "$c" ] || c=$(ctl 2>/dev/null) || return 0
  rule=$(jq -r '.rules.grown // "off"' <<<"$c" 2>/dev/null)
  # Each way on with no slice filed first blocks on open slices a stopped grown filing left on this change's files
  # (growbeside(), lib/grow.sh). Bug: the kept patch was built whole beside them and they built the same files again.
  [ "$rule" = shadow ] || [ "$rule" = on ] || { [ -n "$part" ] || growbeside "$1" "$2" "$3"; return; }
  [ -n "$part" ] || ! jq -e --arg fu "$FOLLOWUP" 'any(.labels[]?; .name == $fu)' <<<"$4" >/dev/null 2>&1 || { growbeside "$1" "$2" "$3"; return; }
  packget "split.$([ -n "$part" ] && echo partFiles || echo growFiles)" lim && files=$(growfiles "$3") && k=$(jq length <<<"$files") || { [ -n "$part" ] || growbeside "$1" "$2" "$3"; return; }
  [ "$k" -gt "$lim" ] || { [ -n "$part" ] || growbeside "$1" "$2" "$3"; return; }
  # shellcheck disable=SC2034 # card()'s local: its later reviews ask no more
  grown=1
  p=${GROWASK//'<files>'/$k}; p=${p//'<limit>'/$lim}
  p+=$'\n\n'$(jq -r '"# The issue: #\(.number) \(.title // "")\n\n\(.body // "")"' <<<"$4")
  p+=$(splitmockup "${part:-$2}" prompt)
  p+=$'\n\n# The files of the change (lines added, lines removed)\n'$(git -C "$3" diff --cached --no-renames --numstat HEAD -- . ':!*.md')
  d=$(git -C "$3" diff --cached --no-renames HEAD -- . ':!*.md')
  p+=$'\n\n# The change\n'"${d:0:$GROW_DIFF}"; [ "${#d}" -le "$GROW_DIFF" ] || p+=$'\n(the rest of the change is left out)'
  if ! fc=$(fullsuitecmds); then v='{"verdict":"failed","why":"the project pack could not be read"}'
  elif ! splitcall "$c" "$p"; then v=$(jq -cn --arg r "$ans" '{verdict: "failed", why: $r}')
  else v=$(jq -Rsc --argjson files "$files" --argjson fullcmds "$fc" "$GROWREAD" <<<"$ans" 2>/dev/null)
    [ -n "$v" ] || v=$(jq -cn --arg a "${ans:0:2000}" '{verdict: "invalid", why: "the answer held no JSON object", answer: $a}'); fi
  g=$(jq -c --arg m "$rule" --argjson k "$k" --argjson l "$lim" --argjson keep "$GROW_KEEP" '
    {mode: $m, files: $k, limit: $l} + .
    | ($k - (.core | length)) as $moved
    | if .verdict == "split" and $moved <= $keep then
        .verdict = "keep" | .why = "The slices would move \($moved) file\(if $moved == 1 then "" else "s" end). The change stays whole for \($keep) files or fewer."
      else . end' <<<"$v") || { [ -n "$part" ] || growbeside "$1" "$2" "$3"; return; }
  if [ "$rule" = on ] && [ "$(jq -r .verdict <<<"$g")" = split ]; then
    # A split part (part) has no GitHub follow-ups: no earlier slices are read, waited on or closed for it.
    if [ -z "$part" ] && { ! u=$(growprior "$2" "$(jq -c .slices <<<"$g")" "$files" "$1") || ! o=$(jq -c 'map(select(.open) | .n)' <<<"$u"); }; then
      g=$(jq -c --arg r "$u" '.why += "; no slice is filed, so the change is kept whole: \($r)"' <<<"$g")
    elif [ -z "$part" ] && ! x=$(growwait "$2" "$(jq -c 'map(.n)' <<<"$u")"); then
      g=$(jq -c --arg r "$x" '.why += "; no slice is filed, so the change is kept whole: \($r)"' <<<"$g")
    # stop (halt(), lib/runjobs.sh) leaves the card to finish from here: its slices are being filed. Its start line names
    # the slices it files in place of, on disk (replaces, RECSYNC: growgone() reads it after a stop): those it closes
    # (open), and those a stopped card closed for the files its slices take, as growafter() hands them (bugs: a stop
    # before growafter() left the replacement unheld; an edited slice of other files, or a file moved out of the slice
    # before its close, took the hold), and the files of each slice it files (slices: growopen(), growleft()). A split
    # part's line has none, and is written all the same (shutopen(), lib/stuck.sh). Bug: stop left a part's first slice card queued.
    elif ! RECSYNC=1 began "$1" "$2" file "$(if [ -n "$part" ]; then echo '{"replaces":[]}'; else jq -c --argjson s "$(jq -c '[.slices[].files[]]' <<<"$g")" --argjson l "$(jq -c '.slices | map({files})' <<<"$g")" '{replaces: map(if .open then {n, files, open} else {n, files: [.files[] | select(IN($s[]))]} | select(.files != []) end), slices: $l}' <<<"$u"; fi)"; then
      g=$(jq -c '.why += "; no slice is filed, so the change is kept whole: the start of the filing could not be recorded"' <<<"$g")
    elif [ -z "$part" ] && ! nums=$(growclose "$1" "$2" "$o"); then
      g=$(jq -c --arg r "${nums%%$'\n'*}" --argjson c "${nums#*$'\n'}" '.why += "; no slice is filed, so the change is kept whole: \($r)" | if $c == [] then . else . + {withdrawn: $c} end' <<<"$g")
    elif { [ -n "$part" ] || g=$(jq -c --argjson u "$o" 'if $u == [] then . else . + {withdrawn: $u} end' <<<"$g"); } \
      && nums=$(if [ -n "$part" ]; then growparts "$1" "$part" "$4" "$(jq -c .slices <<<"$g")"; else splitfile "$1" "$4" "$(jq -c .slices <<<"$g")" 0; fi); x=$?; [ "$x" != 0 ]; then
      [ "$x" != 2 ] || { growstop "$1" "$2" "$3" "$g" "the slices could not be filed whole: $nums"; return 1; } # some may stay open
      g=$(jq -c --arg r "$nums" '.why += "; the slices could not be filed, so the change is kept whole: \($r)"' <<<"$g")
    elif ids=$(jq -c '.cards // null' <<<"$nums") && nums=$(jq -c .filed <<<"$nums") && [ -z "$part" ] && ! x=$(growafter "$2" "$u" "$(jq -c .slices <<<"$g")" "$nums"); then
      # What held the earlier slices back could not be put on the new ones: they are withdrawn, and the change is kept
      # whole. Bug: a new slice the owner's hold or a `Depends on:` should have held back went in the queue.
      # shellcheck disable=SC2046 # one issue number a word
      w=$(splitwithdraw "$2" $(jq -r '.[]' <<<"$nums")) || { growstop "$1" "$2" "$3" "$g" "$x; GitHub did not confirm the close of the slices filed $w"; return 1; }
      g=$(jq -c --arg r "$x" --argjson f "$nums" '.why += "; the slices filed (\($f | map("#\(.)") | join(", "))) are withdrawn, so the change is kept whole: \($r)"' <<<"$g")
    else
      # Each file a slice takes goes back to what HEAD has; one the change added is removed. A split part's slices are
      # cards (ids, with filed []): the grown line names them as cards.
      g=$(jq -c --argjson f "$nums" --argjson c "$ids" '. + {filed: $f} + (if $c == null then {} else {cards: $c} end)' <<<"$g")
      sn=$(jq -r '.cards // (.filed | map("#\(.)")) | join(", ")' <<<"$g")
      while IFS= read -r f; do
        if git -C "$3" cat-file -e "HEAD:$f" 2>/dev/null; then git --literal-pathspecs -C "$3" restore --source=HEAD --staged --worktree -- "$f"
        else git --literal-pathspecs -C "$3" rm -qf -- "$f"; fi >/dev/null 2>&1 \
          || { record "$1" "$2" grown split "$(jq -c --arg k grown --arg m "$model" --argjson u "${use:-null}" "$JUDGELINE" <<<"$g")"
               block "$1" "$2" "$3" "split for its size: the engine could not drop $f from the change; its slices are filed as $sn"; return 1; }
      done < <(jq -r '.slices[].files[]' <<<"$g")
      after=$(growfiles "$3" | jq length) || after=null
      g=$(jq -c --argjson a "${after:-null}" '. + {after: $a}' <<<"$g")
    fi
  fi
  record "$1" "$2" grown "$(jq -r 'if .verdict == "split" then "split" else "kept" end' <<<"$g")" \
    "$(jq -c --arg k grown --arg m "$model" --argjson u "${use:-null}" "$JUDGELINE" <<<"$g")"
  jq -e '.filed' <<<"$g" >/dev/null || { [ -n "$part" ] || growbeside "$1" "$2" "$3"; return; }
  began "$1" "$2" fix
  t=$GROWFIX$'\n'$(jq -r '[.cards // (.filed | map("#\(.)")), .slices] | transpose[] | "- \(.[0]) \(.[1].title): \(.[1].files | join(", "))"' <<<"$g"); t=$(WARMRESUME=1 session "$3" "$5"$'\n\n'"$t" fix builder "$t" "$5") \
    || { block "$1" "$2" "$3" "fix: $t"; return 1; }
  DWDROPPED=$(jq -r '.slices[].files[]' <<<"$g") checkedgate "$1" "$2" "$3" "$4" "$5" fix "$(jq -c --arg r "split for its size: $k files, $(jq -r .after <<<"$g") after; its slices are $sn" '. + {reason: $r}' <<<"$t")" || return 1
  [ -n "$part" ] || growbeside "$1" "$2" "$3" || return 1; return 2 # Bug: growprior() left a stopped filing's slice open beside the core
}
# The slices that cards of <issue> filed for their grown changes and that are still open: a JSON list of {n, by, own,
# at, files}. One is an open issue that a grown line of <issue> names as filed, or whose body is that of a grown slice
# of <issue> (splitfile(): a line that starts "Follow-up of #<issue>: slice ", and the note that the part was moved out
# of its change, the heading of its files or a by that a start line of a filing of <issue> names, each on a line of its
# own text, BODYLINES, not in a quote or a code block; a slice filed just before a restart has no grown line), with or
# without the follow-up label. at: [i, k] of "slice <i> of <k>", or null. files: the "- " lines under its heading now
# (owner edits count; blank lines skipped), else its grown line's, else slice i of the k card by planned at its filing's
# start (growcheck()). by: the card its slice line names ("Conveyor card <card>" after "slice <i> of <k>.", whatever
# words the owner put after it), else null. own: true when the owner or a login of the pack's owners list opened it, as
# for the engine's slices (openedby(), lib/paths.sh): splitcheck(), growresume(), growprior() and growleft() take no other. Bugs: an
# owner's edit hid an open slice, so it was filed again; a blank line or a renamed heading hid its files; a reworded
# note left a real replacement unheld, also with its heading renamed; an issue anyone else opened with a slice's note
# took its hold, blocked the card or was closed as a slice. Fails when the open issues or the records cannot be read.
growopen() { # <issue>
  local l r
  r=$(stdb ask issue cards "$1" -- issue retried "$1" 2>/dev/null) && r=$(jq -sc --argjson n "$1" "$GROWPLAN"'[.[] | objects | select(.issue == $n)] | {filed: ([.[] | select(.step == "grown" and (.grown.filed | type) == "array")
      | [.grown.filed, .grown.slices // []] | transpose[] | select(.[0] != null) | {key: (.[0] | tostring), value: (.[1].files // [])}] | from_entries), plan: ([.[] | select(.step == "start" and (.replaces | type) == "array"
      and (.slices | growplan) != null) | {key: .card, value: .slices}] | from_entries), started: ([.[] | select(.step == "start" and (.replaces | type) == "array") | .card] | unique)}' <<<"$r" 2>/dev/null) && [ -n "$r" ] || return 1
  l=$(openissues number,body,authorAssociation) && l=$(ownbodied "$l") && l=$(jq -c --argjson n "$1" --argjson r "$r" --argjson ow "${PACKOWNERS:-[]}" "$BODYLINES$OPENEDBY$GROWSLICE"'[.[] | bodylines as $b | ($b | slicefiles) as $i
      | ($b | sliceby($n)) as $by | select($r.filed[.number | tostring] or (any($b[] | slicenote?; .p == ($n | tostring)) and ($i != null or any($b[]; contains("moved this part out of its change for #\($n)")) or ($by != null and ($by | IN($r.started[]))))))
      | (first($b[] | slicenote? | select(.p == ($n | tostring) and .i != null and (.i | test("^[1-9][0-9]*$")) and (.k | test("^[1-9][0-9]*$"))) | [.i, .k] | map(tonumber)) // null) as $at | (.number | tostring) as $k
      | {n: .number, by: $by, own: (openedby($ow).role == "you"), at: $at, files: ($i // [] | if . != [] then . elif $r.filed[$k] then $r.filed[$k]
          elif $by != null and $at != null and $at[0] <= $at[1] and ($r.plan[$by] | length) == $at[1] then $r.plan[$by][$at[0] - 1].files else [] end)}]' <<<"$l" 2>/dev/null) && [ -n "$l" ] && printf '%s\n' "$l"
}
# The earlier slices <prior> (growprior()) of <issue> closed, before card <card> files the slices of its grown change
# in their place. Each file of <prior> is in the card's change (growprior()), and the change drops none of them before
# the new slices are filed: a stop or restart between the closing and the filing loses no part (the change still holds
# it whole), and never leaves an old and a new slice open for one part. Bug: the new slices were filed first, and a
# restart before the closing left two open copies of one part. When one cannot be closed, prints why, then on a second
# line the slices it closed before (a JSON list, for the grown line's withdrawn), and fails: the change is kept whole,
# and it has each file of the slices closed before.
growclose() { # <card> <issue> <prior json>
  local x c=()
  for x in $(jq -r '.[]' <<<"$3"); do
    gh_write issue close "$x" --reason "not planned" --comment "Conveyor card $1 built #$2 again, and its change grew again: the change of #$2 and the slices it files next take the files of this slice, so this copy is withdrawn." >/dev/null 2>&1 \
      || { echo "#$x, a slice that an earlier card filed for #$2, could not be closed, so no slice is filed in its place"; printf '%s\n' "${c[@]}" | jq -sc .; return 1; }
    c+=("$x")
  done
}
# Before the earlier slices <slices> of <issue> (growprior()) close, each other open issue that waits on one of them
# waits on <issue> too (`control depends`): their work lands with <issue>'s change or after it. Bug: the loop
# between the close and growafter() picked such an issue, as nothing open held it back. When one cannot be done,
# prints why and fails: the caller closes nothing.
growwait() { # <issue> <slices json>
  local o x e
  [ "$2" != '[]' ] || return 0
  o=$(openissues number,body) && o=$(jq -r --argjson n "$1" --argjson s "$2" "$DEPS"'.[] | .number as $x | select($x != $n and ($x | IN($s[]) | not))
      | needs as $w | select(any($s[]; IN($w[])) and ($n | IN($w[]) | not)) | $x' <<<"$o") \
    || { echo "the open issues could not be read, so one that waits on $(jq -r 'map("#\(.)") | join(", ")' <<<"$2") may not wait on #$1"; return 1; }
  for x in $o; do
    e=$(depends "$x" add "$1" 2>&1 >/dev/null) || { e=${e//$'\n'/; }; echo "#$x waits on a slice to be closed and could not be made to wait on #$1: ${e:0:300}"; return 1; }
  done
}
# Once the slices <new> of a grown change of <issue> (<slices>, by place) are filed in place of the earlier slices
# <prior> (growprior(): those growclose() closed, and those an earlier card closed, growgone()), what held each of
# <prior> back holds the new slices that take a file of it, and no other: they are held when it is (growhold()), and
# each open issue that depends on it depends on them too (`control depends`). Bugs: a replacement went in the queue
# though the owner held the slice it replaced (also when the hold came just before the close, or the card stopped
# between the close and the filing); a hold of one old slice held new slices of other files; an open slice that
# depended on a replaced one could start once the parent landed, before the replacement had. When one cannot be done,
# prints why and fails: the caller withdraws <new>, and the change is kept whole.
growafter() { # <issue> <prior json> <slices json> <new json>
  local m o x e
  m=$(jq -nc --argjson p "$2" --argjson s "$3" --argjson f "$4" '[$f, $s] | transpose | map(.[1].files as $t | {n: .[0], of: [$p[] | select(any(.files[]; IN($t[]))) | .n]})') \
    || { echo "the slices filed could not be read"; return 1; }
  x=$(locked growhold "$m" 2>&1 >/dev/null) || { x=${x//$'\n'/; }; echo "the slices filed could not be held as the slices they replace are: ${x:0:300}"; return 1; }
  [ "$2" != '[]' ] || return 0
  o=$(openissues number,body) && o=$(jq -r --argjson m "$m" "$DEPS"'[$m[].of[]] as $p | .[] | .number as $x | select($x | IN($p[]) | not) | needs as $w
      | [$m[] | select(any(.of[]; IN($w[]))) | .n] | select(. != []) | "\($x) \(join(" "))"' <<<"$o") \
    || { echo "the open issues could not be read, so one that waits on $(jq -r 'map("#\(.n)") | join(", ")' <<<"$2") may not wait on the slices filed"; return 1; }
  while read -r x e; do
    [ -n "$x" ] || continue
    # shellcheck disable=SC2086 # one issue number a word
    e=$(depends "$x" add $e 2>&1 >/dev/null) || { e=${e//$'\n'/; }; echo "#$x waits on a slice withdrawn and could not be made to wait on the slices filed: ${e:0:300}"; return 1; }
  done <<<"$o"
}
# Under the lock: each slice of <map> ([{n, of}], growafter()) is held (`control hold`) when the control record holds
# one of the slices it replaces (of). Read here, after those were closed: an owner's hold just before a close is in it,
# and a closed issue stays in held.
growhold() { # <map json>
  local c h
  c=$(ctl) && h=$(jq -r --argjson m "$1" '(.held // []) as $h | $m[] | select(any(.of[]; IN($h[]))) | .n' <<<"$c") || return 1
  # shellcheck disable=SC2086 # one issue number a word
  [ -z "$h" ] || control hold $h
}
# The grown line of card <card> with <grown json>, its why ended by <why>, and the card blocked: a slice it filed may
# stay open (GitHub did not confirm its close), and the change kept whole beside it could build its work twice. Reads
# growcheck()'s model and use (JUDGELINE).
growstop() { # <card> <issue> <worktree> <grown json> <why>
  record "$1" "$2" grown split "$(jq -c --arg r "$5" --arg k grown --arg m "$model" --argjson u "${use:-null}" ".why += \"; \(\$r)\" | $JUDGELINE" <<<"$4")"
  block "$1" "$2" "$3" "split for its size: $5; the change kept whole beside them could build their work twice"
}
# After a fresh read, outside the lock: each open issue of the list that is a parent (it has GitHub sub-issues,
# parts: openissues()) whose parts are each closed, or landed (its newest card has a landed or pushed line: landed()
# in DEPS, so a part built again after a landing waits for its new card; not one landed with items not met, $dwo), is closed, with a comment that names them and says which landed, and released from held, once the slice cards of its split line (below), if it has one, have each ended too (one plainly shut is named in the comment and read again, as for a split; one landed off main is named on stderr). Push on or off alike: with push off (rules.push), a landed part stays
# open until the owner's push, and a split's slices are its parts, so its umbrella waited for that push.
# A parent of 2 parts or more, one of them landed, is closed only once its whole-feature review has run (or failed) and
# each follow-up it filed has landed on main or is shut (wrgate(), lib/whole.sh).
# So is each open issue of the list with no parts (its slices were never attached as its sub-issues) that is the
# umbrella of a split (a split line with filed slices) whose slices each have a landed line with no item not met, or a closed line (main
# already does it: ALREADY-DONE), or a current card the owner shut. An engine shut does not count.
# The slices that are cards with no GitHub issue (the split line's cards) count the same, by their card's records (TADONE):
# the slice's own card id (its entry can be gone: an older engine's tcput(), lib/testaction.sh, trimmed done entries, split parts among them, which it now keeps; the status reader,
# sliceCards in lib/snapshot.sh, counts it so too), the cards of the slice's entry (by their picked lines too, as an older engine trimmed it), a land-branch card that landed a branch named as the slice's card id included (slicetake(), lib/lane.sh),
# and the cards a slice's grown change was cut into (SPLITGROWN, lib/grow.sh): the issue waits for those too. A slice the split line lists whose current card (its entry's card: land-branch makes a new card current, slicetake(), so a shut of the card before it ends nothing) has the closed line of a plain `shut <card>` (PLAINSHUT, lib/grow.sh: not the engine's shut) ended too; a grown slice does not end so, as `retry <umbrella>` does not give it back: the umbrella does not wait for it, and its close comment names each slice so shut without landing and says that `retry <umbrella>` builds them again (umbrellaback(), lib/partwait.sh); a retry of that card moves its lines to the retried records, so the umbrella waits for the slice again.
# A card counts as landed only while its landed commit is on main (refs/heads/$BRANCH): with push off, the pack's
# defaultBranch changed to a branch without it leaves its parent open. A landed commit git no longer has (pruned once
# its branch went) is not on main either. An umbrella whose slice cards each have a done line, but some only with a
# landed commit off main (the status reader can count those as landed), is not closed, and one line names it and those
# slices. With no open issue that has parts and no split line in the records, none can be closed: once the ended list and the card records are read (endedrecs(), recs(): that read starts programs, such as stdb()'s stat and the cat of skipunknown()), it stops, and neither git, jq nor GitHub is asked. With <done line>, a card record line read as the last one (a part's own landed line: hiddenlast(), lib/hidden.sh), it is the reader alone: it closes nothing, and prints `<kind>\t<issue>` (parts, split or unlanded) for each issue it would read so, a filed slice plainly shut read as ended; exit 1 when the records or main cannot be read.
umbrellas() { # <open issues, a json list> [<done line>]
  local k n s w cur more sl x m b cs off g mv u=${2:+1}
  # The ended list (endedrecs()) first, as older cards: a slice whose lines went to the archive is still done. Then the records now (recs(), not the loop's turncards(): a `retry <umbrella>` while the loop asked GitHub moves a
  # shut slice's line out; one after this read umbrellagate() (lib/partwait.sh) reads again before the close. Bug: the kept shut line closed the umbrella).
  cs=$(endedrecs && echo && recs) || return "${u:-0}"
  [[ $1 == *'"parts"'* || $cs == *'"split"'* ]] || return 0
  # The grown lines of the retried records (olds(), lib/records.sh) too: `retry` moves a blocked part's lines there,
  # its grown line among them, and the slices it was cut into are still the umbrella's (SPLITGROWN). Bug: after a
  # retry of a grown part, the umbrella closed while its slice was held.
  x=$(olds | jq -cR 'fromjson? | objects | select(.step == "grown")') || return "${u:-0}"; cs=$x$'\n'$cs${2:+$'\n'$2}
  b=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") || { echo "conveyor: main ($BRANCH) could not be read; no parent was closed" >&2; return "${u:-0}"; }
  off=$(jq -r 'select(.step == "landed") | .sha | strings' <<<"$cs" | offmain "$b") || return "${u:-0}"
  while IFS=$'\t' read -r k n s w cur more; do
    [ -z "$u" ] || { printf '%s\t%s\n' "$k" "$n"; continue; }
    if [ "$k" = unlanded ]; then echo "conveyor: #$n is not closed: each of its slices landed$([ -z "$w" ] && echo ' or was closed as done' || echo ", was closed as done or was shut without landing ($w)"), but the landed commit of $s is not on main ($BRANCH), so it is read as not landed" >&2; continue; fi
    # $sl: the slices of the split ($s for a split; for a parent with parts, its parts in $s, the slices of its split
    # line, the field after $s, when it has one: the cards grown slices were cut into among them, SPLITGROWN).
    # $mv: those the owner dropped as moved out (MOVEDOUT, `shut <card id> --moved`): named as not built. Bugs: the
    # comment said each Done-when item was built; a parent with parts left out a card cut from a grown slice.
    sl=$s; [ "$k" != parts ] || { sl=$w; w=$cur; cur=$more; }
    # A later read files the worker's findings. Keep the parent open through review and any open follow-ups
    # (wrgate(), lib/whole.sh). Its stdin is not this loop's list.
    [ "$k" != parts ] || wrgate "$n" "$(jq -c --argjson n "$n" 'first(.[] | select(.number == $n)) // {}' <<<"$1")" "$1" "$cs" < /dev/null || continue
    g=''; mv=''; [ "$k" = parts ] || g=$(gonein "$s" "$cs") || g=''
    mv=$(gonein "$sl" "$cs" "$MOVEDOUT") || mv=''; if [ "$k" = parts ]; then m="Conveyor: each part of this issue is closed or landed ($s), so this issue is closed too."; [ -z "$w" ] || m+=" Slices of its split were shut without landing, so their Done-when items are not built: $w. \`conveyor.sh retry $n\` builds them again."; elif [ -n "$w" ]; then m="Conveyor: each follow-up of this issue ended ($s), so this issue is closed. These were shut without landing, so their Done-when items are not built: $w."
      [[ $w == \#* ]] || m+=" \`conveyor.sh retry $n\` builds them again."
    elif [ -n "$g$mv" ]; then m="Conveyor: each follow-up of this issue ended ($s), so this issue is closed."; else m="Conveyor: the last follow-up of this issue is done ($s), so each of its Done-when items is built."; fi; [ -z "$g" ] || m+=" These were closed before their build because $GONECLOSE, so their Done-when items are not built: $g."
    [ -z "$mv" ] || m+=" These were moved out of this issue by the owner and did not land, so their Done-when items are not built here: $mv."
    x=$(CUT=$cur GHGATE=$([ -z "$w" ] || echo umbrellagate) gh_write issue close "$n" --comment "$m" 2>&1 >/dev/null) \
      || { echo "conveyor: #$n is $([ "$k" = parts ] && echo "a parent whose parts are all closed or landed" || echo "an umbrella whose follow-ups have all landed, are already done on main or were shut"), and it could not be closed (${x:0:300}); the loop tries again" >&2; continue; }
    CONVEYOR_RELEASEBY=closed locked control release "$n" >/dev/null 2>&1 || :
    # Remove it from both the previous list and the one asked() is about to save.
    closedparents+=",$n"
    issuesdrop "[$n]" || echo "conveyor: could not remove #$n from $ISSUES" >&2
  done < <(jq -rs --slurpfile open <(printf '%s' "$1") --rawfile off <(printf '%s' "$off") --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" "$DEPS$SPLITGROWN$PLAINSHUT"'$open[0] as $open
    # A card whose landed commit main does not hold: its landed and pushed lines are left out.
    | ($off | split("\n") - [""]) as $off | ([.[] | select(.step == "landed" and (.sha | IN($off[]))) | .card] | unique) as $offc
    # The cards done before that cut ($lc0): a slice card in it alone landed off main (unlanded, below).
    | ([.[] | select('"$TADONE"') | .card] | unique) as $lc0
    | map(select((.step | IN("landed", "pushed")) and (.card | IN($offc[])) | not))
    | landed(.) as $done
    | ([.[] | select(.step == "landed" or (.step == "closed" and (.reason | IN($shut, $own, $eng) | not)))] | group_by(.issue) | map(last | select(.step == "landed" and ((.open | arrays) // []) != []) | .issue)) as $dwo # $dwo: each issue whose last landed (or not shut closed) line names Done-when items not met (open, lib/dwopen.sh: it landed with Refs and stays open), no done part nor slice. Bug: its parent closed.
    | ([.[] | select(.step == "landed" or (.step == "closed" and (.reason | IN($shut, $own, $eng) | not))) | .issue] | unique - $dwo) as $landed
    | INDEX(group_by(.issue)[] | last | select(plainshut($shut; $own)); .issue) as $shutn
    | ([.[] | select('"$TADONE"') | .card] | unique) as $lc | ([.[] | select(plainshut($shut; $own)) | .card] | unique) as $psh | [.[] | select(.step == "grown" and (.grown.cards | type) == "array") | {card, cards: .grown.cards}] as $grown | ([.[] | select(.step == "picked" and (.entry | type) == "string" and (.card | type) == "string") | {e: .entry, c: .card}] | group_by(.e) | map({key: .[0].e, value: map(.c)}) | from_entries) as $pk # the cards picked for each entry: a retried part that landed, its entry trimmed by an older engine
    | [[.[] | select(.step == "split" and (.split.cards | type) == "array" and .split.cards != [] and (.issue | IN($open[].number)))] # $sc: each open issue whose last split line has slice cards, {n: the issue, l: its line, null while a slice is open}. Read for an issue with parts too (#2620): one split into slices and then given parts (`ask parts`) closed once its parts landed, a slice still open.
      | group_by(.issue)[] | last | {n: .issue, l: (splitgrown(.split.cards; $grown; . as $d | ., ($tac[0][]? | select(.id == $d) | .card, (.was // [])[] | strings), ($pk[$d] // [])[]) as $all
      | [$all[] | . as $d | [$d, ($tac[0][]? | select(.id == $d) | .card, (.was // [])[]), ($pk[$d] // [])[]] | {d: $d, ids: ., cur: first(($tac[0][]? | select(.id == $d) | .card | strings), $d)}] as $ids
      | .split.cards as $lst | [$ids[] | select(any(.ids[]; IN($lc[])) | not)] as $not | [$not[] | select((.d | IN($lst[])) and (.cur | IN($psh[])))] as $cut | ($not - $cut) as $not # $cut: a slice the split line lists whose current card (.cur: the card of its entry, which land-branch can make a new one) was plainly shut (PLAINSHUT): not waited for
      | if $not == [] then "split\t\(.issue)\t\($all | join(", "))\(if $cut == [] then "" else "\t\($cut | map(.d) | join(", "))\t\($cut | map(.cur) | join(" "))" end)"
        elif all($not[]; any(.ids[]; IN($lc0[]))) then "unlanded\t\(.issue)\t\($not | map(.d) | join(", "))\(if $cut == [] then "" else "\t\($cut | map(.d) | join(", "))" end)" else null end)}] as $sc # unlanded: its plainly shut slices too, which the warning names
    | ($open[] | select((.parts // []) != [] and all(.parts[]; (.open | not) or (.number | IN($done[]) and (IN($dwo[]) | not))) and (.number | IN($sc[] | select(.l // "" | startswith("split\t") | not) | .n) | not)) # not while a slice is open or landed off main
      | [.parts[] | select(.open and (.number | IN($done[]))) | .ref] as $l | .number as $pn | ([$sc[] | select(.n == $pn) | .l | strings | split("\t")] | first // []) as $sl # $sl: its split line, whose slices ($sl[2], the cards of grown slices among them: the close comment names those moved out) and plainly shut slices ($sl[3], their cards $sl[4]) the close comment names and umbrellagate reads again
      | "parts\t\(.number)\t\(.parts | map(.ref) | join(", "))\(if $l == [] then "" else "; landed, not closed yet: \($l | join(", "))" end)\(if ($sl | length) > 2 then "\t\($sl[2])" else "" end)\(if ($sl | length) > 4 then "\t\($sl[3])\t\($sl[4])" else "" end)"),
      ([.[] | select(.step == "split" and (.split.filed | type) == "array" and .split.filed != [] and (.issue | IN($open[] | select((.parts // []) == []) | .number)))]
      | group_by(.issue)[] | last | (.split.filed - $landed) as $left
      | [$left[] | $shutn[tostring].card] as $cut | select(all($cut[]; . != null))
      | "split\t\(.issue)\t\(.split.filed | map("#\(.)") | join(", "))\(if $left == [] then "" else "\t\($left | map("#\(.)") | join(", "))\t\($cut | join(" "))" end)"),
      ($sc[] | select((.l // "" | startswith("unlanded\t")) or (.n | IN($open[] | select((.parts // []) == []) | .number))) | .l | strings)' \
    --slurpfile tac <([ ! -s "${TACARDS:-}" ] || jq -c '.cards | arrays' "$TACARDS" 2>/dev/null) <<<"$cs" 2>/dev/null)
}
# The issues given attached to <parent> as its GitHub sub-issues (its parts): GitHub takes each one's id, not its
# number. The id is read through graphql (privacy.test.sh's ghwrite refuses a REST call outside gh_write in lib/), in
# gh_write()'s 60 s, as askfiling() counts, as fullDatabaseId, a BigInt that GitHub sends as a string: databaseId is a
# 32-bit Int, and an id over 2147483647 does not fit it. Prints why and fails at the first not attached; those before stay.
attachparts() { # <parent> <issue>...
  local p=$1 n id out sub=true; shift
  if declare -F _tracker_cap >/dev/null 2>&1; then sub=$(_tracker_cap subissues); fi
  if [ "$sub" = false ]; then echo "sub-issues are not supported by this tracker"; return 1; fi
  for n; do
    id=$(gh_run --timeout 60 api graphql -F owner='{owner}' -F repo='{repo}' -F number="$n" -f query='query($owner: String!, $repo: String!, $number: Int!) {
      repository(owner: $owner, name: $repo) { issue(number: $number) { fullDatabaseId } } }' 2>/dev/null \
      | jq -er '.data.repository.issue.fullDatabaseId | strings | select(test("^[0-9]+$"))' 2>/dev/null) || { echo "#$n could not be read"; return 1; }
    out=$(gh_write api "repos/{owner}/{repo}/issues/$p/sub_issues" -X POST -F "sub_issue_id=$id" 2>&1 >/dev/null) \
      || { echo "#$n could not be attached to #$p as its sub-issue: ${out:0:300}"; return 1; }
  done
}
