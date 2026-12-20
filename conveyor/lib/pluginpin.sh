# SPDX-License-Identifier: Apache-2.0
# Plain-JSON reader for a project pack's plugin.commit and plugin.follow, plus enginecommit() for an engine record
# (sourced by shim.sh, conveyor.sh, lib/packread.sh and lib/install.sh). Reads no schema (a pack for newer Conveyor
# can fail an older engine's schema check), sources no other file (bash 3.2+ and jq only), and never falls back to a
# default version on a missing or malformed explicit pin.

# pluginpin <pack> <mode var> <commit var> <follow var> <err var>
# Empty var names are skipped. Reads <pack> as a single JSON object and sets <mode var> to:
#   none   - no plugin key, or plugin is null (<commit var> and <follow var> empty)
#   commit - plugin.commit is a 40-char lowercase hex string, with no plugin.follow key
#   follow - plugin.follow is "main" or "releases", with no plugin.commit key
# Sibling keys at top level or inside .plugin are ignored so older copies can still hand off on newer packs.
# Returns 0 on valid shapes; returns 1 with <err var> set (nothing on stderr) on missing, unreadable or malformed input.
pluginpin() {
  local pp_pack=$1 pp_mode='' pp_commit='' pp_follow='' pp_err='' pp_raw pp_rc pp_msg pp_want
  pp_want='set plugin.commit (40 lowercase hex chars) or plugin.follow ("main" or "releases"), or run /conveyor-belt:setup'
  if [ ! -e "$pp_pack" ]; then
    pp_err="$pp_pack: cannot read project pack; run /conveyor-belt:setup"
    pp_rc=1
  elif [ ! -f "$pp_pack" ] || [ ! -r "$pp_pack" ]; then
    pp_err="$pp_pack: cannot read project pack; check that it is a readable file, or run /conveyor-belt:setup"
    pp_rc=1
  else
    pp_raw=$(jq -sr '
      if length != 1 then "err\t\(. | length) JSON documents, not one"
      elif (.[0] | type) != "object" then "err\ttop level is \(.[0] | type), not object"
      else .[0] | if (has("plugin") | not) or .plugin == null then "none"
        elif (.plugin | type) != "object" then "err\tplugin is \(.plugin | type), not object"
        else .plugin | if has("commit") and has("follow") then "err\tboth plugin.commit and plugin.follow are set"
          elif has("commit") then
            if (.commit | type) == "string" and (.commit | test("\\A[0-9a-f]{40}\\z")) then "commit\t\(.commit)"
            else "err\tinvalid plugin.commit (\(.commit | tojson))" end
          elif has("follow") then
            if (.follow | type) == "string" and (.follow == "main" or .follow == "releases") then "follow\t\(.follow)"
            else "err\tinvalid plugin.follow (\(.follow | tojson))" end
          else "err\tneither plugin.commit nor plugin.follow is set"
          end
        end
      end' "$pp_pack" 2>&1)
    pp_rc=$?
    if [ "$pp_rc" != 0 ]; then
      pp_msg=${pp_raw//$'\n'/ }
      pp_err="$pp_pack: not valid JSON${pp_msg:+ ($pp_msg)}; $pp_want"
      pp_rc=1
    else
      case $pp_raw in
        none) pp_mode=none ;;
        commit$'\t'*) pp_mode=commit pp_commit=${pp_raw#commit$'\t'} ;;
        follow$'\t'*) pp_mode=follow pp_follow=${pp_raw#follow$'\t'} ;;
        err$'\t'*) pp_err="$pp_pack: ${pp_raw#err$'\t'}; $pp_want"; pp_rc=1 ;;
        *) pp_err="$pp_pack: unexpected plugin pin output; $pp_want"; pp_rc=1 ;;
      esac
    fi
  fi
  [ -z "${2:-}" ] || printf -v "$2" %s "$pp_mode"
  [ -z "${3:-}" ] || printf -v "$3" %s "$pp_commit"
  [ -z "${4:-}" ] || printf -v "$4" %s "$pp_follow"
  [ -z "${5:-}" ] || printf -v "$5" %s "$pp_err"
  return "$pp_rc"
}

# Valid 40-hex .commit from an engine record (<file>, default ENGINE); fails when missing, unreadable or invalid.
enginecommit() { # [<engine json>]
  jq -ser 'select(length == 1) | .[0] | objects | .commit | strings | select(test("\\A[0-9a-f]{40}\\z"))' "${1:-$ENGINE}" 2>/dev/null
}
