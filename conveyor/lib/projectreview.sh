# SPDX-License-Identifier: Apache-2.0
# Command-review approval and commit/pack verification helpers for `conveyor.sh project add|create`
# (split from lib/projectadd.sh and sourced by it).

PA_CHANGED_MSG="The project changed after you read it: inspect it again"

_pa_check_branch() {
  local pack=$1/.conveyor/project.json branch
  if [ -e "$pack" ]; then
    branch=$("$HERE/lib/pack.sh" get defaultBranch "$pack") || return 1
  else
    branch=$(_origin_default_branch "$1") || return 1
  fi
  _check_default_branch "$1" "$branch"
}

_pa_is_builtin_starter() { # <spec_json>
  jq -e '.kind == "create" and .starterKind == "builtin"' <<<"$1" >/dev/null 2>&1
}

_pa_no_tests() { # <spec_json>
  jq -e 'any(.setupArgs[]?; . == "--no-tests")' <<<"$1" >/dev/null
}

_pa_skip_pack_state() { # <spec_json>
  # Even a trusted starter needs proof that --no-tests wrote the pack it resumes.
  _pa_is_builtin_starter "$1" && ! _pa_no_tests "$1"
}

_pa_explicitly_approved() { # <spec_json>
  jq -e '(.kind == "create" and .starterKind == "builtin") or (.reviewed.commands == true)' <<<"$1" >/dev/null 2>&1
}

_pa_has_pack_commands() { # <dir> -> 0 if pack has runnable commands (or unreadable), 1 if none
  local dir=$1 rc=0
  [ -n "$dir" ] || return 0
  declare -F pymod_run >/dev/null || . "${BASH_SOURCE[0]%/*}/pymod.sh" || return 0
  (unset CONVEYOR_MAIN && pymod_run project pylib.project _has-pack-commands "$dir") >/dev/null 2>&1 || rc=$?
  [ "$rc" != 1 ]
}

_pa_commands_approved() { # <spec_json> [dir]
  local spec=$1 dir=${2:-}
  _pa_explicitly_approved "$spec" && return 0
  # Setup writes the user's commands into the pack, so use the decision from before setup.
  ! _pa_had_pre_setup_commands "$dir"
}

_pa_reviewed_state_path() { printf '%s/%s.reviewed-state.json\n' "$PA_DIR" "$1"; }
_pa_pre_setup_commands_path() { printf '%s/%s.pre-setup-commands\n' "$PA_DIR" "$1"; }

_pa_record_pre_setup_commands() { # <dir> <spec_json>
  local dir=$1 spec=$2 pfile='' val=0
  [ -n "${PA_W_ID:-}" ] || return 0
  _pa_skip_pack_state "$spec" && return 0
  pfile=$(_pa_pre_setup_commands_path "$PA_W_ID")
  [ ! -e "$pfile" ] || return 0
  if _pa_has_pack_commands "$dir"; then val=1; fi
  _pa_write_private "$pfile" "$val"
}

_pa_had_pre_setup_commands() { # <dir>
  local dir=$1 pfile='' val=''
  if [ -n "${PA_W_ID:-}" ]; then
    pfile=$(_pa_pre_setup_commands_path "$PA_W_ID")
    if [ -r "$pfile" ]; then
      IFS= read -r val < "$pfile" || val=''
      case $val in
        1) return 0 ;;
        0) return 1 ;;
      esac
    fi
  fi
  _pa_has_pack_commands "$dir"
}

_pa_verify_reviewed() { # <dir> <spec_json> [head-pack-only|head-pack-ignore-tracker]
  local dir=$1 spec=$2 mode=${3:-} commit='' out='' rc=0
  _pa_is_builtin_starter "$spec" && return 0
  commit=$(jq -r '.reviewed.commit // ""' <<<"$spec") || return 1
  [ -n "$commit" ] || return 0
  declare -F pymod_run >/dev/null || . "${BASH_SOURCE[0]%/*}/pymod.sh" || return 1
  if [ "$mode" = head-pack-only ]; then
    out=$( (unset CONVEYOR_MAIN && pymod_run project pylib.project _verify-reviewed "$dir" --head-pack-only) 2>&1 ) || rc=$?
  elif [ "$mode" = head-pack-ignore-tracker ]; then
    out=$( (unset CONVEYOR_MAIN && pymod_run project pylib.project _verify-reviewed "$dir" --head-pack-ignore-tracker) 2>&1 ) || rc=$?
  else
    out=$( (unset CONVEYOR_MAIN && pymod_run project pylib.project _verify-reviewed "$dir" --commit "$commit") 2>&1 ) || rc=$?
  fi
  if [ "$rc" != 0 ]; then
    printf '%s\n' "${out:-$PA_CHANGED_MSG}"
    return 1
  fi
}

_pa_verify_step_state() { # <dir> <spec_json> [head-pack-ignore-tracker]
  local dir=$1 spec=$2 fallback_mode=${3:-} sfile='' out='' rc=0
  _pa_skip_pack_state "$spec" && return 0
  if [ -n "${PA_W_ID:-}" ]; then
    sfile=$(_pa_reviewed_state_path "$PA_W_ID")
    if [ -e "$sfile" ]; then
      declare -F pymod_run >/dev/null || . "${BASH_SOURCE[0]%/*}/pymod.sh" || return 1
      out=$( (unset CONVEYOR_MAIN && pymod_run project pylib.project _verify-reviewed "$dir" --saved "$sfile") 2>&1 ) || rc=$?
      if [ "$rc" != 0 ]; then
        printf '%s\n' "${out:-$PA_CHANGED_MSG}"
        return 1
      fi
      return 0
    fi
    # An interrupted setup may have left a decision without a saved pack to verify.
    if [ -e "$(_pa_pre_setup_commands_path "$PA_W_ID")" ] && ! _pa_had_pre_setup_commands "$dir" && _pa_has_pack_commands "$dir"; then
      printf 'Setup stopped before saving the pack state. Inspect %s/.conveyor/project.json, move the generated pack aside and run project retry %s.\n' "$dir" "$PA_W_ID"
      return 1
    fi
  fi
  _pa_verify_reviewed "$dir" "$spec" "$fallback_mode"
}

_pa_save_reviewed_state() { # <dir> <spec_json> [allow-head-move]
  local dir=$1 spec=$2 mode=${3:-} commit='' kind='' sfile='' exp_commit='' state='' new_commit='' rc=0
  [ -n "${PA_W_ID:-}" ] || return 0
  _pa_skip_pack_state "$spec" && return 0
  IFS=$'\037' read -r commit kind < <(jq -r '[.reviewed.commit // "", .kind // ""] | join("\u001f")' <<<"$spec") || return 1
  # A job without reviewed also needs to recognize the pack it wrote on retry and in doctor.
  if [ -z "$commit" ] && _pa_had_pre_setup_commands "$dir"; then return 0; fi
  declare -F pymod_run >/dev/null || . "${BASH_SOURCE[0]%/*}/pymod.sh" || return 1
  sfile=$(_pa_reviewed_state_path "$PA_W_ID")
  if [ "$mode" != allow-head-move ]; then
    if [ -r "$sfile" ]; then
      exp_commit=$(jq -r '.commit // ""' "$sfile" 2>/dev/null) || exp_commit=''
    elif [ "$kind" != create ]; then
      exp_commit=$commit
    fi
  fi
  state=$( (unset CONVEYOR_MAIN && pymod_run project pylib.project _reviewed-state "$dir") 2>&1 ) || rc=$?
  if [ "$rc" != 0 ]; then
    printf '%s\n' "${state:-$PA_CHANGED_MSG}"
    return 1
  fi
  if [ -n "$exp_commit" ]; then
    new_commit=$(jq -r '.commit // ""' <<<"$state" 2>/dev/null) || new_commit=''
    if [ "$new_commit" != "$exp_commit" ]; then
      printf '%s\n' "$PA_CHANGED_MSG"
      return 1
    fi
  fi
  _pa_write_private "$sfile" "$state"
}

_pa_resolve_follow_commit() { # <follow> <engine_json>
  local f=$1 eng=$2 cur='' mode='' pin_c='' hf='' hf_out=''
  cur=$(enginecommit "$eng" 2>/dev/null || :)
  followpolicy "$f" mode pin_c f || return $?
  if [ -n "$pin_c" ]; then
    if [ -z "$cur" ]; then printf '%s\n' "$pin_c"; else printf '%s\n' "$cur"; fi
    return 0
  fi
  if [ "$mode" != auto ] && [ -n "$cur" ]; then
    printf '%s\n' "$cur"
    return 0
  fi
  if hf_out=$(headof "$f" 2>&1); then
    IFS=$'\t' read -r _ hf _ <<<"$hf_out"
  else
    hf=''
  fi
  if [ -n "$hf" ]; then
    printf '%s\n' "$hf"
    return 0
  fi
  if [ -n "$cur" ]; then
    printf '%s\n' "$cur"
    return 0
  fi
  echo "conveyor: could not resolve the latest commit for plugin.follow '$f'${hf_out:+: ${hf_out//$'\n'/; }}"
  return 1
}

_pa_target_commit() { # <target_dir> <spec_json>
  local dir=$1 spec=$2 pm='' pc='' pf='' perr=''
  if [ -f "$dir/.conveyor/project.json" ]; then
    if ! pluginpin "$dir/.conveyor/project.json" pm pc pf perr; then
      echo "$perr"
      return 1
    fi
    case $pm in
      commit) printf '%s\n' "$pc"; return 0 ;;
      follow) _pa_resolve_follow_commit "$pf" "$dir/.git/conveyor-engine.json"; return $? ;;
    esac
  fi
  if jq -e 'any(.setupArgs[]?; . == "--pin")' <<<"$spec" >/dev/null 2>&1 || _pa_auto_pin_local "$spec"; then
    if [ -n "${OWN:-}" ]; then printf '%s\n' "$OWN"; return 0; fi
    [ -z "${RAN:-}" ] || printf '%s\n' "$RAN"
    return 0
  fi
  _pa_resolve_follow_commit releases "$dir/.git/conveyor-engine.json"
}

# True when the installed parent service commit can launch a project loop on another commit via serve/turnrestart.
_pa_machine_can_launch() { # <commit>
  local m=$VERSIONS/$1/conveyor/lib/machine.sh r=$VERSIONS/$1/conveyor/lib/run.sh
  [ -f "$m" ] && [ -f "$r" ] || return 1
  grep -qE '^projects\(\)' "$m" 2>/dev/null \
    && grep -qE 'exec "\$BASH" "\$e" serve([[:space:]]|$)' "$m" 2>/dev/null \
    && grep -qE 'installed "\$p" ro && machined "\$VERSIONS/\$p/conveyor/conveyor\.sh"' "$r" 2>/dev/null \
    && grep -qE 'exec "\$BASH" "\$new" serve([[:space:]]|$)' "$r" 2>/dev/null
}

# The checkout that the machine's Conveyor <pid> runs from, as its command line has it. Fails for a relative path: the
# process has since moved to its main checkout, which can be another one.
_pa_parent_checkout() { # <pid>
  local a
  a=$(p_procs | awk -v p="$1" '$1 == p { sub(/^ *[0-9]+ +[0-9]+ +/, ""); print }')
  [[ $a =~ ^[^\ ]*bash\ (/.*)/conveyor/conveyor\.sh\ machine$ ]] && printf '%s\n' "${BASH_REMATCH[1]}"
}

# Writes the pack that the new project will have to <folder>/.conveyor/project.json: its own pack, or the one that setup
# starts from (PACK0), with the tracker that setup adds. The stand-in owner, paths and test only fill required fields.
_pa_pack_to_be() { # <target_dir> <spec_json> <folder>
  local dir=$1 spec=$2 base='' pack0='' localrepo=false
  if jq -e '.kind == "create" and .home == "local"' <<<"$spec" >/dev/null \
    || { [ -d "$dir" ] && _origin_is_local_dir "$dir"; }; then localrepo=true; fi
  if [ -f "$dir/.conveyor/project.json" ]; then
    base=$(<"$dir/.conveyor/project.json")
  else
    # shellcheck source=setup.sh
    pack0=$(. "$HERE/lib/setup.sh" && printf '%s' "$PACK0") \
      && base=$(jq -n --argjson research '{"model":"default","effort":"default"}' "$pack0"' + {owner: {name: "owner"},
        productPaths: ["src/"], test: {command: "true"}, defaultBranch: "main"}') || return 1
  fi
  mkdir -p "$3/.conveyor" && jq --argjson s "$spec" --argjson l "$localrepo" '
    ($s.tracker // (if $l then {type: "local", storage: "state"} else null end)) as $t
    | if has("tracker") or $t == null then . else .tracker = $t + (if $l then {forge: "none"} else {} end) end' \
    <<<"$base" > "$3/.conveyor/project.json"
}

# True when Conveyor commit <commit> can read the pack in <folder>, as its own loop reads it. A pack that this commit
# refuses too is not the older one's fault: setup reports it.
_pa_reads_pack() { # <commit> <folder>
  local own=${HERE%/*}
  bash "$HERE/lib/servicepack.sh" "$VERSIONS" "$1" "$2" >/dev/null 2>&1 \
    || ! bash "$HERE/lib/servicepack.sh" "${own%/*}" "${own##*/}" "$2" >/dev/null 2>&1
}

# True when a Board on <commit> can read this project's records. It reads the host file itself. Its snapshot command
# hands the project over to the project's own newer commit, whose reader then reads the pack. Only a Board from before
# that hand-over, or one on an unrelated commit, reads the pack itself.
_pa_board_can_read() { # <commit> <target commit> <target_dir> <pack folder>
  local c=$1 tc=$2 base=$VERSIONS/$1 hf=$VERSIONS/$1/.claude/scripts/hostfile.sh d rc=0
  [ -f "$hf" ] && [ -f "$base/conveyor/conveyor.sh" ] || return 1
  # An empty record list is a machine with no project yet, which hostfile.sh refuses at every commit.
  if [ -e "$PA_HOST" ] && ! jq -e 'type == "object" and .records == []' "$PA_HOST" >/dev/null 2>&1; then
    XDG_CONFIG_HOME=${PA_HOST%/conveyor/host.json} bash "$hf" "$3" >/dev/null 2>&1 || return 1
  fi
  if grep -qF "CONVEYOR_RERAN=1 exec bash \"\$ol_e\" \"\$@\"" "$base/conveyor/conveyor.sh"; then
    # As conveyor.sh takes it: a commit that neither history knows counts as older.
    for d in "$base" "$VERSIONS/$tc"; do
      rc=0
      git -C "$d" merge-base --is-ancestor "$c" "$tc" 2>/dev/null || rc=$?
      [ "$rc" -gt 1 ] || break
    done
    [ "$rc" = 1 ] || return 0
  fi
  _pa_reads_pack "$c" "$4"
}

_pa_check_machine() { # <target_dir> <spec_json>
  local dir=$1 spec=$2 tc='' mc='' bc='' st='' pid='' co='' head='' probe='' boards='' err=''
  # A project that this machine already serves: the new one has no pack yet, which install-service and board need.
  local served="in the checkout of a project this machine already serves"
  local how="$served, or use Update Conveyor on the Board"
  (
    # shellcheck disable=SC2034 # read by lib/install.sh
    HOST=$PA_HOST MACH=$PA_MACH VERSIONS=$PA_VERSIONS OWN=${PA_OWN:-} RAN=${PA_RAN:-} MAIN=$dir ENGINE=$dir/.git/conveyor-engine.json
    # shellcheck source=pluginpin.sh
    . "$HERE/lib/pluginpin.sh" || exit 1
    # shellcheck source=install.sh
    . "$HERE/lib/install.sh" || exit 1
    tc=$(_pa_target_commit "$dir" "$spec") || { echo "$tc"; exit 1; }
    [ -n "$tc" ] || exit 0
    probe=$(mktemp -d "$PA_DIR/version-check.XXXXXX") || { echo "could not create a folder for the Conveyor version check"; exit 1; }
    trap 'rm -rf -- "$probe"' EXIT
    # An empty record list is a machine with no project yet, whose service can run; machinestate refuses such a list.
    if [ -e "$PA_HOST" ] && jq -e 'type == "object" and .records == []' "$PA_HOST" >/dev/null 2>&1; then
      HOST=$probe/host.json
      jq 'del(.records)' "$PA_HOST" > "$HOST" || { echo "could not read $PA_HOST"; exit 1; }
    fi
    st=$(machinestate 2>&1) || { echo "could not read the state of the machine's Conveyor${st:+: ${st//$'\n'/; }}"; exit 1; }
    IFS=$'\t' read -r st pid mc <<<"$st"
    boards=$(boardloops)
    if [ "$st" = commit ] || [ -n "$boards" ]; then
      err=$(_pa_pack_to_be "$dir" "$spec" "$probe" 2>&1) \
        || { echo "could not prepare the project's pack for the Conveyor version check: ${err//$'\n'/; }"; exit 1; }
    fi
    if [ "$st" = checkout ]; then
      # Its loops run the checkout's own code and never go on to a project's commit (turndue(), lib/run.sh).
      if ! co=$(_pa_parent_checkout "$pid") || ! head=$(git -C "$co" rev-parse -q --verify HEAD 2>/dev/null); then
        echo "the machine's Conveyor (pid $pid) runs from a checkout whose commit cannot be read, so it may not run commit ${tc:0:7}: update Conveyor first (stop it, then run conveyor.sh install-service $served)"
        exit 1
      fi
      if ! git -C "$co" merge-base --is-ancestor "$tc" "$head" 2>/dev/null; then
        echo "the machine's Conveyor runs from the checkout $co on commit ${head:0:7}, which cannot start a loop on commit ${tc:0:7}: update Conveyor first (stop it, then run conveyor.sh install-service $served)"
        exit 1
      fi
    elif [ "$st" = commit ] && olderthan "$mc" "$tc"; then
      if ! _pa_machine_can_launch "$mc"; then
        echo "the machine's Conveyor runs commit ${mc:0:7}, which cannot start a loop on commit ${tc:0:7}: update Conveyor first (run conveyor.sh install-service $how)"
        exit 1
      fi
      # The loop starts on the service's commit, which must read the pack before the loop can go on to the project's.
      if ! _pa_reads_pack "$mc" "$probe"; then
        echo "the machine's Conveyor runs commit ${mc:0:7}, which cannot read this project's pack to start its loop: update Conveyor first (run conveyor.sh install-service $how)"
        exit 1
      fi
      # A clean folder that can be written is not refused: setup's install() makes it read-only.
      if [ -e "$VERSIONS/$tc" ]; then
        if ! installed "$tc"; then
          echo "$VERSIONS/$tc is not Conveyor commit ${tc:0:7} as it was installed: move that folder away, then try again (setup installs the commit again)"
          exit 1
        fi
        if ! machined "$VERSIONS/$tc/conveyor/conveyor.sh"; then
          echo "Conveyor commit ${tc:0:7} has no machine command, so no loop can start on it: set plugin.commit in the project's pack to a newer Conveyor commit, then try again"
          exit 1
        fi
      fi
    fi
    while IFS=$'\t' read -r _ bc; do
      [ -n "$bc" ] || continue
      if olderthan "$bc" "$tc" && ! _pa_board_can_read "$bc" "$tc" "$dir" "$probe"; then
        echo "the Board runs commit ${bc:0:7}, which cannot read this project's records: update Conveyor first (run conveyor.sh board $how)"
        exit 1
      fi
    done <<<"$boards"
  )
}

_pa_step_setup() { # <spec_json>
  local spec=$1 dir name='' kind='' home='' tjson='' tmp='' rc=0 msg=''
  local -a sargs=()
  local resume=''
  IFS=$'\037' read -r dir name kind home < <(
    jq -r '[.targetDir, .name // "", .kind // "", .home // ""] | join("\u001f")' <<<"$spec"
  )
  if [ "$kind" = create ]; then _pa_verify_step_state "$dir" "$spec" head-pack-ignore-tracker || return 1
  else _pa_verify_step_state "$dir" "$spec" || return 1; fi
  if [ -n "${PA_W_ID:-}" ] && [ -f "$(_pa_reviewed_state_path "$PA_W_ID")" ]; then resume=1; fi
  msg=$(_pa_check_machine "$dir" "$spec" 2>&1) || { echo "$msg"; return 1; }
  if [ "$kind" = url ] && jq -e '.checkTracker == null' <<<"$spec" >/dev/null 2>&1; then
    msg=$(_pa_check_tracker "$spec" "$dir" folder) || { echo "$msg"; return 1; }
  fi
  mapfile -d '' -t sargs < <(jq -j '.setupArgs[] | . + "\u0000"' <<<"$spec")
  sargs+=(--start-held)
  ! _pa_auto_pin_local "$spec" || sargs+=(--pin)
  tjson=$(jq -c '.tracker // empty' <<<"$spec")
  if [ "$kind" = create ]; then
    if [ -z "$tjson" ] && [ "$home" = local ]; then
      tjson='{"type":"local","storage":"state","forge":"none"}'
    fi
    local -x CONVEYOR_SETUP_KIND=create
    if [ -z "$tjson" ] && [ -f "$dir/.conveyor/project.json" ] && jq -e 'has("tracker")' "$dir/.conveyor/project.json" >/dev/null; then
      echo "$dir/.conveyor/project.json already has a tracker block; remove tracker from $dir/.conveyor/project.json and run project retry"
      return 1
    fi
  fi
  if [ -n "$tjson" ]; then
    tmp=$(mktemp "$PA_DIR/tracker-setup.XXXXXX") || { echo "could not create temporary tracker config"; return 1; }
    chmod 600 "$tmp" && printf '%s\n' "$tjson" > "$tmp" || { rm -f "$tmp"; echo "could not write temporary tracker config"; return 1; }
    sargs+=(--tracker-file "$tmp")
  fi
  _pa_record_pre_setup_commands "$dir" "$spec" || return 1
  (
    cd "$dir" || exit 1
    _pa_commands_approved "$spec" "$dir" || export CONVEYOR_NO_REPO_EXEC=1
    CONVEYOR_SETUP_JOB=${PA_W_ID:-} CONVEYOR_SETUP_RESUME=$resume CONVEYOR_MAIN=$dir CONVEYOR_HOST_NAME=$name "$BASH" "$HERE/conveyor.sh" setup "${sargs[@]}"
  ) || rc=$?
  [ -z "$tmp" ] || rm -f "$tmp"
  # Setup checkpoints its writes. Never pin a pack it refused on a tracker or --no-tests check.
  [ "$rc" = 0 ] || return "$rc"
  _pa_save_reviewed_state "$dir" "$spec"
}

_pa_step_doctor() { # <spec_json>
  local spec=$1 dir kind=''
  local -a dargs=(doctor)
  IFS=$'\037' read -r dir kind < <(jq -r '[.targetDir, .kind // ""] | join("\u001f")' <<<"$spec")
  if [ "$kind" = create ]; then _pa_verify_step_state "$dir" "$spec" head-pack-only || return 1
  else _pa_verify_step_state "$dir" "$spec" || return 1; fi
  if ! _pa_commands_approved "$spec" "$dir"; then
    dargs+=(--no-project-commands)
    [ -z "${PA_DOCTOR_SKIP_FILE:-}" ] || printf '1\n' > "$PA_DOCTOR_SKIP_FILE"
  fi
  (cd "$dir" && CONVEYOR_MAIN=$dir "$BASH" "$HERE/conveyor.sh" "${dargs[@]}")
}
