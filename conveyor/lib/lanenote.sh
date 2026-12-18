# SPDX-License-Identifier: Apache-2.0
# The lane's folder, written into the host file for the Board, which reads each record's lanes from there: the
# lanes.<key>.worktree of this checkout's record, the record whose main is this checkout. Nothing else names a
# checkout's record: a record's repo is a name to show, and a checkout's folder may bear another project's. Paths
# are compared as the folders they name (test -ef), so a record that spells its checkout another way (a trailing /.,
# a link) is still this checkout's; each main is read whole, NUL-ended, so one with a tab or a newline in it is
# neither cut short into another path nor passed over. The file is read and replaced under one lock (<host>.lock),
# so two lanes made at once both stay written. With no host file nothing is written; with one that has no such
# record, nothing is written and the line says what the Board needs. A file that cannot be written fails.
# Self-contained so conveyor/lanes/research.sh can source it without loading all of conveyor/lib/lane.sh.
lanenote() { # <host file> <lane key> <main checkout> <lane folder>
  local host=$1 key=$2 main=$3 lane=$4
  [ -d "$main" ] || return 1
  [ -e "$host" ] || return 0
  ( flock 9 || exit 1
    mapfile -d '' a < <(jq -j '.records | arrays | to_entries[] | select(.value | objects | .main | strings | test("\u0000") | not) | "\(.key)\u0000\(.value.main)\u0000"' "$host")
    wait $! || exit 1
    i=
    for ((n = 0; n < ${#a[@]}; n += 2)); do
      m=${a[n+1]}
      [ "$m" = "$main" ] || { [[ $m == /* ]] && [ "$m" -ef "$main" ]; } || continue
      i=${a[n]}; break
    done
    [ -n "$i" ] || exit 3
    jq --argjson i "$i" --arg k "$key" --arg w "$lane" '.records[$i].lanes[$k].worktree = $w' "$host" > "$host.lane.$$" && [ -s "$host.lane.$$" ] && mv "$host.lane.$$" "$host"
  ) 9>>"$host.lock"
  case $? in
    0) ;;
    3) echo "conveyor: the host file $host has no record of this checkout: the Board shows this lane once a record's lanes.$key.worktree names $lane" >&2 ;;
    *) rm -f "$host.lane.$$"; echo "conveyor: the lane's folder $lane could not be written into the host file $host: the Board does not show this lane" >&2; return 1 ;;
  esac
}
