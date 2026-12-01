# SPDX-License-Identifier: Apache-2.0
# The temp space of a test run: the host file's testTmpfs (docs/setup.md). On Linux, /dev/shm (a tmpfs, in RAM) takes
# the place of /tmp, so a test that writes many small files waits on no disk.
# testtmpfs [<parallel>]: prints the folder a test run makes its temp files in, by the host file's testTmpfs:
# - "auto", or unset: /dev/shm (CONVEYOR_TEST_SHM names another folder, for a test) on Linux, when this user can
#   write it and it has at least 2 * <parallel> * testTmpMB free (testTmpMB: 2048 when unset, each test file's share,
#   .conveyor/test-share.sh); else /tmp, with no message. <parallel> is the most test files at once: the size of the
#   machine's pool of test slots (SLOT_N, else slot_pool of lib/slots.sh when it is sourced), else 1.
# - false: /tmp.
# - a path from /: that folder, which this user must be able to write, outside $HOME: in a TMPDIR under $HOME the
#   engine cases make their folder in /tmp (conveyor/tests/lib.sh), outside the test file's share and its cleanup.
# Any other value, a testTmpMB that is not a whole number of MB from 1, a host file that cannot be read or a named
# folder under $HOME or that this user cannot write: it prints why and fails, and no test runs.
testtmpfs() {
  local host=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json shm=${CONVEYOR_TEST_SHM:-/dev/shm} n=${1:-${SLOT_N:-}} h=() f
  if [ -e "$host" ]; then
    mapfile -d '' -t h < <(jq -j '(.testTmpfs | if . == null then "auto" elif . == false then "false"
      elif type == "string" and (. == "auto" or startswith("/")) then . else "?" + tojson end), "\u0000",
      (.testTmpMB // 2048 | tostring), "\u0000"' "$host" 2>/dev/null)
    [ ${#h[@]} = 2 ] || { echo "the host file $host cannot be read"; return 1; }
  else
    h=(auto 2048)
  fi
  [[ ${h[1]} =~ ^[1-9][0-9]{0,6}$ ]] || { echo "the host file's testTmpMB ($host) is '${h[1]}': it must be a whole number of MB from 1"; return 1; }
  case ${h[0]} in
    false) echo /tmp ;;
    auto)
      if [ -z "$n" ] && [ "$(type -t slot_pool)" = function ]; then n=$(slot_pool > /dev/null 2>&1; echo "${SLOT_N:-}"); fi
      [[ $n =~ ^[1-9][0-9]*$ ]] || n=1
      f=$(df -Pk "$shm" 2>/dev/null | awk 'NR == 2 { print $4 }')
      if [[ $OSTYPE == linux* ]] && [ -d "$shm" ] && [ -w "$shm" ] && [[ $f =~ ^[0-9]+$ ]] && [ "$f" -ge $((2 * n * h[1] * 1024)) ]; then
        echo "$shm"
      else
        echo /tmp
      fi ;;
    /*) case ${h[0]%/}/ in "${HOME:-/nonexistent}"/*) echo "the host file's testTmpfs ($host) is '${h[0]}', a folder in your home folder: the engine cases make their folder in /tmp then, outside each test file's share"; return 1 ;; esac
      [ -d "${h[0]}" ] && [ -w "${h[0]}" ] || { echo "the host file's testTmpfs ($host) is '${h[0]}', a folder this user cannot write"; return 1; }
      echo "${h[0]}" ;;
    *) echo "the host file's testTmpfs ($host) is ${h[0]#\?}: it must be \"auto\", false or the path of a folder from /"; return 1 ;;
  esac
}

# testtmpenv <file>: exports TMPDIR as testtmpfs gives it, for the test command of testonce() (lib/testrun.sh), when
# TMPDIR is not set: a TMPDIR the engine has already is kept. When testtmpfs fails, its reason goes to <file> (the
# run's output) and it fails.
testtmpenv() {
  [ -z "${TMPDIR:-}" ] || return 0
  local d
  d=$(testtmpfs) || { echo "conveyor: the test command did not start: $d" > "$1"; return 1; }
  export TMPDIR=$d
}
