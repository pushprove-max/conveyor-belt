#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: `conveyor.sh history diff <card id>` (commands/history.sh, lib/carddiff.sh), read-only unified diff
# resolved from live worktree, regular non-symlink kept patch, or landed commit, capped at 256 KiB on a line boundary.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

cdiffrec() { # <card> <step> [extra json]
  jq -cn --arg c "$1" --arg s "$2" --argjson x "${3:-{\}}" \
    '{card: $c, issue: ($c | capture("-(?<n>[0-9]+)$").n | tonumber), step: $s, time: "2026-12-01T10:00:00Z",
      tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $x'
}

cdiffsums() { find "$T/$CASE/cards" "$ST/cards.jsonl" "$ST/kept" "$R/.git/worktrees" -type f -exec cksum {} + 2>/dev/null | sort; }

# Bug it catches: invalid card IDs or wrong argument counts reached path lookups or exited 0 instead of 2.
t_carddiffargs() {
  setup '[]'
  local out rc
  for args in 'diff' 'diff bad' 'diff ../foo' 'diff c1-1' 'diff c20261201T000000-demo-1 extra'; do
    # shellcheck disable=SC2086 # each case's words split on purpose
    out=$(loop history $args 2>&1 >/dev/null); rc=$?
    [ "$rc" = 2 ] || fail "history $args exited $rc, expected 2: $out"
  done
  out=$(loop history diff c20261201T000000-demo-99 2>&1) || fail "history diff absent card failed: $out"
  jq -e '.card == "c20261201T000000-demo-99" and .source == "none" and .files == [] and .diff == "" and .truncated == false and .totalBytes == 0 and .patchSha == ""' <<<"$out" >/dev/null \
    || fail "history diff absent card returned unexpected JSON: $out"
}

# Bug it catches: a dirty live worktree missed untracked files, followed an untracked symlink outside the worktree,
# modified worktree state, or failed to take priority over kept patches and landed records.
t_carddiffworktreedirty() {
  setup '[]'
  local c=c20261201T100000-demo-1 w f secret before after out
  w=$T/$CASE/cards/$c
  secret=$T/$CASE/outside-untracked.txt
  printf 'secret\nline2\nline3\n' > "$secret"
  git -C "$R" worktree add -q --detach "$w" || fail "could not create worktree"
  f=$(git -C "$w" ls-files | sed -n 1p)
  printf 'dirty change\n' >> "$w/$f"
  printf 'alpha\nbeta\n' > "$w/newfile.txt"
  ln -s "$secret" "$w/link.txt"
  mkdir -p "$ST/kept/$c"
  : >> "$ST/cards.jsonl"
  ln -s "$secret" "$ST/kept/$c/$c.patch" # worktree priority must win without touching symlink kept patch
  before=$(cdiffsums)
  out=$(loop history diff "$c" 2>&1) || fail "history diff dirty worktree failed: $out"
  jq -e --arg c "$c" --arg f "$f" '
    .card == $c and .source == "worktree" and .truncated == false
    and (.diff | contains("+dirty change"))
    and (.diff | contains("Untracked files:"))
    and (.diff | contains("- newfile.txt"))
    and (.diff | contains("- link.txt"))
    and (any(.files[]; .path == $f and .added == 1 and .removed == 0))
    and (any(.files[]; .path == "newfile.txt" and .added == 2 and .removed == 0))
    and (any(.files[]; .path == "link.txt" and .added == 0 and .removed == 0))
    and (.totalBytes > 0)
  ' <<<"$out" >/dev/null || fail "dirty worktree JSON wrong: $out"
  after=$(cdiffsums)
  [ "$after" = "$before" ] || fail "history diff modified files on disk: $(diff -u <(printf '%s\n' "$before") <(printf '%s\n' "$after"))"
}

# Bug it catches: a clean live worktree with commits ahead of base returned source "none" instead of diffing
# <base>..HEAD, or failed to fall through when HEAD equals base.
t_carddiffworktreeahead() {
  setup '[]'
  local c=c20261201T100000-demo-2 w base out
  w=$T/$CASE/cards/$c
  base=$(git -C "$R" rev-parse HEAD)
  git -C "$R" worktree add -q --detach "$w" "$base" || fail "could not create worktree"
  # Clean worktree at base falls through to source "none".
  out=$(loop history diff "$c" 2>&1) || fail "history diff clean-at-base failed: $out"
  jq -e '.source == "none" and .diff == "" and .files == []' <<<"$out" >/dev/null \
    || fail "clean worktree at base did not fall through to none: $out"
  # Add a commit ahead of base; test with explicit .base in records.
  printf 'committed line\n' > "$w/ahead.txt"
  git -C "$w" add ahead.txt && git -C "$w" commit -q -m "ahead"
  cdiffrec "$c" picked "{\"base\":\"$base\"}" >> "$ST/cards.jsonl"
  out=$(loop history diff "$c" 2>&1) || fail "history diff ahead worktree failed: $out"
  jq -e '.source == "worktree" and .truncated == false and (.diff | contains("+committed line")) and (.files == [{path: "ahead.txt", added: 1, removed: 0}])' <<<"$out" >/dev/null \
    || fail "ahead worktree JSON wrong: $out"
  # Without .base in records (even if another card has a bogus .base), merge-base with main still resolves the ahead diff.
  : > "$ST/cards.jsonl"
  cdiffrec c20261201T100000-demo-99 picked '{"base":"deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"}' >> "$ST/cards.jsonl"
  out=$(loop history diff "$c" 2>&1) || fail "history diff ahead worktree (merge-base) failed: $out"
  jq -e '.source == "worktree" and (.diff | contains("+committed line"))' <<<"$out" >/dev/null \
    || fail "ahead worktree merge-base fallback failed: $out"
}

# Bug it catches: kept patches were ignored, lost priority over landed records, leaked symlink targets, or silently
# accepted malformed/non-regular patch files.
t_carddiffkept() {
  setup '[]'
  local c=c20261201T100000-demo-3 d=$ST/kept/c20261201T100000-demo-3 secret out rc
  local c_sym=c20261201T100000-demo-4 c_dir=c20261201T100000-demo-5 c_dang=c20261201T100000-demo-6
  local c_bad=c20261201T100000-demo-7 c_empty=c20261201T100000-demo-8 c_fifo=c20261201T100000-demo-12 sha
  mkdir -p "$d"
  cat > "$d/$c.patch" <<'PATCH'
diff --git a/kept.txt b/kept.txt
new file mode 100644
index 0000000..e69de29
--- /dev/null
+++ b/kept.txt
@@ -0,0 +1,2 @@
+kept one
+kept two
PATCH
  sha=$(git -C "$R" rev-parse HEAD)
  cdiffrec "$c" landed "{\"sha\":\"$sha\"}" >> "$ST/cards.jsonl"
  out=$(loop history diff "$c" 2>&1) || fail "history diff kept patch failed: $out"
  local want_sha
  want_sha=$(git -C "$R" hash-object -- "$d/$c.patch") || fail "could not hash kept patch"
  jq -e --arg c "$c" --arg ps "$want_sha" '.card == $c and .source == "kept" and .truncated == false and .patchSha == $ps and (.diff | contains("+kept one")) and (.files == [{path: "kept.txt", added: 2, removed: 0}])' <<<"$out" >/dev/null \
    || fail "kept patch JSON wrong (or did not beat landed): $out"

  secret=$T/$CASE/secret.patch
  printf 'TOP-SECRET-DATA\n' > "$secret"
  mkdir -p "$ST/kept/$c_sym"
  ln -s "$secret" "$ST/kept/$c_sym/$c_sym.patch"
  out=$(loop history diff "$c_sym" 2>&1); rc=$?
  [ "$rc" != 0 ] && ! grep -q 'TOP-SECRET-DATA' <<<"$out" && grep -qi 'symlink' <<<"$out" \
    || fail "symlink kept patch was not rejected safely (rc=$rc): $out"

  ln -s "$T/$CASE" "$ST/kept/$c_dir"
  out=$(loop history diff "$c_dir" 2>&1); rc=$?
  [ "$rc" != 0 ] && ! grep -q 'TOP-SECRET-DATA' <<<"$out" && grep -qi 'symlink' <<<"$out" \
    || fail "symlink kept dir was not rejected safely (rc=$rc): $out"

  mkdir -p "$ST/kept/$c_dang"
  ln -s "$T/$CASE/does-not-exist" "$ST/kept/$c_dang/$c_dang.patch"
  out=$(loop history diff "$c_dang" 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -qi 'symlink' <<<"$out" \
    || fail "dangling symlink kept patch was not rejected (rc=$rc): $out"

  mkdir -p "$ST/kept/$c_bad"
  printf 'not a valid diff\n' > "$ST/kept/$c_bad/$c_bad.patch"
  out=$(loop history diff "$c_bad" 2>&1); rc=$?
  [ "$rc" != 0 ] || fail "invalid kept patch was silently accepted: $out"

  mkdir -p "$ST/kept/$c_empty"
  : > "$ST/kept/$c_empty/$c_empty.patch"
  out=$(loop history diff "$c_empty" 2>&1) || fail "empty kept patch errored instead of falling through: $out"
  jq -e '.source == "none"' <<<"$out" >/dev/null || fail "empty kept patch did not fall through to none: $out"

  # Bug it catches: opening a FIFO without O_NONBLOCK blocked history diff before rejecting the non-regular file.
  mkdir -p "$ST/kept/$c_fifo"
  mkfifo "$ST/kept/$c_fifo/$c_fifo.patch"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards timeout "$(loadlimit 5)" bash "$SRC/conveyor.sh" history diff "$c_fifo" 2>&1); rc=$?
  [ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qi 'non-regular' <<<"$out" \
    || fail "FIFO kept patch blocked or was not refused (rc=$rc): $out"
}

# Bug it catches: a landed card with no worktree or kept patch failed to return its commit patch from $MAIN, or
# returned a bogus result when the commit SHA was missing from $MAIN.
t_carddifflanded() {
  setup '[]'
  local c=c20261201T100000-demo-9 c_miss=c20261201T100000-demo-10 sha out
  printf 'landed line\n' > "$R/landed.txt"
  git -C "$R" add landed.txt && git -C "$R" commit -q -m "landed change"
  sha=$(git -C "$R" rev-parse HEAD)
  cdiffrec "$c" landed "{\"sha\":\"$sha\"}" >> "$ST/cards.jsonl"
  out=$(loop history diff "$c" 2>&1) || fail "history diff landed card failed: $out"
  jq -e --arg c "$c" '.card == $c and .source == "landed" and .truncated == false and (.diff | contains("+landed line")) and (.diff | contains("diff --git")) and (.diff | contains("landed change") | not) and (.files == [{path: "landed.txt", added: 1, removed: 0}])' <<<"$out" >/dev/null \
    || fail "landed card JSON wrong: $out"
  cdiffrec "$c_miss" landed '{"sha":"deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"}' >> "$ST/cards.jsonl"
  out=$(loop history diff "$c_miss" 2>&1) || fail "history diff missing sha failed: $out"
  jq -e '.source == "none" and .diff == "" and .files == []' <<<"$out" >/dev/null \
    || fail "missing landed sha did not return none: $out"
}

# Bug it catches: diffs over 256 KiB stalled, cut mid-line, or hashed the truncated preview instead of the full patch
# for patchSha (with truncated: true and totalBytes equal to the full patch size).
t_carddifftruncate() {
  setup '[]'
  local c=c20261201T100000-demo-11 d=$ST/kept/c20261201T100000-demo-11 out full_bytes full_sha trunc_sha
  mkdir -p "$d"
  {
    printf 'diff --git a/big.txt b/big.txt\nnew file mode 100644\nindex 0000000..1111111\n--- /dev/null\n+++ b/big.txt\n@@ -0,0 +1,4000 @@\n'
    python3 -S -c '
for i in range(1, 4001):
    print(f"+line {i:04d} " + "x" * 70)
'
  } > "$d/$c.patch"
  full_bytes=$(wc -c < "$d/$c.patch" | tr -d ' ')
  full_sha=$(git -C "$R" hash-object -- "$d/$c.patch") || fail "could not hash full patch"
  [ "$full_bytes" -gt 262144 ] || fail "fixture patch must exceed 256 KiB, got $full_bytes"
  out=$(loop history diff "$c" 2>&1) || fail "history diff >256 KiB patch failed: $out"
  trunc_sha=$(jq -r '.diff' <<<"$out" | git -C "$R" hash-object --stdin) || fail "could not hash truncated diff"
  [ "$full_sha" != "$trunc_sha" ] || fail "fixture full and truncated patch sha collided"
  jq -e --arg c "$c" --argjson total "$full_bytes" --arg ps "$full_sha" '
    .card == $c and .source == "kept" and .truncated == true
    and .totalBytes == $total
    and .patchSha == $ps
    and ((.diff | utf8bytelength) <= 262144)
    and ((.diff | utf8bytelength) > 0)
    and (.diff | endswith("\n"))
    and (.files == [{path: "big.txt", added: 4000, removed: 0}])
  ' <<<"$out" >/dev/null || fail "truncation JSON wrong: $(jq -c '{card, source, truncated, totalBytes, patchSha, diffBytes: (.diff | utf8bytelength), tail: (.diff[-40:]), files}' <<<"$out")"
}

# Bug it catches: invalid UTF-8 bytes expanded 3x into U+FFFD in jq --rawfile, letting .diff exceed 256 KiB (both
# when raw bytes exceed 256 KiB and when raw bytes are under 256 KiB but expand past it).
t_carddiffnonutf8() {
  setup '[]'
  local c_over=c20261201T100000-demo-13 c_under=c20261201T100000-demo-14 out full_bytes
  mkdir -p "$ST/kept/$c_over" "$ST/kept/$c_under"
  python3 -S -c '
import sys
def write_latin1(path, lines):
    with open(path, "wb") as f:
        f.write(f"diff --git a/lat.txt b/lat.txt\nnew file mode 100644\nindex 0000000..1111111\n--- /dev/null\n+++ b/lat.txt\n@@ -0,0 +1,{lines} @@\n".encode("ascii"))
        for i in range(1, lines + 1):
            f.write(b"+" + b"\xe9" * 70 + b"\n")
write_latin1(sys.argv[1], 4200)  # ~302 KiB raw -> >256 KiB raw and ~900 KiB UTF-8
write_latin1(sys.argv[2], 1800)  # ~130 KiB raw -> <=256 KiB raw but ~380 KiB UTF-8
' "$ST/kept/$c_over/$c_over.patch" "$ST/kept/$c_under/$c_under.patch"

  for spec in "$c_over:gt" "$c_under:le"; do
    local c=${spec%:*} mode=${spec#*:}
    full_bytes=$(wc -c < "$ST/kept/$c/$c.patch" | tr -d ' ')
    if [ "$mode" = gt ]; then
      [ "$full_bytes" -gt 262144 ] || fail "fixture $c must exceed 256 KiB raw, got $full_bytes"
    else
      [ "$full_bytes" -le 262144 ] || fail "fixture $c must be <=256 KiB raw, got $full_bytes"
    fi
    out=$(loop history diff "$c" 2>&1) || fail "history diff non-UTF-8 patch ($mode) failed: $out"
    jq -e --arg c "$c" --argjson total "$full_bytes" '
      .card == $c and .source == "kept" and .truncated == true
      and .totalBytes == $total
      and ((.diff | utf8bytelength) <= 262144)
      and ((.diff | utf8bytelength) > 0)
      and (.diff | endswith("\n"))
    ' <<<"$out" >/dev/null || fail "non-UTF-8 truncation JSON wrong ($mode): $(jq -c '{card, source, truncated, totalBytes, diffBytes: (.diff | utf8bytelength), tail: (.diff[-40:])}' <<<"$out")"
  done
}

# Bug it catches (F9): carddiff() discarded cardlines() errors and returned source "none" with exit 0 when the live
# record read or a needed archive file failed. Both must exit nonzero and name the unreadable card records.
t_carddiffreadfail() {
  setup '[]'
  local c=c20261201T100000-demo-15 out rc
  # 1. Corrupt needed archive file through real `history diff`.
  mkdir -p "$ST/archive" && printf 'not gzip data\n' > "$ST/archive/cards-2026-12.jsonl.gz" || fail "could not write corrupt archive"
  out=$(loop history diff "$c" 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -qxF "conveyor: history diff: could not read the card records for $c" <<<"$out" \
    || fail "corrupt archive did not fail history diff (rc=$rc): $out"
  rm -f "$ST/archive/cards-2026-12.jsonl.gz"
  # 2. Real failed live record read through `history diff`: unreadable cards.jsonl with no state.db cache.
  if [ "$(id -u)" != 0 ]; then
    cdiffrec "$c" picked >> "$ST/cards.jsonl" || fail "could not write live record"
    rm -f "$ST/state.db"
    chmod 0200 "$ST/cards.jsonl" || fail "could not make cards.jsonl write-only"
    out=$(loop history diff "$c" 2>&1); rc=$?
    chmod 0644 "$ST/cards.jsonl" || fail "could not restore cards.jsonl permissions"
    [ "$rc" != 0 ] && grep -qxF "conveyor: history diff: could not read the card records for $c" <<<"$out" \
      || fail "failed live record read did not fail history diff (rc=$rc): $out"
    # 3. Bug it catches (E13): an unsearchable or unlistable archive directory (mode 0111) made the glob find no files
    # so archsince() returned 0 and history diff returned source "none".
    local sha
    sha=$(git -C "$R" rev-parse HEAD)
    mkdir -p "$ST/archive" && cdiffrec "$c" landed "{\"sha\":\"$sha\"}" | gzip -c > "$ST/archive/cards-2026-12.jsonl.gz" \
      || fail "could not write landed archive"
    chmod 0111 "$ST/archive" || fail "could not make archive unlistable"
    out=$(loop history diff "$c" 2>&1); rc=$?
    chmod 0700 "$ST/archive" || fail "could not restore archive permissions"
    [ "$rc" != 0 ] && grep -qxF "conveyor: history diff: could not read the card records for $c" <<<"$out" \
      || fail "unlistable archive dir (0111) did not fail history diff (rc=$rc): $out"
    rm -f "$ST/archive/cards-2026-12.jsonl.gz"
  fi
}
