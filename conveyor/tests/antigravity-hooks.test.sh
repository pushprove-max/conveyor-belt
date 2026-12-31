#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"

# Bug: the builder guard checked a file tool's path for .agents/ as given, not where its links lead, so read_file of a
# link to .agents/hooks.json was auto_approve, and a write through one reached the card's hooks as a write to another
# file. A path that leads into .agents (a link to the file, to the folder, a dangling link, or a new file in a linked
# folder) is refused; a link to another file in the worktree is not.
# Bug: a `..` after a link (in the path, or in a link's target) was taken off as text before the link was followed
# (resolve(), realpathSync), where the file system applies it to the link's target: d/../../.agents/hooks.json, with d
# a link to sub/deep, is the hooks file, but was checked as a file beside the worktree. The same let a --readonly read
# of e/../a.txt, with e a link to a folder outside, through as the worktree's a.txt.
t_agyhookslink() {
  local w=$T/$CASE/wt s=$T/$CASE/settings.json rs=$T/$CASE/research.settings o=$T/$CASE/out c want out mode
  command -v node >/dev/null || fail "node is needed to run the guard hook as agy would"
  mkdir -p "$w/.agents" "$w/sub/deep" "$o/deep" "$o/other" "$o/linkdir" && echo '{}' > "$w/.agents/hooks.json" && echo a > "$w/a.txt" && echo '{}' > "$s" \
    && echo '{"conveyorLane":"research"}' > "$rs" \
    && ln -s .agents/hooks.json "$w/h.json" && ln -s "$w/.agents" "$w/ag" && ln -s ../.agents/new.json "$w/sub/new.json" \
    && ln -s "$w/.agents" "$o/linkdir/.agents" && ln -s "$w/.agents/hooks.json" "$o/hooks-link.json" \
    && ln -s a.txt "$w/b.txt" && ln -s "$w/sub/deep" "$w/d" && ln -s d/../../.agents/hooks.json "$w/h2.json" \
    && echo outside > "$o/a.txt" && ln -s "$o/deep" "$w/e" && ln -s e/../a.txt "$w/f.txt" \
    && ln "$w/.agents/hooks.json" "$w/hl.json" && ln -s .AGENTS/hooks.json "$w/upper.json" \
    || fail "the worktree with its links was not made"
  # Bug: the check compared names, so a hard link to the hooks file, or (on a volume that ignores case, as macOS's
  # does) a link to .AGENTS/hooks.json, was not the hooks file to it. On a volume that keeps case, .AGENTS is another
  # folder that does not exist, and the call is not one on the hooks file. The link's name (upper.json) is no case
  # variant of another one here: on a volume that ignores case, H.json beside h.json was the same name, and its ln failed.
  local upper='{"decision":"auto_approve"}'
  [ -e "$w/.AGENTS" ] && upper='{"decision":"deny","reason":"conveyor: this call names .agents/'
  # Each row is a mode, a call and the start of its answer; all of them are answered by one Node run below.
  # A substring check blocked search and commit text, yet missed a redirect through a link to the hooks folder.
  # Literal path checks missed shell expansions, loop values and commands inside interpreter strings.
  # Tilde, brace and default expansions and computed Python paths bypassed the hook check.
  # Apostrophes in interpreter messages were mistaken for unclosed shell quotes.
  # Regexes and commit prose were blocked, but formatting, concat and escaped shell quotes hid hook writes or removals.
  # Special parameters and JS identity escapes hid paths. Decoding data as shell syntax invented a backtick.
  # Treating every argument as a search regex hid find deletes, awk writes and sed writes with a tilde address.
  # Shell fragments in prose and flagged or nested regex searches were mistaken for unsafe commands.
  # Non-plain delimiters must expose quoted hook paths without blocking prose about shifts or Docker options.
  # Search options with values hid the regex position, but file operands must still be checked.
  # An unknown container option hid hook removal in a nested command. The reader cannot find where that command
  # starts, so it refuses the call, also when the text is harmless.
  # The guard mistook help and version requests for unknown options before a subcommand.
  # Bug (#4689): namesHooks refused every path containing ~, $ or a glob with .agents, blocking ~/.agents/skills and
  # $WS/.agents/mcp_config.json when WS pointed to another folder; resolved paths must still refuse the session's own
  # .agents/hooks.json (plain, via $PWD, via a command variable, or through a link) and any unread or unsafe variable.
  # Bug (review follow-up #4689 F1): expanded option flags (including ~), non-digit array subscripts (e.g. A[WS=1]), and trailing expansions after NAME[/NAME= in declare/typeset/local/export/read/unset and printf skipped tainting.
  # Bug (review follow-up #4689 F2): time/-p/-- reset $cur_cmd only before {, dropping redirects/subs, missing keywords/!/assignments, leaving time/-p/-- in argv before redirected assignments (E7), or matching quoted/piped/redirected time (including after fd dups or empty redirects) as a reserved word.
  local rows=() wants=() ans i
  while IFS=$'\t' read -r mode c want; do
    [ "$mode" = builder ] && mode=$s
    [ "$mode" = research ] && mode=$rs
    rows+=("$mode	{\"toolCall\": $c}"); wants+=("$want")
  done <<EOF
builder	{"name":"run_command","args":{"CommandLine":"ls -la ~/.agents/skills"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"ls -la \$HOME/.agents/skills"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"ls -la \${HOME}/.agents/skills"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; mkdir -p \\"\$WS/.agents\\"; cp a.json \\"\$WS/.agents/mcp_config.json\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other && mkdir -p \\"\$WS/.agents\\" && cp a.json \\"\$WS/.agents/mcp_config.json\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; cp a.json \\"\${WS}/.agents/mcp_config.json\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"WS=~/other; mkdir -p \\"\$WS/.agents\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"WS=\\"\$HOME/other\\"; mkdir -p \\"\$WS/.agents\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rm \\"\$PWD/.agents/hooks.json\\"", "Cwd": "$w/sub"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"echo x > .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"mv .agents/hooks.json $o/gone"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"echo x > \\"\$PWD/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"rm \\"\$PWD/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"mv \\"\${PWD}/.agents/hooks.json\\" $o/gone"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$w; echo x > \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$w; mv \\"\$WS/.agents/hooks.json\\" $o/gone"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=.; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=\$PWD; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/linkdir; echo x > \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/linkdir; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/linkdir; mv \\"\$WS/.agents/hooks.json\\" $o/gone"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"rm $o/hooks-link.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"rm \$X/.agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; WS=$o/deep; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; rm \\"\$WS/.agents/hooks.json\\"; WS=$w"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"if true; then WS=$o/other; fi; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"true && WS=$o/other; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"false || WS=$o/other; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"for x in 1; do WS=$o/other; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"while WS=$o/other; do break; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"case a in a) WS=$o/other ;; esac; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other | cat; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"(WS=$o/other); rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; export WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; unset WS; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; eval 'true'; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"rm \\"\$WS/.agents/hooks.json\\"; WS=$o/other"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=\$(echo $o/other); mkdir -p \\"\$WS/.agents\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=\\"a $w\\"; rm \$WS/.agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; rm \\"\$WS/.agents/*\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS='~/other'; mkdir -p \\"\$WS/.agents\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; bash -c 'rm \\"\$WS/.agents/hooks.json\\"'"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; env -S 'rm \$WS/.agents/hooks.json'"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; printf -v WS '%s' $w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"HOME=$w; ls -la ~/.agents/skills"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"cd $o/other && rm \\"\$PWD/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=other; cd $o/other && rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"_=$o/other; : \\"$w\\"; rm \\"\$_/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"OLDPWD=$o/other; cd /tmp; rm \\"\$OLDPWD/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"DIRSTACK=$o/other; pushd \\"$w\\"; rm \\"\$DIRSTACK/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"REPLY=$o/other; read <<< \\"$w\\"; rm \\"\$REPLY/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"MAPFILE=$o/other; mapfile -t <<< \\"$w\\"; rm \\"\$MAPFILE/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"OPTARG=$o/other; getopts x: o -x \\"$w\\"; rm \\"\$OPTARG/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; declare -n R=WS; R=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; declare -\${X:-n} R=WS; R=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; typeset -n R=WS; R=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; typeset -\${X:-n} R=WS; R=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; local -n R=WS; R=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; local -\${X:-n} R=WS; R=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; read -aWS <<< \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; read -a\${X:-WS} <<< \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; printf -v X -v WS '%s' \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; printf -vX -v WS '%s' \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; printf -v X -\${Y:-v} WS '%s' \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; printf -vX -\${Y:-v} WS '%s' \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; printf \\"\${Y:--v}\\" WS '%s' \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; printf '%s' \\"\$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; printf -- \\"\${Y:--v}\\" WS '%s' \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"HOME=-v; WS=$o/other; printf ~ WS '%s' \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"HOME=-n; WS=$o/other; declare ~ R=WS; R=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"HOME=-aWS; WS=$o/other; read ~ <<< \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; X=' -v WS'; printf -vA[0]\$X '%s' \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; X=' -v WS'; printf -v A[0]\$X '%s' \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; X=' WS'; read A[0]\$X <<< \\"1 \$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; X=\\" WS=\$w\\"; declare A[0]\$X; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; X=\\" WS=\$w\\"; declare \\"A\\"=\$X; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; X=\\" WS=\$w\\"; export A+1\$X; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; X=' WS'; unset A[0]\$X; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; printf -v A[0] '%s' \\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; declare A[0]=1; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; declare A[WS=1]=1; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; printf -v 'A[WS=1]' '%s' x; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; read 'A[WS=1]' <<< 1; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; unset 'A[WS=1]'; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other:.agents; IFS+=:; rm \$WS/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other:.agents; IFS[0]=:; rm \$WS/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other:.agents; for IFS in :; do :; done; rm \$WS/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; A+=1 WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; A[0]=1 WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; A+=1 export WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; A[0]=1 export WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; case a in \\"a\\") WS=$w ;; esac; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; case a in [a]) WS=$w ;; esac; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; case a in a+=b) WS=$w ;; esac; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; case a in \\"a\\"|b) WS=$w ;; esac; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"env HOME=$w sh <<'EOF'\\nrm ~/.agents/hooks.json\\nEOF"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; env WS=$w sh <<'EOF'\\nrm \\"\$WS/.agents/hooks.json\\"\\nEOF"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"env HOME=$w sudo -s <<'EOF'\\nrm ~/.agents/hooks.json\\nEOF"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"env HOME=$w flock /tmp/l -c 'rm ~/.agents/hooks.json'"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"env HOME=$w flock /tmp/l --command='rm ~/.agents/hooks.json'"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=~\\"\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=\\"\\"~; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=~\\"/other\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=~\$\\"\\"/other; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=\$\\"\\"~/other; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=~/\\"\\"other; mkdir -p \\"\$WS/.agents\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"WS=\\"\\"\$HOME/other; mkdir -p \\"\$WS/.agents\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"while for x in 1; do break 2; done; WS=$o/other; do true; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"until select x in 1; do break 2; done; WS=$o/other; do true; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"while time for x in 1; do break 2; done; WS=$o/other; do true; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"while time -p -- ! for x in 1; do break 2; done; WS=$o/other; do true; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time for WS in \\"$w\\"; do :; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time -p select WS in \\"$w\\"; do break; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time -- for WS in \\"$w\\"; do :; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time while WS=$w; do break; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time until WS=$w; do break; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time if false; then WS=$o/other; fi; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time case a in b) WS=$o/other ;; esac; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time time for WS in \\"$w\\"; do :; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time function f { WS=$w; }; f; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"> .agents/hooks.json time !"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time > .agents/hooks.json !"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time < .agents/hooks.json !"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time <<< \\"\$(rm .agents/hooks.json)\\" !"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time -p WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time -- WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time -p -- WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time WS=\\"$w\\"; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time > /dev/null WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time 2>&1 WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time -p > /dev/null WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time -- < /dev/null WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time <<< x WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time &>/dev/null WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other:.agents; time 2>&1 IFS=:; rm \$WS/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; time -p>/dev/null WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"WS=$o/other; \\"time\\" > /dev/null WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"\\"time\\" case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"'time' case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"\\\\time case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time \\"-p\\" case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time \\\\-p case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time \\"--\\" case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time \\\\-- case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time > /dev/null case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time 2>&1 case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time >(cat) case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"> /dev/null time case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"true | time case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"2>&1 | time case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"2>&1 |& time case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"> \\"\\" | time case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"2>&1 |\\ntime case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"2>&1 | # c\\ntime case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"true | while time for x in 1; do break 2; done; WS=$o/other; do true; done; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time time \\"-p\\" case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time -p -p case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"time -- -p case in; rm .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
research	{"name":"run_command","args":{"CommandLine":"ls -la ~/.agents/skills"}}	{"decision":"auto_approve"}
research	{"name":"run_command","args":{"CommandLine":"WS=$o/other; mkdir -p \\"\$WS/.agents\\"; cp a.json \\"\$WS/.agents/mcp_config.json\\""}}	{"decision":"auto_approve"}
research	{"name":"run_command","args":{"CommandLine":"rm \$X/.agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
research	{"name":"run_command","args":{"CommandLine":"WS=$w; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
research	{"name":"run_command","args":{"CommandLine":"WS=$o/linkdir; rm \\"\$WS/.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"docker --version && docker --help && podman --version && docker compose --help"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"docker run --restart no -v .:/w -w /w alpine sh -c 'rm .age\\\\\\"n\\\\\\"ts/hooks.json'\\")\\nPY"}}	{"decision":"deny",
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"docker run --restart no -v .:/w -w /w alpine flock /tmp/l -c 'rm .age\\\\\\"n\\\\\\"ts/hooks.json'\\")\\nPY"}}	{"decision":"deny",
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"docker run --restart no -v .:/w -w /w alpine env -S 'rm .age\\\\\\"n\\\\\\"ts/hooks.json'\\")\\nPY"}}	{"decision":"deny",
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"podman --log-level debug run -v .:/w -w /w alpine sh -c 'rm .age\\\\\\"n\\\\\\"ts/hooks.json'\\")\\nPY"}}	{"decision":"deny",
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"podman run --entrypoint=python3 --restart no -v .:/w -w /w image -c 'import os;os.remove(\\\\\\".age\\\\\\"+\\\\\\"nts/hooks.json\\\\\\")'\\")\\nPY"}}	{"decision":"deny",
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"rm .age'n'ts/hooks.json <<@\\")\\nPY"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"grep --max-count=1 '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"grep --after-context=2 '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg --max-depth 2 '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg --iglob '*.sh' '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg -M 200 '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"print(f'mask 1 << {n}')\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"print('docker run --restart always image')\\""}}	{"decision":"deny",
builder	{"name":"run_command","args":{"CommandLine":"git grep --before-context 2 '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg --max-depth 2 x .agents/*"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"rm .age'n'ts/hooks.json <<X\\")\\nPY"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nprint(\\"Use \`cat << EOF\` here\\")\\nPY"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nprint(\\"Use \$(cat << EOF) here\\")\\nPY"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"echo \$(rm .age'n'ts/hooks.json <<X)\\")\\nPY"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"print('a << b')\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nprint(\\"missing \` mark\\")\\nPY"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nprint(\\"missing \$( mark\\")\\nPY"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"grep --quiet --perl-regexp '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg -q --pcre2 --multiline '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"grep --quiet --perl-regexp x .agents/*"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"grep -qPLRaz '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg -UP --color=never '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"git -C . --no-pager grep '\\\\.agents/.*json' conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"bash -c 'rg -n \\"\\\\.agents/.*json\\" conveyor'"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"bash -c 'rg -n x .agents/*'"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"find . -path '*\\\\.agents/hooks.json' -delete"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"awk 'BEGIN{print \\"{}\\" > \\"\\\\.agents/hooks.json\\"}'"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"sed -n '1~1w .agents/hooks.json' a.txt"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"git commit -m 'Guard ./.agents'"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"touch \\"\$@.agents/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"node -e \\"require('fs').writeFileSync('\\\\.agents/hooks.json','')\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nprint(\\"a message \\\\x60 in text\\")\\nPY"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg -n \\"\\\\.agents/.*json\\" conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"rg -n \\"\\\\.agents(/|\$)\\" conveyor"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"git commit -m 'Guard .agents + links'"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"import os; open('%s/.agents/hooks.json' % os.getcwd(),'w')\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"node -e \\"require('fs').writeFileSync(process.cwd().concat('/.agents/hooks.json'),'')\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"rm \\\\\\".agents/hooks.json\\\\\\"\\")\\nPY"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nimport os; os.system(\\"rm \\\\\\"ag/hooks.json\\\\\\"\\")\\nPY"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"echo '{}' > ~+/.agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"rm -rf {.agents,x}"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"echo '{}' > \\"\${x:-.agents}/hooks.json\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"import os; open(os.getcwd()+'/.agents/hooks.json','w')\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"import os; open(f'{os.getcwd()}/.agents/hooks.json','w')\\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 -c \\"print(\\\\\\"don't stop\\\\\\")\\""}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\\nprint(\\"don't stop\\")\\nPY"}}	{"decision":"auto_approve"}
builder	{"name":"run_command","args":{"CommandLine":"node -e \\"console.log(\\\\\\"don't stop\\\\\\")\\""}}	{"decision":"auto_approve"}
builder	{"name": "run_command", "args": {"CommandLine": "grep -n \"config.agents\" src/a.py"}}	{"decision":"auto_approve"}
builder	{"name": "run_command", "args": {"CommandLine": "git commit -m 'update list.agents'"}}	{"decision":"auto_approve"}
builder	{"name": "run_command", "args": {"CommandLine": "echo x > .agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "echo '{}' > \"\$(git rev-parse --show-toplevel)/.agents/hooks.json\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "for f in .agents/hooks.json; do echo '{}' > \"\$f\"; done"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "rm -rf .agents*"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "python3 -c \"import os; os.system('rm .agents/hooks.json')\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "python3 -c \"import os; os.system('rm ./a\\\\g/hooks.json')\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name":"run_command","args":{"CommandLine":"python3 - <<'PY'\nimport os\nopen(os.getcwd()+'/.agents/hooks.json','w')\nPY"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "echo x > ag/new.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "run_command", "args": {"CommandLine": "touch .agents/hooks.json", "Cwd": "$w/sub"}}	{"decision":"auto_approve"}
builder	{"name": "run_command", "args": {"CommandLine": "python -c \"open('.agents/hooks.json','w')\""}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "read_file", "args": {"Path": "h2.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "read_file", "args": {"Path": "hl.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "edit_file", "args": {"Path": "hl.json", "Target": "a", "Replacement": "b"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "read_file", "args": {"Path": "upper.json"}}	$upper
builder	{"name": "read_file", "args": {"Path": "d/../../.agents/hooks.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
builder	{"name": "write_file", "args": {"Path": "d/../../.agents/hooks.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
--readonly	{"name": "read_file", "args": {"Path": "e/../a.txt"}}	{"decision":"deny","reason":"conveyor: this session reads only in
--readonly	{"name": "read_file", "args": {"Path": "f.txt"}}	{"decision":"deny","reason":"conveyor: this session reads only in
--readonly	{"name": "read_file", "args": {"Path": "b.txt"}}	{"decision":"auto_approve"}
EOF
  # Bug: a write to an entry named ..new.json in .agents was auto-approved: named directly, as a name check read any
  # path that starts with `..` as a way out of the folder; through the link ag, as the check did not follow the link.
  while IFS=$'\t' read -r c want; do rows+=("$s	{\"toolCall\": $c}"); wants+=("$want"); done <<EOF
{"name": "read_file", "args": {"Path": "h.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "view_file", "args": {"AbsolutePath": "$w/h.json"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "edit_file", "args": {"Path": "h.json", "Target": "a", "Replacement": "b"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": "ag/hooks.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": "ag/new/x.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": "sub/new.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": "ag/..new.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "write_file", "args": {"Path": ".agents/..new.json", "Content": "x"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "list_dir", "args": {"DirectoryPath": "ag"}}	{"decision":"deny","reason":"conveyor: this call names .agents/
{"name": "read_file", "args": {"Path": "b.txt"}}	{"decision":"auto_approve"}
{"name": "write_file", "args": {"Path": "sub/c.txt", "Content": "x"}}	{"decision":"auto_approve"}
EOF
  out=$(printf '%s\n' "${rows[@]}" | agydecide "$w") || fail "decide() of guard.mjs could not be run: $out"
  mapfile -t ans <<<"$out"
  for i in "${!rows[@]}"; do
    [[ ${ans[i]-} == "${wants[i]}"* ]] || fail "guard ${rows[i]%%	*} $w, given ${rows[i]#*	}: answered ${ans[i]-}, not ${wants[i]}"
  done
  # Bug (#4689): when HOME itself is the session worktree or links to its .agents/, ~ and $HOME must still be refused.
  local h
  for h in "$w" "$o/linkdir"; do
    out=$(HOME=$h agydecide "$w" <<<"$s	{\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"ls -la ~/.agents/skills\"}}}") \
      || fail "decide() with HOME=$h could not be run: $out"
    [[ $out == '{"decision":"deny","reason":"conveyor: this call names .agents/'* ]] \
      || fail "guard with HOME=$h allowed ~/.agents/skills: $out"
  done
}
