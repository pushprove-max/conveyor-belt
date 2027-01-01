# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh status [--json]`: standalone status from local state without a Foreman session, model calls, gh calls,
# live usage queries, or background snapshot writers. Reuses snapprint (commands/snapshot.sh), snapfacts (lib/snapshot.sh)
# with pylib.snapshot, ctlread/state/guardhold/capnow (lib/control.sh), guardread/saysloop (lib/paths.sh),
# mhost (lib/pick.sh), commands/version.sh, and the shared Needs you list (.claude/scripts/dashboard_needs.json).
# Sourced by conveyor.sh.

# Static sources (same order as SNAPLIBS in commands/snapshot.sh) so tools/closure.sh tracks each library directly.
status_load_libs() {
  . "$HERE/lib/slots.sh" || return 1
  . "$HERE/lib/prompts.sh" || return 1
  . "$HERE/lib/control.sh" || return 1
  . "$HERE/lib/preset.sh" || return 1
  . "$HERE/lib/views.sh" || return 1
  . "$HERE/lib/snapshot.sh" || return 1
  . "$HERE/lib/issues.sh" || return 1
  . "$HERE/lib/pick.sh" || return 1
  . "$HERE/lib/testrun.sh" || return 1
  . "$HERE/lib/push.sh" || return 1
  . "$HERE/lib/flaky.sh" || return 1
  . "$HERE/lib/fulltest.sh" || return 1
  . "$HERE/lib/relskip.sh" || return 1
  . "$HERE/lib/testaction.sh" || return 1
  . "$HERE/lib/testdebug.sh" || return 1
  . "$HERE/lib/suiteplan.sh" || return 1
  . "$HERE/lib/patternscan.sh" || return 1
  . "$HERE/lib/testfiles.sh" || return 1
  . "$HERE/lib/testrules.sh" || return 1
  . "$HERE/lib/survey.sh" || return 1
  . "$HERE/lib/lane.sh" || return 1
  . "$HERE/lib/run.sh" || return 1
  . "$HERE/lib/machine.sh" || return 1
  . "$HERE/lib/install.sh" || return 1
  . "$HERE/lib/setup.sh" || return 1
}

status_read_kept() {
  ( set -- status --live
    # shellcheck source=commands/snapshot.sh
    . "$HERE/commands/snapshot.sh" )
}

status_build_local() {
  local gh_dir=$ST/snapgh gh_tmp='' err_f='' out rc
  err_f=$(mktemp) || return 1
  if [ ! -d "$gh_dir" ]; then
    gh_tmp=$(mktemp -d) || { rm -f "$err_f"; return 1; }
    gh_dir=$gh_tmp
  fi
  out=$(
    {
      export GITHUB=$gh_dir
      # Status reports the unreadable host itself. Its local snapshot cannot load machine prices from that file.
      [ "$ST_MHOST_UNREAD" != true ] || HOST=''
      names && snapfacts || exit 1
      PYTHONPATH=$HERE python3 -S -c "$PYMOD" pylib.snapshot "${STATE%/*}" "${SNAPARGS[@]}" < /dev/null
    } 2>"$err_f"
  )
  rc=$?
  grep -vxF 'conveyor: card summaries are rebuilding, reading the original records' "$err_f" >&2 || :
  rm -f "$err_f"
  [ -z "$gh_tmp" ] || rm -rf "$gh_tmp"
  [ "$rc" = 0 ] && [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

status_load_needs_kinds() { # sets ST_NEEDS_KINDS
  local f=$HERE/../.claude/scripts/dashboard_needs.json
  ST_NEEDS_KINDS=$f
  [ -r "$f" ] && jq -es 'length == 1 and (.[0] | type == "array" and all(type == "object" and (.kind | type == "string") and (.from | type == "array" and all(type == "string"))))' "$f" >/dev/null 2>&1 \
    || { echo "conveyor: $f does not read as the list of Needs you kinds" >&2; return 1; }
}

status_engine_meta() { # sets ST_VER, ST_COMMIT
  local line='' ver='' cmt=''
  ST_VER='' ST_COMMIT=${OWN:-}
  # shellcheck source=commands/version.sh
  line=$( . "$HERE/commands/version.sh" ) || return 1
  if [[ $line =~ ^conveyor[[:space:]]+([^[:space:]()]+)[[:space:]]+\(([^[:space:]()]+)\)$ ]]; then
    ver=${BASH_REMATCH[1]} cmt=${BASH_REMATCH[2]}
  elif [[ $line =~ ^conveyor[[:space:]]+\(([^[:space:]()]+)\)$ ]]; then
    cmt=${BASH_REMATCH[1]}
  elif [[ $line =~ ^conveyor[[:space:]]+([^[:space:]()]+)$ ]] && [ "${BASH_REMATCH[1]}" != unknown ]; then
    ver=${BASH_REMATCH[1]}
  fi
  ST_VER=$ver
  [ -n "$ST_COMMIT" ] || ST_COMMIT=$cmt
}

status_host_pause() { # sets ST_MPAUSED, ST_MPAUSE_UNTIL, ST_MHOST_UNREAD
  ST_MPAUSED=false ST_MPAUSE_UNTIL='' ST_MHOST_UNREAD=false
  local h=''
  h=$(mhost)
  [ -n "$h" ] || return 0
  if [ "$(jq -r '.unread // false' <<<"$h" 2>/dev/null)" = true ]; then
    ST_MPAUSED=null ST_MHOST_UNREAD=true
    return 0
  fi
  if [ "$(jq -r '.paused // false' <<<"$h" 2>/dev/null)" = true ]; then
    ST_MPAUSED=true
    ST_MPAUSE_UNTIL=$(jq -r '.pauseUntil | strings // ""' "$HOST" 2>/dev/null) || ST_MPAUSE_UNTIL=''
  fi
}

status_loop_state() { # sets ST_CTL, ST_GRD, ST_STATE, ST_GHOLD, ST_CAP, ST_LOOP_LIVE, ST_LOOP_COMMIT, ST_CTL_RC
  local CTL_V='' lj=''
  ST_CTL=null ST_GRD=null ST_STATE='' ST_GHOLD='' ST_CAP=null ST_LOOP_LIVE=false ST_LOOP_COMMIT='' ST_CTL_RC=0
  if ctlread; then
    ST_CTL=$CTL_V
    { IFS= read -r ST_GRD || ST_GRD=''; } < <(guardread "$CTL_V" 2>/dev/null)
    [ -n "$ST_GRD" ] || ST_GRD=null
    ST_STATE=$(state "$CTL_V" "$ST_GRD") || { echo "conveyor: cannot determine loop state" >&2; return 1; }
    ST_GHOLD=$(guardhold "$ST_STATE" "$ST_GRD" 2>/dev/null) || ST_GHOLD=''
    ST_CAP=$(capnow "$CTL_V" 2>/dev/null) || ST_CAP=null
    [[ $ST_CAP =~ ^[0-9]+$ ]] || ST_CAP=null
  else
    ST_CTL_RC=1
    ST_STATE=$(state '' '') || ST_STATE='control record unreadable'
  fi
  if saysloop; then
    ST_LOOP_LIVE=true
    { lj=$(< "$SAYS"); } 2>/dev/null && [[ $lj =~ ,\"commit\":\"([0-9a-f]{7,64})\"[,}] ]] && ST_LOOP_COMMIT=${BASH_REMATCH[1]}
  fi
}

status_jq_defs() { # prints shared jq defs for status_to_json
  cat <<'EOF'
def squeeze: tostring | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; "") | .[0:160];
def ref: (.name | strings) // (.issue | numbers | select(. > 0) | "#\(.)") // (.card | strings) // "#\(.issue // 0)";
def lopen: [.landedOpen | numbers | select(. >= 1 and . == floor)] != [];
def iswaitcard: ((.waitsFor | arrays | length) > 0)
  or ((.fromParent | objects | ((.waitsFor | arrays | length) > 0) or .unread == true) // false);
def need_item($k; $title):
  if $k == "asks" then
    {kind: $k, card: (.card // null), issue: (.issue // null), name: (.name // null),
     reason: ("\(ref) waits for your decision: \((.question // .title // "question pending") | squeeze)")}
  elif $k == "waiting" then
    {kind: $k, card: (.card // null), issue: (.issue // null), name: (.name // null),
     reason: ("\(ref) needs your yes: \((.sentence // .reason // .title // "") | squeeze)")}
  elif $k == "blocked" then
    {kind: $k, card: (.card // null), issue: (.issue // null), name: (.name // null),
     reason: (if .push == true and .fix.state == "blocked" then ("Push blocked (\(.check)): \(.reason)" | squeeze)
              elif .push == true then ((.reason // "push blocked") | squeeze)
              else "\(ref) is blocked: \((.reason // "blocked") | squeeze)" end)}
  elif $k == "heldCards" then
    {kind: $k, card: (.card // null), issue: 0, name: (.title // null),
     reason: ("\(.card // "card") is held for your approval" + (if (.title | strings | length) > 0 then ": \(.title | squeeze)" else "" end))}
  elif $k == "before" then
    {kind: $k, card: null, issue: (.issue // null), name: null,
     reason: ("#\(.issue // "?") needs your yes before build: \((.title // "") | squeeze)")}
  elif $k == "shutDeps" then
    {kind: $k, card: (.card // null), issue: (.issue // null), name: null,
     reason: ((.reason // "#\(.issue // "?") waits on a shut dependency") | squeeze)}
  elif $k == "farDeps" then
    {kind: $k, card: null, issue: (.issue // null), name: null,
     reason: ("#\(.issue // "?") waits on \(.ref // "external issue"): \((.reason // "unreadable") | squeeze)")}
  elif $k == "pipeline" then
    {kind: $k, card: null, issue: (.issue // null), name: null,
     reason: ("#\(.issue // "?") needs pipeline approval: \((.title // "") | squeeze)")}
  elif $k == "whole" then
    {kind: $k, card: null, issue: (.issue // null), name: null,
     reason: ((.title // "whole-feature review failed") | squeeze)}
  elif $k == "nightly" then
    {kind: $k, card: null, issue: null, name: null,
     reason: (((.title // "The nightly run is off") + (if (.reason | strings | length) > 0 then ": \(.reason)" else "" end)) | squeeze)}
  elif $k == "stopped" then
    {kind: $k, card: null, issue: null, name: null,
     reason: ((.reason // .title // "The engine is stopped") | squeeze)}
  elif $k == "tests" then
    {kind: $k, card: null, issue: (.issue // null), name: null,
     reason: (("the whole test fails on main (\((.issue | numbers | select(. > 0) | "#\(.)") // "no issue filed")): \((.cases | arrays | map(tostring) | select(. != []) | join(", ")) // "no case named")") | squeeze)}
  elif $k == "engines" then
    {kind: $k, card: null, issue: null, name: null,
     reason: ((if .packNotice then .reason else "the plugin commit \(.commit // "") was not taken: \(.reason // "")" end) | squeeze)}
  elif $k == "testRules" then
    {kind: $k, card: null, issue: null, name: null,
     reason: (("the test rules matched \(.matched // "?") files, over the cap of \(.cap // "?") a day, so they filed none") | squeeze)}
  elif $k == "prices" then
    select((.models | arrays | length) > 0)
    | (.models | map(tostring)) as $m
    | {kind: $k, card: null, issue: null, name: null,
       reason: (("\($title): \($m | join(", "))") | squeeze)}
  elif $k == "unserved" then
    select((.kind | strings) and (.count | numbers | . > 0))
    | {kind: $k, card: null, issue: null, name: null,
       reason: (("no lane takes \(.kind) cards: \(.count) queued (Rules, Lanes)") | squeeze)}
  else
    {kind: $k, card: (.card // null), issue: (.issue // null), name: (.name // null),
     reason: (("\($title): \((.reason // .title // .question // tojson) | squeeze)") | squeeze)}
  end;
def need_items:
  . as $snap
  | ((.recordsNow | objects) // {}) as $rn
  | [
      $kinds[0][] | objects
      | .kind as $k | .from as $from | ((.title // .kind) | tostring) as $title
      | (if $k == "blocked" or $k == "waiting" then
           ([($snap | (try getpath($from) catch null)) | arrays | .[] | objects] as $base
            | [$base[].card | strings] as $bc
            | $base + [$rn[$k] | arrays | .[] | objects | select((.card as $c | ($c | type) == "string" and ($c | IN($bc[]))) | not)])
         else
           [($snap | (try getpath($from) catch null)) | (if type == "array" then .[] else . end) | objects]
         end)[]
      | need_item($k; $title)
    ];
EOF
}

status_to_json() { # <snapshot json> <now epoch>
  local snap=$1 now_s=$2 defs
  defs=$(status_jq_defs)
  jq -ce \
    --slurpfile kinds "$ST_NEEDS_KINDS" \
    --arg repo "$REPO" \
    --argjson now "$now_s" \
    --argjson ctl "$ST_CTL" \
    --argjson grd "$ST_GRD" \
    --arg st "$ST_STATE" \
    --arg ghold "$ST_GHOLD" \
    --argjson capmax "$ST_CAP" \
    --argjson looplive "$ST_LOOP_LIVE" \
    --arg loopcommit "$ST_LOOP_COMMIT" \
    --arg ver "$ST_VER" \
    --arg owncommit "$ST_COMMIT" \
    --argjson mpaused "$ST_MPAUSED" \
    --arg mpauseuntil "$ST_MPAUSE_UNTIL" \
    --argjson mhostunread "$ST_MHOST_UNREAD" "$defs"'
    ((.health | objects) // {}) as $h
    | ((.recordsNow | objects) // {}) as $rn
    | ([$rn.blocked, $rn.waiting | arrays | .[] | objects | .card | strings]) as $nowblk
    | ([.belt | arrays | .[] | objects | select((.card | strings | IN($nowblk[])) | not)]) as $belt_raw
    | ($belt_raw | map({
        card: (.card // null),
        issue: (.issue // null),
        name: (.name // null),
        title: ((.title // "") | tostring),
        step: (.step // null),
        stepAt: (.stepAt // null),
        elapsedSec: ((.stepAt | strings | fromdate? | ($now - .) | if . < 0 then 0 else . end) // null),
        model: (.model // null),
        landed: (.landed == true),
        offCap: (.offCap == true)
      })) as $belt
    | ([.queue.cards | arrays | .[] | objects]) as $qcards
    | ($qcards | map(select(.held != true and .rule == null))) as $qfree
    | ((.queue.waiting | arrays) // [] | map(objects | select(.forced != true))) as $qwait
    | [$qwait[] | .issue | numbers] as $w_iss
    | {
        ready: (((.queue.order | arrays) // [] | length) + ($qfree | map(select(iswaitcard | not)) | length) + ((.queue.red | arrays) // [] | length)),
        waiting: (($qwait | length) + ($qfree | map(select(iswaitcard)) | length)),
        held: (([.open.held | arrays | .[] | objects | select((lopen | not) and ((.issue | numbers | IN($w_iss[])) | not))] | length) + ($qcards | map(select(.held == true)) | length)),
        openKnown: ((.open // null) != null)
      } as $queue
    | need_items as $items
    | (if $loopcommit != "" then $loopcommit else ((.health | objects | .commit | strings) // "") end) as $lc
    | ((.health | objects | .guard | objects) // {}) as $hg
    | {
        repo: (if $repo != "" then $repo else (.repo // "") end),
        time: ($h.time // ($now | todate)),
        snapshotAt: (.snapshotAt // $h.time // null),
        snapshotAge: (.snapshotAge // null),
        snapshotFailed: .snapshotFailed,
        recordsNewer: (.recordsNewer == true),
        controlNewer: (.controlNewer == true),
        loop: {
          running: $looplive,
          state: $st,
          reason: (if $st == "paused by guard" and $ghold != "" then $ghold else ($h.reason // null) end),
          pauseUntil: (if $ctl != null then (($ctl.pauseUntil | strings) // null) else ((.control.pauseUntil | strings) // null) end),
          machinePaused: $mpaused,
          machinePauseUntil: (if $mpaused == true and $mpauseuntil != "" then $mpauseuntil else null end),
          machineHostUnread: $mhostunread,
          guardHold: (if $st == "paused by guard" then (if $ghold != "" then $ghold else ($hg.said // null) end) else null end)
        },
        engine: {
          version: (if $ver != "" then $ver else null end),
          commit: (if $lc != "" then $lc elif $owncommit != "" then $owncommit else null end),
          loopCommit: (if $lc != "" then $lc else null end)
        },
        cap: {
          used: ($rn.building // $h.building // ($belt | map(select((.landed | not) and (.offCap | not))) | length)),
          max: ($capmax // $h.builderCap // null)
        },
        belt: $belt,
        queue: $queue,
        unpushedCount: (if $h.pushing.unknown != null or $h.unpushed == null then null else ($h.unpushed | length) end),
        remoteCi: (((.remoteCi | objects) // ($h.remoteCi | objects) // null) as $rci
          | (($ctl != null) and (($ctl.pushChecks | type) == "array") and (($ctl.pushChecks | length) > 0)
              and all($ctl.pushChecks[]; type == "string" and length > 0)) as $has_chosen
          | (has("packPushCi") and (.packPushCi == null or .packPushCi == []) and ($has_chosen | not)) as $none_set
          | if $ctl != null and $ctl.pushCi == false then {mode: "off"}
            elif $ctl != null and $ctl.pushCi == true and ($rci != null and ($rci.mode == "off" or $rci.mode == "unconfigured")) then
              {mode: "unknown", state: "unknown",
               reason: (if $none_set
                        then "control push-ci is on, but neither control.pushChecks nor .conveyor/project.json push.ci is set"
                        else "remote CI status has not been collected yet" end)}
            elif $ctl != null and $ctl.pushCi == null and ($rci != null and ($rci.mode == "off" or ($rci.mode == "unconfigured" and $has_chosen))) then
              (if $none_set
               then {mode: "unconfigured"}
               else {mode: "unknown", state: "unknown", reason: "remote CI status has not been collected yet"} end)
            else $rci end),
        needsYou: {
          count: ($items | length),
          items: $items
        },
        guard: {
          weeklyPct: (if $grd != null then ($grd.weeklyReading // null) else ($hg.reading // null) end),
          weeklyAt: (if $ctl != null then ($ctl.guard // null) else ($hg.at // null) end),
          weeklyResetsAt: ((if $grd != null and $grd.window == "seven_day" then $grd.resetsAt else null end) // $hg.resetsAt // null),
          fiveHourPct: (if $grd != null then ($grd.fiveHourReading // null) else ($hg.fiveHourReading // null) end),
          fiveHourAt: (if $ctl != null then ($ctl.guard5h // null) else ($hg.fiveHourAt // null) end),
          fiveHourResetsAt: ((if $grd != null then $grd.fiveHourResetsAt else null end) // $hg.fiveHourResetsAt // null),
          readAt: ((if $grd != null then $grd.time else null end) // $hg.readAt // null),
          state: ((if $grd != null then $grd.state else null end) // $hg.state // null),
          said: (if $st == "paused by guard" then (if $ghold != "" then $ghold else ($hg.said // null) end) else null end)
        }
      }' <<<"$snap"
}

status_format_text() { # <status json>
  jq -r '
    def took: if . == null then "?" elif . < 60 then "\(. | floor)s" elif . < 3600 then "\(. / 60 | floor)m" else "\(. / 3600 | floor)h\(. % 3600 / 60 | floor)m" end;
    def shortsha: if . == null or . == "" then "" else .[0:12] end;
    def pct($v; $at): if $v == null then "-" elif $at != null then "\($v)% (limit \($at)%)" else "\($v)%" end;
    def cardref: (.name | strings) // (.issue | numbers | select(. > 0) | "#\(.)") // (.card | strings) // "#\(.issue // 0)";
    def loopword: if .loop.running then "loop running" else "loop not running" end;
    def engword: [(.engine.version | strings), (.engine.commit | shortsha | select(. != ""))] | join(" ");
    .belt |= map(select(.landed == false))
    | [
      "\(.repo): \(loopword), \(.loop.state)"
        + (if .loop.pauseUntil != null then " (until \(.loop.pauseUntil))" else "" end)
        + (if .loop.machineHostUnread then "; host file unreadable (picks stopped)"
           elif .loop.machinePaused then "; machine paused" + (if .loop.machinePauseUntil != null then " until \(.loop.machinePauseUntil)" else "" end)
           else "" end)
        + (if engword != "" then "; engine \(engword)" else "" end),
      (select(.snapshotFailed or .recordsNewer)
        | "snapshot: \(.snapshotAge | took) old, "
          + (if .snapshotFailed then "build failed: \(.snapshotFailed.error)" else "card records are newer" end)),
      (select(.loop.guardHold != null) | .loop.guardHold),
      "cap: \(.cap.used // "?")/\(.cap.max // "?")",
      ("usage guard: weekly \(pct(.guard.weeklyPct; .guard.weeklyAt)), 5h \(pct(.guard.fiveHourPct; .guard.fiveHourAt))"),
      ("queue: \(.queue.ready) ready, \(.queue.waiting) waiting, \(.queue.held) held"
        + (if .queue.openKnown then "" else " (open issues unknown)" end)
        + "; unpushed: \(.unpushedCount // "unknown")"),
      (select(.remoteCi != null and .remoteCi.mode != "unconfigured")
        | .remoteCi as $ci
        | if $ci.mode == "off" then "remote ci: off (local only)"
          elif $ci.mode == "unknown" then "remote ci: unknown" + (if ($ci.reason // "") != "" then " (\($ci.reason))" else "" end)
          elif ($ci.sha // "") == "" then
            if ($ci.state // "") == "none" and (($ci.reason // "") == "" or $ci.reason == "no push yet") then
              "remote ci: none (no push yet)"
            else "remote ci: \($ci.state // "unknown")" + (if ($ci.reason // "") != "" then ": \($ci.reason)" else "" end)
            end
          else "remote ci: \($ci.state // "unknown") on \($ci.sha | shortsha)"
            + (if ($ci.reason // "") != "" then ": \($ci.reason)" else "" end)
            + (if (($ci.unpushed | numbers) // 0) > 0 then " (\($ci.unpushed) unpushed)" else "" end)
            + (if ($ci.url // "") != "" then " (\($ci.url))" else "" end)
          end),
      ("belt: \(.belt | length) active"),
      (.belt[] | "  \(cardref) [\(.step // "?")] \(.elapsedSec | took) \(.model // "-") \(.title | gsub("\\s+"; " ") | .[0:60])"),
      ("needs you: \(.needsYou.count)"),
      (.needsYou.items[] | "  - \(.reason)")
    ] | .[]' <<<"$1"
}

status_main() {
  local want_json=0 now_s snap out ST_VER ST_COMMIT ST_MPAUSED ST_MPAUSE_UNTIL ST_MHOST_UNREAD
  local ST_CTL ST_GRD ST_STATE ST_GHOLD ST_CAP ST_LOOP_LIVE ST_LOOP_COMMIT ST_CTL_RC ST_NEEDS_KINDS
  case $# in
    0) ;;
    1) [ "$1" = --json ] && want_json=1 || { echo "usage: conveyor.sh status [--json]" >&2; return 2; } ;;
    *) echo "usage: conveyor.sh status [--json]" >&2; return 2 ;;
  esac
  status_load_libs || return 1
  status_load_needs_kinds || return 1
  names || return 1
  status_host_pause
  if [ -s "$ST/snapshot.live.json" ] || [ -s "$ST/snapshot.json" ]; then
    snap=$(status_read_kept) || return 1
  else
    snap=$(status_build_local) || return 1
  fi
  if [[ ${CONVEYOR_NOW:-} =~ ^[0-9]+$ ]]; then now_s=$CONVEYOR_NOW; else now_s=$EPOCHSECONDS; fi
  status_engine_meta || return 1
  status_loop_state || return 1
  out=$(status_to_json "$snap" "$now_s") || return 1
  if [ "$want_json" = 1 ]; then
    printf '%s\n' "$out"
  else
    status_format_text "$out"
  fi
  return "$ST_CTL_RC"
}

status_main "${@:2}"
