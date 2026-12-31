# SPDX-License-Identifier: Apache-2.0
# Bash bridge to the active project's Python Tracker/Forge driver (`pylib.tracker`), invoked through
# `python3 -S -c "$PYMOD" pylib.tracker` so modules planted in the caller's cwd never shadow stdlib or pylib.
# Reuses PYMOD from lib/records.sh when already loaded, otherwise reads that exact definition from lib/records.sh.

_tracker_root() {
  if [ -n "${CODE:-}" ]; then
    printf '%s\n' "$CODE"
  elif [ -n "${HERE:-}" ]; then
    printf '%s\n' "$HERE"
  else
    (cd "${BASH_SOURCE[0]%/*}/.." && pwd -P)
  fi
}

_tracker_py() {
  local root PYMOD=${PYMOD:-}
  root=$(_tracker_root) || return 1
  if [ -z "$PYMOD" ]; then
    eval "$(sed -n '/^PYMOD=/,/^import runpy/p' "$root/lib/records.sh")" && [ -n "$PYMOD" ] \
      || { echo "conveyor: tracker: no PYMOD in lib/records.sh" >&2; return 1; }
  fi
  command -v python3 >/dev/null 2>&1 || { echo "conveyor: python3 is required for tracker" >&2; return 1; }
  if [ -n "${TRACKER_TIMEOUT:-}" ]; then
    PYTHONPATH="$root" timeout "$TRACKER_TIMEOUT" python3 -S -c "$PYMOD" pylib.tracker "$@"
  else
    PYTHONPATH="$root" python3 -S -c "$PYMOD" pylib.tracker "$@"
  fi
}

# Populate _GH_AUTH_HAS, _GH_AUTH_REF, and _GH_AUTH_HOST from the active project's pack when tracker.type is unset or
# "github" and tracker.authRef is present (even if empty/invalid, so gh_run fails closed). Always returns 0.
_gh_auth_read() {
  local tt='' ref='' host='' has_ref=0 pack='' top=''
  _GH_AUTH_HAS=0 _GH_AUTH_REF='' _GH_AUTH_HOST=''
  if declare -F packget >/dev/null 2>&1 \
      && packget tracker.type tt tracker.authRef ref tracker.host host 2>/dev/null; then
    [ -z "$ref" ] || has_ref=1
  else
    if [ -n "${MAIN:-}" ]; then
      pack=$MAIN/.conveyor/project.json
    else
      top=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
      pack=$top/.conveyor/project.json
    fi
    [ -r "$pack" ] || return 0
    IFS=$'\037' read -r tt has_ref ref host < <(
      jq -r '[(.tracker.type // ""), (if (.tracker | objects | has("authRef")) and .tracker.authRef != null then "1" else "0" end), ((.tracker.authRef // "") | tostring), (.tracker.host // "")] | join("\u001f")' "$pack" 2>/dev/null
    ) || return 0
  fi
  [ -z "$tt" ] || [ "$tt" = github ] || return 0
  [ "$has_ref" = 1 ] || return 0
  _GH_AUTH_HAS=1
  _GH_AUTH_REF=$ref
  _GH_AUTH_HOST=$host
}

_gh_load_pymod() {
  local root
  root=$(_tracker_root) || return 1
  if [ -z "${PYMOD:-}" ]; then
    eval "$(sed -n '/^PYMOD=/,/^import runpy/p' "$root/lib/records.sh")" && [ -n "${PYMOD:-}" ] \
      || { echo "conveyor: $1: no PYMOD in lib/records.sh" >&2; return 1; }
  fi
  command -v python3 >/dev/null 2>&1 || { echo "conveyor: python3 is required for GitHub authRef '$_GH_AUTH_REF'" >&2; return 1; }
  _GH_PYROOT=$root
}

# Check a project's GitHub authRef locally without network calls (token/env checked in store/env; cli runs gh auth token).
gh_auth_local() {
  local _GH_AUTH_HAS=0 _GH_AUTH_REF='' _GH_AUTH_HOST='' _GH_PYROOT='' PYMOD=${PYMOD:-} pyargs=()
  _gh_auth_read
  [ "$_GH_AUTH_HAS" = 1 ] || return 0
  _gh_load_pymod gh_auth_local || return 1
  pyargs=(auth-local --auth-ref "$_GH_AUTH_REF" --timeout 20)
  [ -z "$_GH_AUTH_HOST" ] || pyargs+=(--host "$_GH_AUTH_HOST")
  PYTHONPATH="$_GH_PYROOT" python3 -S -c "$PYMOD" pylib.forge.github "${pyargs[@]}"
}

# Run `gh` with the project's configured GitHub authRef (GH_TOKEN for github.com, GH_ENTERPRISE_TOKEN for GHES)
# scoped to this single child process only. Optional leading `--timeout <sec>`. With no authRef, runs `gh` directly.
gh_run() { # [--timeout <sec>] <gh args...>
  local sec='' _GH_AUTH_HAS=0 _GH_AUTH_REF='' _GH_AUTH_HOST='' _GH_PYROOT='' PYMOD=${PYMOD:-} pyargs=()
  if [ "${1:-}" = --timeout ]; then
    [ $# -ge 2 ] || { echo "usage: gh_run [--timeout <sec>] <gh args...>" >&2; return 2; }
    sec=$2; shift 2
  fi
  _gh_auth_read
  if [ "$_GH_AUTH_HAS" != 1 ]; then
    if [ -n "$sec" ]; then timeout "$sec" gh "$@"; else gh "$@"; fi
    return
  fi
  _gh_load_pymod gh_run || return 1
  pyargs=(exec --auth-ref "$_GH_AUTH_REF")
  [ -z "$_GH_AUTH_HOST" ] || pyargs+=(--host "$_GH_AUTH_HOST")
  [ -z "$sec" ] || pyargs+=(--timeout "$sec")
  # OpenCode links conveyor into its private config. Auth must open the original directory.
  if [[ -n ${CLAUDE_PROJECT_DIR:-} && ${XDG_CONFIG_HOME:-} == "$CLAUDE_PROJECT_DIR.ochome" && -n ${CONVEYOR_OC_CONFIG_HOME:-} ]]; then
    local -x XDG_CONFIG_HOME=$CONVEYOR_OC_CONFIG_HOME
  elif [[ ${XDG_CONFIG_HOME:-} == */research.ochome && -n ${CONVEYOR_RESEARCH_CONFIG_HOME:-} ]]; then
    local -x XDG_CONFIG_HOME=$CONVEYOR_RESEARCH_CONFIG_HOME
  fi
  PYTHONPATH="$_GH_PYROOT" python3 -S -c "$PYMOD" pylib.forge.github "${pyargs[@]}" -- "$@"
}

# Call an allowlisted normalized operation on the active tracker (or `forge.<op>` on the active forge).
# Optional second argument is a JSON object string (or `-` to read it from stdin).
tracker_call() { # <op> [<json-args> | -]
  [ $# -ge 1 ] && [ -n "$1" ] || { echo "usage: tracker_call <op> [<json-args> | -]" >&2; return 2; }
  _tracker_py call "$@"
}

# Print the active tracker's capability descriptor as JSON.
tracker_caps() {
  _tracker_py caps
}

# Check whether credentials are available for the active tracker (prints JSON, exits 0 when ok else 1).
tracker_auth_ok() {
  _tracker_py auth-ok "$@"
}

# Verify the active tracker endpoint is reachable (prints JSON, exits 0 when ok else 1).
tracker_reach() {
  _tracker_py reach
}

# Every JSON and GraphQL string escape (\uXXXX, \u{X...}, \n, \/ ...) decoded, again on each result until nothing is
# left to decode; one line per decoding that changed the text. A high and low surrogate \uXXXX pair decodes as the one
# character it names, as JSON parsers read it; any other code point that is not a character decodes as U+FFFD.
_UNESCAPE_DEFS='def hex: ascii_downcase | explode | reduce .[] as $d (0; . * 16 + (if $d >= 97 then $d - 87 else $d - 48 end));
  def ch: if . > 1114111 or (. >= 55296 and . < 57344) then "\ufffd" else [.] | implode end;
  def _urx: "\\\\(?:u\\{(?<b>[0-9A-Fa-f]+)\\}|u(?<p>[dD][89abAB][0-9A-Fa-f]{2})\\\\u(?<q>[dD][c-fC-F][0-9A-Fa-f]{2})|u(?<h>[0-9A-Fa-f]{4})|(?<c>[^u]))";
  def _urep: if .b then .b | hex | ch elif .p then (.p | hex) as $p | .q | hex | 65536 + ($p - 55296) * 1024 + . - 56320 | ch
    elif .h then .h | hex | ch else .c as $c | {n: "\n", t: "\t", r: "\r", b: "\b", f: "\f"}[$c] // $c end;
  def dec: gsub(_urx; _urep);'
UNESCAPE="$_UNESCAPE_DEFS"' def go: dec as $d | if $d == . then empty else $d, ($d | go) end; go'
# Same decoding passes as UNESCAPE, emitted as a JSON array of {o, l, r} codepoint edits per pass for span provenance.
# shellcheck disable=SC2034 # read by lib/issues.sh
UNESCAPE_TRACE="$_UNESCAPE_DEFS"' def go: [match(_urx; "g")] as $m
  | if ($m | length) == 0 then empty
    else ($m | map({o: .offset, l: .length, r: (.captures | map({key: .name, value: .string}) | from_entries | _urep)})) as $e
    | dec as $d | if $d == . then empty else $e, ($d | go) end end; [go]'

# Tracker issue key pattern (e.g. ENG-42 or DEV_OPS-42): uppercase prefix starting with a letter, hyphen, positive integer.
# shellcheck disable=SC2034 # read by commands/release-prep.sh, lib/claim.sh and lib/push.sh
TRACKER_KEY_RE='[A-Z][A-Z0-9_]*-[1-9][0-9]*'
# jq filter normalizing one trimmed line to a tracker key, positive integer string, or empty.
# shellcheck disable=SC2034 # read by commands/release-prep.sh
TRACKER_REF_JQ='if test("^'"$TRACKER_KEY_RE"'$") then . elif test("^[0-9]+$") then (tonumber | select(. >= 1) | tostring) else empty end'

# Commits and landing requests must not close an unrelated issue on the code host.
closetrailer() { # <issue_num> [<issue_key>] [<keyword>]
  local num=${1:-} key=${2:-} kw=${3:-Closes} same
  case $kw in
    Closes | Fixes) ;;
    *) echo "conveyor: closetrailer: unsupported keyword $kw" >&2; return 1 ;;
  esac
  if [[ $key =~ ^${TRACKER_KEY_RE}$ ]]; then
    printf '%s %s\n' "$kw" "$key"
  elif [[ $num =~ ^[1-9][0-9]*$ && ( -z $key || $key == "#$num" ) ]]; then
    if _push_use_forge; then
      same=$(tracker_call shares_issue_repo) || return 1
      [ "$same" = true ] || kw=Issue
    fi
    printf '%s #%s\n' "$kw" "$num"
  else
    echo "conveyor: closetrailer: invalid issue reference ($num / $key)" >&2; return 1
  fi
}

# Print the active tracker's configured type (default "github").
_tracker_type() {
  local t=''
  if declare -F packget >/dev/null 2>&1; then
    packget tracker.type t 2>/dev/null || t=''
  fi
  printf '%s\n' "${t:-github}"
}

# Print "false" when the active tracker explicitly reports capability <key> as false, else "true".
_tracker_cap() { # <capability key>
  local out
  out=$(tracker_caps 2>/dev/null) \
    && jq -r --arg k "$1" 'if .[$k] == false then "false" else "true" end' <<<"$out" 2>/dev/null \
    || echo true
}

# Print "private" only when tracker_reach succeeds and reports private/internal visibility; fail closed to "public".
_tracker_vis() {
  local r v
  r=$(tracker_reach 2>/dev/null) || { echo public; return 0; }
  v=$(jq -r '.visibility | strings | ascii_downcase' <<<"$r" 2>/dev/null) || v=''
  case $v in
    private | internal) echo private ;;
    *) echo public ;;
  esac
}

# Print "private" only when forge.repo_visibility succeeds and reports "private" or "internal" (and privmode() agrees
# when the active tracker is github); fail closed to "public".
_forge_vis() {
  local r v gv
  r=$(tracker_call forge.repo_visibility 2>/dev/null) || { echo public; return 0; }
  v=$(jq -er 'strings | ascii_downcase' <<<"$r" 2>/dev/null) || v=''
  case $v in
    private | internal) ;;
    *) echo public; return 0 ;;
  esac
  if [ "$(_tracker_type)" = github ] && declare -F privmode >/dev/null 2>&1; then
    gv=$(privmode) || gv=public
    [ "$gv" = private ] || { echo public; return 0; }
  fi
  echo private
}

# Shared fail-closed privacy gate for every outbound tracker, forge, and gh write.
# Forms:
#   tracker_write gh <gh arguments...>     (called by gh_write() compatibility wrapper)
#   tracker_write <op> [<json-args> | -]   (normalized mutating tracker or forge.<op> call)
# GHGATE: optional command run after the privacy check, just before posting; on failure exits 1 without posting.
# A lock fd left in GHGATEFD is closed across the child process and released when tracker_write finishes.
tracker_write() {
  local op st d h root mode terms hits rc=0 GHGATEFD='' cmd='' repo=- body='' payload='{}' args=() meta=() accept_file=${PRIVACY_ACCEPT_FILE:-}
  unset PRIVACY_ACCEPT_FILE
  [ $# -ge 1 ] && [ -n "$1" ] || { echo "usage: tracker_write gh <gh args...> | <op> [<json-args> | -]" >&2; return 2; }
  op=$1; shift
  root=$(_tracker_root) || { echo "conveyor: privacy: the check could not be made; nothing posted" >&2; return 3; }
  st=${STATE%/*}; d=$st/privacy; h=$d/$(date -u +%Y%m%dT%H%M%SZ)-$$-$RANDOM.txt
  mkdir -p "$d" && : > "$h" || { echo "conveyor: privacy: the check could not be made; nothing posted" >&2; return 3; }
  if [ "$op" = gh ]; then
    mode=$(privmode) || { echo "conveyor: privacy: the check could not be made; nothing posted" >&2; return 3; }
    if ! PYTHONPATH="$root" python3 -S -c "$PYMOD" pylib.tracker.writegate prepare "$CARDS" "$st" "$h" "$h.body" "$h.body.meta" \
        3< <([ $# -eq 0 ] || printf '%s\0' "$@"); then
      rm -f "$h".body.*; return 3
    fi
  else
    [ $# -le 1 ] || { rm -f "$h"; echo "usage: tracker_write <op> [<json-args> | -]" >&2; return 2; }
    if [ $# -eq 1 ]; then
      if [ "$1" = - ]; then payload=$(cat) || { rm -f "$h"; echo "conveyor: privacy: the check could not be made; nothing posted" >&2; return 3; }
      else payload=$1; fi
    fi
    mode=$(_tracker_vis)
    if [[ $op == forge.* && $mode == private ]]; then
      mode=$(_forge_vis)
    fi
    if ! PYTHONPATH="$root" python3 -S -c "$PYMOD" pylib.tracker.writegate prepare-op "$op" "$CARDS" "$st" "$h" "$h.body" "$h.body.meta" \
        3< <(printf '%s' "$payload"); then
      rm -f "$h".body.*; return 3
    fi
  fi
  mapfile -d '' -t meta < "$h.body.meta" || { rm -f "$h".body.*; echo "conveyor: privacy: the check could not be made; nothing posted" >&2; return 3; }
  cmd=${meta[0]:-}; repo=${meta[1]:--}; body=${meta[2]:-}; args=("${meta[@]:3}")
  # ISSUEFROZEN (heldissues(), a plan's filing that goes on): the body is frozen, so issueform() makes no Data check.
  local fa=("${MAIN:-}" "${ISSUEPART:-0}" "${ISSUEPARTS:-0}"); [ -z "${ISSUEFROZEN:-}" ] || fa=()
  if [[ $cmd == "issue create" || $cmd == "issue new" || $cmd == "create_issue" ]] \
      && { ! issueform "$body" "${fa[@]}" >&2 || ! pluginissue "$repo" "$h"; }; then
    rm -f "$h" "$h".body.*; return 1
  fi
  # Providers decode escapes in posted text (JSON, GraphQL): check each decoding until none is left.
  jq -Rrs "$UNESCAPE" "$h" > "$h.body.dec" && cat "$h.body.dec" >> "$h" \
    || { echo "conveyor: privacy: the check could not be made; nothing posted" >&2; rm -f "$h".body.*; return 3; }
  terms=''
  if [ "$op" = gh ]; then
    terms=$(termsfile); privhere "$repo" "$cmd" "$@" || mode=public # writes to another repository are checked as public
  elif declare -F termsfile >/dev/null 2>&1; then
    terms=$(termsfile)
  fi
  if [ "$op" = gh ] && [ -n "$accept_file" ]; then
    if ! declare -F privcheck_accept >/dev/null 2>&1; then
      hits="accepted privacy hits are not supported here"
    elif ! hits=$(privcheck_accept "$root" "$mode" "$terms" "$h" "$accept_file" "$cmd" "${args[@]}"); then
      hits=${hits:-"the privacy check failed"}
    else
      hits=''
    fi
  elif [ "$mode" != public ]; then hits='' # private tracker/repository text is posted with no check and no warning
  elif [ -z "$terms" ] && declare -F termsnamed >/dev/null 2>&1 && termsnamed; then hits="the host file's terms file cannot be read"
  else hits=$("$root/privacy/check.sh" ${terms:+--terms "$terms"} "$h"); [ $? -le 1 ] || hits="the privacy check failed"; hits=${hits//"$h:"/line }; fi
  hits=${hits//$'\n'/; }
  if [ -n "$hits" ]; then
    rm -f "$h".body.*; echo "conveyor: privacy: nothing posted; the text is kept at <state>/privacy/${h##*/}: $hits" >&2; return 3
  fi
  [ -z "${GHGATE:-}" ] || "$GHGATE" || { [ -z "$GHGATEFD" ] || exec {GHGATEFD}>&-; rm -f "$h" "$h".body.*; return 1; }
  if [ "$op" = gh ]; then
    if [ -n "$GHGATEFD" ]; then gh_run --timeout 60 "${args[@]}" {GHGATEFD}>&-; rc=$?; exec {GHGATEFD}>&-; else gh_run --timeout 60 "${args[@]}"; rc=$?; fi
  else
    if [ -n "$GHGATEFD" ]; then tracker_call "$op" - < "${args[0]}" {GHGATEFD}>&-; rc=$?; exec {GHGATEFD}>&-; else tracker_call "$op" - < "${args[0]}"; rc=$?; fi
  fi
  rm -f "$h" "$h".body.*; return $rc
}

# List normalized open issues for the active tracker as JSON.
# Optional arguments: `[--fields <csv>] [--label <name>]...` (a bare first non-flag argument is accepted as fields).
tracker_openissues() { # [<fields>] [--label <name>]...
  local args=()
  if [ $# -gt 0 ] && [[ $1 != -* ]]; then
    args+=(--fields "$1")
    shift
  fi
  while [ $# -gt 0 ]; do
    case $1 in
      --label)
        [ $# -ge 2 ] || { echo "usage: tracker_openissues [<fields>] [--label <name>]..." >&2; return 2; }
        args+=(--label "$2"); shift 2 ;;
      --fields)
        [ $# -ge 2 ] || { echo "usage: tracker_openissues [<fields>] [--label <name>]..." >&2; return 2; }
        args+=(--fields "$2"); shift 2 ;;
      -l)
        [ $# -ge 2 ] || { echo "usage: tracker_openissues [<fields>] [--label <name>]..." >&2; return 2; }
        args+=(--label "$2"); shift 2 ;;
      *)
        echo "conveyor: tracker_openissues: unknown option $1" >&2; return 2 ;;
    esac
  done
  _tracker_py openissues "${args[@]}"
}

# How many open issues the control record <json> holds; fails if the list cannot be read.
heldopen() { # <control record>
  local raw
  if [ "$(_tracker_type)" = github ]; then raw=$(gh_run --timeout 60 issue list --state open --limit 100000 --json number)
  else raw=$(TRACKER_TIMEOUT=60 tracker_openissues); fi \
    && jq -e --argjson c "$1" '[.[].number | select(IN($c.held[]))] | length' <<<"$raw"
}
