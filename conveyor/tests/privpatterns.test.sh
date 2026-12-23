#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: privacy/check.sh pattern exemptions and TTY handling (split out of privacy.test.sh to keep each file <= 600 lines).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug (#783): release 1.6.0 was refused on a Board test's SWE-bench task ID, task-django__django-15347, whose "sk-..."
# read as a secret key. A task ID, with its task- prefix (1) or without (2), is not a hit; an sk- key on its own (3),
# after = (4) or in quotes (5) still is.
t_privswebench() {
  local c=$SRC/privacy/check.sh d=$T/$CASE k; mkdir -p "$d"; k="sk-$(printf 'a%.0s' $(seq 24))"
  printf '%s\n' "act(bp(w), 'task-django__django-15347')" 'astropy__astropy-12907' "$k" "KEY=$k" "\"$k\"" > "$d/f"
  [ "$("$c" "$d/f")" = "$(printf '%s\n' "$d/f:3: token" "$d/f:4: token" "$d/f:5: token")" ] || fail "task IDs and keys: $("$c" "$d/f")"
  "$c" "$SRC/../.claude/scripts/__tests__/dashboard-view.ct2-bench-4.test.mjs" || fail "the Benchmarks tab test is a hit"
}

# Bug: the release was refused on docs that name git${AT}github.com, a git SSH address, not a person's email. A git SSH
# address (lines 1 to 4) and a <scheme>:// login (6, issue #3989) are not hits; a bare address at those hosts (5),
# git${AT} at another host with no colon or scheme (7), and an address beside an SSH address on its line (8) still are.
# An example address before a colon (9) still passes.
t_privssh() {
  local c=$SRC/privacy/check.sh f=$T/$CASE/f out; mkdir -p "$T/$CASE"
  printf '%s\n' "fails with git${AT}github.com: Permission denied" "clone git${AT}codeberg.org:o/r.git" "ssh://git${AT}git.sr.ht/~o/r" \
    "git${AT}gitlab.com" "someone${AT}github.com" "ssh://someone${AT}gitlab.com/o/r" "git${AT}corp.io" \
    "git${AT}github.com:o/r by someone${AT}gmail.com" "t${AT}example.com: the test user" > "$f"
  out=$("$c" "$f"); [ "$out" = "$(printf '%s\n' "$f:5: email" "$f:7: email" "$f:8: email")" ] || fail "hits: $out"
}

# Bug (#3989): releases were refused on made-up user:pass logins in web addresses. A plain <scheme>:// login (1, 2) is
# not a hit; an email login (plain @ on 3, %40 on 4), path (5), query (6), mailto (7), scheme-less user:pass (8), and
# an email beside a URL login (9) still are. A real-length token in a login (10) is a token hit, not an email hit.
t_privurl() {
  local c=$SRC/privacy/check.sh f=$T/$CASE/f out tok
  tok="ghp_$(printf 'a%.0s' $(seq 36))"; mkdir -p "$T/$CASE"
  printf '%s\n' "https://user${AT}github.com/o/r" "https://user:pass${AT}github.com/o/r.git" \
    "https://alice${AT}corp.io${AT}github.com/o/r" "https://alice%40corp.io:pass${AT}github.com/o/r" \
    "https://user:pass${AT}github.com/alice${AT}gmail.com" "https://user:pass${AT}github.com?to=alice${AT}gmail.com" \
    "mailto:alice${AT}gmail.com" "user:pass${AT}github.com:o/r" \
    "https://user:pass${AT}github.com/o/r by alice${AT}gmail.com" "https://user:$tok${AT}github.com/o/r" > "$f"
  out=$("$c" "$f"); [ "$out" = "$(printf '%s\n' "$f:3: email" "$f:4: email" "$f:5: email" "$f:6: email" "$f:7: email" "$f:8: email" "$f:9: email" "$f:10: token")" ] || fail "hits: $out"
}

# Bug (#2581): the 1.20.0 release was refused on a Dependabot commit's Signed-off-by line, as GitHub's fixed bot
# sign-off address read as a person's email. That address, in any case and before a colon (lines 1 to 3), is not a
# hit; another user at github.com (4), a longer name that ends in it (5) and a real address beside it (6) still are.
t_privbotsignoff() {
  local c=$SRC/privacy/check.sh f=$T/$CASE/f out; mkdir -p "$T/$CASE"
  printf '%s\n' "Signed-off-by: dependabot[bot] <support${AT}github.com>" "Signed-off-by: x <Support${AT}GitHub.com>" \
    "support${AT}github.com: the bot" "Signed-off-by: someone <someone${AT}github.com>" "mysupport${AT}github.com" \
    "support${AT}github.com by someone${AT}gmail.com" > "$f"
  out=$("$c" "$f"); [ "$out" = "$(printf '%s\n' "$f:4: email" "$f:5: email" "$f:6: email")" ] || fail "hits: $out"
}

# Bug (#275): the 1.4.0 release was refused on busy.test.sh's cgroup path /user.slice/user${AT}1000.service/app.slice,
# a systemd instance unit name read as an email. A unit name (lines 1 to 3) is not a hit; a real address beside one on
# its line (4) and an address at a real domain (5) still are.
t_privunit() {
  local c=$SRC/privacy/check.sh f=$T/$CASE/f out; mkdir -p "$T/$CASE"
  printf '%s\n' "s=/user.slice/user${AT}1000.service/app.slice" "getty${AT}tty1.service and systemd-fsck${AT}dev-sda1.service: ok, sshd${AT}3.socket" \
    "a${AT}b.timer, c${AT}d.mount, e${AT}f.target, g${AT}h.path, i${AT}j.scope, k${AT}l.slice" \
    "user${AT}1000.service by someone${AT}gmail.com" "someone${AT}service.io" > "$f"
  out=$("$c" "$f"); [ "$out" = "$(printf '%s\n' "$f:4: email" "$f:5: email")" ] || fail "hits: $out"
}

# Bug (#329): the 1.5.0 release was refused on swebench.test.sh's HF_HOME="$C/home/hf", a folder named home under the
# case's temp folder read as a user's home. A home or Users folder after a shell variable, a closing } or ), or
# another path part (lines 1 to 3) is not a hit; at the start of a path, after a space, a quote, = or : (4 to 7), and
# beside a non-hit on its line (8), it still is. Right after the exempt dev home, past the : or quote its match ends
# on (9, 10), it is a hit too: a match that took the character before its slash hid the next path.
t_privnested() {
  local c=$SRC/privacy/check.sh f=$T/$CASE/f out H=/home U=/Users; mkdir -p "$T/$CASE"
  printf '%s\n' "HOME=\"\$C$H\" HF_HOME=\"\$C$H/hf\" \${T}$U/a \$C$H$H/x" "tmp$H/x and \$(pwd)$U/x" "a-b_c.d$H/x" \
    "$H/alice/x" "cd $U/bob" "\"$H/a\" '$U/b'" "HOME=$H/a PATH=/bin:$H/a/bin" "\$C$H/hf then $H/alice" \
    "PATH=$H/dev:$H/alice/bin" "[\"$H/dev\",\"$H/alice\"]" > "$f"
  out=$("$c" "$f"); [ "$out" = "$(for l in 4 5 6 7 8 9 10; do echo "$f:$l: home path"; done)" ] || fail "hits: $out"
}

# Bug: a home path followed by a NUL on its line (a binary file in a release's commits) put the NUL in the path's match,
# and the dev-home filter's grep, with no -a, printed "binary file matches" on stderr in place of the match: the hit was
# missed, and the release put grep's line in its record's reasons and the Foreman's wake. The hit is found, beside the
# exempt dev home followed by a NUL (line 2), and the check prints nothing on stderr.
t_privnulhome() {
  local c=$SRC/privacy/check.sh f=$T/$CASE/f.bin out H=/home; mkdir -p "$T/$CASE"
  printf 'x\n%s\0y\n%s\0z\n' "$H/dev" "$H/alice" > "$f"
  out=$("$c" "$f" 2> "$f.err"); [ $? = 1 ] && [ "$out" = "$f:3: home path" ] && [ ! -s "$f.err" ] \
    || fail "check of a file with a home path followed by a NUL: hits: $out, stderr: $(cat "$f.err")"
}

# Bug (#3591): check.sh with no file args defaulted to - and hung on TTY stdin; piped/redirected stdin still works.
t_privtty() {
  local c=$SRC/privacy/check.sh d=$T/$CASE out a H=/home; mkdir -p "$d"; echo 'case:Zed' > "$d/terms"; printf 'ok\n' > "$d/ok"
  out=$(python3 -c 'import os, pty, signal, subprocess, sys
for a in (sys.argv[1:2], sys.argv[1:]):
  m, s = pty.openpty(); p = subprocess.Popen(["bash"] + a, stdin=s, stdout=subprocess.PIPE, stderr=subprocess.PIPE, close_fds=True, start_new_session=True); os.close(s)
  try: o, e = p.communicate(timeout=5)
  except subprocess.TimeoutExpired: os.killpg(p.pid, signal.SIGKILL); os.close(m); p.communicate(timeout=5); sys.exit("timeout: " + str(a))
  os.close(m); assert p.returncode == 2 and b"usage: check.sh" in e and not o, (a, p.returncode, o, e)' "$c" --terms "$d/terms" 2>&1) || fail "TTY check.sh: $out"
  printf 'ok\n' | "$c" >/dev/null && printf 'ok\n' | "$c" - >/dev/null && "$c" < "$d/ok" >/dev/null || fail "piped/redirected ok failed"
  for a in '' -; do out=$(printf '%s/alice/x\n' "$H" | "$c" ${a:+"$a"}); [ $? = 1 ] && [ "$out" = "-:1: home path" ] || fail "piped hit ($a): $out"; done
}
