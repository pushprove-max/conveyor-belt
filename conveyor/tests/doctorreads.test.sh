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
