# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# The whole-feature review (issue 3214). A card's review reads one part against that part's issue, so no review sees
# what is missing between the parts of a parent issue. When the last open part of a parent with 2 parts or more lands,
# umbrellas() (lib/slices.sh) asks wrgate() before it closes the parent: one review reads the parent's text, each
# part's text and the main tree as it stands, with one fixed question (WRQ). Its findings go to the judge as a card's
# do (judged(), lib/review.sh), and each one kept is filed as a follow-up of the parent by the follow-up rules
# (followups(), lib/followups.sh). The parent stays open while such a follow-up is open.
# Its key is the parent's line in WHOLE (lib/paths.sh), {issue, time, result, followups, card, reason, findings, spent,
# dir}, written once the review has ended: a restart reads it and runs no second review. result is kept (findings kept
# and filed; followups: each #<issue> or card id filed), none (no finding kept), failed (the review did not run: its
# CLI failed twice; reason says why), dismissed (a failed line dismissed via `conveyor.sh whole dismiss`; by says who)
# or unfiled (findings kept that could not be filed yet: their judged review files stay in dir, and the loop files
# them again, with no second review). The snapshot lists a failed line in Needs you (wholefailed(),
# pylib/snapshot/parts.py).
# Once the result is kept, none or failed, the parent's card (its newest card, else whole-<parent>) gets a whole line in
# the card records, with the review's cost and the GitHub follow-ups it filed: the card page draws it as the step
# Whole review (track.py lname()), and the pick takes those follow-ups as it takes a landed card's (snapshot/upnext/, Ctx.ready).
# The most bytes of a brief: over it, each part's body is cut to its `## What to build` and `## Done when` sections,
# and then the cut bodies of the parts that landed first are left out one at a time (wrbrief()).
WRMAX=60000
# The question, fixed (issue 3214).
WRQ="These parts were built to deliver the parent's text together. Name each thing the parent's text or the mockup promises a user that does not work from start to end on this tree: a piece of data that nothing writes in a real run, an action whose result does not reach the page, a stage a user cannot reach. Give the file and line of each reader and say what is missing. Do not report a fault inside one part that its own review could see."
# The reviewer's instructions, in place of a card review's (review()'s third argument): no staged change, the tree alone.
WRSAY='This worktree is main as it stands, after each part of the parent issue below landed. No change is staged: read
the code with your tools. Do not run tests or builds and change nothing. Answer the question at the end of this
message. Report each finding on one line: `[P0|P1|P2|P3] file:line what. Proof: <proof>`. Write no other line: any
other line is read as a finding. Last line, exactly: `VERDICT: GO` when you report nothing, otherwise `VERDICT: NO-GO`.'
# The stored mockup's copy in the review's worktree: a reviewer with no shell reads no file outside it (ocrun(),
# lib/review.sh). It is ignored (excludeadd(), lib/control.sh) and not staged: the review, its second try and the judge
# each put the worktree back after their run (git restore, then git clean -fdq, which keeps ignored files), so the copy
# stays while `git diff --cached` stays empty (no mockup diff sent to the reviewer or judge).
WRMOCK=.conveyor-whole-mockup.html
# The text of a part in another repository whose body could not be read (gh issue view --repo failed), before what
# gh said.
WRFAR='This part is in another repository, and its text could not be read:'
# The brief as jq builds it, from $p (the parent's number), $pb (its body), $ps[0] (the parts in landing order,
# [{ref: #<n> or <owner>/<repo>#<n> (#<number> when it has none), number, body, mockup: its `Mockup lines:` line or
# ""}]), $mk (the mockup copy's path, or
# ""), $fs (the files the parts' landed commits changed, one a line) and $q (WRQ). A section of a body runs from its
# `## ` heading to the next `## ` heading; `### ` is no new section.
WRBRIEFJQ='$ps[0] | map(.ref //= "#\(.number)") as $ps
  | def cut: split("\n") | reduce .[] as $l ({k: false, o: []}; (if ($l | test("^##[ \t]")) then .k = ($l | test("^##[ \t]+(What to build|Done when)[ \t]*$"; "i")) else . end)
      | if .k then .o += [$l] else . end) | .o | join("\n");
    def text($m): "# The parent issue #\($p)\n\n\($pb)\n"
      + ([range($ps | length) as $i | $ps[$i] as $x | "\n# Part \($x.ref)\n\n"
          + (if $m[$i] == "out" then "part \($x.ref): text left out" elif $m[$i] == "cut" then ($x.body | cut) else $x.body end) + "\n"] | add // "")
      + (if $mk == "" then "" else "\n# The mockup\n\nThe stored mockup: \($mk)\n" + ([$ps[] | select(.mockup != "") | "Part \(.ref): \(.mockup)\n"] | add // "") end)
      + "\n# The files the parts changed\n\n" + (if $fs == "" then "none could be read\n" else $fs end)
      + "\n# The question\n\n\($q)\n";
  ($ps | map("full")) as $full
  | if (text($full) | utf8bytelength) <= $max then text($full)
    else $ps | map("cut") | until((text(.) | utf8bytelength) <= $max or all(.[]; . == "out"); (to_entries | map(select(.value == "cut")) | .[0].key) as $i | .[$i] = "out") | text(.) end'
wrbrief() { # <parent> <parent body> <parts json, in landing order> <mockup copy's path, or ""> <files, one a line>
  # The bodies reach jq by file: Linux refuses one argument over 128 KiB.
  jq -rn --argjson p "$1" --rawfile pb <(printf '%s' "$2") --slurpfile ps <(printf '%s' "$3") --arg mk "$4" --rawfile fs <(printf '%s' "$5") \
    --arg q "$WRQ" --argjson max "$WRMAX" "$WRBRIEFJQ"
}
# <parent>'s parts (of <parent json>) in landing order (the first landed or closed line of each in <records>, by its
# time, then by its place in <records>, so two of one second keep their order; one with none last), each {ref, number,
# body, mockup}: a part of this repository with its body (issuesread()), one of another repository (ref owner/repo#N)
# with its body as gh issue view --repo gives it, else WRFAR and what gh said. Fails when a body of this repository
# cannot be read.
wrparts() { # <parent json> <records> <stored mockup, or "">
  local ns b ps i x r e far='{}'
  ns=$(jq -r '.parts[] | .number | numbers' <<<"$1") || return 1
  b='{}'; [ -z "$ns" ] || b=$(issuesread body 60 "$ns") || b='{}'
  e=$(mktemp) || return 1
  while IFS= read -r r; do
    # stdout alone is the answer: gh may write a notice to stderr even when it answers (farstates(), lib/issues.sh).
    x=$(gh_run --timeout 60 issue view "${r##*#}" --repo "${r%#*}" --json body 2>"$e" < /dev/null | jq -er '.body | strings') \
      || { x=$(tr '\n' ' ' < "$e"); x="$WRFAR ${x:0:300}"; }
    # The bodies reach jq by file, as wrbrief()'s do: Linux refuses one argument over 128 KiB.
    far=$(jq -c --arg r "$r" --rawfile b <(printf '%s' "$x") '.[$r] = $b' <<<"$far") || { rm -f "$e"; return 1; }
  done < <(jq -r '.parts[] | select(.number | type != "number") | .ref | strings | select(test("^[^/# ]+/[^/# ]+#[0-9]+$"))' <<<"$1")
  rm -f "$e"
  ps=$(jq -cRn --slurpfile b <(printf '%s' "$b") --argjson parts "$(jq -c '[.parts[] | {number, ref}]' <<<"$1")" --slurpfile far <(printf '%s' "$far") --arg nofar "$WRFAR" '
    ([inputs | fromjson? | objects] | to_entries | map(select((.value.step | IN("landed", "closed")) and (.value.issue | IN($parts[].number | numbers))))
      | group_by(.value.issue) | map({key: (.[0].value.issue | tostring), value: (map([(.value.time | strings) // "", .key]) | min)}) | from_entries) as $at
    | [$parts[] | (.number | numbers | tostring) as $k | {ref: (.ref // "#\(.number)"), number, at: $at[$k], body: ($b[0][$k].body | strings)}]
      + [$parts[] | select(.number | type != "number") | {ref: ((.ref | strings) // "in another repository"), number: null, at: null,
          body: ($far[0][.ref | strings] //"\($nofar) its reference is not owner/repo#N")}]
    | sort_by([(.at == null), .at]) | map(del(.at) + {mockup: ""})' < <(printf '%s\n' "$2")) \
    && [ "$(jq 'length' <<<"$ps")" = "$(jq '.parts | length' <<<"$1")" ] || return 1
  # Each part's `Mockup lines:` line, read outside fenced blocks as planissues reads it (unfenced(), lib/issueform.sh).
  [ -z "$3" ] || for i in $(jq -r 'keys[]' <<<"$ps"); do
    x=$(unfenced 0 "" "$(jq -r --argjson i "$i" '.[$i].body' <<<"$ps")" 2>/dev/null) && x=$(grep -m 1 '^Mockup lines:' <<<"$x") || x=''
    ps=$(jq -c --argjson i "$i" --arg x "$x" '.[$i].mockup = $x' <<<"$ps")
  done
  printf '%s\n' "$ps"
}
# The review of <parent> (<parent json>: its open-list entry, with body, labels and parts) read with <records> (card
# lines, umbrellas()'s): prints its WHOLE line, one of result unfiled when the judge kept findings (wrfile() files
# them). Fails, with nothing written, when a part's body or the records cannot be read: the parent stays open and the
# loop asks again. The review runs in a worktree of main in <dir> (WHOLE's folder, then the parent's number), whose
# judged review files (<dir>/whole.review and those beside it) stay there until their findings are filed.
wrrun() { # <parent> <parent json> <records>
  local p=$1 ps t x fs='' mk='' d=${WHOLE%.jsonl}/$1 wt rc card f out ran=true
  ps=$(wrparts "$2" "$3" "$([ ! -f "$MOCKUPS/$p.html" ] || echo 1)") \
    || { echo "conveyor: #$p stays open: the bodies of its parts could not be read for its whole-feature review; the loop tries again" >&2; return 1; }
  # The files the parts' landed commits changed, each once.
  for x in $(jq -r --argjson parts "$(jq -c '[.parts[].number | numbers]' <<<"$2")" 'select(.step == "landed" and (.issue | IN($parts[]))) | .sha | strings' < <(printf '%s\n' "$3") 2>/dev/null); do
    fs+=$(git diff --name-only "$x^" "$x" 2>/dev/null)$'\n'
  done; fs=$(grep -v '^$' <<<"$fs" | sort -u); [ -z "$fs" ] || fs+=$'\n'
  # The card its findings are filed from: the parent's newest card, else whole-<parent>.
  card=$(jq -rn --argjson n "$p" '[inputs | objects | select(.issue == $n and (.card | type) == "string")] | last | .card // empty' < <(printf '%s\n' "$3") 2>/dev/null) || card=''
  card=${card:-whole-$p}
  wt=$d/whole; tadrop "$wt"
  rm -rf "$d" && mkdir -p "$d" || { echo "conveyor: #$p stays open: the folder of its whole-feature review, $d, could not be made" >&2; return 1; }
  [ ! -f "$MOCKUPS/$p.html" ] || mk=$wt/$WRMOCK
  t=$(wrbrief "$p" "$(jq -r '.body // ""' <<<"$2")" "$ps" "$mk" "$fs") || { rm -rf "$d"; echo "conveyor: #$p stays open: the brief of its whole-feature review could not be built" >&2; return 1; }
  # The main tree as it is, in a worktree of its own, as the fast lane's preview reads it (lanereview(), lib/lane.sh).
  if ! out=$(git worktree add -f -q --detach "$wt" "refs/heads/$BRANCH" 2>&1); then
    rc=1; ran=false; out="the main tree could not be checked out for it: ${out:0:300}"
  elif [ -n "$mk" ] && ! { excludeadd "$wt" "/$WRMOCK" && git -C "$wt" check-ignore -q -- "$WRMOCK" && cp "$MOCKUPS/$p.html" "$mk"; } > /dev/null 2>&1; then
    rc=1; ran=false; out="the stored mockup could not be copied to $mk"
  else out=$(reviewed "$wt" "$t" "$WRSAY" < /dev/null); rc=$?; fi
  if [ "$rc" != 0 ]; then
    local sp=null
    if [ "$ran" = true ] && [ -s "$wt.spent" ]; then
      sp=$(jq -ce 'objects | {model, effort, sec, tokens, usage, stats, unread, cli, alsoUsed, firstTry, stalls} | del(.[] | nulls)' "$wt.spent" 2>/dev/null) || sp=null
    fi
    out=$(jq -cn --argjson n "$p" --arg t "$(clock)" --arg c "$card" --arg r "${out%%$'\n'*}" --argjson ran "$ran" --argjson sp "$sp" \
      '{issue: $n, time: $t, result: "failed", card: $c, reason: $r} + (if $ran then (if $sp != null then {spent: $sp} else {} end) else {spent: {ran: false}} end)')
  else
    f=$(judged "$card" "$p" "$wt" "$t" "$out" "$2" < /dev/null)
    # What it spent, the judge's call with it (priced as a review line's judge: SPENTSTEPS, lib/records.sh).
    out=$(jq -c '{spent: ({model, effort, sec, tokens, usage, stats, unread, cli, judge: ((.judge | objects | {model, effort, sec, tokens, usage, stats, cli} | del(.[] | nulls)) // null)} | del(.[] | nulls))}' <<<"$f" 2>/dev/null) \
      && [ -n "$out" ] || out='{}'
    mapfile -t x < <(tofile "$wt.review")
    if [ ${#x[@]} = 0 ]; then out=$(jq -c --argjson n "$p" --arg t "$(clock)" --arg c "$card" '{issue: $n, time: $t, result: "none", card: $c} + .' <<<"$out")
    else out=$(jq -c --argjson n "$p" --arg t "$(clock)" --arg c "$card" --arg d "$d" --args '{issue: $n, time: $t, result: "unfiled", card: $c, dir: $d, findings: $ARGS.positional} + .' "${x[@]}" <<<"$out"); fi
  fi
  tadrop "$wt"; [ "$(jq -r .result <<<"$out")" = unfiled ] || rm -rf "$d"
  [[ $out != *$'\n'* ]] && jq -Re "$WRLINE" <<<"$out" > /dev/null 2>&1 || { rm -rf "$d"; echo "conveyor: #$p stays open: the line of its whole-feature review could not be built; the loop runs it again" >&2; return 1; }
  printf '%s\n' "$out"
}
# Files the findings of <the unfiled line> as follow-ups of the parent (<parent json>) from its judged review files:
# prints its kept line. Fails, printing why, when they could not be filed (followups() withdraws those it filed).
# Each is filed with no `Depends on:` line (FUNODEP, fufile()): the parts it follows have landed, and its card, the
# parent's, is not done while the parent is open.
wrfile() { # <the unfiled line> <parent json>
  local d c fu
  d=$(jq -r '.dir | strings' <<<"$1") && c=$(jq -r .card <<<"$1") && [ -s "$d/whole.review" ] \
    || { echo "its judged review files are not in ${d:-its folder}"; return 1; }
  fu=$(FUNODEP=1 followups "$c" "$2" "$d/whole.review" < /dev/null) || { printf '%s\n' "${fu%%$'\n'*}"; return 1; }
  # What it filed: each #<issue> or card id of <dir>/whole.fucards (a pending line, ? or ~, is none).
  fu=$(awk -F'\t' '!index("?~", substr($0, 1, 1)) && $1 != "" { print $1 }' "$d/whole.fucards" 2>/dev/null | jq -Rcs 'split("\n") - [""]')
  jq -c --arg t "$(clock)" --argjson f "$fu" '.result = "kept" | .time = $t | .followups = $f | del(.dir)' <<<"$1"
}
# Writes <line> of <parent> to WHOLE, synced (the file and its folder: stdb sync). Fails, saying so.
wrput() { # <parent> <line> [<error>]
  { printf '%s\n' "$2" >> "$WHOLE" && stdb sync "$WHOLE"; } \
    || { echo "conveyor: ${3:-#$1 stays open: the line of its whole-feature review could not be written to $WHOLE; the loop runs it again}" >&2; return 1; }
}
# The whole line of <parent>'s card in the card records (record(), lib/records.sh), from its kept, none or failed WHOLE
# <line>, written unless the records, read now under WHOLE's lock (the ended list too), hold one: the loop whose write
# failed after the WHOLE line was written writes it on the next check, and the loop never writes it twice. Fails, saying so.
wrrec() { # <parent> <line>
  local x
  x=$({ endedrecs && echo && recs; } 2>/dev/null) || { echo "conveyor: #$1 stays open: the card records could not be read to write the whole line of its whole-feature review" >&2; return 1; }
  jq -eRn --argjson n "$1" 'any(inputs | fromjson? | objects; .step == "whole" and .issue == $n)' <<<"$x" > /dev/null && return 0
  x=$(jq -c '{reason: (.reason // ""), followups: [.followups[]? | strings | ltrimstr("#") | tonumber? // empty]} + (.spent // {})' <<<"$2") \
    && record "$(jq -r .card <<<"$2")" "$1" whole "$(jq -r .result <<<"$2")" "$x" \
    || { echo "conveyor: #$1 stays open: the whole line of its whole-feature review could not be written to the card records; the loop writes it again" >&2; return 1; }
}
# Whether <parent>'s WHOLE line lets it close: 0 when it is none or failed, or kept and each follow-up it names has
# landed on main (a landed line with no Done-when item open whose commit main holds: offmain(), lib/lane.sh) or is shut
# (a card's closed line, an issue GitHub says is closed: closedissues(), lib/partwait.sh, a queue entry no card was
# picked for that is no longer queued); 1 while one is open.
wrdone() { # <the line> <open issues json> <records>
  local o=() i c b off q
  [ "$(jq -r .result <<<"$1")" = kept ] || return 0
  b=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") \
    && off=$(jq -rR 'fromjson? | objects | select(.step == "landed") | .sha | strings' <<<"$3" | offmain "$b") \
    || { echo "conveyor: #$(jq -r .issue <<<"$1") stays open: main ($BRANCH) could not be read to see whether the follow-ups of its whole-feature review landed" >&2; return 1; }
  # The queue's entry ids (TACARDS, lib/testaction.sh): `shut <card id>` takes an entry no card was picked for off it
  # with no closed line (testcardact(), lib/testcardact.sh), so such a follow-up is shut.
  q=$(if [ -e "$TACARDS" ]; then jq -ce '[.cards[]? | .id | strings]' "$TACARDS"; else echo '[]'; fi 2>/dev/null) \
    || { echo "conveyor: #$(jq -r .issue <<<"$1") stays open: the queue of cards with no GitHub issue ($TACARDS) could not be read to see whether the follow-ups of its whole-feature review were shut" >&2; return 1; }
  # A follow-up card's id is its queue entry's: the card picked for it (a picked line with that entry) can have another id.
  mapfile -t o < <(jq -rRn --slurpfile l <(printf '%s' "$1") --arg off "$off" --argjson q "$q" '($off | split("\n") | map(select(. != "")) | INDEX(.)) as $offc
    | [inputs | fromjson? | objects] as $all | [$all[] | select(.step == "closed" or (.step == "landed" and $offc[(.sha | strings) // ""] == null))] as $r
    | $l[0].followups[]? | strings | . as $f
    | if startswith("#") then (ltrimstr("#") | tonumber? // empty) as $n | select(any($r[]; .step == "landed" and .issue == $n and (((.open | arrays) // []) == [])) | not) | $f
      else [$all[] | select(.step == "picked" and .entry == $f) | .card | strings] as $p | ([$f] + $p) as $ids
        | select((($p == [] and (($f | IN($q[])) | not)) or any($r[]; .card | IN($ids[]))) | not) | $f end' < <(printf '%s\n' "$3"))
  [ ${#o[@]} != 0 ] || return 0
  c=$(closedissues "$(printf '%s\n' "${o[@]}" | sed -n 's/^#//p')" "$2")
  for i in "${o[@]}"; do [[ $i == \#* ]] && grep -qxF "${i#\#}" <<<"$c" || { echo "conveyor: #$(jq -r .issue <<<"$1") stays open: its whole-feature review filed ${o[*]}, and $i has not landed on main or been shut" >&2; return 1; }; done
}
# A busy WHOLE lock leaves the parent open, even when this reader's own worker holds it.
# Under the lock, a missing line starts a worker that holds the lock until it saves the review or exits.
# The reader files unfiled findings, records the result (wrrec()) and checks for closure (wrdone()).
# The first line that fails WRLINE is reported and leaves the parent open.
WRLINE='(fromjson? // null) | objects | select((.issue | type) == "number" and (.result | IN("kept", "none", "failed", "unfiled", "dismissed"))
  and (.result != "kept" or (.followups | type) == "array") and (.result != "unfiled" or (.dir | type) == "string")
  and (.result != "dismissed" or (.by | type) == "string"))'
# The last line of <parent> in WHOLE once every line passes WRLINE; fails (printing the first bad line) when one does not.
wrlast() { # <parent>
  [ ! -s "$WHOLE" ] && return 0
  jq -cRn --argjson n "$1" '[inputs] | to_entries | map(.key as $i | .value | ['"$WRLINE"'] | if . == [] then error("line \($i + 1)") else .[0] end)
      | map(select(.issue == $n)) | last // empty' "$WHOLE" 2>&1
}
# Dismisses a failed whole-feature review of <issue> by writing {issue, time, result: "dismissed", by} to WHOLE under
# WHOLE's lock, only when the issue's last line has result failed.
wrdismiss() { # [--by <who>] <issue>
  local by="the host" n l res line
  [ "${1:-}" != --by ] || { by=${2:-}; shift 2 || set --; }
  n=${1:-}
  [ $# = 1 ] && [[ $n =~ ^[1-9][0-9]{0,8}$ ]] && [[ $by == *[![:space:]]* && $by != *$'\n'* ]] \
    || { echo "usage: conveyor.sh whole dismiss [--by <who>] <issue>" >&2; return 2; }
  ( flock -n 9 || { echo "conveyor: another loop holds the lock of the whole-feature reviews ($WHOLE.lock); nothing dismissed" >&2; exit 1; }
    l=$(wrlast "$n") \
      || { echo "conveyor: $WHOLE has a line that is not a whole-feature review's (${l##*: }); mend or remove it" >&2; exit 1; }
    [ -n "$l" ] || { echo "conveyor: #$n has no failed whole-feature review; nothing dismissed" >&2; exit 1; }
    res=$(jq -r .result <<<"$l")
    [ "$res" = failed ] || { echo "conveyor: #$n's last whole-feature review line is $res, not failed; nothing dismissed" >&2; exit 1; }
    line=$(jq -cn --argjson n "$n" --arg t "$(clock)" --arg by "$by" '{issue: $n, time: $t, result: "dismissed", by: $by}') \
      && [[ $line != *$'\n'* ]] && jq -Re "$WRLINE" <<<"$line" > /dev/null 2>&1 \
      || { echo "conveyor: the dismissed line for #$n could not be built; nothing dismissed" >&2; exit 1; }
    wrput "$n" "$line" "the dismissed line for #$n could not be written to $WHOLE; nothing dismissed" || exit 1
    echo "conveyor: dismissed the failed whole-feature review of #$n" ) 9>>"$WHOLE.lock"
}
wrpid='' # The issue reader's job, reaped by asked() before the next pass through umbrellas().
# Inherit fd 9 so no other reader can pass wrlast before this job publishes its result.
wrworker() { # <parent> <parent json> <records>
  local l
  l=$(wrrun "$@") && wrput "$1" "$l" || return 1
  [ "$(jq -r .result <<<"$l")" != failed ] || echo "conveyor: The whole-feature review of #$1 did not run: $(jq -r .reason <<<"$l")" >&2
}
wrlocked() { # <parent> <parent json> <open issues json> <records>
  local l r
  if ! flock -n 9; then
    [ -n "$wrpid" ] || echo "conveyor: #$1 stays open: another loop holds the lock of the whole-feature reviews ($WHOLE.lock)" >&2
    return 1
  fi
  l=$(wrlast "$1") \
    || { echo "conveyor: #$1 stays open: $WHOLE has a line that is not a whole-feature review's (${l##*: }); mend or remove it" >&2; return 1; }
  if [ -z "$l" ]; then
    # A restart waits for this lock. Shutdown stops the reader and its tree. Log outside the per-read error file.
    wrworker "$1" "$2" "$4" 8>&- </dev/null >/dev/null 2>&"${LOGFD:-2}" &
    wrpid=$!
    return 1
  fi
  r=$(jq -r .result <<<"$l")
  if [ "$r" = unfiled ]; then
    r=$(wrfile "$l" "$2") || { echo "conveyor: #$1 stays open: the findings its whole-feature review kept could not be filed (${r:0:300}); the loop files them again" >&2; return 1; }
    l=$r; wrput "$1" "$l" || return 1; r=${WHOLE%.jsonl}; rm -rf "${r:?}/$1"
    r=$(jq -r .result <<<"$l")
  fi
  [ "$r" != dismissed ] || return 0
  wrrec "$1" "$l" && wrdone "$l" "$3" "$4"
}
# Whether umbrellas() may close <parent>, a parent with parts, now: 0 for one of fewer than 2 parts or one none of
# whose parts landed (each was closed by hand: there is no change to review), else as wrlocked() says; 1 leaves it
# open until the next check.
wrgate() { # <parent> <parent json> <open issues json> <records>
  [ "$(jq -r '.parts // [] | length' <<<"$2" 2>/dev/null)" -ge 2 ] 2>/dev/null || return 0
  jq -eRn --argjson ps "$(jq -c '[.parts[].number | numbers]' <<<"$2")" 'any(inputs | fromjson? | objects; .step == "landed" and (.issue | IN($ps[])))' <<<"$4" > /dev/null || return 0
  wrlocked "$@" 9>>"$WHOLE.lock"
}
