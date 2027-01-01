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
    TRACKERTARGET=${TRACKERTARGET:-} PYTHONPATH="$root" timeout "$TRACKER_TIMEOUT" python3 -S -c "$PYMOD" pylib.tracker "$@"
  else
    TRACKERTARGET=${TRACKERTARGET:-} PYTHONPATH="$root" python3 -S -c "$PYMOD" pylib.tracker "$@"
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

# Print the active tracker's configured type (default "github"), or the type of TRACKERTARGET when that is set.
# TRACKERTARGET binds all the steps of one piece of work (a filing, an issue's update) to one place: "github", or a target
# as tracker_target() prints it. The pack is read again at each step, so a tracker saved in between would get the steps
# that are left: bound_tracker() (pylib/tracker/__init__.py) refuses each call once the project names another place.
_tracker_type() {
  local t=''
  [ -z "${TRACKERTARGET:-}" ] || { printf '%s\n' "${TRACKERTARGET%%:*}"; return; }
  if declare -F packget >/dev/null 2>&1; then
    packget tracker.type t 2>/dev/null || t=''
  fi
  printf '%s\n' "${t:-github}"
}

# The name a user knows a tracker type by, as the Board shows it (PROVIDERS, .claude/dashboard/parts/rules-tracker-pack.js).
tracker_name() { # [<type>]
  local t=${1:-}
  [ -n "$t" ] || t=$(_tracker_type)
  case $t in
    github) echo GitHub ;; gitlab) echo GitLab ;; azure-devops) echo 'Azure DevOps' ;;
    linear) echo Linear ;; jira) echo Jira ;; local) echo 'Local Markdown' ;;
    *) printf '%s\n' "$t" ;;
  esac
}

# A command's answer, or on stderr "<tracker> gave no <what>: <its reason>" and exit 1. type names the tracker, "" for
# the active one. For a tracker that is not GitHub: gh prints its own reason.
tracker_ask() { # <type> <what> <command...>
  local n what=$2 out err rc=0
  n=$(tracker_name "$1") && err=$(mktemp) || return 1
  shift 2
  out=$("$@" 2> "$err") || rc=$?
  if [ "$rc" = 0 ]; then rm -f "$err"; printf '%s\n' "$out"; return 0; fi
  out=$(sed -e 's/^conveyor: tracker: //' -e 's/^conveyor: //' "$err" | tr '\n' ' '); rm -f "$err"
  [ "$rc" != 124 ] || out="it did not answer in time. $out"
  out=${out:0:500}; out=${out% }
  echo "$n gave no $what: ${out:-it gave no reason (exit $rc)}" >&2
  return 1
}

# The open issues of the project that the shell stands in, a JSON list for the Plan page (GET /api/plans/issues). The
# Board runs it with no engine loaded, so the tracker's own reader of the pack gives the type: a pack with an invalid
# tracker is refused, never read as GitHub. The PATH of an ssh shell can lack python3, which that reader needs. There jq
# tells a project of GitHub, which needs gh alone, and any other pack stops with what is missing. It reads only a pack
# file that the tracker's reader takes: no link, no second hard link, and at most 1 MiB (PACK_MAX).
# ghissues() is in lib/splithelpers.sh.
# With --no-local (a reader who is no admin) the issues of a Local Markdown project are refused, exit 77. The list is
# asked for the type that was checked, so a tracker saved in between gives no row (plan_issues(), pylib/tracker/__init__.py).
tracker_planissues() { # [--no-local]
  local t pack=.conveyor/project.json
  if ! command -v python3 > /dev/null 2>&1 && [ ! -L .conveyor ] && { { [ ! -e "$pack" ] && [ ! -L "$pack" ]; } \
      || { [ -n "$(find "$pack" -type f -links 1 -size -2049)" ] \
        && jq -se 'length == 1 and (.[0] | type == "object" and ((has("tracker") | not) or (.tracker | type == "object" and ((has("type") | not) or .type == "github"))))' "$pack" > /dev/null 2>&1; }; }; then
    t=github
  else
    t=$(tracker_call tracker_type) && t=$(jq -er strings <<<"$t") || return 1
  fi
  [ "$t" != github ] || { ghissues open number,title,labels,body; return; }
  if [ "$t" = local ] && [ "${1-}" = --no-local ]; then echo "Only an admin can read the Local Markdown issues of a project." >&2; return 77; fi
  TRACKER_TIMEOUT=${TRACKER_TIMEOUT:-12} tracker_ask "$t" 'issue list' tracker_planrows "$t"
}
# Each row's from says where it was read (issuefrom, TRACKERROW): plan start takes it back as --from.
tracker_planrows() { # <type>
  local rows
  rows=$(tracker_call plan_issues "{\"type\": \"$1\"}") || return
  jq -ce "$TRACKERROW"'.from as $t | .issues | if type == "array" and all(.[]; (.number | type) == "number" and (.key | type) == "string") then map({number, key, url, title, labels, body, from: issuefrom($t)})
    else error("the list has an issue with no number or key") end' <<<"$rows"
}

# jq: row, a normalized issue as the plan commands keep it, its createdAt in the UTC form that fromdateiso8601 reads (some
# trackers give fractions of a second or an offset), or null. issuefrom: where the issue is, its link with no title at its
# end (Linear writes one, which a rename changes), or $t (the from of plan_issues()) when it has no link.
TRACKERROW='def issuefrom($t): if (.url | type) == "string" then .url | sub("(?<k>/issue/[^/]+)/[^/]*$"; "\(.k)") else $t end;
  def utc: capture("^(?<d>[0-9-]{10}T[0-9:]{8})(\\.[0-9]+)?(Z|(?<s>[+-])(?<h>[0-9]{2}):?(?<m>[0-9]{2}))$")
    | ((.d + "Z" | fromdateiso8601) - (if .s then ((.h | tonumber) * 3600 + (.m | tonumber) * 60) * (if .s == "-" then -1 else 1 end) else 0 end)) | todate;
  def row: select((.number | type) == "number" and (.key | type) == "string" and (.title | type) == "string" and (.body | type) == "string")
    | {number, key, url, title, body, createdAt: ((.createdAt | strings | (utc // null)) // null)};'
# One issue of a tracker that is not GitHub, as row (TRACKERROW).
tracker_issuerow() { # <number or key>
  local v
  v=$(tracker_call get_issue "$(jq -cn --arg n "$1" '{number: $n}')") || return
  jq -ce "$TRACKERROW"'row' <<<"$v" || { echo "its answer for $1 has no number, key, title or body" >&2; return 1; }
}

# The place that holds the project's issues (issue_target(), pylib/tracker/__init__.py), "" for GitHub, whose
# repository the callers read and keep in their own way. With check, only once the tracker answers for that place.
tracker_target() { # [check]
  local t
  [ "$(_tracker_type)" != github ] || return 0
  t=$(TRACKER_TIMEOUT=30 tracker_ask '' 'place for its issues' tracker_call issue_target "{\"check\": $([ "${1-}" = check ] && echo true || echo false)}") \
    && jq -er 'strings' <<<"$t"
}
# The part of a target that an issue's key is read in: a Linear or Azure DevOps target ends in #<the Linear project or
# the area path that new issues go to, or nothing>, and an issue keeps its key when it moves to another one.
tracker_holder() { # <target>
  case $1 in linear:* | azure-devops:*) printf '%s\n' "${1%%#*}" ;; *) printf '%s\n' "$1" ;; esac
}
# Exit 0 when the project keeps its issues where <target> says, else 2 with why: a write for an issue of one tracker
# never goes to another one. A filing keeps the whole target, an issue its holder.
tracker_same() { # <target or holder, "" for GitHub> <what is kept there>
  local now was=${1:-github:its repository}
  now=$(tracker_target) || return 1
  [ "$1" != "$now" ] && [ "$1" != "$(tracker_holder "$now")" ] || return 0
  now=${now:-github:its repository}
  echo "conveyor: $2 in $(tracker_name "${was%%:*}") (${was#*:}), but the project now keeps its issues in $(tracker_name "${now%%:*}") (${now#*:}); nothing changed. Set the project's issue tracker back to go on" >&2
  return 2
}

# Take one label off an issue. A tracker that is not GitHub gets the issue's key, by which Linear finds it in one read.
tracker_unlabel() { # <number> <label> <key>
  if [ "$(_tracker_type)" = github ]; then gh_write issue edit "$1" --remove-label "$2"; return; fi
  jq -cn --arg k "$3" --arg l "$2" '{number: $k, label: $l}' | tracker_ask '' "removal of the label $2" tracker_write remove_label -
}

# Print "false" when the active tracker explicitly reports capability <key> as false, else "true".
_tracker_cap() { # <capability key>
  local out
  out=$(tracker_caps 2>/dev/null) \
    && jq -r --arg k "$1" 'if .[$k] == false then "false" else "true" end' <<<"$out" 2>/dev/null \
    || echo true
}

# Print "private" only when tracker_reach succeeds and reports private/internal visibility; fail closed to "public".
# Read afresh at each call, but in a filing, which has its one answer in TRACKERVIS (tracker_visonce()).
_tracker_vis() {
  local r v
  if [ -n "${TRACKERVIS:-}" ] && [ "${TRACKERVIS#* }" = "$(_tracker_place)" ]; then printf '%s\n' "${TRACKERVIS%% *}"; return 0; fi
  r=$(tracker_reach 2>/dev/null) || { echo public; return 0; }
  v=$(jq -r '.visibility | strings | ascii_downcase' <<<"$r" 2>/dev/null) || v=''
  case $v in
    private | internal) echo private ;;
    *) echo public ;;
  esac
}
# Bind the work that follows to the place where the project keeps its issues now: sets TRACKERTARGET (_tracker_type()),
# which the caller has as a local variable. Exit 1 with why when that place cannot be read.
tracker_bind() {
  local t
  t=$(_tracker_type)
  if [ "$t" != github ]; then t=$(tracker_target) || return 1; fi
  TRACKERTARGET=$t
}
# The place that a visibility is of. Each Linear workspace is private, and its name takes a read.
_tracker_place() {
  if [ "$(_tracker_type)" = linear ]; then echo linear
  elif [ -n "${TRACKERTARGET:-}" ]; then printf '%s\n' "$TRACKERTARGET"
  else tracker_target 2>/dev/null; fi
}
# Read the visibility once, now, for all the writes of one filing: TRACKERVIS is "<private | public> <place>", "" for
# GitHub, whose privmode() keeps its own. tracker_reach takes up to five reads, and a filing makes some writes for each
# issue. A failed read is public. Keep it in a local variable, never in a file: the next filing must see a project that
# was made public since. Nor in the environment: conveyor.sh drops one that it was started with.
tracker_visonce() {
  local v place
  TRACKERVIS=''
  [ "$(_tracker_type)" != github ] || return 0
  if place=$(_tracker_place); then v=$(_tracker_vis); else place='' v=public; fi
  TRACKERVIS="$v $place"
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
