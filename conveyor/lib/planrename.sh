# SPDX-License-Identifier: Apache-2.0
plannewid() { od -An -N6 -tx1 /dev/urandom | tr -d ' \n'; }
# The plan name on stdin, trimmed. Check controls before trimming, including a final newline.
plannameread() {
  jq -Rers 'select(test("[\\p{Cc}\\p{Zl}\\p{Zp}]") | not)
    | gsub("^\\p{Zs}+|\\p{Zs}+$"; "") | select(length >= 1 and length <= 80)' \
    || { plandie "Use one line of 1 to 80 characters."; return; }
}
# Read stdin before taking either lock.
planname() {
  local act=$1 name
  shift
  [[ $2 = --rev && $3 =~ ^(0|[1-9][0-9]{0,8})$ && $4 = - ]] \
    || { plandie "plan $act takes <id> --rev <planRev> -"; return; }
  [[ $# = 4 || $5 = --description ]] || { plandie "Use plan rename <id> --rev <planRev> - --description <text>."; return; }
  name=$(plannameread) || return
  if [ "$act" = copy ]; then
    local path
    for path in "$PLANS" "$PLANS/index.lock" "$PLANS/$1" "$PLANS/$1/lock"; do
      [ ! -L "$path" ] || { plandie "Cannot duplicate a plan through a link."; return; }
    done
  fi
  planlocked "$1" planat "$1" "$3" "plan${act}save" "$1" "$name" "${@:6}"
}
# A name has no part in the reviewed artifacts.
planrenamesave() {
  local id=$1 f=$PLANS/$1/plan.json filing
  filing=$(planfiling "$id") || return 1
  if ! jq -e --argjson filing "$filing" '.state != "running" and ($filing.running | not)' "$f" >/dev/null || [ -n "$(prvrunning "$id")" ]; then
    plandie "Wait for the plan to finish, then rename it."
    return
  fi
  local change='.name = $name'
  if [ "$#" = 3 ]; then change+=' | .description = $description'; fi
  if jq -e --arg name "$2" --arg description "${3-}" ". == ($change)" "$f" >/dev/null; then return 0; fi
  plansave "$id" "$change" --arg name "$2" --arg description "${3-}"
}
# Both locks stay held until the complete plan becomes visible to plan list.
plancopysave() (
  local src=$PLANS/$1 id stage kind dir f name decisions=0 versions=0
  for f in "$src/"{plan.json,messages.jsonl,artifacts,artifacts/decision,artifacts/mockup,artifacts/spec,attachments,filing,filing/journal.json,reviews}; do
    [ ! -L "$f" ] || { plandie "Cannot duplicate a plan through a link."; return; }
  done
  planidle "$1" || return
  if [ ! -f "$src/messages.jsonl" ] || ! jq -e --slurpfile talk "$src/messages.jsonl" '
    .run as $n | .state == "done" and any($talk[]; .run == $n and .role == "assistant" and (.text | strings | test("\\S")))
    ' "$src/plan.json" >/dev/null; then
    plandie "Wait for a planner reply before you duplicate this plan."
    return
  fi
  id=$(plannewid) && [[ $id =~ ^[0-9a-f]{12}$ && ! -e $PLANS/$id && ! -L $PLANS/$id ]] \
    || { plandie "Could not get a new plan id. Try Duplicate again." 1; return; }
  umask 077
  stage=$(mktemp -d "$PLANS/.copy.XXXXXXXX") || return 1
  trap 'rm -rf "$stage"' EXIT
  cp "$src/messages.jsonl" "$stage/" || return 1
  for dir in artifacts/decision artifacts/mockup artifacts/spec attachments; do
    kind=${dir##*/}
    mkdir -p "$stage/$dir" || return 1
    for f in "$src/$dir/"*; do
      name=${f##*/}
      [[ $kind != decision || ($name != plan && $name != batch) ]] || continue
      [[ -e $f || -L $f ]] || continue
      [[ -f $f && ! -L $f ]] || { plandie "Cannot copy $kind $name. Only regular files are allowed."; return; }
      if [ "$kind" = decision ]; then ((++decisions))
      elif [[ $kind = mockup && $name =~ ^v[1-9][0-9]*$ ]]; then ((++versions)); fi
      ((decisions <= PLANDECMAX && versions <= PLANMOCKUPS)) || { plandie "Cannot copy more than $PLANDECMAX decisions or $PLANMOCKUPS mockup versions."; return; }
      cp "$f" "$stage/$dir/" || return 1
    done
  done
  jq -ec --arg id "$id" --arg name "$2" --arg now "$(clock)" \
    '{id: $id, name: $name, created: $now, updated: $now, planRev: 1, state: "done", cli, model, effort, planusd, run, pid: null, pstart: null, reason: null}
     + (with_entries(select(.key | IN("shots", "issueNum", "issueTitle", "description", "issueRepo", "issueKey", "issueUrl", "issueTarget", "adminOnly", "spec"))))' \
    "$src/plan.json" > "$stage/plan.json" || return 1
  planmoveshots "$stage" "$PLANS/$id" \
    || { plandie "Plan $1 has an invalid or missing screenshot or its paths could not be saved; nothing copied" 1; return; }
  mv "$stage" "$PLANS/$id" || return 1
  echo "$id"
)
# Move an idle, unfiled plan to another project record, holding both records' index.lock in canonical path order.
. "${BASH_SOURCE[0]%/*}/hostlocal.sh" || return 1
planmove() {
  local id=$1 to=$3 rev=$5 tmain tst tplans path src_real dst_real LC_ALL=C
  [[ $# = 5 && $2 = --to && -n $to && $4 = --rev && $rev =~ ^(0|[1-9][0-9]{0,8})$ ]] \
    || { plandie "plan move takes <id> --to <project> --rev <planRev>"; return; }
  [[ $to =~ ^[A-Za-z0-9._-]+$ && $to != . && $to != .. ]] \
    || { plandie "Invalid target project $to; nothing moved"; return; }
  [ "$to" != "$REPO" ] || { plandie "Plan $id is already in $to; nothing moved"; return; }
  tmain=$(host_local_main "$to") && [ -n "$tmain" ] \
    || { plandie "conveyor/host.json has no local record $to; nothing moved"; return; }
  tst=$(host_state_dir "$tmain") && [ -n "$tst" ] \
    || { plandie "Could not resolve state directory for $to; nothing moved" 1; return; }
  tplans=$tst/plans
  for path in "$PLANS" "$PLANS/index.lock" "$PLANS/spend.jsonl" "$PLANS/$id" "$PLANS/$id/lock" "$tplans" "$tplans/index.lock" "$tplans/spend.jsonl"; do
    [ ! -L "$path" ] || { plandie "Cannot move a plan through a link."; return; }
  done
  planhome && mkdir -p "$tplans" && chmod go-rwx "$tplans" || return 1
  src_real=$(p_realpath "$PLANS") && dst_real=$(p_realpath "$tplans") || return 1
  [ "$src_real" != "$dst_real" ] || { plandie "Source and target plans folders are the same; nothing moved"; return; }
  (
    if [[ $src_real < $dst_real ]]; then
      exec {PIX}>>"$PLANS/index.lock" && flock "$PIX" && exec {TIX}>>"$tplans/index.lock" && flock "$TIX" || exit 1
    else
      exec {TIX}>>"$tplans/index.lock" && flock "$TIX" && exec {PIX}>>"$PLANS/index.lock" && flock "$PIX" || exit 1
    fi
    exec {PLK}>>"$PLANS/$id/lock" && flock "$PLK" \
      && { planok "$id" || { plandie "$id is no plan of this host; nothing moved"; exit; }; } \
      && planeditfinish "$id" && planvisible "$id" planmove \
      && planat "$id" "$rev" planmovesave "$id" "$to" "$tplans"
  )
}
# Copy, verify byte-for-byte, move spend lines, atomically place, then remove source. Caller holds both index locks and source plan lock.
planmovesave() (
  local id=$1 to=$2 tplans=$3 src=$PLANS/$1 links stage='' src_spend=$PLANS/spend.jsonl
  local dst_spend=$tplans/spend.jsonl moved='' snew='' tnew='' src_n move_n keep_n
  links=$(find "$src" -type l -print -quit 2>/dev/null) || return 1
  [ -z "$links" ] || { plandie "Cannot move a plan containing a link."; return; }
  planidle "$id" || return
  if [ -e "$src/filing/journal.json" ]; then
    plandie "Plan $id has a filed issue and cannot move to another project; nothing moved"
    return
  fi
  [ ! -e "$tplans/$id" ] && [ ! -L "$tplans/$id" ] \
    || { plandie "Plan $id already exists in $to; nothing moved"; return; }
  umask 077
  trap '[ -z "${stage:-}" ] || rm -rf "$stage"; [ -z "${moved:-}" ] || rm -f "$moved"; [ -z "${snew:-}" ] || rm -f "$snew"; [ -z "${tnew:-}" ] || rm -f "$tnew"' EXIT
  stage=$(mktemp -d "$tplans/.move.XXXXXXXX") || return 1
  cp -a "$src/." "$stage/" || return 1
  cmp -s "$src/plan.json" "$stage/plan.json" \
    && jq -e --arg id "$id" '.id == $id' "$stage/plan.json" >/dev/null \
    && { [ ! -e "$src/messages.jsonl" ] || cmp -s "$src/messages.jsonl" "$stage/messages.jsonl"; } \
    && diff -qr "$src" "$stage" >/dev/null \
    || { plandie "Plan $id copy verification failed; nothing moved" 1; return; }
  planmoveshots "$stage" "$tplans/$id" \
    || { plandie "Plan $id has an invalid or missing screenshot or its paths could not be saved; nothing moved" 1; return; }
  if [ -s "$src_spend" ]; then
    moved=$(mktemp "$tplans/.spend.move.XXXXXXXX") || return 1
    jq -Rr --arg id "$id" 'select((try (fromjson | type == "object" and .plan == $id) catch false))' "$src_spend" > "$moved" || return 1
    if [ -s "$moved" ]; then
      snew=$(mktemp "$PLANS/.spend.keep.XXXXXXXX") || return 1
      tnew=$(mktemp "$tplans/.spend.new.XXXXXXXX") || return 1
      jq -Rr --arg id "$id" 'select((try (fromjson | type == "object" and .plan == $id) catch false) | not)' "$src_spend" > "$snew" || return 1
      src_n=$(jq -Rrn '[inputs] | length' "$src_spend") \
        && move_n=$(jq -Rrn '[inputs] | length' "$moved") \
        && keep_n=$(jq -Rrn '[inputs] | length' "$snew") \
        && [ "$src_n" = "$((move_n + keep_n))" ] \
        || { plandie "Plan $id spend verification failed; nothing moved" 1; return; }
      { if [ -s "$dst_spend" ]; then cat "$dst_spend" && { [ "$(tail -c 1 "$dst_spend" | wc -l)" -gt 0 ] || printf '\n'; }; fi && cat "$moved"; } > "$tnew" || return 1
    fi
  fi
  if [ -n "$tnew" ]; then
    mv -f "$tnew" "$dst_spend" || return 1
    tnew=''
  fi
  mv "$stage" "$tplans/$id" || { plandie "Plan $id spend moved to $to, but the plan folder could not be moved" 1; return; }
  stage=''
  if [ -n "$snew" ]; then
    mv -f "$snew" "$src_spend" || { plandie "Plan $id was moved to $to, but its spend lines could not be removed from source" 1; return; }
    snew=''
  fi
  rm -rf "${PLANS:?}/${id:?}" \
    || { plandie "Plan $id was copied to $to, but the source folder could not be removed" 1; return; }
  echo "conveyor: plan $id moved to $to"
)
