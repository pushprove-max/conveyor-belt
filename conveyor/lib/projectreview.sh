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

_pa_step_setup() { # <spec_json>
  local spec=$1 dir name='' kind='' home='' tjson='' exp='' tmp='' rc=0 msg=''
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
    if [ -f "$dir/.conveyor/project.json" ] && jq -e 'has("tracker")' "$dir/.conveyor/project.json" >/dev/null 2>&1; then
      if [ -n "$tjson" ]; then
        exp=$tjson
        [ "$home" != local ] || exp=$(jq -c '. + {forge: "none"}' <<<"$exp") || return 1
        if ! jq -en --argjson tr "$exp" --slurpfile pk "$dir/.conveyor/project.json" '$pk[0].tracker == $tr' >/dev/null 2>&1; then
          echo "$dir/.conveyor/project.json already has a tracker block that differs from the project's tracker; remove tracker from $dir/.conveyor/project.json and run project retry"
          return 1
        fi
      else
        echo "$dir/.conveyor/project.json already has a tracker block; remove tracker from $dir/.conveyor/project.json and run project retry"
        return 1
      fi
    fi
  fi
  if [ -n "$tjson" ]; then
    tmp=$(mktemp "$PA_DIR/tracker-setup.XXXXXX") || { echo "could not create temporary tracker config"; return 1; }
    chmod 600 "$tmp" && printf '%s\n' "$tjson" > "$tmp" || { rm -f "$tmp"; echo "could not write temporary tracker config"; return 1; }
    sargs+=(--tracker-file "$tmp")
  fi
  _pa_record_pre_setup_commands "$dir" "$spec" || return 1
  if _pa_commands_approved "$spec" "$dir"; then
    (cd "$dir" && CONVEYOR_SETUP_JOB=${PA_W_ID:-} CONVEYOR_SETUP_RESUME=$resume CONVEYOR_MAIN=$dir CONVEYOR_HOST_NAME=$name "$BASH" "$HERE/conveyor.sh" setup "${sargs[@]}") || rc=$?
  else
    (cd "$dir" && CONVEYOR_MAIN=$dir CONVEYOR_HOST_NAME=$name CONVEYOR_NO_REPO_EXEC=1 "$BASH" "$HERE/conveyor.sh" setup "${sargs[@]}") || rc=$?
  fi
  [ -z "$tmp" ] || rm -f "$tmp"
  # A rejected --no-tests must never mark an existing pack as this job's creation.
  if [ "$rc" != 0 ] && [ -n "${PA_W_ID:-}" ] && [ ! -f "$(_pa_reviewed_state_path "$PA_W_ID")" ] \
    && _pa_no_tests "$spec"; then return "$rc"; fi
  _pa_save_reviewed_state "$dir" "$spec" || return 1
  return "$rc"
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
