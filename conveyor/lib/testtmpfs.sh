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
# testtmpfsinfo [<parallel>]: reads the host file's testTmpfs and testTmpMB into TTF_* variables (host, shm, mode,
# dir, slots, need_kb, total_kb, avail_kb, shm_ok, err). mode is false, auto, or path (a folder from /; no size
# check is made for path). Returns 0 when valid, 1 on error (with TTF_ERR set).
testtmpfsinfo() {
  local n=${1:-${SLOT_N:-}} h=() mb=2048 df=''
  TTF_HOST=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json
  TTF_SHM=${CONVEYOR_TEST_SHM:-/dev/shm}
  TTF_MODE=auto TTF_DIR='' TTF_SLOTS='' TTF_NEED_KB='' TTF_TOTAL_KB='' TTF_AVAIL_KB='' TTF_SHM_OK=0 TTF_ERR=''
  if [ -e "$TTF_HOST" ]; then
    mapfile -d '' -t h < <(jq -j '(.testTmpfs | if . == null then "auto" elif . == false then "false"
      elif type == "string" and (. == "auto" or startswith("/")) then . else "?" + tojson end), "\u0000",
      (.testTmpMB // 2048 | tostring), "\u0000"' "$TTF_HOST" 2>/dev/null)
    [ ${#h[@]} = 2 ] || { TTF_ERR="the host file $TTF_HOST cannot be read"; return 1; }
  else
    h=(auto 2048)
  fi
  mb=${h[1]}
  [[ $mb =~ ^[1-9][0-9]{0,6}$ ]] || { TTF_ERR="the host file's testTmpMB ($TTF_HOST) is '$mb': it must be a whole number of MB from 1"; return 1; }
  case ${h[0]} in
    false) TTF_MODE=false; TTF_DIR=/tmp ;;
    auto)
      TTF_MODE=auto
      if [ -z "$n" ] && [ "$(type -t slot_pool)" = function ]; then n=$(slot_pool > /dev/null 2>&1; echo "${SLOT_N:-}"); fi
      [[ $n =~ ^[1-9][0-9]*$ ]] || n=1
      TTF_SLOTS=$n
      TTF_NEED_KB=$((2 * n * mb * 1024))
      [ -d "$TTF_SHM" ] && [ -w "$TTF_SHM" ] && TTF_SHM_OK=1
      if df=$(p_dfk "$TTF_SHM") && read -r TTF_TOTAL_KB _ TTF_AVAIL_KB <<<"$df"; then :; else TTF_TOTAL_KB=''; TTF_AVAIL_KB=''; fi
      if [[ $OSTYPE == linux* ]] && [ "$TTF_SHM_OK" = 1 ] && [[ $TTF_AVAIL_KB =~ ^[0-9]+$ ]] && [ "$TTF_AVAIL_KB" -ge "$TTF_NEED_KB" ]; then
        TTF_DIR=$TTF_SHM
      else
        TTF_DIR=/tmp
      fi ;;
    /*)
      TTF_MODE=path
      case ${h[0]%/}/ in "${HOME:-/nonexistent}"/*) TTF_ERR="the host file's testTmpfs ($TTF_HOST) is '${h[0]}', a folder in your home folder: the engine cases make their folder in /tmp then, outside each test file's share"; return 1 ;; esac
      [ -d "${h[0]}" ] && [ -w "${h[0]}" ] || { TTF_ERR="the host file's testTmpfs ($TTF_HOST) is '${h[0]}', a folder this user cannot write"; return 1; }
      TTF_DIR=${h[0]} ;;
    *) TTF_ERR="the host file's testTmpfs ($TTF_HOST) is ${h[0]#\?}: it must be \"auto\", false or the path of a folder from /"; return 1 ;;
  esac
}

# shellcheck disable=SC2120 # callers may omit <parallel>
testtmpfs() {
  # shellcheck disable=SC2034 # localized so testtmpfsinfo() does not leak globals into callers
  local TTF_HOST TTF_SHM TTF_MODE TTF_DIR TTF_SLOTS TTF_NEED_KB TTF_TOTAL_KB TTF_AVAIL_KB TTF_SHM_OK TTF_ERR
  testtmpfsinfo "$@" || { echo "$TTF_ERR"; return 1; }
  echo "$TTF_DIR"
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
