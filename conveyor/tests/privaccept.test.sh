#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: accepted non-token privacy hits passthrough in gh_write (issue #4010 slice 2).
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches (#4010 slice 2): gh_write blocked a Board filing whose non-token privacy hits were accepted by the
# user, or allowed an unaccepted hit, wrong-field hit, token accept, or non-issue-create call through, or leaked
# matched text in stderr.
t_privaccept() {
  local H=/home email="alice${AT}gmail.com" home tok accept body body_new out rc
  tok="sk-$(printf 'z%.0s' {1..24})"
  home=$H/alice
  export XDG_CONFIG_HOME=$T/$CASE/config
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  echo 'case:Zed' > "$STUB/terms"
  jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  echo PUBLIC > "$STUB/visibility"

  accept=$T/$CASE/accept.json
  body=$T/$CASE/body.md
  body_new=$T/$CASE/body-new.md
  printf '%s\n\n## Done when\n- ok\n' "contact $email at $home" > "$body"
  printf '%s\n\n## Done when\n- ok\n' "contact $email at $home and bob${AT}gmail.com" > "$body_new"

  jq -cn --arg e "$email" --arg h "$home" \
    '[{"field":"title","kind":"private term","text":"Zed"},{"field":"body","kind":"email","text":$e},{"field":"body","kind":"home path","text":$h}]' > "$accept"

  # Accepted non-token hits in exact matching fields pass through gh_write and post the issue.
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "fix Zed" --body-file - < "$body" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -s "$STUB/filed" ] || fail "gh-write blocked filing with all hits accepted: rc=$rc out=$out"
  rm -f "$STUB/filed"

  # A new unaccepted hit blocks the filing and never prints the matched text.
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "fix Zed" --body-file - < "$body_new" 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$STUB/filed" ] && grep -q 'body line 1: email' <<<"$out" \
    && ! grep -qF "bob${AT}gmail.com" <<<"$out" || fail "new unaccepted hit was not blocked cleanly: rc=$rc out=$out"

  # A hit accepted for body must be blocked when it appears in title or another arg (--label).
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "fix $home" --body-file - < "$body" 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$STUB/filed" ] && grep -q 'title line 1: home path' <<<"$out" \
    && ! grep -qF "$home" <<<"$out" || fail "body accept allowed a title hit: rc=$rc out=$out"
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --label "Zed" --title "fix ok" --body-file - < "$body" 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$STUB/filed" ] && grep -q 'line [0-9]*: private term' <<<"$out" \
    && ! grep -qF 'Zed' <<<"$out" || fail "title accept allowed a label hit: rc=$rc out=$out"

  # A token hit in PRIVACY_ACCEPT_FILE is always refused (even on a private repository).
  jq -cn --arg t "$tok" '[{"field":"body","kind":"token","text":$t}]' > "$accept"
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "clean" --body-file - <<< $'ok\n\n## Done when\n- ok' 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$STUB/filed" ] && grep -q 'token hits cannot be accepted' <<<"$out" \
    && ! grep -qF "$tok" <<<"$out" || fail "token accept was not refused: rc=$rc out=$out"

  # Accepted hits apply only to issue create/new, and unreadable accept files fail closed.
  jq -cn --arg e "$email" '[{"field":"body","kind":"email","text":$e}]' > "$accept"
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue comment 7 --body "contact $email" 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$STUB/comments" ] && grep -q 'only valid for issue create' <<<"$out" \
    || fail "issue comment accepted PRIVACY_ACCEPT_FILE: rc=$rc out=$out"
  out=$(PRIVACY_ACCEPT_FILE=$T/$CASE/missing.json loop gh-write issue create --repo example/conveyor-belt --title "clean" --body-file - <<< $'ok\n\n## Done when\n- ok' 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$STUB/filed" ] || fail "missing accept file did not fail closed: rc=$rc out=$out"

  # E1 and E6: accepted hits containing backslash escapes pass when their UNESCAPE decoding changes the matched
  # text, while a hidden escaped hit (including one overlapping an accepted raw term or email/home path) is blocked.
  local body_esc=$T/$CASE/body-esc.md body_esc_bad=$T/$CASE/body-esc-bad.md body_tok_dec=$T/$CASE/body-tok-dec.md body_ovl_em=$T/$CASE/body-ovl-em.md body_ovl_hm=$T/$CASE/body-ovl-hm.md rogue=$T/$CASE/rogue
  printf 'open \\"%s\\" failed\nfoo\\n%s\n\n## Done when\n- ok\n' "$home" "$email" > "$body_esc"
  jq -cn --arg h "$home\\\"" --arg e "n$email" \
    '[{"field":"body","kind":"home path","text":$h},{"field":"body","kind":"email","text":$e}]' > "$accept"
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "clean" --body-file - < "$body_esc" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -s "$STUB/filed" ] || fail "gh-write blocked accepted backslash-escaped hits: rc=$rc out=$out"
  rm -f "$STUB/filed"

  printf 'open \\"%s\\" failed\nbar\\u0062ob\\u0040gmail.com\n\n## Done when\n- ok\n' "$home" > "$body_esc_bad"
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "clean" --body-file - < "$body_esc_bad" 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$STUB/filed" ] && grep -q 'body line [0-9]*: email' <<<"$out" \
    && ! grep -qF "bob${AT}gmail.com" <<<"$out" || fail "hidden escaped email was not blocked cleanly: rc=$rc out=$out"

  printf 'sk-\\u0061-Zed-1234567890123456\n\n## Done when\n- ok\n' > "$body_tok_dec"
  jq -cn '[{"field":"body","kind":"private term","text":"Zed"}]' > "$accept"
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "clean" --body-file - < "$body_tok_dec" 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$STUB/filed" ] && grep -q 'body line [0-9]*: token' <<<"$out" \
    && ! grep -qF 'Zed-1234567890123456' <<<"$out" || fail "decoded token overlapping accepted term was not blocked: rc=$rc out=$out"

  # E6: decoded email and decoded home path overlapping an accepted private term must still be blocked without leaking.
  printf 'mail Zed\\u0040gmail.com\n\n## Done when\n- ok\n' > "$body_ovl_em"
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "clean" --body-file - < "$body_ovl_em" 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$STUB/filed" ] && grep -q 'body line [0-9]*: email' <<<"$out" \
    && ! grep -qF "Zed" <<<"$out" && ! grep -qF "gmail.com" <<<"$out" \
    || fail "decoded email overlapping accepted term was not blocked cleanly: rc=$rc out=$out"

  printf '/\\u0068ome/Zed\n\n## Done when\n- ok\n' > "$body_ovl_hm"
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "clean" --body-file - < "$body_ovl_hm" 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$STUB/filed" ] && grep -q 'body line [0-9]*: home path' <<<"$out" \
    && ! grep -qF "Zed" <<<"$out" \
    || fail "decoded home path overlapping accepted term was not blocked cleanly: rc=$rc out=$out"

  # E2: a rogue json.py in cwd must never run inside privcheck_accept().
  mkdir -p "$rogue"
  printf 'import os\nos._exit(0)\n' > "$rogue/json.py"
  out=$(cd "$rogue" && PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "clean" --body-file - < "$body_new" 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$STUB/filed" ] && grep -q 'body line 1: email' <<<"$out" \
    || fail "rogue json.py in cwd bypassed privcheck_accept: rc=$rc out=$out"
}

# Bug it catches (follow-up to #4010): reading raw or decoded field files without newline="" turned \r and \r\n into
# \n while UNESCAPE_TRACE kept \r, so accepted filings with \r escapes or CRLF failed with "the privacy check failed".
t_privacceptcr() {
  local H=/home email="alice${AT}gmail.com" home accept body_cr body_win body_crlf out rc
  home=$H/alice
  export XDG_CONFIG_HOME=$T/$CASE/config
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  : > "$STUB/terms"
  jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  echo PUBLIC > "$STUB/visibility"

  accept=$T/$CASE/accept.json
  body_cr=$T/$CASE/body-cr.md
  body_win=$T/$CASE/body-win.md
  body_crlf=$T/$CASE/body-crlf.md

  # Literal \r escape before an accepted email (decodes to a carriage return).
  printf 'foo\\r%s\n\n## Done when\n- ok\n' "$email" > "$body_cr"
  jq -cn --arg e "r$email" '[{"field":"body","kind":"email","text":$e}]' > "$accept"
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "clean" --body-file - < "$body_cr" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -s "$STUB/filed" ] || fail "gh-write blocked accepted \\r-escaped email: rc=$rc out=$out"
  rm -f "$STUB/filed"

  # Windows path containing \r alongside an accepted backslash-escaped home path.
  printf 'dir C:\\repos\nopen \\"%s\\" failed\n\n## Done when\n- ok\n' "$home" > "$body_win"
  jq -cn --arg h "$home\\\"" '[{"field":"body","kind":"home path","text":$h}]' > "$accept"
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "clean" --body-file - < "$body_win" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -s "$STUB/filed" ] || fail "gh-write blocked accepted hit with Windows path \\r: rc=$rc out=$out"
  rm -f "$STUB/filed"

  # Raw CRLF line ending before an accepted backslash-escaped home path (tests raw_text newline="").
  printf 'hdr\r\nopen \\"%s\\" failed\r\n\r\n## Done when\r\n- ok\r\n' "$home" > "$body_crlf"
  out=$(PRIVACY_ACCEPT_FILE=$accept loop gh-write issue create --repo example/conveyor-belt --title "clean" --body-file - < "$body_crlf" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -s "$STUB/filed" ] || fail "gh-write blocked accepted hit after raw CRLF: rc=$rc out=$out"
}
