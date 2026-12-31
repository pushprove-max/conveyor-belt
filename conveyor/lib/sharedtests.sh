# SPDX-License-Identifier: Apache-2.0
# The passes a card keeps at dispatch (testdispatch(), lib/testrun.sh). With the pack's
# test.cache "manifest" and test.fileCommand set and
# the tracer there, each file the list keeps whole as passed (a `pass` line) is checked under test.fileCommand's key,
# as cardstore() (lib/fullcache.sh) keeps it: a kept pass whose read manifest still gives its digest in the worktree
# (tc_check()) gets an `off` line, so the file does not run even if selected (filecmd()). With no change to the
# card or main, a pass without a manifest stands (cardstore skips partial and pooled runs). Any other miss loses its
# `pass` and `ok` lines, so it runs whole (runfiles()), and its entry in <worktree>.keptat goes, as in rerunsince().
# Left as the list has it: a file with no `pass` line, one of the pack's noCache (tc_nocache()), one a `fail` line names
# and one an `off` line keeps off whole already (flakyoff()). Prints the why line of each checked file that
# the card's list holds (TEST_FILES) for the run's log. That of a kept file starts with its
# <worktree>.keptat entry's "kept from the run at <sha>: ", so the test line (testrec(), which puts that entry in place
# of a why that names no kept run) says both where the pass came from and why it still holds. Given <merged files>
# (RERUN_FF: the files the fast resolver merged, to which rerunsince() narrowed the list), a pass that does not hold
# only as main changed a file it read with no conflict (no checked manifest reads a merged file or lists its folder)
# is kept off too, its why saying so (#2172: bug, it was dropped, so its test ran again though only the tests of the
# merged files may). The manifest read for that is the one the card's last run kept the file's pass under
# (<worktree>.deps/.stored, cardstore()); with none there, the newest TC_CANDIDATES as in tc_check(). Bug: an older pass of
# another card's version of the test that read a merged file dropped this card's pass, which did not. Each is read
# through tc_lines(): one it refuses drops the pass.
sharedtests() { # <worktree> [<merged files, one a line>]
  local f k c h mode fc changed='' TC_CMD TC_BATCH keep=() clean=() drop=() ms=(); local -A skip=() own=()
  grep -q $'^pass\t' "$1.rerun" 2>/dev/null || return 0
  grep -qE $'^(changed|main)\t' "$1.rerun" && changed=1
  [ -n "${manifest:-}$changed" ] || return 0
  packget test.cache mode test.fileCommand fc 2>/dev/null && [ "$mode" = manifest ] && [ -n "$fc" ] && cachedeps > /dev/null 2>&1 || return 0
  # shellcheck disable=SC2034 # TC_CMD is read by tc_digest() (lib/testcache.sh), through tc_check()
  TC_CMD=$(fullcmdkey "$1" "test.fileCommand: $fc") || return 0
  while IFS= read -r f; do [ -z "$f" ] || skip[$f]=1; done < <(tc_nocache)
  while IFS=$'\t' read -r k f c; do { [ "$k" = fail ] || { [ "$k" = off ] && [ -z "$c" ]; }; } && [ -n "$f" ] && skip[$f]=1; done < "$1.rerun"
  while IFS=$'\t' read -r f k; do [ -z "$f" ] || own[$f]=$k; done 2>/dev/null < "$1.deps/.stored"
  local check_list=() batch_out='' hf hs hm
  local -A cached=()
  while IFS= read -r f; do
    [ -n "$f" ] && [ -z "${skip[$f]:-}" ] || continue
    check_list+=("$f")
  done < <(awk -F'\t' '$1 == "pass" { print $2 }' "$1.rerun" | sort -u)
  TC_BATCH=''
  if [ ${#check_list[@]} -gt 0 ]; then
    if [ -n "${TC_CHECK_ORIG:-}" ] && [ "$(declare -f tc_check)" = "$TC_CHECK_ORIG" ]; then
      if batch_out=$(tc_check_batch "$1" plain "${check_list[@]}" 2>/dev/null); then
        while IFS=$'\t' read -r hf hs hm; do [ -z "$hf" ] || cached[$hf]=1; done <<<"$batch_out"
      else
        echo "conveyor: sharedtests: batched cache check failed ($?); checking passes again" >&2
      fi
    else
      TC_BATCH=$(mktemp) || return 1
      for f in "${check_list[@]}"; do
        ! tc_check "$1" "$f" 2>/dev/null || cached[$f]=1
      done
    fi
  fi
  for f in "${check_list[@]}"; do
    if [ -n "${cached[$f]:-}" ]; then keep+=("$f")
    # An unchanged pass without its own manifest stands even if another run stored this file.
    elif [ -z "$changed${own[$f]:-}" ]; then continue
    elif ! k=$(tc_key "$f"); then drop+=("$f")
    elif compgen -G "${ST:?}/testcache/v1/$k-*" > /dev/null; then
      [ -n "${2:-}" ] || { drop+=("$f"); continue; }
      # clean: no candidate reads a merged file (F, M) or lists its folder (D).
      if [ -n "${own[$f]:-}" ]; then ms=("$ST/testcache/v1/${own[$f]}"); [[ ${own[$f]} == "$k"-* && ${own[$f]} != */* ]] || ms=(-)
      else
        mapfile -t -n "$TC_CANDIDATES" ms < <(ls -td -- "$ST/testcache/v1/$k"-* 2>/dev/null)
        [ ${#ms[@]} != 0 ] || { drop+=("$f"); continue; }
      fi
      [ -n "$TC_BATCH" ] || TC_BATCH=$(mktemp) || return 1
      if c=$(for h in "${ms[@]}"; do tc_lines "$h" check "$1" || exit 1; done 2>/dev/null) \
        && tc_clean "$2" <<<"$c"; then
        clean+=("$f"); else drop+=("$f"); fi
    elif [ -n "$changed" ]; then drop+=("$f")
    fi
  done
  [ -z "$TC_BATCH" ] || rm -f "$TC_BATCH"
  [ ${#keep[@]} -gt 0 ] || [ ${#clean[@]} -gt 0 ] || [ ${#drop[@]} -gt 0 ] || return 0
  { D=$(printf '%s\n' "${drop[@]}") awk -F'\t' 'BEGIN { n = split(ENVIRON["D"], a, "\n"); for (i = 1; i <= n; i++) d[a[i]] = 1 }
      !(($1 == "pass" || $1 == "ok") && ($2 in d))' "$1.rerun"; for f in "${keep[@]}" "${clean[@]}"; do printf 'off\t%s\n' "$f"; done; } > "$1.rerun.new" \
    && mv -f "$1.rerun.new" "$1.rerun" || { rm -f "$1.rerun.new"; return 0; }
  [ ${#drop[@]} = 0 ] || [ ! -e "$1.keptat" ] || { jq -c 'del(.[$ARGS.positional[]])' "$1.keptat" --args "${drop[@]}" > "$1.keptat.new" \
    && mv -f "$1.keptat.new" "$1.keptat"; } 2>/dev/null || rm -f "$1.keptat.new" "$1.keptat"
  for f in "${keep[@]}"; do
    [ -z "${TEST_FILES:-}" ] || grep -qxF -- "$f" <<<"$TEST_FILES" || continue
    h=$(jq -r --arg f "$f" 'first(.[$f] | arrays | .[] | strings | capture("^kept from the run at (?<h>[0-9a-f]+)").h) // empty' "$1.keptat" 2>/dev/null)
    printf 'TESTRUN why\t%s\t%sthe inputs match a saved pass, so the test does not run again\n' "$f" "${h:+kept from the run at $h: }"
  done
  for f in "${clean[@]}"; do
    [ -z "${TEST_FILES:-}" ] || grep -qxF -- "$f" <<<"$TEST_FILES" || continue
    printf 'TESTRUN why\t%s\tmain changed a file its last pass read with no conflict, and the fast resolver merged no file it read, so the test does not run again\n' "$f"
  done
  for f in "${drop[@]}"; do
    [ -z "${TEST_FILES:-}" ] || grep -qxF -- "$f" <<<"$TEST_FILES" || continue
    printf 'TESTRUN why\t%s\tno saved pass matches the current inputs, so the test runs again\n' "$f"
  done
}
