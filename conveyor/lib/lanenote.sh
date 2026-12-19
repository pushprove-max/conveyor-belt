# SPDX-License-Identifier: Apache-2.0
# The lane's folder, written into the host file for the Board, which reads each record's lanes from there: the
# lanes.<key>.worktree of this checkout's record, the record whose main is this checkout. On a remote SSH host
# setup (hostfile.sh's local-vs-remote rule), when no record matches this checkout locally, the matching record
# is found outside the lock by exact canonical git remote identity over one batched SSH call, then re-checked
# under the lock before writing. Nothing else names a checkout's record: a record's repo is a name to show, and a
# checkout's folder may bear another project's. Paths are compared as the folders they name (test -ef), so a
# record that spells its checkout another way (a trailing /., a link) is still this checkout's; each main is
# read whole, NUL-ended, so one with a tab or a newline in it is neither cut short into another path nor passed
# over. The file is read and replaced under one lock (<host>.lock), so two lanes made at once both stay written.
# With no host file nothing is written; with one that has no such record, nothing is written and the line says
# what the Board needs. A file that cannot be written fails.
# Self-contained so conveyor/lanes/research.sh can source it without loading all of conveyor/lib/lane.sh.
lanenote_remote_key() { # <git remote url>
  local u=$1 scheme='' defport='' host='' port='' path='' part
  [ -n "$u" ] || return 1
  case $u in [/.~]* | *[[:space:][:cntrl:]\\?#]*) return 1 ;; esac
  if [[ $u == *://* ]]; then
    [[ $u =~ ^([A-Za-z+]+)://([^/@]+@)?(\[[0-9A-Fa-f:]+\]|[A-Za-z0-9.-]+)(:([0-9]+))?/(.+)$ ]] || return 1
    scheme=${BASH_REMATCH[1],,}; host=${BASH_REMATCH[3],,}; port=${BASH_REMATCH[5]}; path=${BASH_REMATCH[6]}
    case $scheme in
      https) defport=443 ;;
      http) defport=80 ;;
      ssh | git+ssh) defport=22 ;;
      git) defport=9418 ;;
      *) return 1 ;;
    esac
    if [ -n "$port" ]; then
      (( 10#$port >= 1 && 10#$port <= 65535 )) || return 1
      [ "$((10#$port))" = "$defport" ] && port=''
    fi
  elif [[ $u =~ ^([A-Za-z0-9._-]+@)?(\[[0-9A-Fa-f:]+\]|[A-Za-z0-9.-]+):(.+)$ ]]; then
    host=${BASH_REMATCH[2],,}; path=${BASH_REMATCH[3]}
  else
    return 1
  fi
  if [[ $host == \[*\] ]]; then
    [[ $host =~ ^\[[0-9a-f]*:[0-9a-f:]+\]$ ]] || return 1
  else
    [[ $host =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$ ]] || return 1
  fi
  while [[ $path == /* ]]; do path=${path#/}; done
  while [[ $path == */ ]]; do path=${path%/}; done
  path=${path%.git}
  [ -n "$path" ] || return 1
  path=${path,,}
  local -a parts
  IFS=/ read -r -a parts <<<"$path"
  (( ${#parts[@]} >= 2 )) || return 1
  for part in "${parts[@]}"; do
    [[ $part =~ ^[a-z0-9._-]+$ ]] && [ "$part" != . ] && [ "$part" != .. ] || return 1
  done
  printf '%s\n' "$host${port:+:$((10#$port))}/$path"
}
lanenote_remote_match() { # <host file> <main checkout>
  local host=$1 main=$2 name target r u local_key out idx rurl rkey n count=0 match_i='' match_m=''
  local -a recs=()
  local -A by_idx=()
  name=$(uname -n | cut -d. -f1 | tr -c 'A-Za-z0-9._\n-' -)
  target=$(jq -r --arg n "${name:-localhost}" '
    if type == "object" and .ssh != null and .host != $n
       and (.host | type == "string" and test("^[A-Za-z0-9._-]+$"))
       and (.main | type == "string" and test("^/[^[:cntrl:]]*$"))
       and (.ssh | type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._@-]*$"))
    then .ssh else empty end' "$host" 2>/dev/null) || return 3
  [ -n "$target" ] || return 3
  r=$(jq -r '.remote // "origin" | strings' "$main/.conveyor/project.json" 2>/dev/null) || r=''
  case $r in '' | -* | *[[:cntrl:]]*) r=origin ;; esac
  u=$(git -C "$main" remote get-url -- "$r" 2>/dev/null) || return 3
  local_key=$(lanenote_remote_key "$u") || return 3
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
  while IFS=$'\t' read -r idx rurl; do
    [[ $idx =~ ^[0-9]+$ ]] && [ -n "${by_idx[$idx]+x}" ] || continue
    rkey=$(lanenote_remote_key "$rurl") || { unset "by_idx[$idx]"; continue; }
    if [ "$rkey" = "$local_key" ]; then
      match_i=$idx
      match_m=${by_idx[$idx]}
      count=$((count + 1))
    fi
    unset "by_idx[$idx]"
  done <<<"$out"
  [ "$count" = 1 ] || return 3
  printf '%s\t%s\n' "$match_i" "$match_m"
}
lanenote_write_locked() { # <host file> <lane key> <main checkout> <lane folder> [match index] [match main]
  local host=$1 key=$2 main=$3 lane=$4 match_i=${5:-} match_m=${6:-} i='' n m
  local -a a=()
  ( flock 9 || exit 1
    mapfile -d '' a < <(jq -j '.records | arrays | to_entries[] | select(.value | objects | .main | strings | test("\u0000") | not) | "\(.key)\u0000\(.value.main)\u0000"' "$host")
    wait $! || exit 1
    for ((n = 0; n < ${#a[@]}; n += 2)); do
      m=${a[n+1]}
      [ "$m" = "$main" ] || { [[ $m == /* ]] && [ "$m" -ef "$main" ]; } || continue
      i=${a[n]}; break
    done
    if [ -z "$i" ] && [ -n "$match_i" ]; then
      [ "$(jq -r --argjson i "$match_i" '.records[$i].main // empty | strings' "$host" 2>/dev/null)" = "$match_m" ] || exit 3
      i=$match_i
    fi
    [ -n "$i" ] || exit 3
    jq --argjson i "$i" --arg k "$key" --arg w "$lane" '.records[$i].lanes[$k].worktree = $w' "$host" > "$host.lane.$$" && [ -s "$host.lane.$$" ] && mv "$host.lane.$$" "$host"
  ) 9>>"$host.lock"
}
lanenote() { # <host file> <lane key> <main checkout> <lane folder>
  local host=$1 key=$2 main=$3 lane=$4 rc=0 match='' match_i='' match_m=''
  [ -d "$main" ] || return 1
  [ -e "$host" ] || return 0
  lanenote_write_locked "$host" "$key" "$main" "$lane" || rc=$?
  if [ "$rc" = 3 ] && match=$(lanenote_remote_match "$host" "$main"); then
    IFS=$'\t' read -r match_i match_m <<<"$match"
    rc=0
    lanenote_write_locked "$host" "$key" "$main" "$lane" "$match_i" "$match_m" || rc=$?
  fi
  case $rc in
    0) ;;
    3) echo "conveyor: the host file $host has no record of this checkout: the Board shows this lane once a record's lanes.$key.worktree names $lane" >&2 ;;
    *) rm -f "$host.lane.$$"; echo "conveyor: the lane's folder $lane could not be written into the host file $host: the Board does not show this lane" >&2; return 1 ;;
  esac
}
