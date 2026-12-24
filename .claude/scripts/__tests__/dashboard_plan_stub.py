# SPDX-License-Identifier: Apache-2.0
# stub: the host's conveyor.sh for `plan` and `state-dir`: it records each call, keeps a start's or step's message (its
# stdin), and starts a run as plango() (lib/planlaunch.sh) does, a child that outlives the command and holds none of its
# descriptors; plan-hang makes a launch hang, as a host that never answers. A review writes its round.json with its own
# pid, as prvfreeze() does, then lives on as its round runs; review-refuse makes it refuse, as prvfreeze() does.
PLAN_STUB = r'''#!/usr/bin/env bash
printf '%s %s\n' "CONVEYOR_MAIN=$CONVEYOR_MAIN" "$*" >> "F/conveyor-calls"
[ "$1" != state-dir ] || { echo "F/state"; exit 0; }
case $2 in
  start|step|draft|resume|resend|repair)
    if [[ $2 = start && ${!#} != - ]]; then
      cat "${!#}" > "F/plan-stdin"
      ( while [[ $1 != --shot ]]; do shift || exit 1; done
        cat "$3" > "F/start-image" ) || exit 1
    elif [[ ${!#} = - ]]; then cat > "F/plan-stdin"; fi
    [ ! -e "F/plan-hang" ] || exec sleep 30
    if [ "$2" = start ]; then id=0123456789ab; rm -f "F/state/plans/$id/plan.json"; else id=$3; fi
    p="F/state/plans/$id"; mkdir -p "$p"
    n=$(jq -r '.run // 0' "$p/plan.json" 2>/dev/null || echo 0); echo "{\"run\":$((n + 1))}" > "$p/plan.json"
    ( exec sleep 30 ) > /dev/null 2>&1 < /dev/null &
    echo $! >> "F/runner-pid"
    [ "$2" != start ] || echo "$id" ;;
  review)
    if [ -e "F/review-done" ]; then
      r="F/state/plans/$3/reviews/1"; mkdir -p "$r"; echo '{"round":1,"state":"done","pid":null}' > "$r/round.json"
      exit 0
    fi
    [ ! -e "F/review-refuse" ] || { echo "conveyor: plan $3 has a live run: review it when the run ends; nothing started" >&2; exit 2; }
    r="F/state/plans/$3/reviews/1"; mkdir -p "$r"; echo "{\"round\":1,\"state\":\"running\",\"pid\":$$}" > "$r/round.json"
    echo $$ >> "F/runner-pid"; exec sleep 30 ;;
  decide) [ "$6" != - ] || cat > "F/plan-stdin"; echo "conveyor: plan $3: finding $4 of review round 1: $5" ;;
  rename) cat > "F/plan-stdin" ;;
  edit) cat > "F/plan-stdin"; echo 'Draft saved · rev 4' ;;
  copy) cat > "F/plan-stdin"; echo fedcba987654 ;;
  move) [ ! -e "F/move-refuse" ] || { echo "conveyor: Plan $3 has a filed issue and cannot move to another project; nothing moved" >&2; exit 2; }
    echo "conveyor: plan $3 moved to $5" ;;
  pick) echo "conveyor: plan $3: the decision $4 stored; planRev $(($7 + 1))" ;;
  budget) echo "conveyor: plan $3: budget set to $4; planRev $(($6 + 1))" ;;
  shots)
    d="F/state/plans/$4/attachments"
    if [[ $3 = add ]]; then
      mkdir -p "$d" && cat "$6" > "$d/fedcba987654.png" && echo fedcba987654
    elif [[ $3 = remove ]]; then rm "$d/$5.png"; else exit 1; fi ;;
  stop) echo "conveyor: plan $3: run 1 stopped" ;;
  preflight) [ ! -e "F/preflight-refuse" ] || { echo "conveyor: mockup line 3: <button>Start</button>" >&2; echo "conveyor: planissues: 1 line(s) of the mockup ui draw a control" >&2; exit 1; }
    echo "conveyor: plan $3 passes each check of its filing; nothing filed" ;;
  file) echo "conveyor: plan $3 is filed" ;;
  read-draft) echo '{"rev":3,"markdown":"# Plan","issues":[],"mockup":null}' ;;
  list) if [ -f "F/live" ]; then cat "F/live"; else echo '[{"id":"0123456789ab","run":1}]'; fi ;;
esac
'''
