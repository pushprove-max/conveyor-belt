# SPDX-License-Identifier: Apache-2.0
# Case helpers from servicerenew.test.sh that other case files use too: each file that uses one sources this file.

# The machine's loop as its service runs it, faked: $STUB/fakeloop <commit> starts a process that stays alive and
# writes MACH/loop.json naming it and <commit>, as machineloop writes it. The systemctl and launchctl stubs run it when
# they start the machine's service, on the commit its unit or agent names, unless $STUB/norestart is there; when
# $STUB/packat names a pack, they first note its tests field as it is then ($STUB/packseen). Each process ends with
# the case. The stubs note every call in $STUB/svc.
fakeloops() {
  mkdir -p "$STUB"
  # It keeps no file of its caller open (the engine's copy of stderr among them): a $( ) that ran the stub would wait
  # for it to end.
  cat > "$STUB/fakeloop" <<'EOF'
#!/usr/bin/env bash
for n in {3..255}; do eval "exec $n>&-"; done
sleep 600 </dev/null >/dev/null 2>&1 & # sleep: the faked loop's process, alive until the case ends it
p=$!; echo "$p" >> "$STUB/pids"
s=$(LC_ALL=C ps -o lstart= -p "$p" | sed 's/^ *//; s/ *$//')
mkdir -p "$XDG_CONFIG_HOME/conveyor/machine"
jq -cn --argjson p "$p" --arg t "$s" --arg c "$1" '{pid: $p, started: $t, commit: $c}' > "$XDG_CONFIG_HOME/conveyor/machine/loop.json"
EOF
  cat > "$STUB/started" <<'EOF'
#!/bin/sh
[ ! -e "$STUB/norestart" ] || exit 0
[ ! -e "$STUB/packat" ] || jq -c '.tests' "$(cat "$STUB/packat")" >> "$STUB/packseen"
exec "$STUB/fakeloop" "$(sed -n 's|.*/versions/\([0-9a-f]\{40\}\)/conveyor/conveyor\.sh.*|\1|p' "$1" | head -1)"
EOF
  printf '#!/bin/sh\necho "systemctl $*" >> "$STUB/svc"\ncase "$*" in "--user restart conveyor-machine.service") exec "$STUB/started" "$XDG_CONFIG_HOME/systemd/user/conveyor-machine.service";; esac\n' > "$STUB/systemctl"
  printf '#!/bin/sh\necho "launchctl $*" >> "$STUB/svc"\ncase "$*" in "bootstrap "*conveyor-machine.plist) exec "$STUB/started" "$3";; print*) exit 1;; esac\n' > "$STUB/launchctl"
  chmod +x "$STUB/fakeloop" "$STUB/started" "$STUB/systemctl" "$STUB/launchctl"
  # A run of these cases under a machine's Conveyor carries its mark, which tells servicerenew it runs inside it.
  unset CONVEYOR_MACHINE_ID
  trap 'kill $(cat "$STUB/pids" 2>/dev/null) 2>/dev/null; chmod -R u+w "$T/$CASE"' EXIT
}
