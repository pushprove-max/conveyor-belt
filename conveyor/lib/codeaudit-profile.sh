# SPDX-License-Identifier: Apache-2.0
# The profile of `testaction perf-audit --profile <name>` (sourced by lib/codeaudit.sh): read once when the audit is
# queued, and the priority that it gives a card when the card is filed. commands/perf-export.sh sources it too, for
# perfprivate(). Both load psprivate() (lib/patternscan.sh) first.

# Why the texts of a schema v1 profile, read on standard input, may not be kept, or nothing. Fails when the profile does
# not read. They go to psprivate() in parts, as one argument of a program has a size limit. The project's own name
# (REPO) is allowed: a package often has it in each of its paths.
perfprivate() {
  local texts line part='' why
  texts=$(jq -r '[.commit // empty, .capturedAt, .source, .metric, (.entries[] | .path, .symbol // empty)] | unique[]') || return 1
  while IFS= read -r line; do
    part+=$line$'\n'
    [ "${#part}" -ge 20000 ] || continue
    why=$(REPO='' psprivate "" "$part"); [ -z "$why" ] || { echo "$why"; return; }
    part=''
  done < <(printf '%s\n' "$texts") # not a here-string: see ca_profile()
  REPO='' psprivate "" "$part"
}

# Match the named profile of $ST/perf/profiles with the code of the pinned commit and write it to <out file>, only after
# perfprivate() approves it: a command that is cancelled before that leaves no refused text. Prints the record's
# `profile`, {used, warning}, with the `freshUntil` of a used one. A profile that cannot be used, or can rank nothing
# first, gives a warning on stderr too. The warning never holds the name, which can be a private path.
ca_profile() { # <name> <commit> <out file>
  local out json='' why bad used=true
  if ! out=$(python3 "$CODE/tools/perfprofile.py" prepare "$1" "$ST/perf/profiles" "$MAIN" "$2" "$(clock)" 2>/dev/null); then
    used=false why=${out:-it could not be read}
  else
    why=${out%%$'\n'*} json=${out#*$'\n'}
    # A pipe: bash writes a long here-string to a file in TMPDIR, which a killed command leaves there.
    if ! bad=$(printf '%s\n' "$json" | perfprivate) || [ -n "$bad" ]; then
      used=false why="a path or function name in it ${bad:-could not be checked for private data}"
    elif ! taput "$3" "$json" 2>/dev/null; then
      used=false why='its copy for the audit could not be written'
    fi
  fi
  if [ "$used" = false ]; then
    why="the profile is not used: $why. The audit ranks its findings by the code alone" json=''
  elif [ -n "$why" ]; then
    why="the profile cannot rank a finding first: $why"
  fi
  [ -z "$why" ] || echo "conveyor: $why" >&2
  printf '%s\n' "$json" | jq -cn --argjson u "$used" --arg w "$why" '{used: $u, warning: (if $w == "" then null else $w end)}
    + if $u then input | {freshUntil} else {} end'
}

# Remove what the pre-scan of an audit reads and writes for itself: its prepared profile, code scan and exclude lists.
ca_scanrm() { # <the action's file prefix>
  local s=$TESTACTS/$CA_SUB/${1##*/}
  rm -f "$1.scan.err" "$s.profile" "$s.scan" "$s.exclude" "$s.exclude.fp"
}

# One tool of ca_run()'s pre-scan, whose r, f, bdir and stopped it reads. When the tool fails or a stop comes, it ends
# the action and returns 1.
ca_prescan() { # <output file> <tool> <argument>...
  local sp rc=0
  python3 "$2" "${@:3}" > "$1" 2> "$f.scan.err" < /dev/null & sp=$!
  [ -n "$stopped" ] || { wait "$sp"; rc=$?; }
  if [ -n "$stopped" ]; then
    trap '' TERM; taend "$sp"; wait "$sp" 2>/dev/null; rm -rf "$bdir"
    ca_finish "$r" "$f" stopped null '{}'; taqueue; return 1
  fi
  [ "$rc" != 0 ] || return 0
  rm -rf "$bdir"
  ca_finish "$r" "$f" failed "the $CA_LABEL pre-scanner failed: $(head -c 300 "$f.scan.err" 2>/dev/null)" '{}'; taqueue; return 1
}

# Give each card of the record its effective condition (`ranked`) and wave, and put the static condition and the measured
# cost of its finding above its text. spfile() calls this before single and batch filing part, so both rank the same.
# A profile can pass its last fresh day between the audit and the filing: it promotes nothing then.
ca_rank() { # <record json>
  jq -c --argjson priority "$CA_PRIORITY" --arg now "$(clock)" '
    (.findings | arrays // [] | map(select(.measured) | {key: .pairId, value: .measured}) | from_entries) as $measured
    | .cards |= map($measured[.pairId] as $m | if $m == null then . else
        ($now > $m.freshUntil) as $old
        | ($m.state == "hot" and ($old | not)) as $hot
        | .body = "- Static condition: \(.condition)\n" + (if $hot then "- Ranked as: Measured hot\n" else "" end)
            + "- Measured cost: \(if $old then "Profile is out of date" else $m.text end)\n\n" + .body
        | if $hot then .ranked = "Measured hot" | .wave = $priority[.ranked] else . end end)' <<<"$1"
}
