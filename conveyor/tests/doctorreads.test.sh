#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"

# Doctor used to report ready when ctl rejected an existing control record.
t_doctorbadcontrol() {
  local X out; doctordone
  echo '[' > "$S/conveyor/state/control.json"
  out=$(cd "$S" && bash "$X" doctor 2>&1) && fail "doctor accepted a broken control record"
  grep -qF "missing: cannot read the control record $S/conveyor/state/control.json" <<<"$out" &&
    grep -qx 'build readiness: not ready' <<<"$out" || fail "doctor missed the unreadable record: $out"
}

# Sets the sample's commands to a Rust project's, with a Cargo.toml in its root and a lint tool, and writes the
# machine's service unit with the PATH <path>. PT_HOME is the case's home, whose login shell has ~/.cargo/bin, with a
# cargo in it, on its PATH.
pt_rust() { # <path>
  local u=$XDG_CONFIG_HOME/systemd/user/conveyor-machine.service p=$S/.conveyor/project.json
  PT_HOME=$T/$CASE/home
  # Terminals off: their socket's path is too long under some TMPDIRs, which doctor reports as missing.
  mkdir -p "${u%/*}" "$PT_HOME/.cargo/bin" "${CONVEYOR_DASHBOARD_AUTH%/*}" && : > "$S/Cargo.toml" &&
    printf '{"mode":"off"}\n' > "${CONVEYOR_DASHBOARD_AUTH%/*}/dashboard-term.json" &&
    printf 'PATH=$HOME/.cargo/bin:$PATH\necho hello from the profile\n' > "$PT_HOME/.bash_profile" &&
    printf '#!/bin/sh\n' > "$PT_HOME/.cargo/bin/cargo" && chmod +x "$PT_HOME/.cargo/bin/cargo" &&
    printf '[Service]\nEnvironment="PATH=%s"\nExecStart="%s" "%s" machine\n' "$1" "$BASH" "$X" > "$u" &&
    jq '.lint = {commands: [{files: ["*.toml"], run: "command -v tomlint >/dev/null || { echo no tomlint; exit 127; }; tomlint"}]}
      | .test.command = "RUSTFLAGS=\"-D warnings\" cargo test" | .test.full = "./gradlew test" | del(.test.fileCommand)' "$p" > "$p.new" &&
    mv "$p.new" "$p" || fail "the Rust sample was not made"
}
# With PT_ONLY set, the tools check alone: a whole doctor takes many times as long, and only its readiness lines need it.
# With PT_NOCMD set, a doctor that runs no project command. The sample's service is a systemd unit, so the system is
# Linux unless <env> says another.
pt_doctor() { # [<env>...]
  (cd "$S" && env -u CARGO_HOME -u GOPATH HOME="$PT_HOME" SHELL="$BASH" CONVEYOR_HOST_OS=Linux "$@" \
    bash "$X" doctor ${PT_ONLY:+--project-tools} ${PT_NOCMD:+--no-project-commands} 2>&1)
}

# Bug caught (#4781): cargo was in ~/.cargo/bin, which the login shell has on its PATH and the service has not, and
# doctor said "build readiness: ready", so the first card's test run ended in "command not found".
t_doctorprojecttools() {
  local X out PT_HOME svc=$T/$CASE/svc u; doctordone
  u=$XDG_CONFIG_HOME/systemd/user/conveyor-machine.service
  mkdir -p "$svc"; pt_rust "$svc"
  # 1. No program is found: a line for each, with what needs it, the folder and a fix.
  out=$(pt_doctor) && fail "doctor passed with no cargo on the service's PATH: $out"
  grep -qF "missing: cargo, for test.command, Cargo.toml: it is not on the PATH of the service $u, but in $PT_HOME/.cargo/bin, which is on the PATH of your login shell; fix: run conveyor.sh install-service in $S, then conveyor.sh machine-restart" <<<"$out" &&
    grep -qF "missing: ./gradlew, for test.full: $S/gradlew is not a program that can run; fix: " <<<"$out" &&
    grep -qF "missing: tomlint, for lint command 1: it is not on the PATH of the service $u" <<<"$out" &&
    grep -qx 'build readiness: not ready' <<<"$out" || fail "doctor did not name the tools the service cannot find: $out"
  # 2. All found, cargo and tomlint on the service's PATH alone: no new line, and ready.
  printf '#!/bin/sh\n' | tee "$svc/cargo" "$svc/tomlint" > "$S/gradlew" && chmod +x "$svc/cargo" "$svc/tomlint" "$S/gradlew" || fail "the tools were not made"
  out=$(pt_doctor) || fail "doctor failed with the project's tools found: $out"
  ! grep -qE '^missing: (cargo|tomlint|\./gradlew)|^not checked: the program of' <<<"$out" && grep -qx 'build readiness: ready' <<<"$out" ||
    fail "doctor reported a tool that is there: $out"
  # 3. No service: this shell's PATH, which has cargo, is used, and doctor says so.
  rm "$u"
  out=$(PT_ONLY=1 pt_doctor PATH="$svc:$PATH") || fail "doctor failed with cargo on its own PATH and no service: $out"
  grep -qF "note: this machine has no conveyor-machine service, so the project's tools are looked for on this shell's PATH" <<<"$out" ||
    fail "doctor did not say which PATH it used: $out"
}

# Bug caught: doctor could not read the ESLint command that setup writes, which starts with a `[ -x <path> ]` test, so
# it said "not checked" and "build readiness: ready" with no ESLint in the project.
t_doctortoolseslint() {
  local X out es PT_HOME svc=$T/$CASE/svc p; doctordone
  p=$S/.conveyor/project.json
  mkdir -p "$svc"; pt_rust "$svc"
  # Each other tool is there, so ESLint alone decides the readiness.
  printf '#!/bin/sh\n' | tee "$svc/cargo" > "$S/gradlew" && chmod +x "$svc/cargo" "$S/gradlew" || fail "the tools were not made"
  es=$(. "$SRC/lib/setup.sh" && printf '%s' "$READY_ESLINT") && [ -n "$es" ] || fail "setup's ready ESLint command was not read"
  jq --arg r "$es" '.lint = {commands: [{files: ["*.js"], run: $r}]}' "$p" > "$p.new" && mv "$p.new" "$p" || fail "the ESLint entry was not written"
  out=$(PT_NOCMD=1 pt_doctor) && fail "doctor passed with no ESLint in the project: $out"
  grep -qF "missing: node_modules/.bin/eslint, for lint command 1: $S/node_modules/.bin/eslint is not a program that can run" <<<"$out" &&
    grep -qx 'build readiness: not ready' <<<"$out" || fail "doctor did not name the missing ESLint: $out"
  mkdir -p "$S/node_modules/.bin" && cp "$S/gradlew" "$S/node_modules/.bin/eslint" || fail "ESLint was not made"
  out=$(PT_ONLY=1 pt_doctor) && [ -z "$out" ] || fail "doctor reported an ESLint that is there: $out"
}

# Bug caught: the argument with which a doctor asks a build machine over ssh was offered to users as an option, in the
# help, the usage message and the guide.
t_doctortoolsinternal() {
  local X out; doctordone
  out=$(cd "$S" && bash "$X" doctor --help 2>&1) || fail "doctor --help failed: $out"
  grep -qF -- 'doctor [--no-project-commands]' <<<"$out" && ! grep -qF -- --project-tools <<<"$out" || fail "doctor --help offers the ssh argument: $out"
  out=$(cd "$S" && bash "$X" doctor --other 2>&1) && fail "doctor took an unknown option: $out"
  [ "$out" = 'usage: conveyor.sh doctor [--no-project-commands]' ] || fail "doctor's usage message offers the ssh argument: $out"
  # The guide is searched as text: a page has no behavior to run.
  out=$(grep -nF -- '`doctor` also checks that Conveyor finds' "$SRC/../docs/commands.md") || fail "the guide does not name the tools check"
  ! out=$(grep -rnF -- --project-tools "$SRC/../docs") || fail "the guide offers the ssh argument: $out"
}

# Bug caught: install-service wrote a new PATH to the unit of a service that goes on with its old one, and doctor read
# the file and said ready. And with no service, doctor used a foreground loop's PATH in place of its own; on a Mac, a
# systemd unit left from Linux counted as the service, so it did that too, with no note.
t_doctortoolsrunning() {
  local X out own mac PT_HOME svc=$T/$CASE/svc m pid; doctordone
  m=$XDG_CONFIG_HOME/conveyor/machine
  mkdir -p "$svc" "$m"; pt_rust "$svc"
  ln -s "$PT_HOME/.cargo/bin/cargo" "$svc/cargo" && mkfifo "$T/$CASE/up" "$T/$CASE/hold" || fail "cargo or the FIFOs were not made"
  # A stand-in for the running loop, started with the old PATH: it says it is up, then waits to be let go.
  env PATH="$T/$CASE/old" "$BASH" -c 'echo up > "$1"; read -r _ < "$2"' _ "$T/$CASE/up" "$T/$CASE/hold" & pid=$!
  read -r _ < "$T/$CASE/up"
  jq -cn --argjson p "$pid" --arg t "$(p_started "$pid")" '{pid: $p, started: $t}' > "$m/loop.json"
  out=$(PT_ONLY=1 pt_doctor)
  mac=$(PT_ONLY=1 pt_doctor CONVEYOR_HOST_OS=Darwin PATH="$svc:$PATH")
  rm "$XDG_CONFIG_HOME/systemd/user/conveyor-machine.service"
  own=$(PT_ONLY=1 pt_doctor PATH="$svc:$PATH")
  kill "$pid"; wait "$pid" 2>/dev/null
  grep -qF "missing: cargo, for test.command, Cargo.toml: it is not on the PATH of the machine's running Conveyor (pid $pid)" <<<"$out" ||
    fail "doctor read the unit file in place of the running process's PATH: $out"
  grep -qF "note: this machine has no conveyor-machine service, so the project's tools are looked for on this shell's PATH" <<<"$own" &&
    ! grep -q '^missing: cargo' <<<"$own" || fail "doctor did not use its own PATH with no service: $own"
  grep -qF "note: this machine has no conveyor-machine service, so the project's tools are looked for on this shell's PATH" <<<"$mac" &&
    ! grep -q '^missing: cargo' <<<"$mac" || fail "doctor on a Mac took a systemd unit for its service: $mac"
}

# Bug caught: on macOS, which has no /proc, doctor read the plist that install-service had rewritten, not the PATH the
# agent still runs with, and named no missing cargo.
t_doctortoolsmac() {
  local h=$T/$CASE/home; setup '[]'
  mkdir -p "$h/Library/LaunchAgents" "$h/.cargo/bin" "$XDG_CONFIG_HOME/conveyor/machine" && : > "$R/Cargo.toml" &&
    printf '#!/bin/sh\n' > "$h/.cargo/bin/cargo" && chmod +x "$h/.cargo/bin/cargo" &&
    printf '{"pid":4242,"started":"Thu Dec 31 09:00:00 2026"}\n' > "$XDG_CONFIG_HOME/conveyor/machine/loop.json" &&
    printf '<plist version="1.0"><dict><key>ProgramArguments</key><array><string>/x/conveyor.sh</string></array><key>EnvironmentVariables</key><dict><key>PATH</key><string>%s</string></dict></dict></plist>\n' \
      "$h/.cargo/bin" > "$h/Library/LaunchAgents/conveyor-machine.plist" || fail "the Mac's files were not made"
  # shellcheck disable=SC2016 # expanded inside fx_in
  PT_MAC=$h fx_in '
    . "$HERE/lib/install.sh" && . "$HERE/lib/doctor.sh" || exit 9
    # The two answers of a Mac: ps -E gives the environment the agent started with, the other call its start time.
    ps() { case "$*" in "-E "*) echo "bash /x/conveyor.sh machine HOME=/x PATH=/old/bin SHELL=/bin/zsh" ;; *) echo "S Thu Dec 31 09:00:00 2026" ;; esac; }
    HOME=$PT_MAC SHELL=/none P_OS=Darwin tooldoctor && echo "the check passed"'
  grep -qF "Cargo.toml: it is not on the PATH of the machine's running Conveyor (pid 4242)" "$T/$CASE/run.out" &&
    ! grep -qF 'the check passed' "$T/$CASE/run.out" || fail "doctor did not use the agent's own PATH: $(cat "$T/$CASE/run.out")"
}

# Bug caught: with the loop on a build machine, doctor left that machine's missing tools out and said ready.
t_doctortoolsremote() {
  local X out PT_HOME svc=$T/$CASE/svc rc=$T/$CASE/remote host; doctordone
  host=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "$svc" "$T/$CASE/sshbin"; pt_rust "$svc"; printf '#!/bin/sh\n' > "$S/gradlew"; chmod +x "$S/gradlew"
  # The build machine's own config, with the service; this machine has none, and a host file that names the other.
  cp -a "$XDG_CONFIG_HOME" "$rc" && rm "$XDG_CONFIG_HOME/systemd/user/conveyor-machine.service" &&
    jq '. + {host: "buildbox", ssh: "buildbox"}' "$host" > "$host.new" && mv "$host.new" "$host" || fail "the two machines were not made"
  # stub: ssh, with no network: the command runs here with the build machine's config, or, with PT_OLD set, as an
  # engine there from before --project-tools answers.
  cat > "$T/$CASE/sshbin/ssh" <<'EOF'
#!/usr/bin/env bash
while [ "$1" != -- ]; do shift; done
[ "$2" = buildbox ] || exit 255
case ${PT_OLD:-}:$3 in 1:*--project-tools*) echo 'usage: conveyor.sh doctor [--no-project-commands]' >&2; exit 2 ;; esac
XDG_CONFIG_HOME=$PT_REMOTE exec bash -c "$3"
EOF
  chmod +x "$T/$CASE/sshbin/ssh"
  # The question alone, as tooldoctor() asks it: a whole doctor for each answer would only repeat its other checks.
  pt_ask() { (export PT_REMOTE=$rc PT_OLD=${1:-} HOME=$PT_HOME PATH=$T/$CASE/sshbin:$PATH; unset CARGO_HOME GOPATH
    HERE=$D/conveyor MAIN=$S HOST=$host; . "$HERE/lib/hostlocal.sh" && . "$HERE/lib/doctor.sh" && remotetools cargo 2>&1); }
  # 1. No cargo on the service's PATH there.
  out=$(pt_doctor PT_REMOTE="$rc" PATH="$T/$CASE/sshbin:$PATH") && fail "doctor passed with no cargo on the build machine: $out"
  grep -qF "missing: on the build machine buildbox: cargo, for test.command, Cargo.toml: it is not on the PATH of the service $rc/systemd/user/conveyor-machine.service" <<<"$out" &&
    grep -qx 'build readiness: not ready' <<<"$out" || fail "doctor did not name the build machine's missing tool: $out"
  # 2. No answer to the question: not taken as all found.
  out=$(pt_ask 1) && fail "doctor passed with no answer from the build machine: $out"
  grep -qF "missing: an answer from the build machine buildbox on the project's tools (cargo): usage:" <<<"$out" ||
    fail "doctor did not say that the build machine gave no answer: $out"
  # 3. Found there.
  printf '#!/bin/sh\n' | tee "$svc/cargo" > "$svc/tomlint" && chmod +x "$svc/cargo" "$svc/tomlint"
  out=$(pt_ask) && [ -z "$out" ] || fail "doctor reported a tool that is there on the build machine: $out"
}

# Bug caught: a variable or a wrapper before the program, or a shell builtin, read as the tool, so doctor would report a
# tool that is there or miss one that is not. "-" is a command doctor says it did not check.
t_doctortoolword() {
  local c want got
  . "$SRC/lib/doctor.sh"
  while IFS='|' read -r want c; do
    [[ $want != '#'* ]] || continue
    got=$(HOME=/h toolword "$c") || got=-
    [ "$got" = "$want" ] || fail "the program of [$c] is [$got], not [$want]"
  done <<'EOF'
cargo|cargo test
cargo|  A=1 B="two words" C='x y' cargo test && echo done
# fixed limit: a command's text, read and never run
cargo|env A=1 timeout 300 cargo test
npm|npm ci; echo done
./gradlew|./gradlew test
/h/.cargo/bin/cargo|~/.cargo/bin/cargo test
-|cd app && cargo test
ruff|command -v ruff >/dev/null || exit 127
ty|command -v ty >/dev/null || { echo 'lint: missing ty'; exit 127; }; mapfile -d '' f < <(git ls-files -z); ty check
-|command -v ruff >/dev/null || exit 0
cargo|[ -x ci/env ] || exit 1; cargo test
-|[ -x ci/env ] || exit 0; cargo test
-|[ -x ci/env ] && cargo test
-|command -v ruff >/dev/null && ruff check
-|PATH=/x/bin cargo test
# fixed limit: a command's text, read and never run
-|timeout -k 5 300 cargo test
-|"$TOOL" test
-|~other/bin/cargo test
EOF
}

# A failed issue list used to count as a successful readiness check.
t_doctorbadissues() {
  local X out; doctordone
  echo '[' > "$G/issues" # the fixture's issue list command fails to parse this
  out=$(cd "$S" && bash "$X" doctor 2>&1) && fail "doctor accepted a failed issue list"
  grep -qF 'open issues not checked' <<<"$out" &&
    grep -qx 'build readiness: not ready' <<<"$out" || fail "doctor hid the failed issue list: $out"
}

# Doctor used to fetch the whole history into a disposable repository on each call.
t_doctormirror() {
  local X out p tip m rc; doctordone
  m=$V/mirror.git
  p=$S/.conveyor/project.json
  jq '{commit:.plugin.commit}' "$p" > "$S/.git/conveyor-engine.json" &&
    jq 'del(.plugin.commit) | .plugin.follow = "main"' "$p" > "$p.new" && mv "$p.new" "$p" &&
    git -C "$D" commit -q --allow-empty -m newer && git -C "$D" push -q origin main &&
    tip=$(git -C "$D" rev-parse HEAD) || fail "could not advance the plugin branch"
  # Doctor showed only the final install summary, losing the cause from the failed background take.
  mv "$m.lock" "$m.saved" && mkdir "$m.lock" || fail "could not block the mirror lock"
  out=$(cd "$S" && bash "$X" take --force 2>&1); rc=$?
  rmdir "$m.lock" && mv "$m.saved" "$m.lock" || fail "could not restore the mirror lock"
  [ "$rc" != 0 ] && jq -cn --argjson rc "$rc" --arg out "$out" '{exit:$rc, output:$out}' > "$S/.git/conveyor-engine.log" ||
    fail "could not record the failed take: $out"
  # Try the install lock while Git updates the mirror, before it publishes the new tip.
  git -C "$m" config core.hooksPath "$m/hooks" || fail "could not set mirror hooks"
  cat > "$m/hooks/reference-transaction" <<'EOF'
#!/usr/bin/env bash
[ "$1" = prepared ] || exit 0
flock -n 8 8>>../mirror.git.lock
echo $? > lock-result
EOF
  chmod +x "$m/hooks/reference-transaction" || fail "could not set the mirror lock probe"
  out=$(cd "$S" && bash "$X" doctor 2>&1) || fail "doctor failed: $out"
  grep -q 'last failure: .*mirror\.git\.lock' <<<"$out" || fail "doctor hid the install error: $out"
  grep -qF "1 commit behind the plugin's main ($tip)" <<<"$out" &&
    [ "$(git -C "$m" rev-parse main)" = "$tip" ] && [ "$(cat "$m/lock-result")" = 1 ] ||
    fail "doctor did not count the new tip in the locked install mirror: $out"
}

# Bug caught: on Linux with only a general ~/.codex (mode 0775, non-credential files), doctor passed and cards
# started building before blocking at the Codex review step instead of failing with the login command.
t_doctorcodexcred() {
  [[ $OSTYPE == linux* ]] || return 0
  local X out home=$T/$CASE/home cred=$T/$CASE/codex-auth host ctl
  doctordone
  host=$XDG_CONFIG_HOME/conveyor/host.json
  ctl=$S/conveyor/state/control.json
  mkdir -p "$home/.codex" && chmod 775 "$home/.codex" &&
    echo personal > "$home/.codex/AGENTS.md" &&
    printf '{"tokens":{"access_token":"t"}}\n' > "$home/.codex/auth.json" && chmod 600 "$home/.codex/auth.json" &&
    jq '.reviewer = {cli: "codex", model: "cx-1", effort: "low"}' "$ctl" > "$ctl.new" && mv "$ctl.new" "$ctl" ||
    fail "could not prepare general ~/.codex fixture"
  # 1. General ~/.codex fails doctor and names the folder and command.
  out=$(cd "$S" && env -u CONVEYOR_CODEX_LOGIN_HOME HOME="$home" CODEX_HOME="$home/.codex" bash "$X" doctor 2>&1) &&
    fail "doctor passed with general ~/.codex: $out"
  grep -qF "missing: Linux Codex review refuses to bind a general-purpose or unsafe credential directory ($home/.codex) writable; fix: run 'conveyor.sh login codex --account <name>'" <<<"$out" &&
    grep -qx 'build readiness: not ready' <<<"$out" ||
    fail "doctor did not report general ~/.codex failure with folder and command: $out"
  # 2. Dedicated mode-0700 credential-only codexAuthHome clears the refusal.
  mkdir -p -m 700 "$cred" && printf '{"tokens":{"access_token":"t"}}\n' > "$cred/auth.json" && chmod 600 "$cred/auth.json" &&
    jq --arg d "$cred" '.codexAuthHome = $d' "$host" > "$host.new" && mv "$host.new" "$host" ||
    fail "could not configure codexAuthHome"
  out=$(cd "$S" && env -u CONVEYOR_CODEX_LOGIN_HOME HOME="$home" CODEX_HOME="$home/.codex" bash "$X" doctor 2>&1) || true
  ! grep -qF 'Linux Codex review refuses' <<<"$out" ||
    fail "doctor still refused after setting credential-only codexAuthHome: $out"
  # 3. Proxy-routed Codex review skips the credential-home refusal.
  jq 'del(.codexAuthHome) | .codexProxy = {kind: "proxy", baseUrl: "http://127.0.0.1:9/v1", roles: {reviewer: "proxy"}}' "$host" > "$host.new" && mv "$host.new" "$host" ||
    fail "could not configure codexProxy"
  out=$(cd "$S" && env -u CONVEYOR_CODEX_LOGIN_HOME HOME="$home" CODEX_HOME="$home/.codex" bash "$X" doctor 2>&1) || true
  ! grep -qF 'Linux Codex review refuses' <<<"$out" ||
    fail "doctor refused a proxy-routed Codex review: $out"
}
