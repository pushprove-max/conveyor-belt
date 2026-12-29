# SPDX-License-Identifier: Apache-2.0
# Case helpers from install.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file
. "$(dirname "${BASH_SOURCE[0]}")/engine.sh"

# Two commits of Conveyor in a code repo whose origin is a bare repo beside it, as `install` clones from: $A takes a
# cap of 1 to 8 only, $B is this code. The installs go under $XDG_DATA_HOME, in $V. Made once per run (codemake,
# lib.sh template) and copied: made afresh, with its copy of the engine, it cost each case about 0.35 s; copied, 0.03 s.
coderepo() {
  codeenv; template code codemake && mkdir -p "$T/$CASE" && cp -a "$FIXTURE.code/code" "$D" && cp -a "$FIXTURE.code/code.git" "$D.git" \
    && git -C "$D" remote set-url origin "$D.git" && A=$(git -C "$D" rev-parse HEAD~1) && B=$(git -C "$D" rev-parse HEAD) \
    || fail "the code repo was not made"
}
# The names coderepo sets for the case's folder, also for a case whose code repo comes copied in a template (doctordone).
codeenv() {
  # CLAUDE_CONFIG_DIR: the case's own, as an install writes auto-update in Claude Code's settings (autoupdate(), lib/lean.sh).
  export XDG_DATA_HOME=$T/$CASE/data CLAUDE_CONFIG_DIR=$T/$CASE/claude; V=$T/$CASE/data/conveyor/versions; D=$T/$CASE/code
}
# In a subshell, show boardloops the foreground Board until the fixture starts its replacement.
foreground_board() { # <installed commit>
  export TEST_BOARD_LOOP="$V/$1/.claude/scripts/dashboard.sh"
  ps() {
    command ps "$@"
    if [ "$*" = "-A -ww -o pid=,ppid=,args=" ] && [ ! -e "$STUB/board-start" ]; then
      echo "999999 1 bash $TEST_BOARD_LOOP --loop"
    fi
  }
  export -f ps
}
# capbound <control.sh> <n>: change only the cap's upper bound. Fail unless exactly one cap bound matches.
capbound() {
  local re='\.cap | type == "number" and \. >= 1 and \. <= '
  [ "$(grep -o "$re"'100 and' "$1" | wc -l)" = 1 ] && sed -i "s/\\($re\\)100 and/\\1$2 and/" "$1" && grep -q "$re$2 and" "$1"
}
codemake() { # <folder>: the code repo coderepo copies, in <folder>/code, its origin in <folder>/code.git
  local D=$1/code
  mkdir -p "$1" && git init -q --bare -b main "$D.git" && git clone -q "$D.git" "$D" 2>/dev/null || return 1
  # The engine without its tests (half its files): no case runs them, and every case copies, clones and hashes the rest.
  ln -s "$SRC/../.claude" "$D/.claude"; copy_engine "$D/conveyor"
  capbound "$D/conveyor/lib/control.sh" 8 || { echo "the old code's cap bound was not set" >&2; return 1; }
  git -C "$D" add -A && git -C "$D" commit -qm A && cp "$SRC/lib/control.sh" "$D/conveyor/lib/" && git -C "$D" commit -qam B \
    && git -C "$D" push -q origin main || { echo "the code repo's commits were not made" >&2; return 1; }
}
# After coderepo: C, a commit of it with no machine's Conveyor (as every commit before it), installed.
machineless() {
  sed -i '/^cmd machine /d' "$D/conveyor/conveyor.sh" && git -C "$D" commit -qam C && C=$(git -C "$D" rev-parse HEAD) && git -C "$D" push -q origin main \
    && bash "$D/conveyor/conveyor.sh" install "$C" >/dev/null || fail "the commit with no machine's Conveyor was not installed"
}
# The fixture of the service's cases (service.test.sh, serviceown.test.sh), the Board's (board.test.sh) and shim.sh's
# from a plugin copy (shim.test.sh).
service_start() { # main and a code repo whose commit A is installed; systemctl and launchctl stubs
  export XDG_CONFIG_HOME=$T/$CASE/config # the host file it makes records in is the case's own, not the other cases'
  setup '[]'; coderepo; trap 'chmod -R u+w "$T/$CASE"' EXIT
  bash "$D/conveyor/conveyor.sh" install "$A" >/dev/null || fail "install of $A failed"
  # A unit or agent named stuck cannot be stopped; agents east and stuck are loaded, every other is not. With
  # $STUB/nomachine, the machine's unit does not start.
  printf '#!/bin/sh\necho "systemctl $*" >> "$STUB/svc"\ncase "$*" in *stuck*) exit 1;; *"enable --now conveyor-machine"*) [ ! -e "$STUB/nomachine" ];; esac\n' > "$STUB/systemctl"
  printf '#!/bin/sh\necho "launchctl $*" >> "$STUB/svc"\ncase "$*" in "bootout "*stuck*) exit 1;; "print "*east*|"print "*stuck*) exit 0;; print*) exit 1;; esac\n' > "$STUB/launchctl"
  chmod +x "$STUB/systemctl" "$STUB/launchctl"
}
