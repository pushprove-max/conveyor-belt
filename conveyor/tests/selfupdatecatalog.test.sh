#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases for self-update check, release fallback, and version catalog merging.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/selfupdate.sh"

# Writes a configurable gh stub into $STUB/gh for self-update check/status/versions tests.
_su_gh_stub() { # <dir>
  local d=$1
  # stub: records gh subcommands and serves release list/view/auth status from fixture files in $d
  cat > "$STUB/gh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1 \$2" >> "$d/gh.log"
case "\$1 \$2" in
  "auth status") [ ! -e "$d/gh.out" ] ;;
  "release list")
    [ ! -e "$d/gh.fail" ] || { echo "gh failed" >&2; exit 1; }
    cat "$d/releases.json" ;;
  "release view")
    [ ! -e "$d/gh.view.fail" ] || { echo "view failed" >&2; exit 1; }
    cat "$d/release-view.json" ;;
  *) echo "unexpected gh call: \$*" >&2; exit 99 ;;
esac
EOF
  chmod +x "$STUB/gh"
}

# Bug caught: self-update check ignored checkMinutes TTL or the 60 s --force cooldown, re-fetched release notes for
# the same tag, failed to cap multi-byte UTF-8 notes at 16384 bytes, reused wrong-channel cache, or broke on corrupt cache.
t_selfupdatecheck() {
  local d=$T/$CASE cache out rc n_list n_view nb
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config XDG_CACHE_HOME=$d/cache
  cache=$XDG_CACHE_HOME/conveyor/update-check.json
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  git -C "$D" tag -a v1.2.0 "$B" -m "release v1.2.0" && git -C "$D" push -q origin v1.2.0 || fail "could not tag v1.2.0"
  printf '[{"tagName":"v1.2.0","isDraft":false,"isPrerelease":false}]\n' > "$d/releases.json"
  # Multi-byte UTF-8 body (2-byte U+00E9 repeated 10000 times = 20000 bytes) must be capped at <= 16384 valid UTF-8 bytes.
  python3 -c 'import json; print(json.dumps({"body": "é" * 10000, "publishedAt": "2026-12-20T00:00:00Z", "url": "https://example.com/r/v1.2.0"}))' \
    > "$d/release-view.json" || fail "could not write release-view.json"
  _su_gh_stub "$d"
  # 1. Invalid flags/values exit 2; malformed host.json exits 2.
  for bad in "--channel" "--channel beta" "--bogus"; do
    # shellcheck disable=SC2086 # intentional word split for flag pair
    out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check $bad 2>&1); rc=$?
    [ "$rc" = 2 ] || fail "bad check flag '$bad' did not exit 2 (rc=$rc): $out"
  done
  printf '{"updates":{"checkMinutes":5}}\n' > "$XDG_CONFIG_HOME/conveyor/host.json"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --json 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "malformed checkMinutes did not exit 2 (rc=$rc): $out"
  rm -f "$XDG_CONFIG_HOME/conveyor/host.json"
  # 2. First check queries release list + view, writes cache atomically, and caps UTF-8 notes to 16384 bytes.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --json 2>&1); rc=$?
  nb=$(jq -r '.latest.notes' <<<"$out" | tr -d '\n' | LC_ALL=C wc -c | tr -d ' ')
  [ "$rc" = 0 ] && [ -f "$cache" ] \
    && [ "$(jq -cS 'keys' "$cache")" = '["channel","checkedAt","error","latest"]' ] \
    && [ "$(jq -r '.channel + " " + .latest.version + " " + .latest.commit + " " + (.error | tostring)' <<<"$out")" = "releases v1.2.0 $B null" ] \
    && [ "$nb" -eq 16384 ] \
    && [ -z "$(find "${cache%/*}" -maxdepth 1 -name 'update-check.json.*')" ] \
    || fail "first check failed (rc=$rc nb=$nb): out=$out"
  n_list=$(grep -cxF 'release list' "$d/gh.log"); n_view=$(grep -cxF 'release view' "$d/gh.log")
  [ "$n_list" = 1 ] && [ "$n_view" = 1 ] || fail "expected 1 list + 1 view call, got $n_list/$n_view"
  # 3. Second check within checkMinutes and --force within 60 s both hit cache without calling gh.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(wc -l < "$d/gh.log")" -eq 2 ] || fail "cached check hit gh (rc=$rc): $(cat "$d/gh.log")"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --force --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(wc -l < "$d/gh.log")" -eq 2 ] || fail "--force inside 60 s cooldown hit gh (rc=$rc): $(cat "$d/gh.log")"
  # 4. After 60 s, --force re-queries release list but skips release view for the same tag+commit.
  jq '.checkedAt = ((now - 65) | floor | todate)' "$cache" > "$d/c" && mv -f "$d/c" "$cache"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --force --json 2>&1); rc=$?
  n_list=$(grep -cxF 'release list' "$d/gh.log"); n_view=$(grep -cxF 'release view' "$d/gh.log")
  [ "$rc" = 0 ] && [ "$n_list" = 2 ] && [ "$n_view" = 1 ] \
    && [ "$(jq -r '.latest.notes' <<<"$out" | tr -d '\n' | LC_ALL=C wc -c | tr -d ' ')" -eq 16384 ] \
    || fail "--force after cooldown failed or re-fetched notes (rc=$rc list=$n_list view=$n_view): $out"
  # 5. --force cooldown refuses cross-channel checks with exit 1 instead of returning the other channel's cache,
  # while same-channel releases --force still hits cache; neither makes a remote query.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel main --force --json 2>&1); rc=$?
  [ "$rc" = 1 ] \
    && [ "$(jq -r '[.channel, (.latest | tostring), ((.error // "") | contains("cooldown") and contains("releases"))] | join("|")' <<<"$out")" = "main|null|true" ] \
    && [ "$(jq -r '.channel' "$cache")" = releases ] \
    && [ "$(grep -cxF 'release list' "$d/gh.log")" = 2 ] \
    || fail "cross-channel --force --json inside 60 s cooldown did not refuse for main (rc=$rc): out=$out gh=$(cat "$d/gh.log")"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel main --force 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *main* && $out == *cooldown* && $out != *'latest on releases'* ]] \
    && [ "$(grep -cxF 'release list' "$d/gh.log")" = 2 ] \
    || fail "cross-channel --force plain text inside 60 s cooldown did not refuse for main (rc=$rc): out=$out"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --force --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.channel' <<<"$out")" = releases ] && [ "$(grep -cxF 'release list' "$d/gh.log")" = 2 ] \
    || fail "releases --force inside 60 s cooldown hit gh (rc=$rc): out=$out gh=$(cat "$d/gh.log")"
  # 6. Non-forced switch to --channel main queries mainof main without dropping cached release notes.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel main --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.channel + " " + .latest.commit + " " + .latest.version' <<<"$out")" = "main $B ${B:0:7}" ] \
    || fail "channel=main check failed (rc=$rc): $out"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel releases --json 2>&1); rc=$?
  n_list=$(grep -cxF 'release list' "$d/gh.log"); n_view=$(grep -cxF 'release view' "$d/gh.log")
  [ "$rc" = 0 ] && [ "$n_list" = 3 ] && [ "$n_view" = 1 ] \
    && [ "$(jq -r '.latest.notes' <<<"$out" | tr -d '\n' | LC_ALL=C wc -c | tr -d ' ')" -eq 16384 ] \
    || fail "releases check after main re-fetched notes or lost them (rc=$rc list=$n_list view=$n_view): $out"
  # 7. Corrupt cache is treated as stale and replaced cleanly.
  printf '{broken' > "$cache"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel releases --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.latest.version' <<<"$out")" = v1.2.0 ] && [ "$(jq -r '.error' "$cache")" = null ] \
    || fail "corrupt cache recovery failed (rc=$rc): $out"
}

# Bug caught: git ls-remote tag fallback picked v1.9.0 over v1.10.0, failed to peel annotated tags, leaked draft tags
# when gh was authenticated with no published releases, or failed to cache error JSON with exit 1 on failure.
t_selfupdatefallback() {
  local d=$T/$CASE cache out rc
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config XDG_CACHE_HOME=$d/cache
  cache=$XDG_CACHE_HOME/conveyor/update-check.json
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  git -C "$D" tag -a v1.9.0 "$A" -m "v1.9.0" && git -C "$D" tag -a v1.10.0 "$B" -m "v1.10.0" \
    && git -C "$D" push -q origin v1.9.0 v1.10.0 || fail "could not push release tags"
  _su_gh_stub "$d"
  # 1. Unauthenticated gh falls back to git ls-remote --tags (numeric semver + annotated tag peel).
  : > "$d/gh.out"; : > "$d/gh.fail"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel releases --json 2>&1); rc=$?
  [ "$rc" = 0 ] \
    && [ "$(jq -r '[.channel, .latest.version, .latest.commit, (.latest.notes | tostring), (.error | tostring)] | join("|")' <<<"$out")" = "releases|v1.10.0|$B|null|null" ] \
    || fail "unauthenticated gh fallback failed (rc=$rc): $out"
  # 2. Missing gh from PATH falls back cleanly via git ls-remote --tags.
  rm -f "$STUB/gh" "$cache"
  out=$(nocmd gh "$d/nogh" && CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel releases --json 2>&1); rc=$?
  [ "$rc" = 0 ] \
    && [ "$(jq -r '.latest.version + " " + .latest.commit + " " + (.latest.notes | tostring)' <<<"$out")" = "v1.10.0 $B null" ] \
    || fail "missing gh fallback failed (rc=$rc): $out"
  # 3. Missing gh with no vX.Y.Z tags caches error JSON and exits 1.
  rm -f "$cache"
  git -C "$D" push -q origin :refs/tags/v1.9.0 :refs/tags/v1.10.0 || fail "could not delete remote tags"
  out=$(nocmd gh "$d/nogh2" && CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel releases --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(jq -r '.latest' <<<"$out")" = null ] && [ "$(jq -r '.error != null' "$cache")" = true ] \
    || fail "missing gh with no tags did not cache error and exit 1 (rc=$rc): $out"
  # 4. Authenticated gh with no published releases (only draft) must NOT leak draft tag via git fallback.
  _su_gh_stub "$d"; rm -f "$d/gh.out" "$d/gh.fail" "$cache"
  printf '[{"tagName":"v9.9.9","isDraft":true,"isPrerelease":false}]\n' > "$d/releases.json"
  git -C "$D" tag v9.9.9 "$B" && git -C "$D" push -q origin v9.9.9 || fail "could not push draft tag"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update check --channel releases --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(jq -r '.latest' <<<"$out")" = null ] && [ "$(jq -r '.error != null' "$cache")" = true ] \
    || fail "authenticated empty gh leaked draft or skipped error cache (rc=$rc): $out"
}

# Bug caught: self-update versions accepted invalid --limit, failed to mark running/previous/pinned/default,
# duplicated a commit present both locally and in update-check.json, or dropped remote cached releases.
t_selfupdateversions() {
  local d=$T/$CASE C cache out rc bad
  setup '[]'; coderepo
  export XDG_CONFIG_HOME=$d/config XDG_CACHE_HOME=$d/cache
  cache=$XDG_CACHE_HOME/conveyor/update-check.json
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "${cache%/*}"
  git -C "$D" commit -q --allow-empty -m C && C=$(git -C "$D" rev-parse HEAD) && git -C "$D" push -q origin main || fail "push C failed"
  bash "$D/conveyor/conveyor.sh" install "$A" >/dev/null 2>&1 || fail "install A failed"
  bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null 2>&1 || fail "install B failed"
  bash "$D/conveyor/conveyor.sh" install "$C" >/dev/null 2>&1 || fail "install C failed"
  bash "$D/conveyor/conveyor.sh" install "$B" >/dev/null 2>&1 || fail "re-install B for default-version failed"
  jq -n --arg a "$A" --arg b "$B" --arg c "$C" '{commit: $c, taken: [$a, $b, $c]}' > "$R/.git/conveyor-engine.json"
  jq -n --arg c "$A" '{updates:{pin:{version:"v0.9.0",commit:$c,at:"2026-12-20T00:00:00Z",by:"admin",reason:""}}}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "pin A fixture failed"
  # 1. Invalid --limit values exit 2.
  for bad in 0 51 05 -1 abc; do
    out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update versions --limit "$bad" --json 2>&1); rc=$?
    [ "$rc" = 2 ] || fail "bad --limit '$bad' did not exit 2 (rc=$rc): $out"
  done
  # 2. Cached remote release not installed locally appears as local: false after running and previous.
  local rsha=ffffffffffffffffffffffffffffffffffffffff
  jq -n --arg c "$rsha" '{checkedAt:(now|floor|todate),channel:"releases",latest:{version:"v2.0.0",commit:$c,publishedAt:"2026-12-20T00:00:00Z",url:"https://example.com/v2.0.0",notes:"rel notes"},error:null}' \
    > "$cache"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update versions --json 2>&1); rc=$?
  [ "$rc" = 0 ] \
    && [ "$(jq -r '[.versions[].commit] | join(",")' <<<"$out")" = "$C,$B,$rsha,$A" ] \
    && [ "$(jq -r '.versions[0] | "\(.local)|\(.running)|\(.previous)"' <<<"$out")" = "true|true|false" ] \
    && [ "$(jq -r '.versions[1] | "\(.local)|\(.previous)|\(.default)"' <<<"$out")" = "true|true|true" ] \
    && [ "$(jq -r '.versions[2] | "\(.local)|\(.version)|\(.notes)"' <<<"$out")" = "false|v2.0.0|rel notes" ] \
    && [ "$(jq -r '.versions[3] | "\(.local)|\(.pinned)"' <<<"$out")" = "true|true" ] \
    || fail "versions merge failed (rc=$rc): $out"
  # 3. Cached release matching running commit merges in place without duplicating the entry.
  jq -n --arg c "$C" '{checkedAt:(now|floor|todate),channel:"releases",latest:{version:"v1.9.0",commit:$c,publishedAt:"2026-12-20T00:00:00Z",url:"https://example.com/v1.9.0",notes:"here"},error:null}' \
    > "$cache"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update versions --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.versions | length' <<<"$out")" = 3 ] \
    && [ "$(jq -r '.versions[0] | "\(.local)|\(.running)|\(.version)|\(.notes)"' <<<"$out")" = "true|true|v1.9.0|here" ] \
    || fail "versions dedupe merge failed (rc=$rc): $out"
  # 4. --limit slices the result.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update versions --limit 2 --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '[.versions[].commit] | join(",")' <<<"$out")" = "$C,$B" ] \
    || fail "versions --limit 2 failed (rc=$rc): $out"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught (#4624): self-update apply without --target reused a stale cached check commit and moved default-version
# backward, ignored fetch errors (exiting 0 with the old cached commit), or re-applied when default was already current.
t_selfupdateapplyfresh() {
  local d=$T/$CASE SU_OLD SU_NEW host sf hist dv cache orig_url stale_ca out rc
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; sf=${host%/*}/machine/self-update.json
  hist=${host%/*}/machine/self-update-history.jsonl; dv=$XDG_DATA_HOME/conveyor/default-version
  cache=$XDG_CACHE_HOME/conveyor/update-check.json
  mkdir -p "${cache%/*}"
  jq '.updates = {channel:"main"}' "$host" > "$host.tmp" && mv -f "$host.tmp" "$host"
  # 1. Fresh-timestamp cache holding SU_OLD while main is on SU_NEW: apply fetches and installs SU_NEW.
  jq -cn --arg c "$SU_OLD" --arg v "${SU_OLD:0:7}" \
    '{checkedAt:(now|floor|todate),channel:"main",latest:{version:$v,commit:$c,publishedAt:null,url:null,notes:null},error:null}' > "$cache"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --now 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" \
    && [ "$(jq -r '[.state, .target.commit] | join("|")' "$sf")" = "done|$SU_NEW" ] \
    && [ "$(cat "$dv")" = "versions/$SU_NEW/" ] \
    && [ "$(jq -r '.latest.commit' "$cache")" = "$SU_NEW" ] \
    || fail "apply reused stale cache instead of fetching SU_NEW (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) dv=$(cat "$dv" 2>/dev/null) ca=$(cat "$cache" 2>/dev/null)"
  # 2. Default already on SU_NEW (with stale cache pointing to SU_OLD): apply changes nothing and says up to date.
  rm -f "$sf" "$hist" "$d/svc.log"
  jq -cn --arg c "$SU_OLD" --arg v "${SU_OLD:0:7}" \
    '{checkedAt:(now|floor|todate),channel:"main",latest:{version:$v,commit:$c,publishedAt:null,url:null,notes:null},error:null}' > "$cache"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --now 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'up to date'* ]] && [ ! -e "$sf" ] && [ ! -e "$hist" ] && [ ! -e "$d/svc.log" ] \
    && [ "$(cat "$dv")" = "versions/$SU_NEW/" ] \
    || fail "apply did not skip when default is already on newest commit (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"
  # 3. Remote main pointing to ancestor SU_OLD while default is on SU_NEW: apply changes nothing and says up to date.
  git -C "$D" push -qf origin "$SU_OLD:refs/heads/main" || fail "could not rewind remote main"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --now 2>&1); rc=$?
  git -C "$D" push -qf origin "$SU_NEW:refs/heads/main" || fail "could not restore remote main"
  [ "$rc" = 0 ] && [[ $out == *'up to date'* ]] && [ ! -e "$sf" ] && [ ! -e "$hist" ] && [ ! -e "$d/svc.log" ] \
    && [ "$(cat "$dv")" = "versions/$SU_NEW/" ] \
    || fail "apply moved default back to ancestor SU_OLD (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) dv=$(cat "$dv" 2>/dev/null)"
  # 4. Failed fetch with valid cached SU_OLD exits 1 with reason and leaves cache, state, default, engine, and services untouched.
  orig_url=$(git -C "$D" remote get-url origin) || fail "could not read origin URL"
  jq -cn --arg c "$SU_OLD" --arg v "${SU_OLD:0:7}" \
    '{checkedAt:(now|floor|todate),channel:"main",latest:{version:$v,commit:$c,publishedAt:null,url:null,notes:null},error:null}' > "$cache"
  stale_ca=$(cat "$cache")
  git -C "$D" remote set-url origin "$d/no-such-remote.git" || fail "could not break origin URL"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --now 2>&1); rc=$?
  git -C "$D" remote set-url origin "$orig_url" || fail "could not restore origin URL"
  [ "$rc" = 1 ] && [[ $out == *'could not resolve main branch from remote'* ]] \
    && [ "$(cat "$cache")" = "$stale_ca" ] \
    && [ ! -e "$sf" ] && [ ! -e "$hist" ] && [ ! -e "$d/svc.log" ] \
    && [ "$(cat "$dv")" = "versions/$SU_NEW/" ] \
    && [ "$(jq -r '.commit' "$R/.git/conveyor-engine.json")" = "$SU_NEW" ] \
    || fail "failed fetch changed state or omitted reason (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) dv=$(cat "$dv" 2>/dev/null)"
  # 5. Explicit --target SU_OLD still moves back from SU_NEW to SU_OLD.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_OLD" --now 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" \
    && [ "$(jq -r '[.state, .target.commit] | join("|")' "$sf")" = "done|$SU_OLD" ] \
    && [ "$(cat "$dv")" = "versions/$SU_OLD/" ] \
    || fail "explicit --target SU_OLD failed (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) dv=$(cat "$dv" 2>/dev/null)"
  chmod -R u+w "$V" 2>/dev/null || :
}
