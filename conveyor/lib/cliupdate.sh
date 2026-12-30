# SPDX-License-Identifier: Apache-2.0
# Engine CLI version monitor, service-PATH auto-detection, busy.sh guard, and detached host-locked updater.
# Sourced statically by commands/clis.sh. Reuses paths.sh, requires.sh, portable.sh, installsystemd.sh, busy.sh,
# hostlocal.sh, control.sh, pick.sh, and tests/cli-smoke.sh (via `conveyor.sh clis --smoke`).

CU_STATE=$MACH/cli-update.json
CU_LOCK=$MACH/cli-update.lock
CU_HIST=$MACH/cli-update-history.jsonl
# shellcheck disable=SC2034 # read by lib/cliupdateapply.sh, sourced beside this file
CU_LOG=$MACH/cli-update.log
CU_HIST_MAX=50
# shellcheck disable=SC2034 # read by lib/cliupdateapply.sh, sourced beside this file
CU_TAIL_MAX=4096
CU_CACHE_TTL=21600
CU_FORCE_COOLDOWN=60
# shellcheck disable=SC2034 # read by lib/cliupdateapply.sh, sourced beside this file
CU_UPDATE_TIMEOUT=300

_cu_now_utc() {
  TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T\n' "$EPOCHSECONDS"
}

_cu_cache_path() {
  printf '%s/conveyor/cli-versions.json\n' "${XDG_CACHE_HOME:-$HOME/.cache}"
}

_cu_no_symlink() { # <path> <label>
  local p=$1 label=$2
  if [ -L "$p" ]; then
    echo "conveyor: refusing symlink $label path: $p" >&2
    return 1
  fi
  if [ -e "$p" ] && [ ! -f "$p" ]; then
    echo "conveyor: refusing non-regular $label path: $p" >&2
    return 1
  fi
  return 0
}

_cu_quote_arg() { # <arg>
  local a=$1
  if [[ $a =~ ^[A-Za-z0-9_./:@%+=,-]+$ ]]; then
    printf '%s' "$a"
  else
    printf '%q' "$a"
  fi
}

_cu_format_cmd() { # <arg>...
  local out='' a
  for a in "$@"; do
    out+="${out:+ }$(_cu_quote_arg "$a")"
  done
  printf '%s' "$out"
}

CU_SANITIZE_PY='
import re
def cu_sanitize(text, max_bytes=0):
    text = (text or "").replace("\r\n", "\n").replace("\r", "")
    text = re.sub(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)", "", text)
    text = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", text)
    text = re.sub(r"\x1b[@-Z\\-_]", "", text)
    text = re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]", "", text)
    text = re.sub(r"([A-Za-z][A-Za-z0-9+.-]*://)[^/\s:@]+:[^/\s@]+@", r"\1[REDACTED]@", text)
    text = re.sub(r"(?i)(authorization\s*[:=]\s*(?:bearer|basic|token)\s+)\S+", r"\1[REDACTED]", text)
    text = re.sub(r"(?i)(\bbearer\s+)[A-Za-z0-9._~+/=-]+", r"\1[REDACTED]", text)
    text = re.sub(r"(?i)([?&](?:token|access_token|auth|auth_token|api_key|apikey|key|secret|password|sig|signature)=)[^&#\s\"'\''<>]+", r"\1[REDACTED]", text)
    text = re.sub(r"\b(?:gh[pousr]_[A-Za-z0-9_]{16,}|github_pat_[A-Za-z0-9_]{16,}|sk-[A-Za-z0-9_-]{16,})", "[REDACTED]", text)
    if max_bytes > 0:
        raw = text.encode("utf-8")
        if len(raw) > max_bytes:
            raw = raw[-max_bytes:]
            while raw and (raw[0] & 0xC0) == 0x80:
                raw = raw[1:]
        return raw.decode("utf-8")
    return text
'

_cu_sanitize_text() { # <max_bytes> (reads stdin)
  python3 -IS -c "$CU_SANITIZE_PY"'
import sys
sys.stdout.buffer.write(cu_sanitize(sys.stdin.buffer.read().decode("utf-8", "replace"), int(sys.argv[1])).encode("utf-8"))
' "$1"
}

# Strict allowlist reader for cli-versions.json. Returns 0 with normalized JSON, 1 if absent/invalid, 2 if symlink/non-regular.
_cu_cache_read() { # <path>
  local p=$1
  if [ -L "$p" ]; then
    echo "conveyor: refusing symlink cache path: $p" >&2
    return 2
  fi
  [ -e "$p" ] || return 1
  if [ ! -f "$p" ]; then
    echo "conveyor: refusing non-regular cache path: $p" >&2
    return 2
  fi
  jq -ce '
    def valid_entry:
      type == "object"
      and (keys - ["latest", "source", "error"] == [])
      and (.latest == null or (.latest | type == "string"))
      and (.source == null or (.source | type == "string"))
      and (.error == null or (.error | type == "string"));
    select(type == "object")
    | select((keys - ["checkedAt", "entries"] == []))
    | select((.checkedAt | type) == "string" and (.checkedAt | test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z")))
    | select((.entries | type) == "object")
    | select((.entries | keys - ["claude", "codex", "opencode", "antigravity"]) == [])
    | select(.entries | to_entries | all(.value | valid_entry))
    | {checkedAt, entries}
  ' "$p" 2>/dev/null
}

_cu_cache_write() { # <path> <json>
  local p=$1 json=$2 tmp=''
  _cu_no_symlink "$p" cache || return 1
  mkdir -p "${p%/*}" || return 1
  tmp=$(mktemp "${p}.XXXXXX") || return 1
  if printf '%s\n' "$json" > "$tmp" && mv -f "$tmp" "$p"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

_cu_state_write() { # <json>
  local tmp=''
  _cu_no_symlink "$CU_STATE" state || return 1
  mkdir -p "$MACH" || return 1
  tmp=$(mktemp "$CU_STATE.XXXXXX") || return 1
  if printf '%s\n' "$1" > "$tmp" && mv -f "$tmp" "$CU_STATE"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

_cu_lock_held() {
  [ -f "$CU_LOCK" ] && [ ! -L "$CU_LOCK" ] || return 1
  if ( flock -n 9 ) 9>>"$CU_LOCK" 2>/dev/null; then
    return 1
  fi
  return 0
}

_cu_state_read() {
  local raw='' locked=false
  if [ -L "$CU_STATE" ]; then
    echo "conveyor: refusing symlink state path: $CU_STATE" >&2
    return 2
  fi
  [ -f "$CU_STATE" ] || { printf 'null\n'; return 0; }
  raw=$(jq -ce 'select(type == "object")' "$CU_STATE" 2>/dev/null) || { printf 'null\n'; return 0; }
  _cu_lock_held && locked=true
  jq -cn --argjson s "$raw" --argjson lk "$locked" '
    ($s.state | IN("starting", "updating", "verifying")) as $active
    | $s + {stale: ($active and ($lk | not))}
  '
}

_cu_history_read() {
  if [ -L "$CU_HIST" ]; then
    echo "conveyor: refusing symlink history path: $CU_HIST" >&2
    return 2
  fi
  [ -e "$CU_HIST" ] || { printf '[]\n'; return 0; }
  if [ ! -f "$CU_HIST" ]; then
    echo "conveyor: refusing non-regular history path: $CU_HIST" >&2
    return 2
  fi
  # Read JSONL in Python rather than `jq -Rcs` to avoid jq 1.8's 4096-byte multibyte UTF-8 split bug.
  python3 -IS -c '
import json, sys
path, limit = sys.argv[1], int(sys.argv[2])
items = []
try:
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except ValueError:
                continue
            if isinstance(obj, dict):
                items.append(obj)
except OSError:
    items = []
items.reverse()
print(json.dumps(items[:limit], ensure_ascii=False, separators=(",", ":")))
' "$CU_HIST" "$CU_HIST_MAX" 2>/dev/null || printf '[]\n'
}

_cu_history_append() { # <json>
  local line tmp=''
  _cu_no_symlink "$CU_HIST" history || return 1
  mkdir -p "$MACH" || return 1
  line=$(jq -c . <<<"$1") || return 1
  tmp=$(mktemp "$CU_HIST.XXXXXX") || return 1
  if { [ -f "$CU_HIST" ] && cat "$CU_HIST"; printf '%s\n' "$line"; } | tail -n "$CU_HIST_MAX" > "$tmp" && mv -f "$tmp" "$CU_HIST"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# Resolves effective PATH from conveyor-machine service unit, Board service fallback, or caller PATH.
_cu_effective_path() {
  local os munit bunit p
  os=${CONVEYOR_HOST_OS:-$(uname -s)}
  if [ "$os" = Darwin ]; then
    munit="$HOME/Library/LaunchAgents/conveyor-machine.plist"
    bunit="$HOME/Library/LaunchAgents/com.conveyor.dashboard.plist"
  else
    munit="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/conveyor-machine.service"
    bunit="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/dashboard.service"
  fi
  if p=$(service_existing_path "$munit" "$os" 2>/dev/null) && [ -n "$p" ]; then
    CU_EFF_PATH=$p
    CU_PATH_SOURCE=machine-service
    return 0
  fi
  if p=$(service_existing_path "$bunit" "$os" 2>/dev/null) && [ -n "$p" ]; then
    CU_EFF_PATH=$p
    CU_PATH_SOURCE=board-service
    return 0
  fi
  CU_EFF_PATH=$(p_path; printf '%s' "$PATH")
  CU_PATH_SOURCE=caller
}

_cu_find_bin() { # <eff_path> <bin>
  local p=$1 bin=$2 d
  local -a dirs=()
  [ -n "$p" ] && [ -n "$bin" ] || return 1
  IFS=':' read -r -a dirs <<<"$p"
  for d in "${dirs[@]}"; do
    [ -n "$d" ] || continue
    while [ "$d" != / ] && [ "${d%/}" != "$d" ]; do d=${d%/}; done
    if [ -f "$d/$bin" ] && [ -x "$d/$bin" ]; then
      printf '%s/%s\n' "${d:-}" "$bin"
      return 0
    fi
  done
  return 1
}

_cu_version_of() { # <eff_path> <bin> <path>
  local eff=$1 bin=$2 path=$3 saved=$PATH
  [ -n "$path" ] || return 0
  PATH=$eff
  req_state "$bin"
  PATH=$saved
  printf '%s' "${REQ_VER:-}"
}

_cu_compat_json() { # <eff_path> <cli> <path> <ver>
  local eff=$1 cli=$2 path=$3 ver=$4 saved=$PATH below=false min_v=null min_r=null rec_min=null pulse_w=null msg rc
  case $cli in
    claude)
      min_v=$(jq -cn --arg v "$REQ_GUARDS_MIN" '$v')
      rec_min=$(jq -cn --arg v "$(req_min claude)" '$v')
      if [ -n "$path" ]; then
        PATH=$eff
        msg=$(req_guards 2>&1); rc=$?
        [ "$rc" = 0 ] || { below=true; min_r=$(jq -cn --arg m "$msg" '$m'); }
        msg=$(req_pulse 2>&1); rc=$?
        [ "$rc" = 0 ] || pulse_w=$(jq -cn --arg m "$msg" '$m')
        PATH=$saved
      fi ;;
    opencode)
      min_v='"2.0.0"'
      if [ -n "$path" ]; then
        PATH=$eff
        msg=$(ocmajor 2>&1); rc=$?
        [ "$rc" = 0 ] || { below=true; min_r=$(jq -cn --arg m "$msg" '$m'); }
        PATH=$saved
      fi ;;
  esac
  jq -cn --argjson b "$below" --argjson mv "$min_v" --argjson mr "$min_r" \
    --argjson rm "$rec_min" --argjson pw "$pulse_w" \
    '{belowMinimum: $b, minVersion: $mv, minReason: $mr, recommendedMin: $rm, pulseWarning: $pw}'
}

_cu_pkg_expected() { # <cli>
  case $1 in
    claude) printf '%s' '@anthropic-ai/claude-code' ;;
    codex) printf '%s' '@openai/codex' ;;
    opencode) printf '%s' '@opencode/cli' ;;
    *) printf '' ;;
  esac
}

_cu_pkg_name_from_root() { # <cli> <nm_dir> <path_pkg>
  local cli=$1 nm_dir=$2 path_pkg=$3 exp pj='' name=''
  exp=$(_cu_pkg_expected "$cli")
  pj="$nm_dir/$path_pkg/package.json"
  if [ -f "$pj" ] && [ ! -L "$pj" ]; then
    name=$(jq -r '.name | strings' "$pj" 2>/dev/null || :)
  fi
  if [ -n "$exp" ]; then
    [ "$path_pkg" = "$exp" ] || return 1
    [ -z "$name" ] || [ "$name" = "$exp" ] || return 1
    printf '%s' "$exp"
    return 0
  fi
  [ -n "$name" ] || name=$path_pkg
  [[ $name =~ ^(@[a-z0-9._-]+/)?[a-z0-9._-]+$ ]] || return 1
  printf '%s' "$name"
}

_cu_in_home() { # <path>
  local h=${HOME:-} hr='' p=${1:-}
  [ -n "$h" ] && [ -n "$p" ] || return 1
  h=${h%/}
  [ -n "$h" ] || return 1
  [[ $p == "$h" || $p == "$h/"* ]] && return 0
  hr=$(p_realpath "$h")
  hr=${hr%/}
  [ -n "$hr" ] && [[ $p == "$hr" || $p == "$hr/"* ]]
}

_cu_reset_detect() {
  CU_METHOD=manual
  CU_CAN_UPDATE=false
  CU_PREFIX=''
  CU_PKG=''
  CU_BREW_NAME=''
  CU_BREW_KIND=''
  CU_MANUAL_REASON=''
  CU_MANUAL_CMD=''
  CU_UPD_CMD=()
  CU_UPD_ENV=()
}

_cu_detect_brew() { # <eff_path> <path> <real_path>
  local eff=$1 path=$2 rp=$3 prefix='' kind='' name='' brew_bin='' check_dir=''
  if [[ $rp =~ ^(.*)/Cellar/([^/]+)/ ]]; then
    prefix=${BASH_REMATCH[1]}; kind=formula; name=${BASH_REMATCH[2]}
  elif [[ $rp =~ ^(.*)/Caskroom/([^/]+)/ ]]; then
    prefix=${BASH_REMATCH[1]}; kind=cask; name=${BASH_REMATCH[2]}
  else
    return 1
  fi
  CU_BREW_NAME=$name
  CU_BREW_KIND=$kind
  CU_PREFIX=$prefix
  if [ -x "$prefix/bin/brew" ]; then
    brew_bin="$prefix/bin/brew"
  else
    brew_bin=$(_cu_find_bin "$eff" brew) || brew_bin=''
  fi
  if [ "$kind" = cask ]; then check_dir="$prefix/Caskroom"; else check_dir="$prefix/Cellar"; fi
  if [ -z "$brew_bin" ]; then
    CU_METHOD=manual
    CU_MANUAL_REASON="brew executable not found for Homebrew prefix $prefix"
    CU_MANUAL_CMD="brew upgrade $name"
    return 0
  fi
  if [ -w "$prefix" ] && [ -w "$check_dir" ] && [ -w "${path%/*}" ]; then
    CU_METHOD=brew
    CU_CAN_UPDATE=true
    CU_UPD_CMD=("$brew_bin" upgrade "$name")
  else
    CU_METHOD=manual
    if _cu_in_home "$prefix"; then
      CU_MANUAL_REASON="Homebrew prefix $prefix is not writable"
    else
      CU_MANUAL_REASON="Homebrew prefix $prefix is not writable without sudo"
    fi
    CU_MANUAL_CMD=$(_cu_format_cmd "$brew_bin" upgrade "$name")
  fi
  return 0
}

_cu_detect_pnpm() { # <eff_path> <cli> <path> <real_path>
  local eff=$1 cli=$2 path=$3 rp=$4 home='' layout='' gdir='' nm_dir='' raw_pkg='' pkg='' pnpm_bin='' first='' shim='' re=''
  if [[ $rp =~ ^(.*)/global/([^/]+)/\.pnpm/.*/node_modules/(@[^/]+/[^/]+|[^/]+)(/.*)?$ ]]; then
    home=${BASH_REMATCH[1]}; layout=${BASH_REMATCH[2]}; raw_pkg=${BASH_REMATCH[3]}
  elif [[ $rp =~ ^(.*)/global/([^/]+)/node_modules/(@[^/]+/[^/]+|[^/]+)(/.*)?$ ]]; then
    home=${BASH_REMATCH[1]}; layout=${BASH_REMATCH[2]}; raw_pkg=${BASH_REMATCH[3]}
  elif [ -f "$rp" ] && IFS= read -r first <"$rp" 2>/dev/null && [[ $first == '#!'* ]]; then
    # Real pnpm global installs write a shell shim at $PNPM_HOME/<bin> referencing global/<layout>/(.pnpm/.../)?node_modules/<pkg>.
    shim=$(head -c 65536 "$rp" 2>/dev/null | tr '\0' ' ') || shim=''
    re='global/([^/[:space:]"'"'"']+)/(\.pnpm/[^[:space:]"'"'"']*/)?node_modules/(@[^/[:space:]"'"'"']+/[^/[:space:]"'"'"']+|[^/[:space:]"'"'"']+)(/|["'"'"'[:space:]]|$)'
    if [[ $shim =~ $re ]] && [ -d "${rp%/*}/global/${BASH_REMATCH[1]}" ]; then
      home=${rp%/*}; layout=${BASH_REMATCH[1]}; raw_pkg=${BASH_REMATCH[3]}
    else
      return 1
    fi
  else
    return 1
  fi
  # pnpm appends the layout folder (e.g. 5) to --global-dir itself, so pass <home>/global, not <home>/global/<layout>.
  gdir="$home/global"
  nm_dir="$gdir/$layout/node_modules"
  pkg=$(_cu_pkg_name_from_root "$cli" "$nm_dir" "$raw_pkg") || {
    CU_METHOD=manual
    CU_MANUAL_REASON="could not derive pnpm package from binary path"
    return 0
  }
  CU_PREFIX=$gdir
  CU_PKG=$pkg
  pnpm_bin=$(_cu_find_bin "$eff" pnpm) || pnpm_bin=''
  if [ -z "$pnpm_bin" ] && [ -x "$home/pnpm" ]; then pnpm_bin="$home/pnpm"; fi
  if [ -z "$pnpm_bin" ]; then
    CU_METHOD=manual
    CU_MANUAL_REASON="pnpm not found on effective PATH"
    CU_MANUAL_CMD="PNPM_HOME=$(_cu_quote_arg "$home") pnpm add -g --global-dir $(_cu_quote_arg "$gdir") ${pkg}@latest"
    return 0
  fi
  if [ -d "$gdir" ] && [ -w "$gdir" ] && [ -d "$gdir/$layout" ] && [ -w "$gdir/$layout" ] && [ -w "${path%/*}" ]; then
    CU_METHOD=pnpm
    CU_CAN_UPDATE=true
    CU_UPD_ENV=("PNPM_HOME=$home")
    CU_UPD_CMD=("$pnpm_bin" add -g --global-dir "$gdir" "${pkg}@latest")
  else
    CU_METHOD=manual
    if _cu_in_home "$gdir"; then
      CU_MANUAL_REASON="pnpm global dir $gdir is not writable"
      CU_MANUAL_CMD="PNPM_HOME=$(_cu_quote_arg "$home") $(_cu_format_cmd "$pnpm_bin" add -g --global-dir "$gdir" "${pkg}@latest")"
    else
      CU_MANUAL_REASON="pnpm global dir $gdir is not writable without sudo"
      CU_MANUAL_CMD="sudo env PNPM_HOME=$(_cu_quote_arg "$home") $(_cu_format_cmd "$pnpm_bin" add -g --global-dir "$gdir" "${pkg}@latest")"
    fi
  fi
  return 0
}

_cu_detect_bun() { # <eff_path> <cli> <path> <real_path>
  local eff=$1 cli=$2 path=$3 rp=$4 root='' gdir='' nm_dir='' raw_pkg='' pkg='' bun_bin=''
  if [[ $rp =~ ^(.*)/install/global/node_modules/(@[^/]+/[^/]+|[^/]+)(/.*)?$ ]]; then
    root=${BASH_REMATCH[1]}; gdir="$root/install/global"; nm_dir="$gdir/node_modules"; raw_pkg=${BASH_REMATCH[2]}
  else
    return 1
  fi
  pkg=$(_cu_pkg_name_from_root "$cli" "$nm_dir" "$raw_pkg") || {
    CU_METHOD=manual
    CU_MANUAL_REASON="could not derive bun package from binary path"
    return 0
  }
  CU_PREFIX=$root
  CU_PKG=$pkg
  bun_bin=$(_cu_find_bin "$eff" bun) || bun_bin=''
  if [ -z "$bun_bin" ] && [ -x "$root/bin/bun" ]; then bun_bin="$root/bin/bun"; fi
  if [ -z "$bun_bin" ]; then
    CU_METHOD=manual
    CU_MANUAL_REASON="bun not found on effective PATH"
    CU_MANUAL_CMD="BUN_INSTALL=$(_cu_quote_arg "$root") bun add -g ${pkg}@latest"
    return 0
  fi
  if [ -d "$gdir" ] && [ -w "$gdir" ] && [ -w "${path%/*}" ]; then
    CU_METHOD=bun
    CU_CAN_UPDATE=true
    CU_UPD_ENV=("BUN_INSTALL=$root")
    CU_UPD_CMD=("$bun_bin" add -g "${pkg}@latest")
  else
    CU_METHOD=manual
    if _cu_in_home "$gdir"; then
      CU_MANUAL_REASON="bun global dir $gdir is not writable"
      CU_MANUAL_CMD="BUN_INSTALL=$(_cu_quote_arg "$root") $(_cu_format_cmd "$bun_bin" add -g "${pkg}@latest")"
    else
      CU_MANUAL_REASON="bun global dir $gdir is not writable without sudo"
      CU_MANUAL_CMD="sudo env BUN_INSTALL=$(_cu_quote_arg "$root") $(_cu_format_cmd "$bun_bin" add -g "${pkg}@latest")"
    fi
  fi
  return 0
}

_cu_detect_npm() { # <eff_path> <cli> <path> <real_path>
  local eff=$1 cli=$2 path=$3 rp=$4 prefix='' nm_dir='' raw_pkg='' pkg='' npm_bin=''
  if [[ $rp =~ ^(.*)/lib/node_modules/(@[^/]+/[^/]+|[^/]+)(/.*)?$ ]]; then
    prefix=${BASH_REMATCH[1]}; nm_dir="$prefix/lib/node_modules"; raw_pkg=${BASH_REMATCH[2]}
  else
    return 1
  fi
  if [ -z "$prefix" ] || [ ! -d "$prefix" ]; then
    CU_METHOD=manual
    CU_MANUAL_REASON="could not derive global npm prefix from binary path"
    return 0
  fi
  pkg=$(_cu_pkg_name_from_root "$cli" "$nm_dir" "$raw_pkg") || {
    CU_METHOD=manual
    CU_MANUAL_REASON="could not derive global npm package from binary path"
    return 0
  }
  CU_PREFIX=$prefix
  CU_PKG=$pkg
  npm_bin=$(_cu_find_bin "$eff" npm) || npm_bin=''
  if [ -z "$npm_bin" ] && [ -x "$prefix/bin/npm" ]; then npm_bin="$prefix/bin/npm"; fi
  if [ -z "$npm_bin" ]; then
    CU_METHOD=manual
    CU_MANUAL_REASON="npm not found on effective PATH"
    CU_MANUAL_CMD="NPM_CONFIG_PREFIX=$(_cu_quote_arg "$prefix") npm install -g --prefix $(_cu_quote_arg "$prefix") ${pkg}@latest"
    return 0
  fi
  if [ -d "$nm_dir" ] && [ -w "$nm_dir" ] && [ -w "${path%/*}" ]; then
    CU_METHOD=npm
    CU_CAN_UPDATE=true
    # shellcheck disable=SC2034 # read by lib/cliupdateapply.sh, sourced beside this file
    CU_UPD_ENV=("NPM_CONFIG_PREFIX=$prefix")
    CU_UPD_CMD=("$npm_bin" install -g --prefix "$prefix" "${pkg}@latest")
  else
    CU_METHOD=manual
    if _cu_in_home "$prefix"; then
      CU_MANUAL_REASON="npm prefix $prefix is not writable"
      CU_MANUAL_CMD="NPM_CONFIG_PREFIX=$(_cu_quote_arg "$prefix") $(_cu_format_cmd "$npm_bin" install -g --prefix "$prefix" "${pkg}@latest")"
    else
      CU_MANUAL_REASON="npm prefix $prefix is not writable without sudo"
      CU_MANUAL_CMD="sudo env NPM_CONFIG_PREFIX=$(_cu_quote_arg "$prefix") $(_cu_format_cmd "$npm_bin" install -g --prefix "$prefix" "${pkg}@latest")"
    fi
  fi
  return 0
}

_cu_detect_ospkg() { # <path> <real_path>
  local path=$1 rp=$2 out='' pkg=''
  [ "${CONVEYOR_HOST_OS:-$(uname -s)}" != Darwin ] || return 1
  if command -v dpkg >/dev/null 2>&1; then
    out=$(timeout -k 1 5 dpkg -S "$rp" 2>/dev/null || timeout -k 1 5 dpkg -S "$path" 2>/dev/null) || out=''
    if [[ $out =~ ^([a-z0-9][a-z0-9+.-]*)(:[a-z0-9-]+)?:[[:space:]] ]]; then
      pkg=${BASH_REMATCH[1]}
      CU_METHOD=manual
      CU_MANUAL_REASON="managed by system package manager (dpkg: $pkg)"
      CU_MANUAL_CMD="sudo apt-get update && sudo apt-get install --only-upgrade $pkg"
      return 0
    fi
  fi
  if command -v rpm >/dev/null 2>&1; then
    out=$(timeout -k 1 5 rpm -qf --queryformat '%{NAME}\n' "$rp" 2>/dev/null || :)
    if [[ $out =~ ^[A-Za-z0-9._+-]+$ ]]; then
      CU_METHOD=manual
      CU_MANUAL_REASON="managed by system package manager (rpm: $out)"
      CU_MANUAL_CMD="sudo dnf upgrade $out"
      return 0
    fi
  fi
  return 1
}

_cu_detect_native() { # <eff_path> <cli> <bin> <path> <real_path>
  local eff=$1 cli=$2 bin=$3 path=$4 rp=$5 sub='' help='' saved=$PATH wdir='' writable=0
  case $cli in
    claude) sub=update ;;
    codex)
      if [[ $rp =~ ^(.*)/\.codex/packages/standalone/ ]]; then
        wdir="${BASH_REMATCH[1]}/.codex/packages/standalone"
        PATH=$eff
        help=$(timeout -k 1 10 "$path" --help </dev/null 2>&1) || help=''
        PATH=$saved
        if [[ $help =~ (^|$'\n')[[:space:]]*(update)([[:space:],]|$) ]]; then
          sub=${BASH_REMATCH[2]}
        fi
      fi ;;
    opencode) sub=upgrade ;;
    antigravity)
      PATH=$eff
      help=$(timeout -k 1 10 "$path" --help </dev/null 2>&1) || help=''
      PATH=$saved
      if [[ $help =~ (^|$'\n')[[:space:]]*(update|upgrade)([[:space:],]|$) ]]; then
        sub=${BASH_REMATCH[2]}
      fi ;;
  esac
  if [ -z "$sub" ]; then
    CU_METHOD=manual
    CU_MANUAL_REASON="no supported updater or package manager detected for $bin"
    CU_MANUAL_CMD=''
    return 0
  fi
  if [ "$cli" = claude ] && [[ $rp =~ ^(.*)/versions/[^/]+(/.*)?$ ]]; then
    wdir="${BASH_REMATCH[1]}/versions"
    [ -w "$wdir" ] && [ -w "${path%/*}" ] && writable=1
  elif [ "$cli" = codex ] && [ -n "$wdir" ]; then
    [ -w "$wdir" ] && writable=1
  else
    [ -w "${rp%/*}" ] && writable=1
  fi
  if [ "$writable" = 1 ]; then
    CU_METHOD=native
    CU_CAN_UPDATE=true
    # shellcheck disable=SC2034 # read by lib/cliupdateapply.sh, sourced beside this file
    CU_UPD_CMD=("$path" "$sub")
  elif _cu_in_home "$rp"; then
    CU_METHOD=manual
    CU_MANUAL_REASON="install directory is not writable"
    CU_MANUAL_CMD=$(_cu_format_cmd "$path" "$sub")
  else
    CU_METHOD=manual
    CU_MANUAL_REASON="install directory is not writable without sudo"
    CU_MANUAL_CMD="sudo $(_cu_format_cmd "$path" "$sub")"
  fi
}

_cu_detect_install() { # <eff_path> <cli> <bin> <path> <real_path>
  local eff=$1 cli=$2 bin=$3 path=$4 rp=$5
  _cu_reset_detect
  if [ -z "$path" ]; then
    CU_MANUAL_REASON="not installed on effective service PATH"
    return 0
  fi
  _cu_detect_brew "$eff" "$path" "$rp" && return 0
  _cu_detect_pnpm "$eff" "$cli" "$path" "$rp" && return 0
  _cu_detect_bun "$eff" "$cli" "$path" "$rp" && return 0
  _cu_detect_npm "$eff" "$cli" "$path" "$rp" && return 0
  # Reject unrecognized node_modules layouts (e.g. Yarn global, node_modules/.bin) instead of misclassifying as native.
  if [[ $rp == */node_modules/* ]]; then
    CU_METHOD=manual
    CU_MANUAL_REASON="could not derive global package manager prefix from binary path"
    return 0
  fi
  _cu_detect_ospkg "$path" "$rp" && return 0
  _cu_detect_native "$eff" "$cli" "$bin" "$path" "$rp"
}

_cu_upstream_fetch_one() { # <cli> <method> <pkg> <brew_kind> <brew_name> [prev_latest] [prev_source]
  local cli=$1 method=$2 pkg=$3 bkind=$4 bname=$5 prev_latest=${6:-} prev_src=${7:-} url='' src='' jqf='' body='' ver=''
  if [ "$method" = brew ] && [ -n "$bname" ]; then
    if [ "$bkind" = cask ]; then
      url="https://formulae.brew.sh/api/cask/${bname}.json"
      src="homebrew-cask"
      jqf='.version | strings | split(",")[0] | ltrimstr("v")'
    else
      url="https://formulae.brew.sh/api/formula/${bname}.json"
      src="homebrew-formula"
      jqf='.versions.stable | strings | ltrimstr("v")'
    fi
  elif [ -n "$(_cu_pkg_expected "$cli")" ]; then
    pkg=$(_cu_pkg_expected "$cli")
    url="https://registry.npmjs.org/${pkg}/latest"
    src="npm"
    jqf='.version | strings | ltrimstr("v")'
  elif [ "$cli" = antigravity ] && [ -n "$pkg" ]; then
    url="https://registry.npmjs.org/${pkg}/latest"
    src="npm"
    jqf='.version | strings | ltrimstr("v")'
  else
    printf '{"latest":null,"source":null,"error":null}\n'
    return 0
  fi
  if ! body=$(curl -fsSL --max-time 10 "$url" 2>/dev/null); then
    jq -cn --arg v "$prev_latest" --arg s "${src:-$prev_src}" \
      '{latest: (if $v == "" then null else $v end), source: (if $s == "" then null else $s end), error: "upstream lookup failed"}'
    return 0
  fi
  ver=$(jq -r "$jqf" <<<"$body" 2>/dev/null) || ver=''
  ver=${ver%%$'\n'*}
  if [[ ! $ver =~ ^[0-9][0-9]*(\.[0-9][0-9]*)*(-[0-9A-Za-z.-]+)?$ ]]; then
    jq -cn --arg v "$prev_latest" --arg s "${src:-$prev_src}" \
      '{latest: (if $v == "" then null else $v end), source: (if $s == "" then null else $s end), error: "invalid version from upstream"}'
    return 0
  fi
  jq -cn --arg v "$ver" --arg s "$src" '{latest: $v, source: $s, error: null}'
}

# Resolves .live records for open cards using MODELCAT's cliof() so MODELCAT stays the single source of truth.
_cu_live_clis() { # <all_procs> <recs> <host_clis>
  local all=$1 recs=$2 host_clis=$3 proj card cdir lf lf_json live_in='[]' clis_arr
  while IFS=$'\t' read -r proj card cdir; do
    lf="$cdir/$card.live"
    [ -f "$lf" ] && [ ! -L "$lf" ] || continue
    lf_json=$(jq -ce --arg p "$proj" --arg c "$card" '
      select(type == "object")
      | {project: $p, card: $c,
         seatCli: (if (.seatCli | type) == "string" then .seatCli else null end),
         model: (if (.model | type) == "string" then .model else null end),
         step: (if (.step | type) == "string" then .step else null end)}
    ' "$lf" 2>/dev/null) || continue
    live_in=$(jq -c --argjson x "$lf_json" '. + [$x]' <<<"$live_in")
  done < <(jq -r --argjson recs "$recs" '
    ($recs | map({key: .repo, value: .cards}) | from_entries) as $cd
    | [.[] | select(.card != null and .closed == false) | {project, card}] | unique[]
    | select($cd[.project] != null)
    | [.project, .card, $cd[.project]] | @tsv
  ' <<<"$all" 2>/dev/null)
  [ "$live_in" != '[]' ] || { printf '[]\n'; return 0; }
  clis_arr=$(jq -Rsc 'split(" ") | map(gsub("\n"; "") | select(. != ""))' <<<"$CLINAMES")
  jq -c --argjson h "$host_clis" --argjson valid "$clis_arr" "$MODELCAT"'
    map(. + {cli: (
      if (.seatCli | type) == "string" and (.seatCli as $s | $valid | index($s)) != null then .seatCli
      elif (.model | type) == "string" and .model != "" then .model as $m | ($h | cliof($m))
      else null end
    )})
  ' <<<"$live_in"
}

_cu_busy_match() { # <cli_paths> <all_procs> <live_clis> <is_remote:0|1>
  # Pass JSON payloads on stdin (NUL-delimited) so large process tables never hit MAX_ARG_STRLEN.
  printf '%s\0%s\0%s\0' "$1" "$2" "$3" | python3 -IS -c "$CU_SANITIZE_PY"'
import json, os, sys
parts = sys.stdin.buffer.read().split(b"\x00", 3)
cli_paths, procs, live_list = (json.loads(parts[i]) for i in range(3))
is_remote = sys.argv[1] == "1"
by_cli = {k: {"busyCards": [], "busyProcesses": []} for k in cli_paths}
live_by_key = {(x["project"], x["card"]): x for x in live_list if isinstance(x, dict) and x.get("project") and x.get("card")}
seen_card_cli, rp_cache = set(), {}

def rp(p):
    if p not in rp_cache:
        rp_cache[p] = os.path.realpath(p)
    return rp_cache[p]

def target_exe(cmd):
    parts = (cmd or "").split()
    if not parts: return []
    out, base = [parts[0]], os.path.basename(parts[0])
    i = 1
    if base == "env":
        while i < len(parts) and (parts[i].startswith("-") or ("=" in parts[i] and not parts[i].startswith("/"))): i += 1
        if i < len(parts):
            out.append(parts[i]); base = os.path.basename(parts[i]); i += 1
    if base in ("sh", "bash", "dash", "zsh"):
        while i < len(parts) and parts[i].startswith("-"): i += 1
        if i < len(parts): out.append(parts[i])
    return out

def proc_role(cmd):
    low = (cmd or "").lower()
    if "foreman" in low: return "foreman"
    if "research" in low or "fast-lane" in low or "lane/" in low: return "lane"
    if "terminal" in low or "tmux" in low: return "terminal"
    return "session"

def add_busy_card(cli, proj, card, p, live):
    key = (cli, proj, card)
    if cli in by_cli and key not in seen_card_cli:
        seen_card_cli.add(key)
        model = live.get("model") if isinstance(live, dict) else None
        step = p.get("step") or (live.get("step") if isinstance(live, dict) else None)
        by_cli[cli]["busyCards"].append({"project": proj, "card": card, "issue": p.get("issue"),
            "step": step, "model": model if isinstance(model, str) else None})

def match_clis(cmd):
    matched = set()
    for ex in target_exe(cmd):
        ex_base, ex_rp = os.path.basename(ex), (rp(ex) if ex.startswith("/") else "")
        for cli, info in cli_paths.items():
            if cli in matched:
                continue
            b, cp, crp = info.get("bin") or cli, info.get("path") or "", info.get("realPath") or ""
            if ex_base == b or (cp and ex == cp) or (crp and ex_rp and ex_rp == crp):
                matched.add(cli)
    return matched

if not is_remote:
    for p in procs:
        card, proj = p.get("card"), p.get("project")
        if not card or p.get("closed") is not False:
            continue
        live = live_by_key.get((proj, card), {})
        cli = live.get("cli")
        if cli in by_cli:
            add_busy_card(cli, proj, card, p, live)

for p in procs:
    cmd = p.get("command") or ""
    card, proj = p.get("card"), p.get("project")
    if card is not None:
        if not is_remote and p.get("closed") is False:
            live = live_by_key.get((proj, card), {})
            for cli in match_clis(cmd):
                add_busy_card(cli, proj, card, p, live)
        continue
    clean_cmd = cu_sanitize(cmd.replace("\n", " ").replace("\r", " ").replace("\t", " "))[:200]
    role = proc_role(cmd)
    for cli in match_clis(cmd):
        by_cli[cli]["busyProcesses"].append({"pid": p.get("pid"), "command": clean_cmd, "role": role})

print(json.dumps({"busyUnknown": False, "byCli": by_cli}, separators=(",", ":")))
' "$4"
}

_cu_busy_scan() { # <cli_paths_json>
  local cli_paths=$1 hrc=0 table='' all='' recs='[]' host_clis='{}' live_clis='[]'
  declare -F host_is_remote >/dev/null || { echo '{"busyUnknown":true,"byCli":{}}'; return 0; }
  host_is_remote "$HOST" >/dev/null 2>&1 || hrc=$?
  [ "$hrc" != 2 ] || { echo '{"busyUnknown":true,"byCli":{}}'; return 0; }
  table=$(busy_table 0 2>/dev/null) && [ -n "$table" ] || { echo '{"busyUnknown":true,"byCli":{}}'; return 0; }
  if [ "$hrc" = 0 ]; then
    all=$(busy_procs '[]' "$$" <<<"$table" 2>/dev/null) && jq -e 'type == "array"' <<<"$all" >/dev/null 2>&1 \
      || { echo '{"busyUnknown":true,"byCli":{}}'; return 0; }
  else
    all=$(busy_read <<<"$table" 2>/dev/null) && jq -e 'type == "array"' <<<"$all" >/dev/null 2>&1 \
      || { echo '{"busyUnknown":true,"byCli":{}}'; return 0; }
    recs=$(busy_recs 2>/dev/null) && jq -e 'type == "array"' <<<"$recs" >/dev/null 2>&1 || recs='[]'
    if [ -f "$CLIS" ] && [ ! -L "$CLIS" ]; then
      host_clis=$(jq -c '.clis // {}' "$CLIS" 2>/dev/null) || host_clis='{}'
    fi
    live_clis=$(_cu_live_clis "$all" "$recs" "$host_clis") || { echo '{"busyUnknown":true,"byCli":{}}'; return; }
  fi
  _cu_busy_match "$cli_paths" "$all" "$live_clis" "$([ "$hrc" = 0 ] && echo 1 || echo 0)" 2>/dev/null \
    || echo '{"busyUnknown":true,"byCli":{}}'
}

_cu_row_state() { # <updating:0|1> <path> <ver> <latest> <below:true|false>
  local upd=$1 path=$2 ver=$3 latest=$4 below=$5
  [ "$upd" != 1 ] || { printf 'updating'; return 0; }
  [ -n "$path" ] || { printf 'not-installed'; return 0; }
  [ "$below" != true ] || { printf 'below-minimum'; return 0; }
  [ -n "$latest" ] && [ -n "$ver" ] || { printf 'latest-unknown'; return 0; }
  if req_vge "$latest" "$ver" && ! req_vge "$ver" "$latest"; then
    printf 'update-available'
  else
    printf 'up-to-date'
  fi
}

_cu_collect_all() { # <do_fetch:0|1> <force:0|1>
  local do_fetch=$1 force=$2 cache_path cached='' cache_rc=0 checked_at='' entries='{}'
  local cache_hit=false cooldown=false cooldown_s=0 age=0
  local cli bin path rp ver compat below latest src lerr upd_flag=0 state
  local worker='null' history='[]' busy='{}' busy_unknown=false cli_paths='{}' rows='{}'
  local -A c_bin=() c_path=() c_rp=() c_ver=() c_compat=() c_method=() c_can=() c_prefix=() c_pkg=() c_bname=() c_bkind=() c_mreason=() c_mcmd=()
  _cu_effective_path
  cache_path=$(_cu_cache_path)
  cached=$(_cu_cache_read "$cache_path") || cache_rc=$?
  [ "$cache_rc" != 2 ] || return 1
  if [ "$cache_rc" = 0 ] && [ -n "$cached" ]; then
    checked_at=$(jq -r '.checkedAt' <<<"$cached")
    entries=$(jq -c '.entries' <<<"$cached")
  fi
  for cli in $CLINAMES; do
    bin=${CLIBIN[$cli]:-$cli}
    path=$(_cu_find_bin "$CU_EFF_PATH" "$bin") || path=''
    rp=''; [ -z "$path" ] || rp=$(p_realpath "$path")
    ver=$(_cu_version_of "$CU_EFF_PATH" "$bin" "$path")
    compat=$(_cu_compat_json "$CU_EFF_PATH" "$cli" "$path" "$ver")
    _cu_detect_install "$CU_EFF_PATH" "$cli" "$bin" "$path" "$rp"
    c_bin[$cli]=$bin; c_path[$cli]=$path; c_rp[$cli]=$rp; c_ver[$cli]=$ver; c_compat[$cli]=$compat
    c_method[$cli]=$CU_METHOD; c_can[$cli]=$CU_CAN_UPDATE; c_prefix[$cli]=$CU_PREFIX; c_pkg[$cli]=$CU_PKG
    c_bname[$cli]=$CU_BREW_NAME; c_bkind[$cli]=$CU_BREW_KIND; c_mreason[$cli]=$CU_MANUAL_REASON; c_mcmd[$cli]=$CU_MANUAL_CMD
    cli_paths=$(jq -c --arg c "$cli" --arg b "$bin" --arg p "$path" --arg r "$rp" \
      '.[$c] = {bin: $b, path: $p, realPath: $r}' <<<"$cli_paths")
  done
  if [ "$do_fetch" = 1 ]; then
    local need_fetch=1
    if [ -n "$checked_at" ]; then
      age=$(jq -rn --arg t "$checked_at" --argjson n "$EPOCHSECONDS" '$n - ($t | fromdate? // ($n + 1))')
      if [ "$age" -ge 0 ] && [ "$force" = 1 ] && [ "$age" -lt "$CU_FORCE_COOLDOWN" ]; then
        need_fetch=0; cache_hit=true; cooldown=true; cooldown_s=$((CU_FORCE_COOLDOWN - age))
      elif [ "$age" -ge 0 ] && [ "$force" = 0 ] && [ "$age" -lt "$CU_CACHE_TTL" ]; then
        need_fetch=0; cache_hit=true
      fi
    fi
    if [ "$need_fetch" = 1 ]; then
      local new_entries='{}' one prev_l='' prev_s=''
      for cli in $CLINAMES; do
        prev_l=$(jq -r --arg c "$cli" '.[$c].latest // ""' <<<"$entries")
        prev_s=$(jq -r --arg c "$cli" '.[$c].source // ""' <<<"$entries")
        one=$(_cu_upstream_fetch_one "$cli" "${c_method[$cli]}" "${c_pkg[$cli]}" "${c_bkind[$cli]}" "${c_bname[$cli]}" "$prev_l" "$prev_s")
        new_entries=$(jq -c --arg c "$cli" --argjson e "$one" '.[$c] = $e' <<<"$new_entries")
      done
      checked_at=$(_cu_now_utc)
      entries=$new_entries
      _cu_cache_write "$cache_path" "$(jq -cn --arg t "$checked_at" --argjson e "$entries" '{checkedAt: $t, entries: $e}')" || return 1
    fi
  fi
  worker=$(_cu_state_read) || return 1
  history=$(_cu_history_read) || return 1
  busy=$(_cu_busy_scan "$cli_paths")
  busy_unknown=$(jq -r '.busyUnknown' <<<"$busy")
  local w_active='' w_cli=''
  w_active=$(jq -r 'if . != null and (.stale | not) and (.state | IN("starting", "updating", "verifying")) then .cli else "" end' <<<"$worker")
  w_cli=$w_active
  for cli in $CLINAMES; do
    latest=$(jq -r --arg c "$cli" '.[$c].latest // ""' <<<"$entries")
    src=$(jq -r --arg c "$cli" '.[$c].source // ""' <<<"$entries")
    lerr=$(jq -r --arg c "$cli" '.[$c].error // ""' <<<"$entries")
    below=$(jq -r '.belowMinimum' <<<"${c_compat[$cli]}")
    upd_flag=0; [ "$w_cli" != "$cli" ] || upd_flag=1
    state=$(_cu_row_state "$upd_flag" "${c_path[$cli]}" "${c_ver[$cli]}" "$latest" "$below")
    rows=$(jq -c --arg c "$cli" --arg b "${c_bin[$cli]}" --arg p "${c_path[$cli]}" --arg rp "${c_rp[$cli]}" \
      --arg ps "$CU_PATH_SOURCE" --arg v "${c_ver[$cli]}" --arg l "$latest" --arg ls "$src" --arg le "$lerr" \
      --arg st "$state" --argjson cp "${c_compat[$cli]}" --arg m "${c_method[$cli]}" --argjson cu "${c_can[$cli]}" \
      --arg px "${c_prefix[$cli]}" --arg pk "${c_pkg[$cli]}" --arg mr "${c_mreason[$cli]}" --arg mc "${c_mcmd[$cli]}" \
      --argjson bc "$(jq -c --arg c "$cli" '.byCli[$c].busyCards // []' <<<"$busy")" \
      --argjson bp "$(jq -c --arg c "$cli" '.byCli[$c].busyProcesses // []' <<<"$busy")" '
      def sorn: if . == "" then null else . end;
      .[$c] = {
        cli: $c, bin: $b, path: ($p | sorn), realPath: ($rp | sorn), pathSource: $ps,
        version: ($v | sorn), latest: ($l | sorn), latestSource: ($ls | sorn), latestError: ($le | sorn),
        state: $st, belowMinimum: $cp.belowMinimum, minVersion: $cp.minVersion, minReason: $cp.minReason,
        recommendedMin: $cp.recommendedMin, pulseWarning: $cp.pulseWarning,
        method: $m, canUpdate: $cu, prefix: ($px | sorn), package: ($pk | sorn),
        manualReason: ($mr | sorn), manualCommand: ($mc | sorn),
        busyCards: $bc, busyProcesses: $bp
      }' <<<"$rows")
  done
  jq -cn --arg ca "$checked_at" --arg ps "$CU_PATH_SOURCE" --arg ep "$CU_EFF_PATH" \
    --argjson ch "$cache_hit" --argjson cd "$cooldown" --argjson cs "$cooldown_s" \
    --argjson df "$([ "$do_fetch" = 1 ] && echo true || echo false)" \
    --argjson bu "$busy_unknown" --argjson clis "$rows" --argjson w "$worker" --argjson h "$history" '
    {checkedAt: (if $ca == "" then null else $ca end), pathSource: $ps, effectivePath: $ep,
     busyUnknown: $bu, clis: $clis, worker: $w, history: $h}
    + (if $df then {cacheHit: $ch, cooldown: $cd, cooldownSeconds: $cs} else {} end)'
}

_cu_emit_text() { # <json>
  jq -r '
    "pathSource: \(.pathSource)  checkedAt: \(.checkedAt // "never")  busyUnknown: \(.busyUnknown)",
    (.clis | to_entries[] | .value |
      "  \(.cli) (\(.bin)): \(.version // "missing") -> \(.latest // "unknown") [\(.state)] method=\(.method) canUpdate=\(.canUpdate) path=\(.path // "none")"
      + (if (.busyCards | length) > 0 then " busyCards=\(.busyCards | length)" else "" end)
      + (if (.busyProcesses | length) > 0 then " busyProcesses=\(.busyProcesses | length)" else "" end)),
    (if .worker != null then "worker: \(.worker.cli) \(.worker.state)\(if .worker.stale then " (stale)" else "" end)" else empty end)
  ' <<<"$1"
}

cu_status() {
  local as_json=0 out
  while [ $# -gt 0 ]; do
    case $1 in
      --json) as_json=1; shift ;;
      *) echo "usage: conveyor.sh clis status [--json]" >&2; return 2 ;;
    esac
  done
  out=$(_cu_collect_all 0 0) || return 1
  if [ "$as_json" = 1 ]; then printf '%s\n' "$out"; else _cu_emit_text "$out"; fi
}

cu_check() {
  local as_json=0 force=0 out
  while [ $# -gt 0 ]; do
    case $1 in
      --json) as_json=1; shift ;;
      --force) force=1; shift ;;
      *) echo "usage: conveyor.sh clis check [--force] [--json]" >&2; return 2 ;;
    esac
  done
  out=$(_cu_collect_all 1 "$force") || return 1
  if [ "$as_json" = 1 ]; then printf '%s\n' "$out"; else _cu_emit_text "$out"; fi
}
