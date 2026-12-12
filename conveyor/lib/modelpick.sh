# SPDX-License-Identifier: Apache-2.0
# The rule Pick settings (the control record's rules.pick: off, shadow or on; off by default). card() asks
# modelpick() once, after the worktree is made (cardtree(), lib/card.sh) and the split check, and before the build, for an issue of its own (not a main-red fix card,
# issue 0, nor a branch); the slices of a split issue are issues of their own, so each gets its own pick. Code
# decides the group. On uses the judge's seats unless the owner set them for the issue. Shadow only records the pick.
# The group is "<size> <kind>". size is small when the issue is under each of the pack's split thresholds (SPLITSIZE
# and split.doneWhen, split.files, split.areas, split.chars, as splitcheck() measures it, lib/slices.sh), else medium
# when it is under twice each of them, else large.
# kind is pipeline when its title or body names one of the pack's pipelineFiles or a file under one (onpipeline(),
# lib/followups.sh, which reads a directory or a file with no extension too, as SPLITSIZE's files do not); else docs
# when it has the label documentation, or names files and each is a Markdown file or a file under docs/; else code.
# A retry keeps the issue's group. Rebuild the pick from current settings and ask the judge again.
# shellcheck disable=SC2034 # PICK, PICKCARD, PICKSEAT and PICKSEATS are card()'s, read by line() in lib/records.sh and seat() in lib/control.sh
modelpick() { # <card> <issue>: sets card()'s PICK, PICKCARD and PICKSEAT
  local c=${CARDCTL:-} rule a b by=auto issue='' group
  [ -n "$c" ] || c=$(ctl 2>/dev/null) || return 0
  rule=$(jq -r '.rules.pick // "off"' <<<"$c" 2>/dev/null)
  [ "$rule" = shadow ] || [ "$rule" = on ] || return 0
  b=$(seat builder "$c" | jq -c '{model, effort}') && [ -n "$b" ] || { echo "conveyor: card $1: no builder to record in its pick" >&2; return 0; }
  # The owner's builder for the issue counts only when the pack allows its model the builder: one it no longer allows is
  # passed over (percard(), seat()), and the card builds on the project's, or on the pick's (a project builder of the
  # same model does not make it the owner's).
  modelsallowed a 2>/dev/null || a=null
  ! jq -e --arg n "$2" --argjson c "$c" "$OKMODELS"'$c.cards[$n].builder | objects | .model as $m | [$a | okmodels("builder")[][]] | index($m) != null' \
    --argjson a "$a" -n >/dev/null 2>&1 || by=owner
  group=$(stdb ask issue retried "$2" -- issue cards "$2" 2>/dev/null | jq -rs --argjson n "$2" '
    map(objects | select(.issue == $n and (.pick.group | type) == "string")) | sort_by(.time) | last | .pick.group // empty' 2>/dev/null)
  if [ -z "$group" ]; then
    issue=$(gh issue view "$2" --json number,title,body,labels 2>/dev/null) && jq -e 'objects | .number' <<<"$issue" >/dev/null 2>&1 || return 0
    group=$(cardgroup "$issue") || return 0
  fi
  PICK=$(jq -cn --arg g "$group" --argjson b "$b" --arg by "$by" --arg m "$rule" '{group: $g, choice: $b, by: $by, mode: $m}') || return 0
  PICKCARD=$1
  pickjudge "$1" "$2" "$c" "$issue"
}
# <issue json>: prints the issue's group, "<size> <kind>", as the top of this file says; with the rule Pick settings
# off too, as planneed() reads it for every card. Fails when the issue or the pack cannot be read.
cardgroup() {
  local size t1 t2 t3 t4 pipe group
  size=$(jq -c --arg area "$AREA" "$SPLITSIZE" <<<"$1") && packget split.doneWhen t1 split.files t2 split.areas t3 split.chars t4 pipelineFiles pipe || return 1
  group=$(jq -r --argjson t "[$t1,$t2,$t3,$t4]" 'def under($k): (.doneWhen | length) < $t[0] * $k and (.files | length) < $t[1] * $k and .areas < $t[2] * $k and .chars < $t[3] * $k;
    if under(1) then "small" elif under(2) then "medium" else "large" end' <<<"$size") && [ -n "$group" ] || return 1
  if [ -n "$(onpipeline "$(jq -r '(.title // "") + "\n" + (.body // "")' <<<"$1")" <<<"$pipe")" ]; then group+=' pipeline'
  elif jq -e --argjson s "$size" 'any(.labels[]?; .name == "documentation") or ($s.files | length > 0 and all(.[]; test("\\.md$") or startswith("docs/")))' <<<"$1" >/dev/null; then group+=' docs'
  else group+=' code'; fi
  printf '%s\n' "$group"
}
# <issue json> <issue number> <the card it resumes (resumeplan(), lib/card.sh), or ''> <card>: prints 1 when the card's
# build sessions (its first build, and a bug card's rebuild) must write a plan before they edit (CONVEYOR_PLAN_REQUIRED,
# which builder() in lib/session.sh gives the hook .claude/hooks/plan-before-edit.sh), else 0. 1 for a retried card (it
# resumes a blocked card; its issue has retried lines, as `retry` moved them there; or, with no GitHub issue (0), it
# was given back of a card, testcardwas(), lib/testaction.sh, or is a main-red fix card given back of one, redwas(),
# lib/redfix.sh, kept patch or not) and for an issue whose group
# (cardgroup()) is medium, large or pipeline; 0 for a small docs or small code issue on its first try. An issue whose
# group cannot be read gets 0, with why on stderr.
planneed() {
  local g r=$3
  if [ "$2" = 0 ]; then r+=$(testcardwas "$4"; redwas "$4"); else r+=$(stdb ask issue retried "$2" 2>/dev/null | jq -c --argjson n "$2" 'objects | select(.issue == $n)' 2>/dev/null); fi
  [ -z "$r" ] || { echo 1; return 0; }
  g=$(cardgroup "$1") || { echo "conveyor: the issue's size cannot be read, so its build plans before it edits only as a small card does: not at all" >&2; echo 0; return 0; }
  case $g in medium\ * | large\ * | *\ pipeline) echo 1 ;; *) echo 0 ;; esac
}
# The judge's fit of its answer to what the pack allows each seat, in jq, with $r the pack's pick lists (pick: {<seat>:
# {<model>: {min, max}}}; {} when it sets none): effs($r; $e; $s; $g; $m), the efforts seat $s may take on model $m of
# program $g: those the model takes (modeleffs() of lib/paths.sh, with EFFORTS, $e, and the host's report, $h, which
# each caller passes: an Antigravity model's are those `agy models` lists it with; none for an OpenCode builder)
# inside the model's range in the seat's list
# (either bound left out: none on that side; in the order of $e.opencode, which lists every effort); chosen($r; $e;
# $s), on models.allowed, the models the pick may give seat $s, each {model, g: its program, efforts}: those the pack
# allows the seat (okmodels: the builder's, or the review's for the reviewer and the judge) that its list names (all
# of them when the seat has no list), less one of a program with no effort in its range; fit(...; $m; $f), the effort
# for effort $f: $f itself, else the nearest end of the range (null: the program takes none).
# clamp($ans; $r; $e; $now; $pr), on models.allowed, is the answer fitted: each seat {model, effort, why, asked:
# {model, effort} as the judge gave them} and, when either was moved, clamp: why and what it was moved to. A model
# not chosen gives, for a seat with a list, the chosen one nearest in price to it (input and output per million
# tokens, in the price table $pr: {<model>: {input, output}}, pickcall()'s, read by priced(): an agy slug at its
# model's price), else the project's model ($now, the
# seats in force) when it is chosen, else the first chosen; a seat with none chosen at all is {why, asked, clamp},
# and the project's seat stands.
PICKCLAMP="$OKMODELS"'def noeff($s; $g): $s == "builder" and $g == "opencode";
  def listed($r; $s): ($r[$s] | type) == "object";
  def effs($r; $e; $s; $g; $m): (if noeff($s; $g) then [] else ($m | modeleffs($g; $e; $h)) // [] end) as $l | $e.opencode as $o
    | (($r[$s] | objects | .[$m] | objects) // {}) as $b | ($o | index($b.min // $o[0])) as $lo | ($o | index($b.max // $o[-1])) as $hi
    | $l | map(. as $f | ($o | index($f)) as $i | select($lo != null and $hi != null and $i >= $lo and $i <= $hi));
  def chosen($r; $e; $s): [okmodels(if $s == "builder" then "builder" else "reviewer" end) | to_entries[] | .key as $g | .value[] | . as $m
    | select((listed($r; $s) | not) or ($r[$s] | has($m))) | {model: $m, g: $g, efforts: effs($r; $e; $s; $g; $m)} | select(noeff($s; .g) or .efforts != [])];
  def fit($r; $e; $s; $g; $m; $f): effs($r; $e; $s; $g; $m) as $l | $e.opencode as $o
    | if $l == [] then null elif ($l | index($f)) != null then $f
      else (($o | index($f)) // -1) as $i | [$l[] | . as $x | select(($o | index($x)) <= $i)] | last // $l[0] end;
  def price($pr): priced($pr) | if type == "object" and (.input | type) == "number" and (.output | type) == "number" then .input + .output else null end;
  def clamp($ans; $r; $e; $now; $pr): . as $a | [("builder", "reviewer", "judge") as $s
    | ($ans[$s] | if type == "object" then . else {} end) as $q
    | ($a | chosen($r; $e; $s)) as $ok
    | (if listed($r; $s) and ($q.model | type) == "string" then ($q.model | price($pr)) as $p
        | if $p == null then null else [$ok[] | (.model | price($pr)) as $x | select($x != null) | {m: ., d: ($x - $p | if . < 0 then -. else . end)}] | min_by(.d) | .m? end
       else null end) as $near
    | (first($ok[] | select(.model == $q.model)) // $near // first($ok[] | select(.model == $now[$s].model)) // $ok[0]) as $m
    | {why: ($q.why | strings // null), asked: {model: ($q.model // null), effort: ($q.effort // null)}} as $w
    | {key: $s, value: (if $m == null then $w + {clamp: (if listed($r; $s) then "pick.\($s) names no model the pack allows the \($s) with an effort its program takes" else "the pack allows the \($s) no model" end) + ", so the project'"'"'s \($s) stands"}
        else fit($r; $e; $s; $m.g; $m.model; (if ($q.effort | type) == "string" then $q.effort else $now[$s].effort end)) as $f
          | {model: $m.model, effort: $f} + $w
          + (if $m.model == $q.model and $f == $q.effort then {}
             else {clamp: ([if $m.model == $q.model then empty elif ($q.model | type) != "string" then "the answer named no model for the \($s)"
                   elif listed($r; $s) then "\($q.model) is not one of the models pick.\($s) lets the pick give the \($s)"
                   else "\($q.model) is not a model the pack allows the \($s)" end,
                 if $f == $q.effort then empty
                 elif ($q.effort | type) != "string" then (if $m.model == $q.model then "the answer named no effort for the \($s)" else empty end)
                 elif noeff($s; $m.g) then "\($m.model) takes no effort"
                 else "\($q.effort) is not one of the efforts the \($s) may take on \($m.model) (\($m.efforts | join(", ")))" end]
                 | join("; ")) + ": \($m.model) at \($f // "no effort")"} end) end)}] | from_entries;'
# The judge's pick of the three seats (the rule Pick settings, Shadow or On, on a card modelpick() picked): the judge
# is asked once, as Pick for me asks it (pickcall(), lib/control.sh), and its answer fitted to the pack (PICKCLAMP)
# goes in the pick as asked: {builder, reviewer, judge, model: the judge's}, or {failed: why} when the issue cannot be
# read or the judge fails, times out or names no model for any seat; the card then builds on the project's seats, as
# it does in Shadow. The call is a card line of its own, step seats (ok or failed, with the call's model, effort, sec,
# tokens and usage, or unread), so its tokens and price count on the card. Each card asks the judge: a later card of
# the issue asks again. A seat the owner set for the issue always wins (seat(), lib/control.sh). When
# the judge's seats run on a Claude account at the weekly limit guard, the card builds on the seats it had before, and
# asked.guard says so.
# shellcheck disable=SC2034 # PICKSEAT and PICKSEATS are card()'s, read by seat() in lib/control.sh
pickjudge() { # <card> <issue> <control record> [<issue json>]
  local asked issue=${4:-} a r k='' now x h ok=ok s0=${PICKSEAT:-} ss0=${PICKSEATS:-} p0=$PICK PICKANS='' PICKMODEL='' PICKUSE='' PICKWHY='' PICKPRICES=''
  { [ -n "$issue" ] || issue=$(gh issue view "$2" --json number,title,body,labels 2>/dev/null); } && jq -e 'objects | .number' <<<"$issue" >/dev/null 2>&1 \
    || PICKWHY="the issue could not be read"
  # The judge is given only the models the pick may give each seat, each at the efforts of its range (chosen()).
  packget pick r 2>/dev/null && [ -n "$r" ] || r='{}'
  h=$(hostclis 2>/dev/null) && [ -n "$h" ] || h=null
  ! modelsallowed a || k=$(jq -c --argjson r "$r" --argjson e "$EFFORTS" --argjson h "$h" "$PICKCLAMP"'{builder: chosen($r; $e; "builder"), reviewer: chosen($r; $e; "reviewer"), judge: chosen($r; $e; "judge")}' <<<"$a" 2>/dev/null) || k=''
  [ -n "$PICKWHY" ] || pickcall "$issue" "$3" "$k" || :
  if [ -z "$PICKWHY" ]; then
    if ! jq -e 'any(.[]; type == "object" and (.model | type == "string"))' <<<"$PICKANS" >/dev/null 2>&1; then PICKWHY="the judge's answer named no model for any seat: ${PICKANS:0:300}"
    else
      now=$(for x in builder reviewer judge; do SEATCARD='' seat "$x" "$3" || echo null; done | jq -cs '{builder: .[0], reviewer: .[1], judge: .[2]}')
      [ -n "$PICKPRICES" ] || PICKPRICES='{}'
      modelsallowed a && asked=$(jq -c --argjson q "$PICKANS" --argjson r "$r" --argjson e "$EFFORTS" --argjson h "$h" --argjson now "$now" --arg m "$PICKMODEL" --argjson pr "$PICKPRICES" \
        "$PICKCLAMP"'clamp($q; $r; $e; $now; $pr) + {model: $m}' <<<"$a" 2>/dev/null) && [ -n "$asked" ] \
        || PICKWHY="the judge's answer could not be fitted to the models and efforts the pack allows"
    fi
  fi
  if [ -n "$PICKWHY" ]; then
    ok=failed; asked=$(jq -cn --arg w "$PICKWHY" '{failed: $w}')
    echo "conveyor: card $1: Pick settings: the card builds on the project's seats: $PICKWHY" >&2
  fi
  PICK=$(jq -c --argjson s "$asked" '.asked = $s' <<<"$PICK") || return 0
  [ -z "$PICKUSE" ] || record "$1" "$2" seats "$ok" "$(jq -c --arg w "$PICKWHY" '. + {reason: $w}' <<<"$PICKUSE")"
  # Shadow, or a failed ask: the seats stand as modelpick() left them.
  [ "$(jq -r .mode <<<"$PICK")" = on ] && ! jq -e '.asked.failed' <<<"$PICK" >/dev/null 2>&1 || return 0
  if [ "$(jq -r .by <<<"$PICK")" = auto ]; then
    x=$(jq -c '.asked.builder | select(.model != null) | {model, effort}' <<<"$PICK" 2>/dev/null)
    [ -z "$x" ] || { PICKSEAT=$x; PICK=$(jq -c --argjson s "$x" '.choice = $s | .judged = true' <<<"$PICK") || :; }
  fi
  x=$(jq -c '[.asked | to_entries[] | select((.key | IN("reviewer", "judge")) and (.value.model != null)) | {key, value: (.value | {model, effort})}]
    | from_entries' <<<"$PICK" 2>/dev/null) && [ "$x" != '{}' ] && PICKSEATS=$x || :
  # The weekly limit guard, on the judge's seats: pick read the project's, and a builder or reviewer moved to Claude
  # can run on an account the guard holds (cardaccts(), lib/paths.sh), so the accounts they run on are asked for here.
  [ "${PICKSEAT:-}${PICKSEATS:-}" != "$s0$ss0" ] && [ "$(state "$3" "$(SEATCARD=$2 guardread "$3" ask | jq -r '.pct // empty')")" = "paused by guard" ] || return 0
  x="the judge's seats run on a Claude account at the weekly limit guard, so the card builds on the project's seats"
  echo "conveyor: card $1: Pick settings: $x" >&2
  PICKSEAT=$s0; PICKSEATS=$ss0; PICK=$(jq -c --argjson s "$(jq -c .asked <<<"$PICK")" --arg w "$x" '.asked = $s + {guard: $w}' <<<"$p0") || :
}
