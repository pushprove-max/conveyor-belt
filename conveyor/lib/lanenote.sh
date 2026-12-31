# SPDX-License-Identifier: Apache-2.0
# The lane's folder, written into the host file for the Board, which reads each record's lanes from there: the
# lanes.<key>.worktree of this checkout's record, the record whose main is this checkout. On a remote SSH host
# setup (hostfile.sh's local-vs-remote rule), when no record matches this checkout locally, the matching record
# is found outside the lock by exact canonical git remote identity over one batched SSH call, then re-checked
# under the lock before writing. Nothing else names a checkout's record: a record's repo is a name to show, and a
# checkout's folder may bear another project's. Local paths can name the same folder through a link or a trailing
# /., but an SSH record's main is compared literally without probing the other host's path on this machine.
# The file is read and replaced under one lock (<host>.lock), so two lanes made at once both stay written.
# Without a choice JSON, no host file writes nothing, and a host file with no such record writes nothing and names
# what the Board needs. With a choice JSON, a missing host file or missing record fails without writing.
# A file that cannot be written fails.
# Self-contained so conveyor/lanes/research.sh can source it without loading all of conveyor/lib/lane.sh.
# Remote-vs-local classification, SSH target validation, and canonical remote matching delegate to hostlocal.sh.
_LANENOTE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
. "$_LANENOTE_DIR/hostlocal.sh" || return 1
lanenote_remote_match() { # <host file> <main checkout>
  local host=$1 main=$2 target r u out match_i='' match_m='' n
  local -a recs=()
  local -A by_idx=()
  target=$(host_ssh_target "$host" 2>/dev/null) || return 3
  r=$(jq -r '.remote // "origin" | strings' "$main/.conveyor/project.json" 2>/dev/null) || r=''
  case $r in '' | -* | *[[:cntrl:]]*) r=origin ;; esac
  u=$(git -C "$main" remote get-url -- "$r" 2>/dev/null) || return 3
  mapfile -d '' recs < <(jq -j '.records | arrays | to_entries[] | select(.value | objects | .main | strings | test("^/[^[:cntrl:]]*$")) | "\(.key)\u0000\(.value.main)\u0000"' "$host" 2>/dev/null)
  wait $! || return 3
  [ "${#recs[@]}" -gt 0 ] || return 3
  for ((n = 0; n < ${#recs[@]}; n += 2)); do
    by_idx[${recs[n]}]=${recs[n+1]}
  done
  out=$(for ((n = 0; n < ${#recs[@]}; n += 2)); do printf '%s\n%s\n' "${recs[n]}" "${recs[n+1]}"; done \
    | timeout -k 2 10 ssh -o BatchMode=yes -o ConnectTimeout=5 -- "$target" \
        'sh -c '\''while IFS= read -r i && IFS= read -r m; do
          r=$(jq -r ".remote // \"origin\" | strings" "$m/.conveyor/project.json" 2>/dev/null)
          case $r in "" | -* | *[[:cntrl:]]*) r=origin ;; esac
          u=$(git -C "$m" remote get-url -- "$r" 2>/dev/null) || continue
          printf "%s\t%s\n" "$i" "$u"
        done'\''' 2>/dev/null) || return 3
  match_i=$(host_match_remote "$u" <<<"$out") || return 3
  [ -n "${by_idx[$match_i]+x}" ] || return 3
  match_m=${by_idx[$match_i]}
  printf '%s\t%s\n' "$match_i" "$match_m"
}
lanenote_local_index() { # <host file> <main checkout>
  python3 -IS -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from pylib.local_checkout import find_record
with open(sys.argv[2], encoding="utf-8") as f:
    host = json.load(f)
record = find_record(host, main=sys.argv[3])
if record is not None:
    print(host["records"].index(record))
' "$_HOSTLOCAL_ENGINE" "$1" "$2"
}
lanenote_write_locked() { # <host file> <lane key> <main checkout> <lane folder> [match index] [match main] [choice json]
  local host=$1 key=$2 main=$3 lane=$4 match_i=${5:-} match_m=${6:-} choice=${7:-} i
  ( flock 9 || exit 1
    i=$(lanenote_local_index "$host" "$main") || exit 1
    if [ -z "$i" ] && [ -n "$match_i" ]; then
      [ "$(jq -r --argjson i "$match_i" '.records[$i].main // empty | strings' "$host" 2>/dev/null)" = "$match_m" ] || exit 3
      i=$match_i
    fi
    [ -n "$i" ] || exit 3
    if [ -n "$choice" ]; then
      jq --argjson i "$i" --arg k "$key" --arg w "$lane" --argjson c "$choice" \
        '.records[$i].lanes[$k] = ((.records[$i].lanes[$k] // {}) + {worktree: $w} + $c | if .model == null then del(.model) else . end | if .effort == null then del(.effort) else . end)' \
        "$host" > "$host.lane.$$" && [ -s "$host.lane.$$" ] && mv "$host.lane.$$" "$host"
    else
      jq --argjson i "$i" --arg k "$key" --arg w "$lane" '.records[$i].lanes[$k].worktree = $w' "$host" > "$host.lane.$$" && [ -s "$host.lane.$$" ] && mv "$host.lane.$$" "$host"
    fi
  ) 9>>"$host.lock"
}
lanenote() { # <host file> <lane key> <main checkout> <lane folder> [choice json]
  local host=$1 key=$2 main=$3 lane=$4 choice=${5:-} rc=0 match='' match_i='' match_m=''
  [ -d "$main" ] || return 1
  if [ ! -e "$host" ]; then
    [ -z "$choice" ] || { echo "conveyor: the host file $host does not exist; cannot save the $key lane choice" >&2; return 1; }
    return 0
  fi
  lanenote_write_locked "$host" "$key" "$main" "$lane" "" "" "$choice" || rc=$?
  if [ "$rc" = 3 ] && match=$(lanenote_remote_match "$host" "$main"); then
    IFS=$'\t' read -r match_i match_m <<<"$match"
    rc=0
    lanenote_write_locked "$host" "$key" "$main" "$lane" "$match_i" "$match_m" "$choice" || rc=$?
  fi
  case $rc in
    0) ;;
    3)
      if [ -n "$choice" ]; then
        echo "conveyor: the host file $host has no record of this checkout; cannot save the $key lane choice" >&2
        return 1
      fi
      echo "conveyor: the host file $host has no record of this checkout: the Board shows this lane once a record's lanes.$key.worktree names $lane" >&2 ;;
    *) rm -f "$host.lane.$$"; echo "conveyor: the lane's folder $lane could not be written into the host file $host: the Board does not show this lane" >&2; return 1 ;;
  esac
}
