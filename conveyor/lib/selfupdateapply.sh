# SPDX-License-Identifier: Apache-2.0
# Detached 5-phase machine-wide self-update worker and apply/rollback/cancel commands (sourced by commands/self-update.sh
# and lazily by selfupdate_pin() in lib/selfupdate.sh). Reuses install.sh, machine.sh, pick.sh, and portable.sh.

SU_STATE=$MACH/self-update.json
SU_LOCK=$MACH/self-update.lock
SU_HIST=$MACH/self-update-history.jsonl
SU_LOG=$MACH/self-update.log
SU_CANCEL=$MACH/self-update.cancel
SU_HIST_MAX=50

_su_now_utc() {
  jq -nr 'now | floor | todate'
}

_su_running_commit() { # [--allow-fallback]
  local ms='' st='' mc='' ec='' dv='' allow_fb=0
  [ "${1:-}" != --allow-fallback ] || allow_fb=1
  if ms=$(machinestate 2>/dev/null); then
    IFS=$'\t' read -r st _ mc <<<"$ms"
    if [ "$st" = commit ] && [ -n "$mc" ]; then printf '%s\n' "$mc"; return 0; fi
    # Never fall back to a project or install commit while a live machine process runs with no commit.
    [ "$allow_fb" = 1 ] || [ "$st" != checkout ] || return 0
  fi
  if [ -n "${OWN:-}" ]; then printf '%s\n' "$OWN"; return 0; fi
  ec=$(enginecommit "$ENGINE" 2>/dev/null || :)
  [ -z "$ec" ] || { printf '%s\n' "$ec"; return 0; }
  dv=$(_su_default_ver)
  [ -z "$dv" ] || { printf '%s\n' "$dv"; return 0; }
  [[ ${RAN:-} =~ ^[0-9a-f]{40}$ ]] && printf '%s\n' "$RAN" || :
}

_su_commit_ver() { # <commit>
  local c=$1 ca='' v=''
  [[ $c =~ ^[0-9a-f]{40}$ ]] || return 0
  ca=$(_su_cache_read "$(_su_cache_path)") || ca=''
  if [ -n "$ca" ]; then
    v=$(jq -r --arg c "$c" 'select(.channel == "releases" and (.latest | type) == "object" and .latest.commit == $c) | .latest.version // empty' <<<"$ca" 2>/dev/null || :)
  fi
  [ -n "$v" ] || [ ! -d "$VERSIONS/$c" ] || v=$(_su_manifest_ver "$VERSIONS/$c")
  [ -n "$v" ] || v=${c:0:7}
  printf '%s\n' "$v"
}

_su_state_build() { # <state> <kind> <step> <from_ver> <from_commit> <target_ver> <target_commit> <auto_pin> <reason> <busy_json> <error> <started_at> <completed_at> [auto] [warnings_json]
  local now
  now=$(_su_now_utc)
  jq -cn \
    --arg st "$1" --arg k "$2" --argjson step "$3" \
    --arg fv "$4" --arg fc "$5" --arg tv "$6" --arg tc "$7" \
    --argjson ap "$8" --arg r "$9" --argjson busy "${10}" \
    --arg err "${11}" --arg sa "${12}" --arg ua "$now" --arg ca "${13}" \
    --argjson au "${14:-false}" --argjson warns "${15:-[]}" \
    '{
      state: $st,
      kind: $k,
      step: $step,
      from: {version: (if $fv != "" then $fv else null end), commit: (if $fc != "" then $fc else null end)},
      target: {version: (if $tv != "" then $tv else null end), commit: (if $tc != "" then $tc else null end)},
      autoPin: $ap,
      auto: $au,
      reason: $r,
      busyCards: $busy,
      warnings: $warns,
      error: (if $err != "" then $err else null end),
      startedAt: (if $sa != "" then $sa else $ua end),
      updatedAt: $ua,
      completedAt: (if $ca != "" then $ca else null end)
    }'
}

_su_state_write() { # <json>
  p_write_atomic "$SU_STATE" state "$1"
}

_su_history_append() { # <json>
  local line tmp=''
  mkdir -p "$MACH" || return 1
  line=$(jq -c . <<<"$1") || return 1
  tmp=$(mktemp "$SU_HIST.XXXXXX") || return 1
  if { [ -f "$SU_HIST" ] && cat "$SU_HIST"; printf '%s\n' "$line"; } | tail -n "$SU_HIST_MAX" > "$tmp" && mv -f "$tmp" "$SU_HIST"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

_su_busy_json() { # <busy string from restartbusy()>
  [ -n "$1" ] || { printf '[]\n'; return 0; }
  jq -cn --arg b "$1" '$b | split(", ") | map(select(length > 0))'
}

_su_add_warning() { # <step> <message>
  local step=$1 msg=$2 c=${SU_J_SHA:-}
  SU_J_WARNINGS=$(jq -cn --argjson w "${SU_J_WARNINGS:-[]}" --arg s "$step" --arg m "$msg" --arg c "$c" \
    '$w + [if $c != "" then {step: $s, message: $m, commit: $c} else {step: $s, message: $m} end]') || return 1
}

_su_write_phase() { # <state> <step> [busy_json] [error] [completed]
  local st=$1 step=$2 busy=${3:-[]} err=${4:-} done_at='' au=false warns=${SU_J_WARNINGS:-[]} js
  [ "${5:-}" != 1 ] || done_at=$(_su_now_utc)
  [ "${SU_J_AUTO:-0}" != 1 ] || au=true
  if [ "$au" = true ] && [ "$st" != "done" ] && [ "$warns" = '[]' ] && [ -n "${SU_J_PREV_WARNS:-}" ] && [ "$SU_J_PREV_WARNS" != '[]' ]; then
    warns=$(_su_carry_mr_warnings "$SU_J_PREV_WARNS" "$SU_J_SHA")
  fi
  js=$(_su_state_build "$st" "$SU_J_KIND" "$step" "$SU_J_FROM_VER" "$SU_J_FROM_SHA" \
    "$SU_J_VER" "$SU_J_SHA" "$SU_J_AUTOPIN" "$SU_J_REASON" "$busy" "$err" "$SU_J_STARTED" "$done_at" "$au" "$warns") || return 1
  # Record history before publishing the terminal state so readers that observe completion also see the entry.
  [ "${5:-}" != 1 ] || _su_history_append "$js" || return 1
  _su_state_write "$js" || return 1
}

# Returns unresolved machine-restart warnings from $SU_STATE (or an optional JSON array) so belt-busy polls and
# auto-update phases keep each warning's own target commit and clear it when the machine runs that commit or the
# state's target commit.
_su_carry_mr_warnings() { # [warnings_json] [target_commit]
  local src='' ms='' st='' mc='' tc='' stamp=0
  if ms=$(machinestate 2>/dev/null); then
    IFS=$'\t' read -r st _ mc <<<"$ms"
  fi
  if [ $# -ge 1 ]; then
    src=$1
    tc=${2:-}
  elif [ -f "$SU_STATE" ]; then
    src=$(jq -c '.warnings // []' "$SU_STATE" 2>/dev/null || printf '[]\n')
    tc=$(jq -r '.target.commit // ""' "$SU_STATE" 2>/dev/null || :)
    stamp=1
  else
    printf '[]\n'; return 0
  fi
  jq -cn --argjson w "$src" --arg st "$st" --arg mc "$mc" --arg tc "$tc" --argjson stamp "$stamp" '
    if $st == "commit" and $mc != "" and $tc != "" and $mc == $tc then []
    else ($w | if type == "array" then . else [] end) | map(
      select(type == "object" and .step == "machine-restart" and (.message | type) == "string")
      | (if (.commit | type) == "string" and .commit != "" then .commit else "" end) as $own
      | select((($st == "commit" and $mc != "") and (
          ($own != "" and $mc == $own) or (.message | startswith("machine process runs with no commit"))
        )) | not)
      | if $own != "" then .commit = $own
        elif $stamp == 1 and $tc != "" then .commit = $tc
        else del(.commit) end
    )
    end' 2>/dev/null || printf '[]\n'
}

# Writes idle/belt-busy to self-update.json without appending to history (busy polls must not crowd history or look
# like a failed or cancelled attempt).
_su_write_belt_busy() { # <step> <from_ver> <from_sha> <ver> <sha> <busy_json> [started_at] [warnings_json]
  local step=$1 fv=$2 fc=$3 tv=$4 tc=$5 busy=$6 sa=${7:-} warns=${8:-} now js
  now=$(_su_now_utc)
  if [ -n "$warns" ]; then
    warns=$(_su_carry_mr_warnings "$warns" "$tc")
  else
    warns=$(_su_carry_mr_warnings)
  fi
  js=$(_su_state_build idle update "$step" "$fv" "$fc" "$tv" "$tc" false belt-busy "$busy" "" "${sa:-$now}" "$now" true "$warns") || return 1
  _su_state_write "$js"
}

# Checks the current project ($MAIN) read-only for a ready released/unheld issue or queued card.
# Returns 0 when none is ready, 1 with a short reason on stdout, or 2 with an error message on stdout.
selfupdate_project_ready() {
  local c='' ceff='' issues='' tmp_iss='' tmp_pp='' ready_iss='' drc=0 relonly='' tcards='' first=''
  names >/dev/null 2>&1 || { printf 'pack could not be read\n'; return 2; }
  c=$(ctl 2>/dev/null) || { printf 'control record could not be read\n'; return 2; }
  [ -z "$(blocknow "$c")" ] || return 0
  ceff=$(pauselift "$c") || { printf 'control record could not be read\n'; return 2; }
  [ "$(state "$ceff" "$(guardread "$ceff")")" = running ] || return 0
  if ! ghwait >/dev/null 2>&1 && issues=$(openissues "$FIELDS" 2>/dev/null) && jq -e 'arrays' <<<"$issues" >/dev/null 2>&1; then
    :
  elif [ -s "$ISSUES" ]; then
    issues=$(issuesopen) || { printf 'saved open issues could not be read\n'; return 2; }
  elif [ -s "$ST/snapgh/issues" ] && jq -e 'arrays' "$ST/snapgh/issues" >/dev/null 2>&1; then
    issues=$(<"$ST/snapgh/issues")
  else
    printf 'open issues could not be read\n'
    return 2
  fi
  tmp_iss=$(mktemp) || { printf 'could not create temp file\n'; return 2; }
  tmp_pp=$(mktemp) || { rm -f "$tmp_iss"; printf 'could not create temp file\n'; return 2; }
  printf '%s\n' "$issues" > "$tmp_iss" || { rm -f "$tmp_iss" "$tmp_pp"; printf 'could not write temp file\n'; return 2; }
  ready_iss=$(drypick "$tmp_iss" "$ST" 2>/dev/null) || drc=$?
  if [ "$drc" != 0 ]; then
    rm -f "$tmp_iss" "$tmp_pp"
    if p_hasdata "$TACARDS" && ! p_read_tacards "$TACARDS" >/dev/null 2>&1; then
      printf 'could not check queued cards\n'
    else
      printf 'could not check ready issues\n'
    fi
    return 2
  fi
  if [ -n "$ready_iss" ]; then
    rm -f "$tmp_iss" "$tmp_pp"
    printf 'issue #%s is ready\n' "$ready_iss"
    return 1
  fi
  if p_hasdata "$TACARDS"; then
    relonly=$(DRYPICK=1 rellimit "$issues" 2>/dev/null) || {
      rm -f "$tmp_iss" "$tmp_pp"
      if ! p_read_tacards "$TACARDS" >/dev/null 2>&1; then
        printf 'could not check queued cards\n'
      else
        printf 'could not read release limit\n'
      fi
      return 2
    }
    tcards=$(DRYPICK=1 TCPROBE=id PICKPARENTS="$tmp_pp" RELONLY="$relonly" testpick "$issues" 2>/dev/null) || {
      rm -f "$tmp_iss" "$tmp_pp"
      printf 'could not check queued cards\n'
      return 2
    }
    if [ -n "$tcards" ]; then
      first=${tcards%%$'\n'*}
      first=${first%% *}
      rm -f "$tmp_iss" "$tmp_pp"
      printf 'queued card %s is ready\n' "${first#c:}"
      return 1
    fi
  fi
  rm -f "$tmp_iss" "$tmp_pp"
  return 0
}

# Checks every project in $HOST for running cards, release runs, waiting slots, ready released issues, or ready
# queued cards. Returns 0 when idle, 1 with ", "-joined reasons on stdout, or 2 with an error message on stdout.
_su_belt_busy() {
  local b='' recs='' hrc=0 is_remote=0 r='' m='' eng='' p='' t='' w='' ready='' rrc=0 out=''
  b=$(restartbusy) || { printf '%s\n' "${b:-could not inspect running cards}"; return 2; }
  if [ -n "$b" ]; then
    printf '%s\n' "$b"
    return 1
  fi
  recs=$(projects) || { printf 'could not read host project records\n'; return 2; }
  [ -n "$recs" ] || return 0
  declare -F host_is_remote >/dev/null || . "${BASH_SOURCE[0]%/*}/hostlocal.sh" || { printf 'could not load hostlocal.sh\n'; return 2; }
  host_is_remote "$HOST" || hrc=$?
  case $hrc in 0) is_remote=1 ;; 1) is_remote=0 ;; *) printf 'could not read host config\n'; return 2 ;; esac
  [ "$is_remote" = 0 ] || return 0
  while IFS=$'\t' read -r r m eng; do
    [ -n "$r" ] || continue
    if [ -f "$MACH/slots/$r.json" ]; then
      IFS=$'\037' read -r p t w <<<"$(jq -r '[.pid, .started, .wants] | map(if . == null then "" else tostring end) | join("\u001f")' "$MACH/slots/$r.json" 2>/dev/null)" || :
      if [ -n "$p" ] && [ "$w" = true ] && p_alive "$p" "$t"; then
        out+="${out:+, }$r (a card is waiting for a slot)"
        continue
      fi
    fi
    [ -d "$m" ] || continue
    rrc=0
    ready=$(CONVEYOR_MAIN="$m" "$BASH" "$HERE/conveyor.sh" self-update _ready 2>/dev/null) || rrc=$?
    case $rrc in
      0) ;;
      1) out+="${out:+, }$r (${ready:-a card is ready})" ;;
      *) printf '%s\n' "$r: ${ready:-could not check ready cards}"; return 2 ;;
    esac
  done <<<"$recs"
  [ -z "$out" ] || { printf '%s\n' "$out"; return 1; }
  return 0
}

# Resolves <sha|tag> to "<40-hex commit>\t<version label>". Exits 2 on invalid syntax or unknown/ambiguous short sha, 1 on failed remote tag lookup.
_su_resolve_target() { # <target>
  local raw=$1 ca='' hits=() d c h src='' m
  if [[ $raw =~ ^[0-9a-f]{40}$ ]]; then
    printf '%s\t%s\n' "$raw" "$(_su_commit_ver "$raw")"
    return 0
  fi
  if [[ $raw =~ ^[0-9a-f]{7,39}$ ]]; then
    if [ -d "$VERSIONS" ]; then
      for d in "$VERSIONS/$raw"*; do
        [ -d "$d" ] || continue
        c=${d##*/}
        [[ $c =~ ^[0-9a-f]{40}$ ]] && hits+=("$c")
      done
    fi
    ca=$(_su_cache_read "$(_su_cache_path)") || ca=''
    if [ -n "$ca" ]; then
      c=$(jq -r --arg p "$raw" 'select((.latest | type) == "object" and (.latest.commit | startswith($p))) | .latest.commit' <<<"$ca" 2>/dev/null || :)
      if [ -n "$c" ] && [[ " ${hits[*]} " != *" $c "* ]]; then hits+=("$c"); fi
    fi
    if [ ${#hits[@]} = 0 ] && [ -d "$VERSIONS/mirror.git" ]; then
      h=$(git --no-replace-objects -C "$VERSIONS/mirror.git" rev-parse --verify "${raw}^{commit}" 2>/dev/null || :)
      [[ ! $h =~ ^[0-9a-f]{40}$ ]] || hits+=("$h")
    fi
    if [ ${#hits[@]} = 1 ]; then
      printf '%s\t%s\n' "${hits[0]}" "$(_su_commit_ver "${hits[0]}")"
      return 0
    fi
    if [ ${#hits[@]} -gt 1 ]; then
      echo "conveyor: commit prefix '$raw' is ambiguous" >&2
      return 2
    fi
    echo "conveyor: commit '$raw' is not valid or not found locally" >&2
    return 2
  fi
  if [[ $raw =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    ca=$(_su_cache_read "$(_su_cache_path)") || ca=''
    if [ -n "$ca" ]; then
      h=$(jq -r --arg t "$raw" 'select(.channel == "releases" and (.latest | type) == "object" and .latest.version == $t) | .latest.commit // empty' <<<"$ca" 2>/dev/null || :)
      if [[ $h =~ ^[0-9a-f]{40}$ ]]; then
        printf '%s\t%s\n' "$h" "$raw"
        return 0
      fi
    fi
    src=$(releaserepo 2>/dev/null) || { echo "conveyor: cannot determine plugin repository URL to resolve tag $raw" >&2; return 1; }
    h=$(tagcommit "$src" "$raw" 2>/dev/null) && [[ $h =~ ^[0-9a-f]{40}$ ]] \
      || { echo "conveyor: tag $raw could not be resolved on $src" >&2; return 1; }
    printf '%s\t%s\n' "$h" "$raw"
    return 0
  fi
  echo "conveyor: invalid target '$raw' (expected a commit sha or release tag vX.Y.Z)" >&2
  return 2
}

# Lists non-pinned local project checkouts as "<repo>\t<main>" lines; sets SU_HAS_REMOTE if host is remote.
_su_target_projects() {
  local recs='' hrc=0 is_remote=0 r m eng='' pm='' pe=''
  # shellcheck disable=SC2034 # pc and pf are written by pluginpin() via printf -v
  local pc='' pf=''
  recs=$(projects) || return 2
  [ -n "$recs" ] || return 0
  declare -F host_is_remote >/dev/null || . "${BASH_SOURCE[0]%/*}/hostlocal.sh" || return 1
  host_is_remote "$HOST" || hrc=$?
  case $hrc in 0) is_remote=1 ;; 1) is_remote=0 ;; *) return 2 ;; esac
  [ "$is_remote" = 0 ] || return 0
  while IFS=$'\t' read -r r m eng; do
    [ -n "$r" ] && [ -d "$m" ] && [ "$eng" != checkout ] || continue
    if pluginpin "$m/.conveyor/project.json" pm pc pf pe; then
      [ "$pm" != commit ] || continue
    fi
    printf '%s\t%s\n' "$r" "$m"
  done <<<"$recs"
}

# Checks that a target has bin/conveyor when the user has a regular-file ~/.local/bin/conveyor.
# Symlinks (Homebrew) and absent launchers are left untouched.
_su_launcher_ok() { # <sha>
  local src_bin=$VERSIONS/$1/bin/conveyor lp=${HOME:-}/.local/bin/conveyor
  [ -f "$lp" ] && [ ! -L "$lp" ] || return 0
  [ -f "$src_bin" ] || { echo "conveyor: target $1 lacks bin/conveyor; launcher left untouched" >&2; return 1; }
}

# Atomically refreshes regular-file ~/.local/bin/conveyor when it differs from $VERSIONS/<sha>/bin/conveyor.
# Symlinks (Homebrew) and absent launchers are left untouched; callers verify _su_launcher_ok first.
_su_refresh_launcher() { # <sha>
  local src_bin=$VERSIONS/$1/bin/conveyor lp=${HOME:-}/.local/bin/conveyor tmp=''
  [ -f "$lp" ] && [ ! -L "$lp" ] || return 0
  ! cmp -s "$src_bin" "$lp" || return 0
  tmp=$(mktemp "$lp.XXXXXX") || return 1
  if cat "$src_bin" > "$tmp" && chmod 755 "$tmp" && mv -f "$tmp" "$lp"; then
    echo "conveyor: refreshed launcher $lp"
    return 0
  fi
  rm -f "$tmp"
  return 1
}

_su_close_lock() {
  [ -z "${SU_LOCK_FD:-}" ] || eval "exec ${SU_LOCK_FD}>&-"
}

_su_cancel_requested() {
  [ -e "$SU_CANCEL" ]
}

_su_phase_stage() {
  local err='' src=''
  _su_write_phase staging 1 || return 1
  src=$(releaserepo 2>/dev/null || :)
  if ! err=$(_su_close_lock; install "$SU_J_SHA" ${src:+"$src"} 2>&1); then
    _su_write_phase failed 1 '[]' "stage install failed: ${err//$'\n'/; }" 1
    return 1
  fi
  if ! installed "$SU_J_SHA" ro; then
    _su_write_phase failed 1 '[]' "staged commit $SU_J_SHA failed read-only verification" 1
    return 1
  fi
  if ! err=$(_su_close_lock; boardvenv_sync "$VERSIONS/$SU_J_SHA/.claude/scripts/requirements.txt" 2>&1); then
    _su_write_phase failed 1 '[]' "boardvenv_sync failed: ${err//$'\n'/; }" 1
    return 1
  fi
  return 0
}

_su_phase_precheck() {
  local list='' r m rel='' why='' pm='' pe=''
  # shellcheck disable=SC2034 # written by pluginpin() via printf -v
  local pc='' pf=''
  _su_write_phase precheck 2 || return 1
  list=$(_su_target_projects) || {
    _su_write_phase failed 2 '[]' "could not read host project records" 1
    return 1
  }
  [[ $SU_J_VER =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] && rel=$SU_J_VER
  while IFS=$'\t' read -r r m; do
    [ -n "$r" ] || continue
    why=''
    if ! pluginpin "$m/.conveyor/project.json" pm pc pf pe; then
      why="pack could not be read: ${pe:-invalid project.json}"
    else
      why=$(targetcheck "$SU_J_SHA" "$m" "$m/.conveyor/project.json") || :
    fi
    if [ -n "$why" ]; then
      enginerecord "$m/.git/conveyor-engine.json" "$SU_J_SHA" "$why" "$rel" || :
      _su_write_phase blocked 2 '[]' "$r: $why" 1
      return 1
    fi
  done <<<"$list"
  return 0
}

# Runs restartgo() under mlocked() so RNPROJ/RNOUT stay in one shell across restartnowput() and restartnowafter(),
# holding the machine lock and release freeze continuously through machinekick().
_su_restart_locked() { # <mine_or_empty> <go> [idle]
  local mine=$1 go=$2 idle=${3:-0} rc=0 b=''
  _su_close_lock
  if [ -z "$mine" ]; then
    # Check restartbusy() before relfreeze(): restartbusy() calls relunder(), which flocks the same release lock files.
    if [ "$idle" = 1 ]; then
      if ! b=$(restartbusy); then echo "the projects of the host file could not be read"; return 2
      elif [ -n "$b" ]; then echo "$b"; return 2; fi
    fi
    if relfreeze; then :
    elif [ $? = 1 ]; then echo "$RELBUSY (a release run is under way)"; return 2
    else echo "the projects of the host file could not be read"; return 2
    fi
  fi
  restartgo "$mine" "$go" || rc=$?
  relthaw
  return "$rc"
}

# Upgrades a waiting restart marker to go:true under $MACH/lock after re-checking busy cards, cancel, and release runs.
_su_drain_go_locked() { # <mine marker> <going marker>
  local mine=$1 go=$2 b='' rrc=0
  _su_close_lock
  ! _su_cancel_requested || return 1
  [ "$(cat "$RESTARTF" 2>/dev/null)" = "$mine" ] || return 1
  b=$(restartbusy) && [ -z "$b" ] || { echo "${b:-the projects of the host file could not be read}"; return 2; }
  if relfreeze; then
    :
  else
    rrc=$?
    [ "$rrc" = 1 ] && echo "$RELBUSY (a release run is under way)" || echo "the projects of the host file could not be read"
    return 2
  fi
  if ! { printf '%s\n' "$go" > "$RESTARTF.new" && mv -f "$RESTARTF.new" "$RESTARTF"; }; then
    relthaw
    return 3
  fi
  relthaw
  return 0
}

# Writes a going restart marker directly for --auto under $MACH/lock without ever writing a waiting drain marker.
# Returns 0 on success, 1 when busy (belt-busy), 2 when another restart stands, 3 on read/write error, 4 if cancelled.
_su_auto_go_locked() { # <going marker>
  local go=$1 b='' rrc=0
  _su_close_lock
  ! _su_cancel_requested || return 4
  if [ -s "$RESTARTF" ] && restarting >/dev/null; then
    echo "another machine restart is already waiting or going"
    return 2
  fi
  b=$(restartbusy) || { echo "the projects of the host file could not be read"; return 3; }
  [ -z "$b" ] || { echo "$b"; return 1; }
  if relfreeze; then
    :
  else
    rrc=$?
    if [ "$rrc" = 1 ]; then
      echo "$RELBUSY (a release run is under way)"
      return 1
    fi
    echo "the projects of the host file could not be read"
    return 3
  fi
  if ! { printf '%s\n' "$go" > "$RESTARTF.new" && mv -f "$RESTARTF.new" "$RESTARTF"; }; then
    relthaw
    echo "could not write restart marker"
    return 3
  fi
  relthaw
  return 0
}

# Auto-update phase 3: never enters the waiting drain loop. Re-checks every project and writes go:true directly when idle.
_su_phase_drain_auto() { # <pid> <rrc> <rrel>
  local me=$1 rrc=$2 rrel=$3 busy='' rc=0 mine='' go=''
  busy=$(_su_belt_busy) || rc=$?
  if [ "$rc" = 2 ]; then
    _su_write_phase failed 3 '[]' "${busy:-could not inspect running cards}" 1
    return 1
  fi
  if [ "$rc" = 1 ]; then
    _su_write_belt_busy 3 "$SU_J_FROM_VER" "$SU_J_FROM_SHA" "$SU_J_VER" "$SU_J_SHA" "$(_su_busy_json "$busy")" "$SU_J_STARTED" "${SU_J_PREV_WARNS:-}" || :
    return 1
  fi
  if [ "$SU_J_NOW" = 1 ]; then
    if [ "$rrc" = 0 ] && [ -n "$rrel" ]; then
      _su_write_phase blocked 3 "$(_su_busy_json "$rrel (a release run is under way)")" "release run under way in $rrel; refusing to interrupt" 1
      return 1
    fi
    if mlocked restartgoing; then
      _su_write_phase failed 3 '[]' "another restart is already going" 1
      return 1
    fi
    return 0
  fi
  mine=$(restartme "$me") || { _su_write_phase failed 3 '[]' "could not build restart marker" 1; return 1; }
  go=$(jq -c '.go = true' <<<"$mine") || { _su_write_phase failed 3 '[]' "could not build restart marker" 1; return 1; }
  busy=$(mlocked _su_auto_go_locked "$go"); rc=$?
  case $rc in
    0) SU_GO_MARKER=$go; return 0 ;;
    1) _su_write_belt_busy 3 "$SU_J_FROM_VER" "$SU_J_FROM_SHA" "$SU_J_VER" "$SU_J_SHA" "$(_su_busy_json "$busy")" "$SU_J_STARTED" "${SU_J_PREV_WARNS:-}" || :; return 1 ;;
    2) _su_write_phase blocked 3 '[]' "${busy:-another machine restart is already waiting or going}" 1; return 1 ;;
    4) rm -f "$SU_CANCEL"; _su_write_phase idle 3 '[]' "cancelled" 1; return 1 ;;
    *) _su_write_phase failed 3 '[]' "${busy:-could not mark restart as going}" 1; return 1 ;;
  esac
}

_su_phase_drain() {
  local me=$BASHPID mine='' go='' busy='' rrel='' rrc=0 rc=0 lim=${CONVEYOR_RESTART_LIMIT:-$RESTART_LIMIT} end
  [[ $lim =~ ^[1-9][0-9]*$ ]] || { _su_write_phase failed 3 '[]' "CONVEYOR_RESTART_LIMIT is \"$lim\", not a whole number of minutes" 1; return 1; }
  if _su_cancel_requested; then
    rm -f "$SU_CANCEL"
    _su_write_phase idle 3 '[]' "cancelled" 1
    return 1
  fi
  rrel=$(relanywhere 2>/dev/null) || rrc=$?
  if [ "$rrc" = 2 ]; then
    _su_write_phase blocked 3 '[]' "the records of $HOST do not read: cannot verify no release run is under way" 1
    return 1
  fi
  if [ "${SU_J_AUTO:-0}" = 1 ]; then
    _su_phase_drain_auto "$me" "$rrc" "$rrel"
    return $?
  fi
  _su_write_phase draining 3 || return 1
  if [ "$SU_J_NOW" = 1 ]; then
    if [ "$rrc" = 0 ] && [ -n "$rrel" ]; then
      _su_write_phase blocked 3 "$(_su_busy_json "$rrel (a release run is under way)")" "release run under way in $rrel; refusing to interrupt" 1
      return 1
    fi
    if mlocked restartgoing; then
      _su_write_phase failed 3 '[]' "another restart is already going" 1
      return 1
    fi
    return 0
  fi
  mine=$(restartme "$me") || { _su_write_phase failed 3 '[]' "could not build restart marker" 1; return 1; }
  go=$(jq -c '.go = true' <<<"$mine") || { _su_write_phase failed 3 '[]' "could not build restart marker" 1; return 1; }
  mlocked restartmark "$mine" || { _su_write_phase blocked 3 '[]' "another machine restart is already waiting or going" 1; return 1; }
  SU_MINE_MARKER=$mine
  end=$((SECONDS + lim * 60))
  while :; do
    if _su_cancel_requested || [ "$(cat "$RESTARTF" 2>/dev/null)" != "$mine" ]; then
      mlocked restartdrop "$mine" || :
      SU_MINE_MARKER=''
      rm -f "$SU_CANCEL"
      _su_write_phase idle 3 '[]' "cancelled" 1
      return 1
    fi
    busy=$(restartbusy) || {
      mlocked restartdrop "$mine" || :
      SU_MINE_MARKER=''
      _su_write_phase failed 3 '[]' "could not inspect running cards" 1
      return 1
    }
    if [ -z "$busy" ]; then
      busy=$(mlocked _su_drain_go_locked "$mine" "$go"); rc=$?
      if [ "$rc" = 0 ]; then
        SU_MINE_MARKER=''
        SU_GO_MARKER=$go
        return 0
      elif [ "$rc" = 1 ]; then
        mlocked restartdrop "$mine" || :
        SU_MINE_MARKER=''
        rm -f "$SU_CANCEL"
        _su_write_phase idle 3 '[]' "cancelled" 1
        return 1
      elif [ "$rc" != 2 ]; then
        mlocked restartdrop "$mine" || :
        SU_MINE_MARKER=''
        _su_write_phase failed 3 '[]' "could not mark restart as going" 1
        return 1
      fi
    fi
    if [ "$(cat "$RESTARTF" 2>/dev/null)" = "$mine" ]; then
      _su_write_phase draining 3 "$(_su_busy_json "$busy")" || :
    fi
    if [ "$SECONDS" -ge "$end" ]; then
      mlocked restartdrop "$mine" || :
      SU_MINE_MARKER=''
      _su_write_phase blocked 3 "$(_su_busy_json "$busy")" "cards or a release run still run after $lim minute$([ "$lim" = 1 ] || echo s): $busy" 1
      return 1
    fi
    sleep "$MACHINE_RESTART_POLL"
  done
}

# Captures in-flight cards in the caller's shell (not mlocked()'s subshell) before an upgrading install-service restarts.
_su_upgrade_now_begin() { # <go marker>
  local go=$1 mlk
  mkdir -p "$MACH/slots" || { _su_write_phase failed 4 '[]' "could not prepare $MACH/slots" 1; return 1; }
  exec {mlk}>>"$MACH/lock" || { _su_write_phase failed 4 '[]' "could not open $MACH/lock" 1; return 1; }
  flock -w 30 "$mlk" || { exec {mlk}>&-; _su_write_phase failed 4 '[]' "could not lock $MACH/lock before restart" 1; return 1; }
  if restartgoing; then
    exec {mlk}>&-; _su_write_phase failed 4 '[]' "another restart is already going" 1; return 1
  elif ! restartnowput; then
    exec {mlk}>&-; _su_write_phase failed 4 '[]' "could not write in-flight cards to $RESTARTNOW" 1; return 1
  elif ! { printf '%s\n' "$go" > "$RESTARTF.new" && mv -f "$RESTARTF.new" "$RESTARTF"; }; then
    exec {mlk}>&-; _su_write_phase failed 4 '[]' "could not write restart marker" 1; return 1
  fi
  SU_GO_MARKER=$go
  exec {mlk}>&-
}

_su_upgrade_now_end() { # <restarted: 0|1>
  local restarted=$1 mlk
  [ -n "${SU_GO_MARKER:-}" ] || return 0
  if exec {mlk}>>"$MACH/lock" 2>/dev/null && flock -w 30 "$mlk"; then
    [ "$restarted" != 1 ] || restartnowafter
    restartdrop "$SU_GO_MARKER" || :
    exec {mlk}>&-
  else
    [ -z "${mlk:-}" ] || exec {mlk}>&- 2>/dev/null || :
    echo "conveyor: could not lock $MACH/lock after restart to finish restart-now update" >&2
  fi
  SU_GO_MARKER=''
}

_su_apply_service() { # <svc_main> <me> [skip_msg]
  local svc_main=$1 me=$2 skip_msg=${3:-} ms_st='' mc_before='' ms_st_after='' mc_after='' err='' go='' busy='' rc=0 used_now_put=0 restarted=0 run_board=1
  go=$SU_GO_MARKER
  [ -n "$go" ] || go=$(restartme "$me" | jq -c '.go = true') || { _su_write_phase failed 4 '[]' "could not build restart marker" 1; return 1; }
  IFS=$'\t' read -r ms_st _ mc_before < <(machinestate 2>/dev/null || :)
  [ "$ms_st" = commit ] || mc_before=''
  if [ -n "$skip_msg" ]; then
    [ -z "${SU_GO_MARKER:-}" ] || { mlocked restartdrop "$SU_GO_MARKER" || :; SU_GO_MARKER=''; }
    _su_add_warning machine-restart "$skip_msg" || return 1
    _su_write_phase applying 4 || return 1
    installed "$SU_J_SHA" ro || run_board=0
  else
    if [ "$SU_J_NOW" = 1 ] && [ -n "$mc_before" ] && olderthan "$mc_before" "$SU_J_SHA"; then
      _su_upgrade_now_begin "$go" || return 1
      used_now_put=1
    fi
    if ! err=$(_su_close_lock; cd "$svc_main" && CONVEYOR_MAIN="$svc_main" "$BASH" "$VERSIONS/$SU_J_SHA/conveyor/conveyor.sh" install-service </dev/null 8>&- 2>&1); then
      mc_after=$(machinecommit 2>/dev/null || :)
      [ "$used_now_put" != 1 ] || { [ "$mc_after" = "$mc_before" ] || restarted=1; _su_upgrade_now_end "$restarted"; }
      [ -z "${SU_MINE_MARKER:-}" ] || { mlocked restartdrop "$SU_MINE_MARKER" || :; SU_MINE_MARKER=''; }
      [ -z "${SU_GO_MARKER:-}" ] || { mlocked restartdrop "$SU_GO_MARKER" || :; SU_GO_MARKER=''; }
      if [[ $err == *'a release run of '* || $err == *'cards are running '* ]]; then
        _su_add_warning machine-restart "install-service refused: ${err//$'\n'/; }" || :
        _su_write_phase blocked 4 '[]' "install-service refused: ${err//$'\n'/; }" 1
      else
        _su_add_warning machine-restart "install-service failed: ${err//$'\n'/; }" || :
        _su_write_phase failed 4 '[]' "install-service failed: ${err//$'\n'/; }" 1
      fi
      return 1
    fi
    IFS=$'\t' read -r ms_st_after _ mc_after < <(machinestate 2>/dev/null || :)
    [ "$ms_st_after" = commit ] || mc_after=''
    if [ "$used_now_put" = 1 ]; then
      [ "$mc_after" = "$mc_before" ] || restarted=1
      _su_upgrade_now_end "$restarted"
    fi
    if [ "$ms_st_after" = checkout ] || { [ -n "$mc_after" ] && [ "$mc_after" != "$SU_J_SHA" ]; }; then
      busy=$(mlocked _su_restart_locked "$SU_GO_MARKER" "$go" "$([ "$ms_st_after" = checkout ] && echo 1 || echo 0)" 2>&1); rc=$?
      if [ "$rc" != 0 ]; then
        [ -z "${SU_GO_MARKER:-}" ] || { mlocked restartdrop "$SU_GO_MARKER" || :; SU_GO_MARKER=''; }
        if [ "$rc" = 2 ]; then
          _su_add_warning machine-restart "restart refused: ${busy//$'\n'/; }" || :
          _su_write_phase blocked 4 "$(_su_busy_json "$busy")" "restart refused: ${busy//$'\n'/; }" 1
        else
          _su_add_warning machine-restart "restart failed: ${busy//$'\n'/; }" || :
          _su_write_phase failed 4 '[]' "restart failed: ${busy//$'\n'/; }" 1
        fi
        return 1
      fi
      SU_GO_MARKER=''
    else
      [ -z "${SU_GO_MARKER:-}" ] || { mlocked restartdrop "$SU_GO_MARKER" || :; SU_GO_MARKER=''; }
    fi
    if ! err=$(_su_close_lock; servicecheck "$SU_J_SHA" 2>&1); then
      _su_add_warning machine-restart "servicecheck failed: ${err//$'\n'/; }" || :
      _su_write_phase failed 4 '[]' "servicecheck failed: ${err//$'\n'/; }" 1
      return 1
    fi
    SU_SVC_MAIN=$svc_main
  fi
  if [ "$run_board" = 1 ]; then
    if ! err=$(_su_close_lock; cd "$svc_main" && CONVEYOR_MAIN="$svc_main" "$BASH" "$VERSIONS/$SU_J_SHA/conveyor/conveyor.sh" board </dev/null 8>&- 2>&1); then
      _su_write_phase failed 4 '[]' "board restart failed: ${err//$'\n'/; }" 1
      return 1
    fi
  fi
}

_su_phase_apply() {
  local me=$BASHPID list='' r m rel='' svc_main='' err='' ms_st='' pol='' skip_msg='' skip_install=0
  SU_SVC_MAIN=''
  [ -n "${SU_J_WARNINGS:-}" ] || SU_J_WARNINGS='[]'
  _su_write_phase applying 4 || return 1
  list=$(_su_target_projects) || { _su_write_phase failed 4 '[]' "could not read host project records" 1; return 1; }
  IFS=$'\t' read -r ms_st _ < <(machinestate 2>/dev/null || :)
  if [ "$ms_st" = checkout ]; then
    if ! pol=$(selfupdate_policy 2>&1); then
      _su_write_phase failed 4 '[]' "could not read updates policy: ${pol//$'\n'/; }" 1
      return 1
    fi
    if [ "$(jq -r '.mode' <<<"$pol")" = off ]; then
      skip_msg="machine process runs with no commit and updates.mode is off; left running (run conveyor.sh install-service to restart it)"
    elif ! installed "$SU_J_SHA" ro; then
      skip_msg="machine process runs with no commit and no installed version exists for ${SU_J_SHA:0:7}; left running (run conveyor.sh install-service to restart it)"
      skip_install=1
    fi
  fi
  if [ "$skip_install" = 0 ]; then
    if ! err=$(_su_launcher_ok "$SU_J_SHA" 2>&1); then
      _su_write_phase failed 4 '[]' "launcher refresh failed: ${err//$'\n'/; }" 1
      return 1
    fi
    [[ $SU_J_VER =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] && rel=$SU_J_VER
    while IFS=$'\t' read -r r m; do
      [ -n "$r" ] || continue
      enginerecord "$m/.git/conveyor-engine.json" "$SU_J_SHA" "" "$rel" || { _su_write_phase failed 4 '[]' "could not update $m/.git/conveyor-engine.json" 1; return 1; }
      if [ -z "$svc_main" ] || [ "$m" -ef "$MAIN" ]; then svc_main=$m; fi
    done <<<"$list"
    if ! err=$(default_version_set "$SU_J_SHA" 2>&1); then
      _su_write_phase failed 4 '[]' "default_version_set failed: ${err//$'\n'/; }" 1
      return 1
    fi
    if ! err=$(_su_refresh_launcher "$SU_J_SHA" 2>&1); then
      _su_write_phase failed 4 '[]' "launcher refresh failed: ${err//$'\n'/; }" 1
      return 1
    fi
    if [ "$SU_J_AUTOPIN" = true ]; then
      if ! err=$(_su_write_pin "$SU_J_SHA" "$SU_J_VER" "$SU_J_BY" "$SU_J_REASON" 2>&1); then
        _su_write_phase failed 4 '[]' "could not write updates.pin: ${err//$'\n'/; }" 1
        return 1
      fi
    fi
  fi
  if [ -n "$svc_main" ]; then
    _su_apply_service "$svc_main" "$me" "$skip_msg" || return 1
  elif [ -n "$skip_msg" ]; then
    [ -z "${SU_GO_MARKER:-}" ] || { mlocked restartdrop "$SU_GO_MARKER" || :; SU_GO_MARKER=''; }
    _su_add_warning machine-restart "$skip_msg" || return 1
    _su_write_phase applying 4 || return 1
  elif [ "$ms_st" = checkout ]; then
    [ -z "${SU_GO_MARKER:-}" ] || { mlocked restartdrop "$SU_GO_MARKER" || :; SU_GO_MARKER=''; }
    skip_msg="machine process runs with no commit and no unpinned, non-checkout project exists to restart it from; left running (run conveyor.sh install-service in a project checkout that pins or follows a commit to restart it)"
    _su_add_warning machine-restart "$skip_msg" || return 1
    _su_write_phase failed 4 '[]' "$skip_msg" 1
    return 1
  fi
  if ! err=$(_su_close_lock; prune 2>&1); then
    echo "conveyor: self-update prune warning: ${err//$'\n'/; }" >&2
  fi
  return 0
}

_su_phase_verify() {
  local dv='' pol='' pin_c='' list='' r m ec='' mc=''
  _su_write_phase verifying 5 || return 1
  dv=$(_su_default_ver)
  if [ "$dv" != "$SU_J_SHA" ]; then
    _su_write_phase failed 5 '[]' "default-version is ${dv:-none}, expected $SU_J_SHA" 1
    return 1
  fi
  if [ "$SU_J_AUTOPIN" = true ]; then
    pol=$(selfupdate_policy) || { _su_write_phase failed 5 '[]' "could not re-read updates policy after switch" 1; return 1; }
    pin_c=$(jq -r '.pin.commit // ""' <<<"$pol")
    if [ "$pin_c" != "$SU_J_SHA" ]; then
      _su_write_phase failed 5 '[]' "updates.pin.commit is ${pin_c:-none}, expected $SU_J_SHA" 1
      return 1
    fi
  fi
  list=$(_su_target_projects) || { _su_write_phase failed 5 '[]' "could not read host project records" 1; return 1; }
  while IFS=$'\t' read -r r m; do
    [ -n "$r" ] || continue
    ec=$(enginecommit "$m/.git/conveyor-engine.json" 2>/dev/null || :)
    if [ "$ec" != "$SU_J_SHA" ]; then
      _su_write_phase failed 5 '[]' "project $r engine commit is ${ec:-none}, expected $SU_J_SHA" 1
      return 1
    fi
  done <<<"$list"
  if [ -n "${SU_SVC_MAIN:-}" ]; then
    mc=$(machinecommit 2>/dev/null || :)
    if [ "$mc" != "$SU_J_SHA" ]; then
      _su_write_phase failed 5 '[]' "running machine commit is ${mc:-none}, expected $SU_J_SHA" 1
      return 1
    fi
  fi
  _su_write_phase "done" 5 '[]' '' 1
  return 0
}

_su_worker_cleanup() {
  [ -z "${SU_MINE_MARKER:-}" ] || mlocked restartdrop "$SU_MINE_MARKER" >/dev/null 2>&1 || :
  [ -z "${SU_GO_MARKER:-}" ] || mlocked restartdrop "$SU_GO_MARKER" >/dev/null 2>&1 || :
  rm -f "$SU_CANCEL"
}

selfupdate_worker() { # <job_file>
  local job=${1:-} fd
  [ -n "$job" ] && [ -f "$job" ] || { echo "conveyor: self-update worker requires a job file" >&2; return 2; }
  mkdir -p "$MACH" || return 1
  exec {fd}>>"$SU_LOCK" || return 1
  flock -n "$fd" || { echo "conveyor: another self-update worker holds $SU_LOCK" >&2; exec {fd}>&-; return 1; }
  SU_LOCK_FD=$fd SU_MINE_MARKER='' SU_GO_MARKER='' SU_SVC_MAIN='' SU_J_AUTO=0 SU_J_WARNINGS='[]' SU_J_PREV_WARNS=''
  IFS=$'\037' read -r SU_J_KIND SU_J_SHA SU_J_VER SU_J_NOW SU_J_AUTOPIN SU_J_BY SU_J_FROM_SHA SU_J_FROM_VER SU_J_STARTED < <(
    jq -r '[.kind, .sha, .ver, (.now | tostring), (.autoPin | tostring), .by, (.fromSha // ""), (.fromVer // ""), .startedAt] | join("\u001f")' "$job"
  ) || { rm -f "$job"; exec {fd}>&-; return 1; }
  SU_J_AUTO=$(jq -r 'if .auto == true then "1" else "0" end' "$job") || { rm -f "$job"; exec {fd}>&-; return 1; }
  SU_J_REASON=$(jq -r '.reason // ""' "$job") || { rm -f "$job"; exec {fd}>&-; return 1; }
  SU_J_PREV_WARNS=$(jq -c '.prevMrWarnings // []' "$job") || { rm -f "$job"; exec {fd}>&-; return 1; }
  rm -f "$job"
  trap _su_worker_cleanup EXIT
  _su_phase_stage && _su_phase_precheck && _su_phase_drain && _su_phase_apply && _su_phase_verify
  local rc=$?
  _su_worker_cleanup
  trap - EXIT
  exec {fd}>&-
  unset SU_LOCK_FD
  return "$rc"
}

_su_start_switch() { # <kind> <sha> <ver> <now:0|1> <autoPin:0|1> <by> <reason> [auto:0|1]
  local kind=$1 sha=$2 ver=$3 now=$4 ap_n=$5 by=$6 reason=$7 auto_n=${8:-0} ap=false is_auto=false from_sha='' from_ver='' started='' init='' job='' prev_warns='[]'
  [ "$ap_n" != 1 ] || ap=true
  [ "$auto_n" != 1 ] || is_auto=true
  if [ "$ap" = true ]; then
    local perr=''
    perr=$(jq -ne --arg v "$ver" --arg c "$sha" --arg b "$by" --arg r "$reason" \
      "${SELFUPDATE_VALIDATE_JQ} {version: \$v, commit: \$c, at: (now | todate), by: \$b, reason: \$r} | valid_pin" 2>&1 >/dev/null) \
      || { echo "conveyor: ${perr#jq: error (at *:): }" >&2; return 2; }
  fi
  mkdir -p "$MACH" || return 1
  if ! ( flock -n 9 ) 9>>"$SU_LOCK"; then
    echo "conveyor: a self-update is already running ($SU_LOCK)" >&2
    return 1
  fi
  rm -f "$SU_CANCEL"
  from_sha=$(_su_running_commit)
  [ -z "$from_sha" ] || from_ver=$(_su_commit_ver "$from_sha")
  [ "$is_auto" != true ] || prev_warns=$(_su_carry_mr_warnings)
  started=$(_su_now_utc)
  init=$(_su_state_build staging "$kind" 1 "$from_ver" "$from_sha" "$ver" "$sha" "$ap" "$reason" '[]' '' "$started" '' "$is_auto" "$prev_warns") || return 1
  _su_state_write "$init" || return 1
  job=$(mktemp "$MACH/self-update.job.XXXXXX") || return 1
  chmod 600 "$job" || { rm -f "$job"; return 1; }
  jq -cn --arg k "$kind" --arg s "$sha" --arg v "$ver" --argjson n "$now" --argjson ap "$ap" --argjson au "$is_auto" \
    --arg b "$by" --arg r "$reason" --arg fs "$from_sha" --arg fv "$from_ver" --arg sa "$started" --argjson pw "$prev_warns" \
    '{kind: $k, sha: $s, ver: $v, now: $n, autoPin: $ap, auto: $au, by: $b, reason: $r, fromSha: $fs, fromVer: $fv, startedAt: $sa, prevMrWarnings: $pw}' > "$job" \
    || { rm -f "$job"; return 1; }
  (
    exec </dev/null >>"$SU_LOG" 2>&1 8>&-
    [ -z "${LOGFD:-}" ] || eval "exec ${LOGFD}>&-"
    CONVEYOR_MAIN=$MAIN p_execsid "$BASH" "$HERE/conveyor.sh" self-update _worker "$job"
  ) &
  disown $! 2>/dev/null || :
  echo "conveyor: self-update $kind started for $ver (${sha:0:7}); progress in $SU_STATE"
}

# `conveyor.sh self-update apply [--target <sha|tag>] [--now] [--auto]`
selfupdate_apply() {
  local target='' now=0 auto=0 pol chan='' ca='' ferr='' sha='' ver='' dv='' run='' resolved='' order='' hskip='' src='' busy='' brc=0 from_ver=''
  while [ $# -gt 0 ]; do
    case $1 in
      --target) [ $# -ge 2 ] || { echo "conveyor: --target requires a value" >&2; return 2; }; target=$2; shift 2 ;;
      --now) now=1; shift ;;
      --auto) auto=1; shift ;;
      *) echo "conveyor: unknown self-update apply option: $1" >&2; return 2 ;;
    esac
  done
  pol=$(selfupdate_policy) || return $?
  if [ "$auto" = 1 ] && selfupdate_held "$pol"; then
    echo "conveyor: auto-update held by updates policy or pin"
    return 0
  fi
  if [ -n "$target" ]; then
    resolved=$(_su_resolve_target "$target") || return $?
    IFS=$'\t' read -r sha ver <<<"$resolved"
  else
    chan=$(jq -r '.channel' <<<"$pol") || return 1
    ca=$(_su_cache_read "$(_su_cache_path)") || ca=''
    ca=$(_su_fetch_latest "$chan" "$ca") || return 1
    ferr=$(jq -r '.error // ""' <<<"$ca") || return 1
    [ -z "$ferr" ] || { echo "conveyor: update check ($chan) failed: $ferr" >&2; return 1; }
    _su_cache_write "$(_su_cache_path)" "$ca" || { echo "conveyor: could not write update check cache" >&2; return 1; }
    sha=$(jq -r '.latest.commit // empty' <<<"$ca")
    ver=$(jq -r '.latest.version // empty' <<<"$ca")
    [[ $sha =~ ^[0-9a-f]{40}$ ]] || { echo "conveyor: no target commit available on channel $chan" >&2; return 1; }
    [ -n "$ver" ] || ver=${sha:0:7}
    if [ "$chan" = main ]; then
      dv=$(_su_default_ver)
      if [ -n "$dv" ]; then
        if [ "$sha" = "$dv" ]; then
          echo "conveyor: engine is up to date (${sha:0:7})"
          return 0
        fi
        src=$(releaserepo 2>/dev/null || :)
        order=$(p_commit_order "$sha" "$dv" "${VERSIONS:-}" "${HERE:+${HERE%/*}}" "$src")
        if [ "$order" = older ]; then
          echo "conveyor: engine is up to date (${sha:0:7} is older than default ${dv:0:7})"
          return 0
        fi
      fi
    fi
  fi
  if [ "$auto" = 1 ]; then
    run=$(_su_running_commit)
    if [ "$sha" = "$run" ]; then
      echo "conveyor: already on $ver (${sha:0:7})"
      return 0
    fi
    if [ -n "$run" ]; then
      src=$(releaserepo 2>/dev/null || :)
      order=$(p_commit_order "$sha" "$run" "${VERSIONS:-}" "${HERE:+${HERE%/*}}" "$src")
      if [ -n "$order" ]; then
        echo "conveyor: auto-update skipped ($order) for $ver (${sha:0:7})"
        return 0
      fi
    elif [ "$(machinestate 2>/dev/null | cut -f1)" != checkout ]; then
      echo "conveyor: auto-update skipped (unknown-order) for $ver (${sha:0:7})"
      return 0
    fi
    hskip=$(p_auto_hist_skip "$SU_HIST" "$sha" 2>&1) || {
      echo "conveyor: auto-update could not read $SU_HIST: ${hskip:-invalid history}" >&2
      return 1
    }
    if [ -n "$hskip" ]; then
      echo "conveyor: auto-update skipped ($hskip) for $ver (${sha:0:7})"
      return 0
    fi
    busy=$(_su_belt_busy) || brc=$?
    if [ "$brc" = 2 ]; then
      echo "conveyor: auto-update could not verify idle belt: ${busy:-unknown error}" >&2
      return 1
    fi
    if [ "$brc" = 1 ]; then
      mkdir -p "$MACH" || return 1
      if ! ( flock -n 9 ) 9>>"$SU_LOCK"; then
        echo "conveyor: a self-update is already running ($SU_LOCK)" >&2
        return 1
      fi
      [ -z "$run" ] || from_ver=$(_su_commit_ver "$run")
      _su_write_belt_busy 0 "$from_ver" "$run" "$ver" "$sha" "$(_su_busy_json "$busy")" || return 1
      echo "conveyor: auto-update deferred (belt-busy) for $ver (${sha:0:7}): $busy"
      return 0
    fi
  fi
  _su_start_switch update "$sha" "$ver" "$now" 0 "${USER:-cli}" "" "$auto"
}

# `conveyor.sh self-update rollback [<tag|sha>] [--now] [--reason <text>]`
selfupdate_rollback() {
  local target='' now=0 reason='' sha='' ver='' run='' installs='' resolved=''
  while [ $# -gt 0 ]; do
    case $1 in
      --now) now=1; shift ;;
      --reason) [ $# -ge 2 ] || { echo "conveyor: --reason requires a value" >&2; return 2; }; reason=$2; shift 2 ;;
      --*) echo "conveyor: unknown self-update rollback option: $1" >&2; return 2 ;;
      *)
        [ -z "$target" ] || { echo "conveyor: self-update rollback accepts at most one target" >&2; return 2; }
        target=$1; shift ;;
    esac
  done
  selfupdate_policy >/dev/null || return $?
  if [ -n "$target" ]; then
    resolved=$(_su_resolve_target "$target") || return $?
    IFS=$'\t' read -r sha ver <<<"$resolved"
  else
    run=$(_su_running_commit --allow-fallback)
    installs=$(_su_local_installs)
    sha=$(_su_prev_commit "$run" "$installs")
    [ -n "$sha" ] || { echo "conveyor: no previous local version found to roll back to" >&2; return 1; }
    ver=$(_su_commit_ver "$sha")
  fi
  _su_start_switch rollback "$sha" "$ver" "$now" 1 "${USER:-cli}" "$reason"
}

. "${BASH_SOURCE[0]%/*}/selfupdatecancel.sh" || return 1
