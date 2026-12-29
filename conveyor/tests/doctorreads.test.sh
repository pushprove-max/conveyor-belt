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
