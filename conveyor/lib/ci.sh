# SPDX-License-Identifier: Apache-2.0
# Read-only named remote CI checks (push.ci, control push-ci): one bounded live read per decision,
# never sleeping or polling under any lock, and never calling ghlimitput.
# Sourced by lib/push.sh (and read by commands/release-prep.sh and lib/setup.sh doctor).

CI_TIMEOUT=20

# Print push.ci from .conveyor/project.json as a compact JSON array ("[]" when omitted). Returns 1 on read error.
cipack() {
  local raw=''
  packget push.ci raw || return 1
  [ -n "$raw" ] || { printf '[]\n'; return 0; }
  jq -ce 'arrays' <<<"$raw" 2>/dev/null || return 1
}

# Print the control record's pushCi value ("null", "true", or "false"). Returns 1 on read error.
cictl() {
  local c
  c=$(ctl 2>/dev/null) || return 1
  jq -er 'if .pushCi == null then "null" elif (.pushCi | type) == "boolean" then (.pushCi | tostring) else error("bad pushCi") end' <<<"$c" 2>/dev/null
}

# Exit 0 when remote CI checks are enabled on this machine, 1 when disabled, 2 when pack/control cannot be read
# or control push-ci is "on" while push.ci is empty.
cienabled() {
  local v n len
  v=$(cictl) || { echo "conveyor: cannot read control.pushCi; treating remote CI checks as unavailable" >&2; return 2; }
  [ "$v" != false ] || return 1
  n=$(cipack) || { echo "conveyor: cannot read push.ci from .conveyor/project.json; treating remote CI checks as unavailable" >&2; return 2; }
  len=$(jq 'length' <<<"$n" 2>/dev/null) || return 2
  if [ "$v" = true ] && [ "$len" = 0 ]; then
    echo "conveyor: control push-ci is on, but .conveyor/project.json sets no push.ci" >&2
    return 2
  fi
  [ "$len" -gt 0 ]
}

_ci_unavail() { # <sha> <reason>
  jq -cn --arg s "$1" --arg r "$2" '{sha: $s, state: "unavailable", checks: [], reason: $r, url: ""}'
}

# One bounded live read of push.ci checks on <sha> through tracker_call forge.ci_state (default-to-GitHub resolution,
# not gated on _push_use_forge()). Respects an active ghwait() pause and never calls ghlimitput.
cicheck() { # <sha> [names_json]
  local sha=$1 names=${2:-} w payload out rc=0
  if [ -z "$names" ]; then
    names=$(cipack) || { _ci_unavail "$sha" "cannot read push.ci from .conveyor/project.json"; return 0; }
  fi
  if declare -F ghwait >/dev/null 2>&1 && w=$(ghwait 2>/dev/null); then
    _ci_unavail "$sha" "$w"
    return 0
  fi
  payload=$(jq -cn --arg r "$sha" --argjson n "$names" --argjson t "$CI_TIMEOUT" '{ref: $r, names: $n, timeout_sec: $t}') \
    || { _ci_unavail "$sha" "cannot build CI check request"; return 0; }
  out=$(cd "$MAIN" && TRACKER_TIMEOUT=$((CI_TIMEOUT + 5)) tracker_call forge.ci_state "$payload" 2>&1) || rc=$?
  if [ "$rc" != 0 ]; then
    _ci_unavail "$sha" "${out%%$'\n'*}"
    return 0
  fi
  if jq -ce 'objects | select((.state | IN("green", "pending", "red", "missing", "unavailable")) and (.checks | type) == "array")' <<<"$out" >/dev/null 2>&1; then
    printf '%s\n' "$out"
  else
    _ci_unavail "$sha" "malformed CI state response"
  fi
}

# Format one CI result JSON as a short human-readable summary with URL when present.
cisay() { # <ci_json>
  jq -r '"\(.state): \(.reason // "unknown")" + (if (.url // "") != "" then " (\(.url))" else "" end)' <<<"$1"
}

# Shared refusal message for pending/red/missing/unavailable candidate CI checks.
_ci_refusal_msg() { # <sha> <ci_json> <state>
  local msg="remote CI on ${1:0:12} is $(cisay "$2")"
  case $3 in
    pending)
      msg+="; pause picks, wait for checks to pass, and run release again (the passed suite is reused when the head has not moved)" ;;
    missing)
      msg+="; add push on $BRANCH to your CI workflow so checks run on merged commits" ;;
  esac
  printf '%s\n' "$msg"
}

# release-prep (non-idle modes): refuse before relsuite() if CI is red (or pending for a full release-run);
# print a notice and continue if pending on a standalone release-prep.
cireleaseprep() { # <sha>
  local sha=$1 rc=0 ci state
  cienabled || rc=$?
  case $rc in
    1) return 0 ;;
    2) echo "conveyor: release-prep: remote CI check could not be configured or read; refusing before the suite" >&2; return 1 ;;
  esac
  ci=$(cicheck "$sha")
  state=$(jq -r .state <<<"$ci")
  case $state in
    green) return 0 ;;
    red)
      echo "conveyor: release-prep: refused before the suite; remote CI is $(cisay "$ci")" >&2
      return 1 ;;
    pending)
      if [ -r "${RELRUN:-}" ] && [ "$(jq -r '.full // false' "$RELRUN" 2>/dev/null)" = true ]; then
        echo "conveyor: release-prep: refused before the suite; $(_ci_refusal_msg "$sha" "$ci" "$state")" >&2
        return 1
      fi
      echo "conveyor: release-prep: notice: remote CI is still $(cisay "$ci"); running the suite now"
      return 0 ;;
    *)
      echo "conveyor: release-prep: warning: remote CI is $(cisay "$ci"); release will require green checks" >&2
      return 0 ;;
  esac
}

# Normal release pre-suite check: refuse live pending or red remote CI before running the suite, with the check link.
cireleasepresuite() { # <sha>
  local sha=$1 rc=0 ci state
  cienabled || rc=$?
  case $rc in
    1) return 0 ;;
    2) echo "conveyor: release: refused, nothing tagged or released: remote CI configuration could not be read" >&2; return 1 ;;
  esac
  ci=$(cicheck "$sha")
  state=$(jq -r .state <<<"$ci")
  case $state in
    pending|red)
      echo "conveyor: release: refused, nothing tagged or released: $(_ci_refusal_msg "$sha" "$ci" "$state")" >&2
      return 1 ;;
  esac
  return 0
}

# Return the second parent (landing-PR head) of merge commit <sha> when its Git tree matches <sha> identically
# and a merged non-cross-repository landing PR matches that parent. Prints nothing otherwise.
cireleaseparent() { # <sha>
  local sha=$1 p1='' p2='' extra='' t1 t2 mpr='' msha='' out=''
  read -r _ p1 p2 extra < <(git -C "$MAIN" rev-list --parents -n 1 "$sha" 2>/dev/null) || return 0
  [ -n "$p1" ] && [ -n "$p2" ] && [ -z "$extra" ] || return 0
  t1=$(git -C "$MAIN" rev-parse "$sha^{tree}" 2>/dev/null) && t2=$(git -C "$MAIN" rev-parse "$p2^{tree}" 2>/dev/null) && [ "$t1" = "$t2" ] || return 0
  if [ -r "${LANDPR:-}" ]; then
    msha=$(jq -er --arg p "$p2" 'objects | select(.merged != null and .merge.result == "merged" and .merge.sha == $p) | .merge.sha' "$LANDPR" 2>/dev/null) || msha=''
    if [ -n "$msha" ]; then printf '%s\n' "$p2"; return 0; fi
  fi
  if _push_use_forge; then
    out=$(jq -cn --arg h "$LANDING" --arg b "$BRANCH" --argjson l "${PRLIST:-100}" '{state: "merged", head: $h, base: $b, limit: $l}' \
      | TRACKER_TIMEOUT=20 tracker_call forge.pr_list - 2>/dev/null) || out=''
  else
    out=$(gh_run --timeout 20 pr list --head "$LANDING" --base "$BRANCH" --state merged --limit "${PRLIST:-100}" --json number,headRefOid,mergeCommit,isCrossRepository 2>/dev/null) || out=''
  fi
  mpr=$(jq -er --arg s "$sha" --arg p "$p2" 'arrays | map(select(.isCrossRepository == false and (.mergeCommit.oid // "") == $s and (.headRefOid // "") == $p)) | .[0].number // empty' <<<"$out" 2>/dev/null) || mpr=''
  [ -z "$mpr" ] || printf '%s\n' "$p2"
}

# Check release CI on exact <sha>, with narrow identical-tree landing-parent fallback only when <sha> is missing checks.
cireleasecheck() { # <sha> [parent_sha]
  local sha=$1 parent=${2:-} ci state pci pstate t1 t2 msg
  ci=$(cicheck "$sha")
  state=$(jq -r .state <<<"$ci")
  [ "$state" != green ] || return 0
  if [ "$state" = missing ] && [ -n "$parent" ] && [ "$parent" != "$sha" ]; then
    if t1=$(git rev-parse "$sha^{tree}" 2>/dev/null) && t2=$(git rev-parse "$parent^{tree}" 2>/dev/null) && [ "$t1" = "$t2" ]; then
      pci=$(cicheck "$parent")
      pstate=$(jq -r .state <<<"$pci")
      if [ "$pstate" = green ]; then
        echo "conveyor: release: exact commit ${sha:0:12} has no CI checks; accepting green checks from identical-tree landing parent ${parent:0:12}"
        return 0
      fi
      msg="remote CI on ${sha:0:12} is $(cisay "$ci") (identical-tree landing parent ${parent:0:12} is $(cisay "$pci"))"
      echo "conveyor: release: refused, nothing tagged or released: $msg" >&2
      return 1
    fi
  fi
  echo "conveyor: release: refused, nothing tagged or released: $(_ci_refusal_msg "$sha" "$ci" "$state")" >&2
  return 1
}

# Print the release-suite commit status for <sha> ("success", "failure", "pending", "none", etc.).
relsuitestate() { # <sha>
  local out
  # Put </dev/null before gh_run and close ) after 2>/dev/null so the REST read matches t_ghwrite.
  out=$(</dev/null gh_run --timeout 60 api "repos/{owner}/{repo}/commits/$1/statuses?per_page=100" 2>/dev/null) \
    && jq -r '[.[] | select(.context == "conveyor/release-suite")][0].state // "none"' <<<"$out" 2>/dev/null
} < /dev/null

# Release gate called before the final HEAD check and before merging/tagging (bypassed by RELSKIP only).
cireleasegate() { # <sha> [pr_number]
  local sha=$1 pr=${2:-} rc=0 parent=''
  [ -z "${RELSKIP:-}" ] || return 0
  cienabled || rc=$?
  case $rc in
    1) return 0 ;;
    2) echo "conveyor: release: refused, nothing tagged or released: remote CI configuration could not be read" >&2; return 1 ;;
  esac
  [ -n "$pr" ] || parent=$(cireleaseparent "$sha")
  cireleasecheck "$sha" "$parent"
}

# Doctor check: fail with an actionable message if push.ci is configured on an unsupported or disabled forge.
cidoctor() {
  local v n len root out='' rc=0
  n=$(cipack) || return 0
  len=$(jq 'length' <<<"$n" 2>/dev/null) || return 0
  [ "$len" -gt 0 ] || return 0
  if v=$(cictl) && [ "$v" = false ]; then
    ok "push.ci is disabled on this machine (control push-ci off)"
    return 0
  fi
  root=$(_tracker_root) || return 1
  out=$(cd "$MAIN" && python3 -S -I -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib.tracker import get_forge
try:
    f = get_forge()
except Exception as e:
    print(f"err:{e}")
    raise SystemExit(1)
if f is None:
    print("none:forge is disabled (tracker.forge=none or no Git remotes)")
    raise SystemExit(1)
cls = type(f).__name__
if cls != "GitHubForge":
    print(f"unsupported:{cls}")
    raise SystemExit(1)
print("ok:GitHubForge")
' "$root" 2>&1) || rc=$?
  if [ "$rc" = 0 ] && [ "$out" = ok:GitHubForge ]; then
    ok "push.ci uses a supported GitHub forge"
    return 0
  fi
  no "push.ci requires a GitHub or GHES forge (${out#*:})" \
    "use a GitHub/GHES remote, remove push.ci from .conveyor/project.json, or run conveyor.sh control push-ci off on this machine"
  return 1
}

_ci_write_feed() { # <dir> <json>
  local d=$1 json=$2 tmp=$1/ci.new
  printf '%s\n' "$json" > "$tmp" && mv -f "$tmp" "$d/ci" || { rm -f "$tmp"; return 1; }
}

_ci_unpushed() { # <sha>
  local sha=$1 n=''
  [ -n "$sha" ] && [ -n "${BRANCH:-}" ] || { printf 'null\n'; return 0; }
  n=$(git -C "$MAIN" rev-list --count "refs/heads/$BRANCH" --not "$sha" 2>/dev/null) || n=''
  [[ $n =~ ^[0-9]+$ ]] && printf '%s\n' "$n" || printf 'null\n'
}

_ci_feed_unavail() { # <dir> <sha> <names_json> <reason> <unpushed_json>
  local json
  json=$(jq -cn --arg s "$2" --argjson n "$3" --arg r "$4" --argjson u "$5" \
    '{mode: "on", sha: $s, names: $n, state: "unavailable", reason: $r, url: "", checks: [], unpushed: $u}') || return 1
  _ci_write_feed "$1" "$json"
}

# Return the commit whose remote CI state cifeedsync() reports: pushed(), except under push.landAs "pr"
# once pushed() has merged into REMOTE/BRANCH, where the merged REMOTE/BRANCH commit is the release candidate.
_ci_sha() {
  local sha='' r=''
  sha=$(pushed 2>/dev/null) || return 0
  [ -n "$sha" ] || return 0
  if [ "$(landas 2>/dev/null)" = pr ] && [ -n "${REMOTE:-}" ] && [ -n "${BRANCH:-}" ] \
    && r=$(git -C "$MAIN" rev-parse -q --verify "refs/remotes/$REMOTE/$BRANCH^{commit}" 2>/dev/null) \
    && [ "$r" != "$sha" ] && git -C "$MAIN" merge-base --is-ancestor "$sha" "$r" 2>/dev/null; then
    printf '%s\n' "$r"
  else
    printf '%s\n' "$sha"
  fi
}

# Write the timestamp-free remote CI feed file <dir>/ci atomically (never deleting it, so snapfed() keeps in-flight
# snapshots). Keyed to pushed(), advancing to REMOTE/BRANCH once a landAs "pr" commit has merged there;
# off and unconfigured modes make zero CI API calls.
cifeedsync() { # <dir>
  local d=$1 ctlv='' names='' len=0 sha='' unp=null ci='' json='' state='' parent='' pci='' lp=null
  ctlv=$(cictl) || {
    sha=$(pushed 2>/dev/null) || sha=''
    unp=$(_ci_unpushed "$sha")
    names=$(cipack 2>/dev/null) || names='[]'
    _ci_feed_unavail "$d" "$sha" "$names" "cannot read control.pushCi; treating remote CI checks as unavailable" "$unp"
    return
  }
  if [ "$ctlv" = false ]; then
    _ci_write_feed "$d" '{"mode":"off"}'
    return
  fi
  names=$(cipack) || {
    sha=$(pushed 2>/dev/null) || sha=''
    unp=$(_ci_unpushed "$sha")
    _ci_feed_unavail "$d" "$sha" '[]' "cannot read push.ci from .conveyor/project.json; treating remote CI checks as unavailable" "$unp"
    return
  }
  len=$(jq 'length' <<<"$names" 2>/dev/null) || {
    sha=$(pushed 2>/dev/null) || sha=''
    unp=$(_ci_unpushed "$sha")
    _ci_feed_unavail "$d" "$sha" '[]' "cannot parse push.ci from .conveyor/project.json" "$unp"
    return
  }
  if [ "$len" = 0 ]; then
    if [ "$ctlv" = true ]; then
      sha=$(pushed 2>/dev/null) || sha=''
      unp=$(_ci_unpushed "$sha")
      _ci_feed_unavail "$d" "$sha" '[]' "control push-ci is on, but .conveyor/project.json sets no push.ci" "$unp"
      return
    fi
    _ci_write_feed "$d" '{"mode":"unconfigured"}'
    return
  fi
  sha=$(_ci_sha)
  if [ -z "$sha" ]; then
    json=$(jq -cn --argjson n "$names" \
      '{mode: "on", sha: "", names: $n, state: "none", reason: "no push yet", url: "", checks: [], unpushed: null}') || return 1
    _ci_write_feed "$d" "$json"
    return
  fi
  unp=$(_ci_unpushed "$sha")
  ci=$(cicheck "$sha" "$names") || {
    _ci_feed_unavail "$d" "$sha" "$names" "cannot check remote CI state" "$unp"
    return
  }
  state=$(jq -r '.state // "unavailable"' <<<"$ci")
  if [ "$state" = missing ] && parent=$(cireleaseparent "$sha") && [ -n "$parent" ] && [ "$parent" != "$sha" ]; then
    pci=$(cicheck "$parent" "$names") || pci=''
    if [ "$(jq -r '.state // ""' <<<"$pci" 2>/dev/null)" = green ]; then
      lp=$(jq -cn --arg p "$parent" --argjson pci "$pci" \
        '{sha: $p, state: "green", url: ($pci.url // ""), identicalTree: true}') || lp=null
    fi
  fi
  json=$(jq -cn --arg s "$sha" --argjson n "$names" --argjson ci "$ci" --argjson u "$unp" --argjson lp "$lp" \
    '{mode: "on", sha: (if ($ci.sha // "") != "" then $ci.sha else $s end), names: $n,
      state: ($ci.state // "unavailable"), reason: ($ci.reason // ""), url: ($ci.url // ""),
      checks: ($ci.checks // []), unpushed: $u} + (if $lp != null then {landingParent: $lp} else {} end)') || return 1
  _ci_write_feed "$d" "$json"
}
