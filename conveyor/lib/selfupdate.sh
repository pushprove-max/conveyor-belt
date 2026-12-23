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

# Validates and writes updates.pin in $HOST under $HOST.lock without installing or restarting services.
_su_write_pin() { # <commit> <version> <by> <reason>
  local c=$1 ver=$2 by=$3 reason=$4 pin_json err
  pin_json=$(jq -cn --arg v "$ver" --arg c "$c" --arg b "$by" --arg r "$reason" \
    '{version: $v, commit: $c, at: (now | todate), by: $b, reason: $r}') || return 1
  err=$(jq -ne "${SELFUPDATE_VALIDATE_JQ} (\$ARGS.positional[0] | fromjson) | valid_pin" --args "$pin_json" 2>&1 >/dev/null) \
    || { echo "conveyor: ${err#jq: error (at *:): }" >&2; return 2; }
  selfupdate_policy >/dev/null || return $?
  # shellcheck disable=SC2016 # $a is expanded by jq inside hostset()
  hostset "${SELFUPDATE_VALIDATE_JQ} (.updates | valid_updates) as \$_ | ((.updates // {}) + {pin: (\$a | fromjson)}) as \$u | (\$u | valid_updates) as \$_2 | .updates = \$u" "$pin_json" || return 1
}

# Sets updates.pin in $HOST under $HOST.lock. Writes immediately without installing or restarting services when
# <tag|sha> resolves to the running commit. Otherwise launches the detached 5-phase switch with autoPin=true.
selfupdate_pin() { # <tag|sha> [--version <tag|sha7>] [--by <actor>] [--reason <text>] [--now]
  local raw=${1:-} c='' ver='' ver_set=0 by=${USER:-cli} reason='' now=0 cur_eng mc='' running='' rsrc='' resolved=''
  [ -n "$raw" ] || { echo "conveyor: self-update pin expects a tag or commit id, got: (empty)" >&2; return 2; }
  shift
  while [ $# -gt 0 ]; do
    case $1 in
      --version) [ $# -ge 2 ] || { echo "conveyor: --version requires a value" >&2; return 2; }; ver=$2; ver_set=1; shift 2 ;;
      --by) [ $# -ge 2 ] || { echo "conveyor: --by requires a value" >&2; return 2; }; by=$2; shift 2 ;;
      --reason) [ $# -ge 2 ] || { echo "conveyor: --reason requires a value" >&2; return 2; }; reason=$2; shift 2 ;;
      --now) now=1; shift ;;
      *) echo "conveyor: unknown self-update pin option: $1" >&2; return 2 ;;
    esac
  done
  if [[ $raw =~ ^[0-9a-f]{40}$ ]]; then
    c=$raw
    [ "$ver_set" = 1 ] || ver=${c:0:7}
  else
    declare -F _su_resolve_target >/dev/null || . "${BASH_SOURCE[0]%/*}/selfupdateapply.sh" || return 1
    resolved=$(_su_resolve_target "$raw") || return $?
    IFS=$'\t' read -r c rsrc <<<"$resolved"
    [ "$ver_set" = 1 ] || ver=${rsrc:-${c:0:7}}
  fi
  # Validate pin fields before checking running state or starting a switch so malformed inputs exit 2.
  jq -ne --arg v "$ver" --arg c "$c" --arg b "$by" --arg r "$reason" \
    "${SELFUPDATE_VALIDATE_JQ} {version: \$v, commit: \$c, at: (now | todate), by: \$b, reason: \$r} | valid_pin" >/dev/null 2>&1 \
    || { _su_write_pin "$c" "$ver" "$by" "$reason"; return $?; }
  selfupdate_policy >/dev/null || return $?
  mc=$(machinecommit 2>/dev/null || :)
  cur_eng=$(enginecommit "$ENGINE" 2>/dev/null || :)
  running=${mc:-${OWN:-${cur_eng:-${RAN:-}}}}
  if [ "$c" = "$running" ]; then
    _su_write_pin "$c" "$ver" "$by" "$reason" || return $?
    selfupdate_policy
    return $?
  fi
  declare -F _su_start_switch >/dev/null || . "${BASH_SOURCE[0]%/*}/selfupdateapply.sh" || return 1
  _su_start_switch pin "$c" "$ver" "$now" 1 "$by" "$reason"
}

# Checks whether <commit>'s install accepts <main>'s pack and has every hook its .claude/settings.json runs through
# shim.sh. Prints the refusal reason and returns 1 when refused; prints nothing and returns 0 when accepted.
targetcheck() { # <commit> <main> [<pack>]
  local tc=$1 m=$2 pack=${3:-$2/.conveyor/project.json} why=''
  if ! why=$("$VERSIONS/$tc/conveyor/lib/pack.sh" check "$pack" 2>&1); then
    printf 'its check of the pack failed: %s\n' "${why//$'\n'/; }"
    return 1
  elif why=$(MAIN=$m hooksmissing "$VERSIONS/$tc") && [ -n "$why" ]; then
    printf 'it lacks hooks .claude/settings.json runs through shim.sh: %s\n' "${why//$'\n'/, }"
    return 1
  fi
  return 0
}

# Atomically records a taken commit (when <reason> is empty) or a refusal (when non-empty) in <engine json>.
# A record that is not there, empty or not JSON is begun again. Following releases, the release tag is kept beside it.
enginerecord() { # <engine json> <commit> <reason> [<release tag>]
  local eng=$1 c=$2 why=$3 rel=${4:-} t
  mkdir -p "${eng%/*}" || return 1
  t=$(mktemp "$eng.XXXXXX") || return 1
  if { cat "$eng" 2>/dev/null || :; } | jq -n --arg c "$c" --arg r "$why" --arg v "$rel" '(input? | objects) // {}
    | if $r == "" then {commit: $c, taken: ((.taken // []) - [$c] + [$c]), head} + (if $v != "" then {release: $v} else {} end)
    else . + {refused: ({commit: $c, reason: $r[0:1500], since: (now | todate)} + (if $v != "" then {release: $v} else {} end))} end' > "$t" \
    && mv -f "$t" "$eng"; then
    return 0
  fi
  rm -f "$t"
  return 1
}

# Clears updates.pin to null in $HOST under $HOST.lock, preserving all other policy keys.
selfupdate_unpin() {
  [ $# = 0 ] || { echo "usage: conveyor.sh self-update unpin" >&2; return 2; }
  selfupdate_policy >/dev/null || return $?
  hostset "${SELFUPDATE_VALIDATE_JQ} (.updates | valid_updates) as \$_ | .updates = ((.updates // {}) + {pin: null})" "" || return 1
  selfupdate_policy
}

# Cache path for upstream update checks and release notes.
_su_cache_path() {
  printf '%s/conveyor/update-check.json\n' "${XDG_CACHE_HOME:-$HOME/.cache}"
}

# Strict allowlist reader for update-check.json; returns 1 on absent, symlink, malformed, or unexpected shape.
_su_cache_read() { # <path>
  local path=$1
  [ -f "$path" ] && [ ! -L "$path" ] || return 1
  jq -ce '
    select(type == "object")
    | select(.channel == "releases" or .channel == "main")
    | select((.checkedAt | type) == "string" and (.checkedAt | test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z")))
    | select(.latest == null or ((.latest | type) == "object"
        and ((.latest.version | type) == "string")
        and ((.latest.commit | type) == "string" and (.latest.commit | test("\\A[0-9a-f]{40}\\z")))
        and (.latest.publishedAt == null or (.latest.publishedAt | type) == "string")
        and (.latest.url == null or (.latest.url | type) == "string")
        and (.latest.notes == null or (.latest.notes | type) == "string")))
    | select(.error == null or (.error | type) == "string")
    | {checkedAt, channel, latest, error}
  ' "$path" 2>/dev/null
}

# Atomic write of update-check.json via temp file in the same directory and rename.
_su_cache_write() { # <path> <json>
  local path=$1 json=$2 tmp=''
  mkdir -p "${path%/*}" || return 1
  tmp=$(mktemp "${path}.XXXXXX") || return 1
  if printf '%s\n' "$json" > "$tmp" && mv -f "$tmp" "$path"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# Cache path for last fetched release notes, kept separate so main checks do not drop cached notes.
_su_notes_path() {
  printf '%s/conveyor/update-check-notes.json\n' "${XDG_CACHE_HOME:-$HOME/.cache}"
}

# Strict allowlist reader for update-check-notes.json; returns 1 on absent, symlink, malformed, or wrong tag/commit.
_su_notes_read() { # <path> <tag> <commit>
  local path=$1 tag=$2 commit=$3
  [ -f "$path" ] && [ ! -L "$path" ] || return 1
  jq -ce --arg t "$tag" --arg c "$commit" '
    select(type == "object")
    | select((keys | sort) == ["commit","notes","publishedAt","url","version"])
    | select(.version == $t and .commit == $c)
    | select(.publishedAt == null or (.publishedAt | type) == "string")
    | select(.url == null or (.url | type) == "string")
    | select((.notes | type) == "string")
    | {publishedAt, url, notes}
  ' "$path" 2>/dev/null
}

# git ls-remote --tags fallback matching install.sh when gh is unavailable or unauthenticated.
# Prints "<src>\t<commit>\t<tag>".
_su_release_git() { # <src>
  local src=$1 t h
  t=$(timeout 60 git ls-remote --tags -- "$src" 'refs/tags/v*' 2>/dev/null \
    | awk '$2 ~ /^refs\/tags\/v[0-9]+\.[0-9]+\.[0-9]+$/ {
        t = substr($2, 11); v = substr(t, 2); split(v, a, ".")
        k = sprintf("%010d.%010d.%010d", a[1], a[2], a[3])
        if (best == "" || k > best) { best = k; tag = t }
      } END { if (tag != "") print tag }') && [ -n "$t" ] || return 1
  h=$(tagcommit "$src" "$t") || return 1
  printf '%s\t%s\t%s\n' "$src" "$h" "$t"
}

# Resolve newest release "<src>\t<commit>\t<tag>\t<gh|git>" via gh, falling back to _su_release_git() only when gh is
# missing or unauthenticated. Returns 1 when gh fails while authenticated, 2 when the git tag fallback fails.
_su_release_lookup() { # <src>
  local src=$1 raw='' commit='' tag=''
  if command -v gh >/dev/null 2>&1 && raw=$(releaseof 2>/dev/null) \
    && IFS=$'\t' read -r src commit tag <<<"$raw" && [ -n "$src" ] \
    && [[ $commit =~ ^[0-9a-f]{40}$ ]] && [ -n "$tag" ]; then
    printf '%s\t%s\t%s\tgh\n' "$src" "$commit" "$tag"
    return 0
  fi
  if ! command -v gh >/dev/null 2>&1 || ! timeout 15 gh auth status >/dev/null 2>&1; then
    if raw=$(_su_release_git "$src" 2>/dev/null) && IFS=$'\t' read -r src commit tag <<<"$raw" \
      && [[ $commit =~ ^[0-9a-f]{40}$ ]] && [ -n "$tag" ]; then
      printf '%s\t%s\t%s\tgit\n' "$src" "$commit" "$tag"
      return 0
    fi
    return 2
  fi
  return 1
}

# Normalizes `gh release view --json body,publishedAt,url` on stdin and caps notes at 16384 valid UTF-8 bytes.
_su_notes_json() {
  python3 -S -c '
import json, sys
try:
    d = json.loads(sys.stdin.read())
except Exception:
    sys.exit(1)
if not isinstance(d, dict):
    sys.exit(1)
body = d.get("body")
if body is None:
    notes = ""
elif isinstance(body, str):
    b = body.encode("utf-8")
    if len(b) > 16384:
        b = b[:16384].decode("utf-8", "ignore").encode("utf-8")
    notes = b.decode("utf-8")
else:
    sys.exit(1)
pub = d.get("publishedAt")
pub = pub if isinstance(pub, str) and pub else None
url = d.get("url")
url = url if isinstance(url, str) and url else None
print(json.dumps({"publishedAt": pub, "url": url, "notes": notes}, separators=(",", ":")))
'
}

_su_manifest_ver() { # <root dir>
  local f=$1/.claude-plugin/plugin.json
  [ -f "$f" ] || return 0
  jq -r '.version | strings | select(length > 0)' "$f" 2>/dev/null || :
}

_su_default_ver() {
  local l=''
  [ -f "$DEFAULT_VERSION" ] && IFS= read -r l < "$DEFAULT_VERSION" || return 0
  [[ $l =~ ^versions/([0-9a-f]{40})/$ ]] && printf '%s\n' "${BASH_REMATCH[1]}" || :
}

_su_launcher_json() {
  local lp=${HOME:-}/.local/bin/conveyor state target=''
  if [ -L "$lp" ]; then
    state=homebrew
    target=$(readlink "$lp" 2>/dev/null || :)
  elif [ -f "$lp" ]; then
    state=user-managed
  elif [ ! -e "$lp" ] && [ ! -L "$lp" ]; then
    state=absent
  else
    state=other
  fi
  jq -cn --arg p "$lp" --arg s "$state" --arg t "$target" \
    '{path: $p, state: $s, target: (if $s == "homebrew" and $t != "" then $t else null end)}'
}

# Lists locally installed $VERSIONS/<40-hex> directories as JSON objects with commit, version, and mtimeNs.
_su_local_installs() {
  local d c v mt items=()
  [ -d "$VERSIONS" ] || { printf '[]\n'; return 0; }
  for d in "$VERSIONS"/[0-9a-f]*; do
    [ -d "$d" ] || continue
    c=${d##*/}
    [[ $c =~ ^[0-9a-f]{40}$ ]] || continue
    v=$(_su_manifest_ver "$d")
    mt=$(p_mtimens "$d" 2>/dev/null || :)
    [[ $mt =~ ^[0-9]+$ ]] || mt=0
    items+=("$(jq -cn --arg c "$c" --arg v "$v" --argjson m "$mt" \
      '{commit: $c, version: (if $v != "" then $v else null end), mtimeNs: $m}')")
  done
  if [ ${#items[@]} = 0 ]; then
    printf '[]\n'
  else
    printf '%s\n' "${items[@]}" | jq -cs 'sort_by(-.mtimeNs, .commit)'
  fi
}

_su_check_emit() { # <json> <want_json>
  local out=$1 as_json=$2 err ch ver c
  err=$(jq -r '.error // ""' <<<"$out")
  if [ "$as_json" = 1 ]; then
    printf '%s\n' "$out"
  elif [ -n "$err" ]; then
    ch=$(jq -r '.channel' <<<"$out")
    echo "conveyor: update check ($ch) failed: $err" >&2
  else
    ch=$(jq -r '.channel' <<<"$out")
    ver=$(jq -r '.latest.version // ""' <<<"$out")
    c=$(jq -r '.latest.commit // ""' <<<"$out")
    if [ -n "$ver" ] && [ -n "$c" ]; then
      echo "conveyor: latest on $ch: $ver (${c:0:7})"
    else
      echo "conveyor: no release found on $ch"
    fi
  fi
  [ -z "$err" ]
}

# Fetches upstream latest for <channel> (releases|main) and prints the new cache JSON object.
_su_fetch_latest() { # <channel> <cached json or empty>
  local chan=$1 cached=${2:-} src='' commit='' tag='' raw='' used_gh='' err='' latest='null' meta='' notes_entry='' rurl=''
  if [ "$chan" = main ]; then
    if raw=$(mainof main 2>/dev/null) && IFS=$'\t' read -r src commit <<<"$raw" \
      && [ -n "$src" ] && [[ $commit =~ ^[0-9a-f]{40}$ ]]; then
      rurl=${src%/}; rurl=${rurl%.git}
      if [[ $rurl =~ ^(https://github\.com/|ssh://git@github\.com/|git@github\.com:)([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)$ ]]; then
        rurl="https://github.com/${BASH_REMATCH[2]}/commit/$commit"
      else
        rurl=''
      fi
      latest=$(jq -cn --arg v "${commit:0:7}" --arg c "$commit" --arg u "$rurl" \
        '{version: $v, commit: $c, publishedAt: null, url: (if $u != "" then $u else null end), notes: null}')
    else
      err='could not resolve main branch from remote'
    fi
  else
    local via='' lrc=0
    if ! src=$(releaserepo 2>/dev/null); then
      err='cannot determine plugin repository URL'
    elif raw=$(_su_release_lookup "$src"); then
      IFS=$'\t' read -r src commit tag via <<<"$raw"
      [ "$via" != gh ] || used_gh=1
    else
      lrc=$?
      if [ "$lrc" = 2 ]; then
        err='could not resolve latest release tag from git remote'
      else
        err='could not resolve latest published release via gh'
      fi
    fi
    if [ -z "$err" ]; then
      meta=$( [ -n "$cached" ] && jq -ce --arg t "$tag" --arg c "$commit" \
        'select(.channel == "releases" and (.latest | type) == "object" and .latest.version == $t and .latest.commit == $c and .latest.notes != null)
         | {publishedAt: .latest.publishedAt, url: .latest.url, notes: .latest.notes}' <<<"$cached" 2>/dev/null ) || meta=''
      if [ -z "$meta" ]; then
        meta=$(_su_notes_read "$(_su_notes_path)" "$tag" "$commit") || meta=''
      fi
      if [ -z "$meta" ] && [ -n "$used_gh" ]; then
        meta=$(timeout 60 gh release view "$tag" -R "$src" --json body,publishedAt,url 2>/dev/null | _su_notes_json 2>/dev/null) || meta=''
        # Keep notes in a sibling cache so main checks do not drop them; update-check.json write below reports cache errors.
        if [ -n "$meta" ]; then
          notes_entry=$(jq -cn --arg v "$tag" --arg c "$commit" --argjson m "$meta" \
            '{version: $v, commit: $c, publishedAt: $m.publishedAt, url: $m.url, notes: $m.notes}') || notes_entry=''
          [ -z "$notes_entry" ] || _su_cache_write "$(_su_notes_path)" "$notes_entry" || :
        fi
      fi
      [ -n "$meta" ] || meta='{"publishedAt":null,"url":null,"notes":null}'
      latest=$(jq -cn --arg v "$tag" --arg c "$commit" --argjson m "$meta" \
        '{version: $v, commit: $c, publishedAt: $m.publishedAt, url: $m.url, notes: $m.notes}')
    fi
  fi
  if [ -n "$err" ] && [ -n "$cached" ]; then
    latest=$(jq -c --arg ch "$chan" 'if .channel == $ch and (.latest | type) == "object" then .latest else null end' <<<"$cached")
  fi
  jq -cn --arg ch "$chan" --argjson l "$latest" --arg e "$err" \
    '{checkedAt: (now | floor | todate), channel: $ch, latest: $l, error: (if $e != "" then $e else null end)}'
}

# `conveyor.sh self-update check [--channel releases|main] [--force] [--json]`
selfupdate_check() {
  local chan='' force=0 as_json=0 pol check_min ttl cached='' cache_path fresh='' out
  while [ $# -gt 0 ]; do
    case $1 in
      --channel)
        [ $# -ge 2 ] || { echo "conveyor: --channel requires a value (releases or main)" >&2; return 2; }
        [[ $2 == releases || $2 == main ]] || { echo "conveyor: --channel must be releases or main, got: $2" >&2; return 2; }
        chan=$2; shift 2 ;;
      --force) force=1; shift ;;
      --json) as_json=1; shift ;;
      *) echo "conveyor: unknown self-update check option: $1" >&2; return 2 ;;
    esac
  done
  pol=$(selfupdate_policy) || return $?
  [ -n "$chan" ] || chan=$(jq -r '.channel' <<<"$pol") || return 1
  check_min=$(jq -r '.checkMinutes' <<<"$pol") || return 1
  ttl=$((check_min * 60))
  cache_path=$(_su_cache_path)
  cached=$(_su_cache_read "$cache_path") || cached=''
  if [ -n "$cached" ]; then
    fresh=$(jq -cr --arg ch "$chan" --argjson ttl "$ttl" --argjson f "$force" --argjson now "$EPOCHSECONDS" '
      ($now - (.checkedAt | fromdate? // ($now + 1))) as $age
      | if $age >= 0 and $f == 1 and $age < 60 then
          if .channel == $ch then "hit"
          else {checkedAt: .checkedAt, channel: $ch, latest: null,
                error: "--force cooldown active: last check was on \(.channel), wait \(60 - $age) s or omit --force"}
          end
        elif $age >= 0 and $f == 0 and .channel == $ch and $age < $ttl then "hit"
        else empty end
    ' <<<"$cached" 2>/dev/null) || fresh=''
    if [ "$fresh" = hit ]; then
      _su_check_emit "$cached" "$as_json"
      return $?
    elif [ -n "$fresh" ]; then
      _su_check_emit "$fresh" "$as_json"
      return $?
    fi
  fi
  out=$(_su_fetch_latest "$chan" "$cached") || return 1
  _su_cache_write "$cache_path" "$out" || { echo "conveyor: could not write update check cache $cache_path" >&2; return 1; }
  _su_check_emit "$out" "$as_json"
}

# Builds one project's status JSON for selfupdate_status() with zero network calls.
_su_project_status() { # <repo> <main> <engine> <is_remote>
  local r=$1 m=$2 e=$3 is_remote=$4 pmode=invalid pcommit='' pfollow='' perr='' pinned=false
  local eng ec='' rel='' refused=null head=null s='' c='' ac=0 relrun=false
  if [ "$is_remote" = 1 ]; then
    pmode=remote
  elif [ -d "$m" ]; then
    if pluginpin "$m/.conveyor/project.json" pmode pcommit pfollow perr; then
      [ "$pmode" != commit ] || pinned=true
    else
      pmode=invalid
    fi
    eng=$m/.git/conveyor-engine.json
    if [ -f "$eng" ]; then
      ec=$(enginecommit "$eng" 2>/dev/null || :)
      rel=$(jq -r '.release | strings' "$eng" 2>/dev/null || :)
      refused=$(jq -c '.refused | objects' "$eng" 2>/dev/null || printf 'null\n')
      head=$(jq -c '.head | objects' "$eng" 2>/dev/null || printf 'null\n')
      [ -n "$refused" ] || refused=null
      [ -n "$head" ] || head=null
    fi
    if [ "$m" -ef "$MAIN" ]; then
      s=$ST; c=$CARDS
      ac=$(restartnowopen "$s" | wc -l | tr -d ' ') || ac=0
    else
      s=$(host_state_dir "$m" "$HOST") || return $?
      if [ -r "$s/cards.jsonl" ]; then
        ac=$(restartnowopen "$s" | wc -l | tr -d ' ') || ac=0
      fi
      c=$(reccards "$m") || c=''
    fi
    [[ $ac =~ ^[0-9]+$ ]] || ac=0
    if [ -n "$c" ] && CARDS=$c relunder; then
      relrun=true
    fi
  else
    pmode=missing
    perr="$m: checkout path does not exist locally"
  fi
  jq -cn --arg r "$r" --arg m "$m" --arg e "$e" --arg pm "$pmode" --argjson pin "$pinned" \
    --arg pc "$pcommit" --arg pf "$pfollow" --arg ec "$ec" --arg rel "$rel" \
    --argjson ref "$refused" --argjson hd "$head" --arg pe "$perr" \
    --argjson ac "$ac" --argjson rr "$relrun" \
    '{repo: $r, main: $m, engine: (if $e != "" then $e else null end),
      pinned: $pin, pluginMode: $pm,
      pluginCommit: (if $pc != "" then $pc else null end),
      follow: (if $pf != "" then $pf else null end),
      engineCommit: (if $ec != "" then $ec else null end),
      release: (if $rel != "" then $rel else null end),
      refused: $ref, head: $hd,
      packError: (if $pe != "" then $pe else null end),
      activeCards: $ac, releaseRunning: $rr}'
}

# `conveyor.sh self-update status [--json]` (zero network calls).
selfupdate_status() {
  local as_json=0 pol run_ver run_commit run_src ms='' ms_state='' mc='' dv launcher cached installs
  local recs='' is_remote=0 hrc=0 r m e proj_items=() projects_json out
  while [ $# -gt 0 ]; do
    case $1 in
      --json) as_json=1; shift ;;
      *) echo "conveyor: unknown self-update status option: $1" >&2; return 2 ;;
    esac
  done
  pol=$(selfupdate_policy) || return $?
  recs=$(projects) || return 2
  run_ver=$(_su_manifest_ver "${HERE%/*}")
  run_commit=${OWN:-${RAN:-}}
  if [ -n "$OWN" ]; then run_src=install
  elif [ -n "$RAN" ]; then run_src=checkout
  else run_src=plugin; fi
  ms=$(machinestate 2>/dev/null || :)
  IFS=$'\t' read -r ms_state _ mc <<<"$ms"
  [ "$ms_state" = commit ] || mc=''
  case $ms_state in commit|checkout|stopped) ;; *) ms_state='' ;; esac
  dv=$(_su_default_ver)
  launcher=$(_su_launcher_json)
  cached=$(_su_cache_read "$(_su_cache_path)") || cached=null
  installs=$(_su_local_installs | jq -c 'map({commit, version})')
  if [ -n "$recs" ]; then
    declare -F host_state_dir >/dev/null || . "${BASH_SOURCE[0]%/*}/hostlocal.sh" || return 1
    host_is_remote "$HOST" || hrc=$?
    case $hrc in 0) is_remote=1 ;; 1) is_remote=0 ;; *) return 2 ;; esac
    while IFS=$'\t' read -r r m e; do
      [ -n "$r" ] || continue
      proj_items+=("$(_su_project_status "$r" "$m" "$e" "$is_remote")")
    done <<<"$recs"
  fi
  if [ ${#proj_items[@]} = 0 ]; then
    projects_json='[]'
  else
    projects_json=$(printf '%s\n' "${proj_items[@]}" | jq -cs '.')
  fi
  out=$(jq -cn --arg rv "$run_ver" --arg rc "$run_commit" --arg rs "$run_src" \
    --arg mc "$mc" --arg mstate "$ms_state" --arg dv "$dv" --arg dvp "$DEFAULT_VERSION" \
    --argjson pol "$pol" --argjson l "$launcher" --argjson ca "$cached" \
    --argjson inst "$installs" --argjson pr "$projects_json" '
    ($pr | map(.activeCards) | add // 0) as $ac |
    ($pr | map(select(.releaseRunning) | .repo) | first // null) as $rr |
    {
      running: {
        version: (if $rv != "" then $rv else null end),
        commit: (if $rc != "" then $rc else null end),
        source: $rs,
        machineCommit: (if $mc != "" then $mc else null end),
        machineState: (if $mstate != "" then $mstate else null end),
        defaultVersion: (if $dv != "" then $dv else null end),
        defaultVersionPath: $dvp
      },
      policy: $pol,
      pin: $pol.pin,
      launcher: $l,
      cache: $ca,
      installed: $inst,
      activity: {
        activeCards: $ac,
        releaseRunning: ($rr != null),
        releaseRepo: $rr
      },
      projects: $pr
    }')
  if [ "$as_json" = 1 ]; then
    printf '%s\n' "$out"
    return 0
  fi
  jq -r '
    "running: \(.running.version // "unknown") (\((.running.commit // "none")[0:7]), \(.running.source))",
    "machine: \(if .running.machineCommit then .running.machineCommit[0:7] elif .running.machineState == "checkout" then "checkout" else "stopped" end)  default: \((.running.defaultVersion // "none")[0:7])  launcher: \(.launcher.state)",
    "policy: mode=\(.policy.mode) channel=\(.policy.channel) when=\(.policy.when) every=\(.policy.checkMinutes)m keep=\(.policy.keepVersions) pin=\(.pin.version // "none")",
    "activity: activeCards=\(.activity.activeCards) releaseRunning=\(.activity.releaseRunning)",
    (.projects[] | "project \(.repo): \(if .pinned then "pinned \(.pluginCommit[0:7])" elif .follow then "follow \(.follow)" else .pluginMode end) engine=\((.engineCommit // "none")[0:7])\(if .release then " (\(.release))" else "" end)\(if .refused then " REFUSED" else "" end)")
  ' <<<"$out"
}

# Selects the previous local commit relative to <running> from $ENGINE's .taken (reversed), falling back to newest local install.
_su_prev_commit() { # <running commit> <installs json>
  local run=$1 installs=$2 prev=''
  if [ -f "$ENGINE" ]; then
    prev=$(jq -r --arg run "$run" --argjson inst "$installs" '
      ($inst | map(.commit)) as $have |
      [(.taken // []) | reverse[] | select(type == "string" and test("\\A[0-9a-f]{40}\\z") and . != $run and (. as $c | $have | index($c) != null))]
      | first // empty
    ' "$ENGINE" 2>/dev/null || :)
  fi
  if [ -z "$prev" ]; then
    prev=$(jq -r --arg run "$run" '[.[] | select(.commit != $run) | .commit] | first // empty' <<<"$installs")
  fi
  [ -z "$prev" ] || printf '%s\n' "$prev"
}

# `conveyor.sh self-update versions [--limit 20] [--json]` (zero network calls).
selfupdate_versions() {
  local limit=20 as_json=0 pol pin_c='' mc='' dv='' ec='' running='' prev='' installs cached='null' out
  while [ $# -gt 0 ]; do
    case $1 in
      --limit)
        [ $# -ge 2 ] || { echo "conveyor: --limit requires an integer from 1 to 50" >&2; return 2; }
        [[ $2 =~ ^[1-9][0-9]?$ ]] && [ "$2" -ge 1 ] && [ "$2" -le 50 ] \
          || { echo "conveyor: --limit must be an integer from 1 to 50, got: $2" >&2; return 2; }
        limit=$2; shift 2 ;;
      --json) as_json=1; shift ;;
      *) echo "conveyor: unknown self-update versions option: $1" >&2; return 2 ;;
    esac
  done
  pol=$(selfupdate_policy) || return $?
  pin_c=$(jq -r '.pin.commit // ""' <<<"$pol")
  mc=$(machinecommit 2>/dev/null || :)
  dv=$(_su_default_ver)
  ec=$(enginecommit "$ENGINE" 2>/dev/null || :)
  if [ -n "$mc" ]; then running=$mc
  elif [ -n "${OWN:-}" ]; then running=$OWN
  elif [ -n "$ec" ]; then running=$ec
  elif [ -n "$dv" ]; then running=$dv
  elif [[ ${RAN:-} =~ ^[0-9a-f]{40}$ ]]; then running=$RAN
  fi
  installs=$(_su_local_installs)
  prev=$(_su_prev_commit "$running" "$installs")
  cached=$(_su_cache_read "$(_su_cache_path)") || cached=null
  out=$(jq -cn --arg run "$running" --arg prev "$prev" --arg pin "$pin_c" --arg dv "$dv" \
    --argjson lim "$limit" --argjson inst "$installs" --argjson ca "$cached" '
    (if ($ca | type) == "object" and $ca.channel == "releases" and ($ca.latest | type) == "object" then [$ca.latest] else [] end) as $rels |
    ($rels | map({(.commit): .}) | add // {}) as $rmap |
    ($inst | map(.commit)) as $lset |
    ($inst | map(
      ($rmap[.commit] // null) as $rel |
      {
        version: (if $rel != null then $rel.version else (.version // .commit[0:7]) end),
        commit: .commit,
        local: true,
        running: (.commit == $run),
        previous: (.commit == $prev),
        pinned: ($pin != "" and .commit == $pin),
        default: ($dv != "" and .commit == $dv),
        publishedAt: (if $rel != null then $rel.publishedAt else null end),
        url: (if $rel != null then $rel.url else null end),
        notes: (if $rel != null then $rel.notes else null end),
        _mtime: .mtimeNs
      }
    )) as $locals |
    ($rels | map(select(.commit as $c | $lset | index($c) == null) | {
      version: .version,
      commit: .commit,
      local: false,
      running: false,
      previous: false,
      pinned: ($pin != "" and .commit == $pin),
      default: ($dv != "" and .commit == $dv),
      publishedAt: .publishedAt,
      url: .url,
      notes: .notes,
      _mtime: -1
    })) as $remoteOnly |
    ($locals + $remoteOnly
      | sort_by((if .running then 0 elif .previous then 1 elif (.local | not) then 2 else 3 end), -._mtime, .commit)
      | map(del(._mtime))
      | .[:$lim]) as $list |
    {
      running: (if $run != "" then $run else null end),
      previous: (if $prev != "" then $prev else null end),
      limit: $lim,
      versions: $list
    }')
  if [ "$as_json" = 1 ]; then
    printf '%s\n' "$out"
    return 0
  fi
  jq -r '.versions[] | [
      .version,
      .commit[0:7],
      (if .local then "local" else "remote" end),
      (if .running then "running" else empty end),
      (if .previous then "previous" else empty end),
      (if .pinned then "pinned" else empty end),
      (if .default then "default" else empty end)
    ] | join(" ")' <<<"$out"
}
