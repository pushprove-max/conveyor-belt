# SPDX-License-Identifier: Apache-2.0
# Machine-wide update policy and version pin stored in $HOST (.updates), read and validated through one reader
# (selfupdate_policy()) and written atomically via hostset() (lib/machine.sh) under $HOST.lock.
SELFUPDATE_DEFAULTS='{"mode":"auto","channel":"releases","when":"idle","windowUtc":"03:00-05:00","checkMinutes":30,"keepVersions":3,"pin":null}'
# shellcheck disable=SC2016 # jq program, not shell expansion
SELFUPDATE_VALIDATE_JQ='
def no_ctrl: explode | all(. >= 32 and . != 127);
def valid_pin:
  if . == null then null
  elif type != "object" then error("updates.pin must be null or an object, got \(type)")
  else
    (["at","by","commit","reason","version"]) as $pkeys |
    (keys - $pkeys) as $extra |
    ($pkeys - keys) as $miss |
    if ($extra | length) > 0 then error("updates.pin has unknown key(s): \($extra | join(", "))")
    elif ($miss | length) > 0 then error("updates.pin is missing key(s): \($miss | join(", "))")
    elif (.version | type) != "string" or (.version | length) == 0 or (.version | length) > 128 or (.version | no_ctrl | not) then error("updates.pin.version must be a 1-128 char string without control characters")
    elif (.commit | type) != "string" or (.commit | test("\\A[0-9a-f]{40}\\z") | not) then error("updates.pin.commit must be a 40-char lowercase hex commit id")
    elif (.at | type) != "string" or (.at | test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z") | not) then error("updates.pin.at must be a UTC ISO timestamp (YYYY-MM-DDTHH:MM:SSZ)")
    elif (.by | type) != "string" or (.by | length) == 0 or (.by | no_ctrl | not) then error("updates.pin.by must be a non-empty string without control characters")
    elif (.reason | type) != "string" or (.reason | length) > 240 then error("updates.pin.reason must be a string of 0 to 240 characters")
    else {version, commit, at, by, reason} end
  end;
def valid_updates:
  ({mode:"auto",channel:"releases",when:"idle",windowUtc:"03:00-05:00",checkMinutes:30,keepVersions:3,pin:null}) as $d |
  if . == null then $d
  elif type != "object" then error("updates must be an object, got \(type)")
  else
    (["channel","checkMinutes","keepVersions","mode","pin","when","windowUtc"]) as $ukeys |
    (keys - $ukeys) as $extra |
    if ($extra | length) > 0 then error("updates has unknown key(s): \($extra | join(", "))")
    else
      ($d + .) |
      if (.mode | type) != "string" or ((.mode == "auto" or .mode == "notify" or .mode == "off") | not) then error("updates.mode must be auto, notify, or off, got \(.mode | tojson)")
      elif (.channel | type) != "string" or ((.channel == "releases" or .channel == "main") | not) then error("updates.channel must be releases or main, got \(.channel | tojson)")
      elif (.when | type) != "string" or ((.when == "idle" or .when == "window") | not) then error("updates.when must be idle or window, got \(.when | tojson)")
      elif (.windowUtc | type) != "string" or (.windowUtc | test("\\A([01][0-9]|2[0-3]):[0-5][0-9]-([01][0-9]|2[0-3]):[0-5][0-9]\\z") | not) then error("updates.windowUtc must be HH:MM-HH:MM (UTC), got \(.windowUtc | tojson)")
      elif (.checkMinutes | type) != "number" or (.checkMinutes != (.checkMinutes | floor)) or .checkMinutes < 15 or .checkMinutes > 1440 then error("updates.checkMinutes must be an integer from 15 to 1440, got \(.checkMinutes | tojson)")
      elif (.keepVersions | type) != "number" or (.keepVersions != (.keepVersions | floor)) or .keepVersions < 2 or .keepVersions > 10 then error("updates.keepVersions must be an integer from 2 to 10, got \(.keepVersions | tojson)")
      else {mode, channel, when, windowUtc, checkMinutes: (.checkMinutes | floor), keepVersions: (.keepVersions | floor), pin: (.pin | valid_pin)} end
    end
  end;
'

# Single reader for $HOST's .updates merged with defaults. Exits 2 on malformed host.json or .updates.
selfupdate_policy() {
  local out err
  if p_absent "$HOST"; then
    printf '%s\n' "$SELFUPDATE_DEFAULTS"
    return 0
  fi
  err=$(jq -es 'length == 1 and (.[0] | type) == "object"' "$HOST" 2>&1 >/dev/null) \
    || { echo "conveyor: $HOST: host file must be a single JSON object${err:+ ($err)}" >&2; return 2; }
  out=$(jq -ce "${SELFUPDATE_VALIDATE_JQ} .updates | valid_updates" "$HOST" 2>&1) \
    || { echo "conveyor: $HOST: ${out#jq: error (at *:): }" >&2; return 2; }
  printf '%s\n' "$out"
}

# True (0) when policy JSON holds background updates (pin set, or mode is notify/off).
selfupdate_held() { # <policy json>
  jq -e '.pin != null or .mode != "auto"' >/dev/null 2>&1 <<<"$1"
}

# Updates one or more policy keys in $HOST under $HOST.lock, preserving all other keys (including pin).
selfupdate_policy_set() { # [<key>=<value>...]
  local a k v patch='{}'
  if [ $# = 0 ]; then selfupdate_policy; return; fi
  for a in "$@"; do
    [[ $a == *=* ]] || { echo "conveyor: self-update policy expects key=value, got: $a" >&2; return 2; }
    k=${a%%=*} v=${a#*=}
    case $k in
      mode) [[ $v == auto || $v == notify || $v == off ]] \
        || { echo "conveyor: updates.mode must be auto, notify, or off, got: $v" >&2; return 2; }
        patch=$(jq -cn --argjson p "$patch" --arg v "$v" '$p + {mode: $v}') ;;
      channel) [[ $v == releases || $v == main ]] \
        || { echo "conveyor: updates.channel must be releases or main, got: $v" >&2; return 2; }
        patch=$(jq -cn --argjson p "$patch" --arg v "$v" '$p + {channel: $v}') ;;
      when) [[ $v == idle || $v == window ]] \
        || { echo "conveyor: updates.when must be idle or window, got: $v" >&2; return 2; }
        patch=$(jq -cn --argjson p "$patch" --arg v "$v" '$p + {when: $v}') ;;
      window) [[ $v =~ ^([01][0-9]|2[0-3]):[0-5][0-9]-([01][0-9]|2[0-3]):[0-5][0-9]$ ]] \
        || { echo "conveyor: updates.windowUtc must be HH:MM-HH:MM (UTC), got: $v" >&2; return 2; }
        patch=$(jq -cn --argjson p "$patch" --arg v "$v" '$p + {windowUtc: $v}') ;;
      every) [[ $v =~ ^[1-9][0-9]{0,3}$ ]] && [ "$v" -ge 15 ] && [ "$v" -le 1440 ] \
        || { echo "conveyor: updates.checkMinutes must be an integer from 15 to 1440, got: $v" >&2; return 2; }
        patch=$(jq -cn --argjson p "$patch" --argjson v "$v" '$p + {checkMinutes: $v}') ;;
      keep) [[ $v =~ ^[1-9][0-9]{0,1}$ ]] && [ "$v" -ge 2 ] && [ "$v" -le 10 ] \
        || { echo "conveyor: updates.keepVersions must be an integer from 2 to 10, got: $v" >&2; return 2; }
        patch=$(jq -cn --argjson p "$patch" --argjson v "$v" '$p + {keepVersions: $v}') ;;
      *) echo "conveyor: unknown self-update policy key: $k (expected mode, channel, when, window, every, or keep)" >&2; return 2 ;;
    esac
  done
  selfupdate_policy >/dev/null || return $?
  # shellcheck disable=SC2016 # $a is expanded by jq inside hostset()
  hostset "${SELFUPDATE_VALIDATE_JQ} (.updates | valid_updates) as \$_ | ((.updates // {}) + (\$a | fromjson)) as \$u | (\$u | valid_updates) as \$_2 | .updates = \$u" "$patch" || return 1
  selfupdate_policy
}

# Sets updates.pin in $HOST under $HOST.lock. Writes immediately without installing or restarting services when
# <commit> matches the running commit (OWN, RAN, or ENGINE's .commit) or is already installed read-only.
selfupdate_pin() { # <commit> [--version <tag|sha7>] [--by <actor>] [--reason <text>]
  local c=${1:-} ver='' by=${USER:-cli} reason='' cur_eng pin_json err
  [[ $c =~ ^[0-9a-f]{40}$ ]] \
    || { echo "conveyor: self-update pin expects a 40-char lowercase hex commit id, got: ${c:-(empty)}" >&2; return 2; }
  ver=${c:0:7}
  shift
  while [ $# -gt 0 ]; do
    case $1 in
      --version) [ $# -ge 2 ] || { echo "conveyor: --version requires a value" >&2; return 2; }; ver=$2; shift 2 ;;
      --by) [ $# -ge 2 ] || { echo "conveyor: --by requires a value" >&2; return 2; }; by=$2; shift 2 ;;
      --reason) [ $# -ge 2 ] || { echo "conveyor: --reason requires a value" >&2; return 2; }; reason=$2; shift 2 ;;
      *) echo "conveyor: unknown self-update pin option: $1" >&2; return 2 ;;
    esac
  done
  pin_json=$(jq -cn --arg v "$ver" --arg c "$c" --arg b "$by" --arg r "$reason" \
    '{version: $v, commit: $c, at: (now | todate), by: $b, reason: $r}') || return 1
  err=$(jq -ne "${SELFUPDATE_VALIDATE_JQ} (\$ARGS.positional[0] | fromjson) | valid_pin" --args "$pin_json" 2>&1 >/dev/null) \
    || { echo "conveyor: ${err#jq: error (at *:): }" >&2; return 2; }
  selfupdate_policy >/dev/null || return $?
  cur_eng=$(enginecommit "$ENGINE" 2>/dev/null || :)
  if [ "$c" != "${OWN:-}" ] && [ "$c" != "${RAN:-}" ] && [ "$c" != "$cur_eng" ] && ! installed "$c" ro; then
    echo "conveyor: commit $c is not the running commit and is not installed read-only in $VERSIONS/$c: run conveyor.sh install $c" >&2
    return 1
  fi
  # shellcheck disable=SC2016 # $a is expanded by jq inside hostset()
  hostset "${SELFUPDATE_VALIDATE_JQ} (.updates | valid_updates) as \$_ | ((.updates // {}) + {pin: (\$a | fromjson)}) as \$u | (\$u | valid_updates) as \$_2 | .updates = \$u" "$pin_json" || return 1
  selfupdate_policy
}

# Clears updates.pin to null in $HOST under $HOST.lock, preserving all other policy keys.
selfupdate_unpin() {
  [ $# = 0 ] || { echo "usage: conveyor.sh self-update unpin" >&2; return 2; }
  selfupdate_policy >/dev/null || return $?
  hostset "${SELFUPDATE_VALIDATE_JQ} (.updates | valid_updates) as \$_ | .updates = ((.updates // {}) + {pin: null})" "" || return 1
  selfupdate_policy
}
