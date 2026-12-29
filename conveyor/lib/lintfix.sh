# SPDX-License-Identifier: Apache-2.0
# Sourced by lint.sh. A fix runs on the staged tree in a disposable worktree. Only the
# filtered patch that passed a second read can reach the card's index and files.

# One file's zero-context diff. Compare its old side with the new side of the card's hunks.
# Keep the whole file or none of it. Separate hunks can merge or move imports.
lintfixhunks() { # <card ranges or all> <diff>
  LC_ALL=C RANGES="$1" awk '
    BEGIN { ranges = ENVIRON["RANGES"]; n = split(ranges, lines, "\n") }
    !seen && /^(diff --git |--- |\+\+\+ )/ { header = header $0 ORS; next }
    /^@@ / {
      seen = 1
      count = split(substr($2, 2), a, ",") == 1 ? 1 : a[2]
      start = a[1] + 0
      keep = ranges == "all" || count == 0
      for (i = 1; !keep && i <= n; i++) {
        split(lines[i], h, " ")
        keep = start >= h[1] && start + count <= h[1] + h[2]
      }
      if (!keep) exit
    }
    seen { patch[++size] = $0 }
    END {
      if (!keep) exit
      printf "%s", header
      for (i = 1; i <= size; i++) print patch[i]
    }
  ' "$2"
}

lintfixpatch() { # <card worktree> <base> <scratch> <result> <fix>
  local wt=$1 t=$3 w=$3/tree tree f ranges status=0 why
  tree=$(git -C "$wt" write-tree) && lintindex "$wt" "$t/index" &&
    linthunkmap "$wt" "$t/index" "$2" "$4" "$t/status" > "$t/hunks" &&
    lintbasewt "$wt" "$2" "$w" && git -C "$w" read-tree --reset -u "$tree" || return 1
  for f in "${fixfiles[@]}"; do
    [[ $(git -C "$w" ls-files -s -- ":(literal)$f") == 100* ]] || return 1
  done
  lintcall "$w" "$t/index" "$5" "$t/out" "${fixfiles[@]}" || status=$?
  fsec=$LINT_SEC fwait=$LINT_WAIT
  if [ "$status" != 0 ]; then
    why=$(head -c 200 "$t/out")
    fixerror="fix exited $status${why:+: $why}"
    [ -z "$LINT_OVER" ] || fixerror="fix exceeded its time limit of $LINT_LIMIT seconds"
    return 1
  fi
  for f in "${fixfiles[@]}"; do
    [ -f "$w/$f" ] && [ ! -L "$w/$f" ] || { fixerror="fix left no regular file at $f"; return 1; }
    ranges=$(jq -r --arg f "$f" '.[$f].hunks | if . == "all" then . else .[]? | "\(.[2]) \(.[3])" end' "$t/hunks") &&
      git -C "$w" diff --no-ext-diff --no-textconv --no-color --no-renames -U0 --inter-hunk-context=0 --src-prefix=a/ --dst-prefix=b/ "$tree" -- ":(literal)$f" > "$t/diff" &&
      lintfixhunks "$ranges" "$t/diff" >> "$t/patch" || return 1
  done
  [ -s "$t/patch" ] || { fixerror='fix made no change on the card lines'; return 1; }
  git -C "$w" read-tree --reset -u "$tree" && git -C "$w" clean -fdq &&
    git -C "$w" apply --index --unidiff-zero "$t/patch"
}

# As lintrun, return 0 for pass, 1 for findings and 2 for a gate error. Each command
# sees the findings left by earlier corrections, including changes to line numbers.
lintautofix() { # <worktree> <base> <card> <results> <lint field>
  local fixcommand fix row t fixerror status=1 next fsec fwait
  while read -r fixcommand; do
    row=$(jq -c --argjson n "$fixcommand" 'select(.n == $n and (.reported | length) > 0)' "$4") ||
      { LINT_WHY="could not read the findings of lint command $fixcommand"; return 2; }
    [ -n "$row" ] || continue
    fix=$(jq -r --argjson n "$fixcommand" '.commands[$n-1].fix' <<<"$5") ||
      { LINT_WHY="could not read the fix of lint command $fixcommand"; return 2; }
    mapfile -d '' -t fixfiles < <(jq -j '[.reported[].file] | unique[] + "\u0000"' <<<"$row")
    t=$(mktemp -d) || { LINT_WHY='could not create the lint fix directory'; return 2; }
    fixerror='could not prepare the lint fix patch'
    fsec=0 fwait=0
    if lintfixpatch "$1" "$2" "$t" "$row" "$fix"; then
      lintrun "$t/tree" "$2" "$3" "$t/result"; next=$?
      if [ "$next" = 2 ]; then
        fixerror="fix failed its check: $LINT_WHY"; LINT_WHY=''
      elif ! jq -e -s --argjson n "$fixcommand" '.[ $n-1 ].result | IN("pass","findings")' "$t/result" >/dev/null; then
        fixerror='fix could not be checked because the command was skipped'
      elif git -C "$1" apply --index --unidiff-zero "$t/patch"; then
        fixerror='' status=$next
      else fixerror='could not apply the lint fix to the card'; fi
    fi
    lintbasegone "$1" "$t/tree"
    [ -z "$fixerror" ] || : > "$t/result"
    # A new finding must not cancel a correction. Match by file and message, ignoring line shifts.
    jq -c --slurpfile after "$t/result" --argjson n "$fixcommand" --arg err "$fixerror" --argjson sec "$fsec" --argjson wait "$fwait" "$LINTJQ"'
      . as $old | ($after[.n-1] // .) | if $after != [] then
        .sec += $old.sec | .slotWait += $old.slotWait | .corrected = $old.corrected | .fixError = $old.fixError end
      | if .n == $n then .sec += $sec | .slotWait += $wait |
          if $err != "" then .fixError = $err
          else (.reported | map(.line = 0)) as $left
            | .corrected = ($old.reported | map(. + {kind:"line", base:.file, at:0})
                | lintmatch($left; $old.complexity).rep | length) end
        else . end' "$4" > "$t/merged" && mv "$t/merged" "$4" || {
      rm -rf "$t"; LINT_WHY='could not record the lint fix results'; return 2
    }
    rm -rf "$t"
    [ "$status" != 0 ] || break
  done < <(jq -r '.commands | to_entries[] | select(.value.fix) | .key + 1' <<<"$5")
  return "$status"
}
