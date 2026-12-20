# SPDX-License-Identifier: Apache-2.0
# Serena, a code search over MCP, for card sessions. The rule Serena (the control record's rules.serena: `control rules
# serena=<role,role,...|off>`, the Board's Rules tab) names the sessions that start with it, of build, fix, testfix,
# review and judge; it is off ([]) by default, so a machine with no Serena changes nothing. Serena is the one MCP
# server a card session may get, with its web dashboard and GUI log window off and (a Serena that has the option, 2.x)
# its agent interface tools on its command line, whatever the user's ~/.serena/serena_config.yml says (its REPL
# interface, Serena 2.1's default, gives serena_repl alone in place of find_symbol and the other search tools, and no
# session is allowed serena_repl). The engine changes only that file's web_dashboard line, on the machine's yes to the
# lean settings (lib/lean.sh) (Serena itself adds each project it starts in to the file's list of projects). Sourced
# by lib/control.sh.
# shellcheck disable=SC2034 # the roles the rule takes, read by control() (lib/control.sh)
SERENAROLES='build|fix|testfix|review|judge'
# The line a session's prompt gets with Serena (SERENA_SAY): which tool answers which search, and grep for the rest.
SERENATIP="Serena finds code by symbol (a function, class or variable). Use find_symbol to find a symbol by name \
(include_body=true reads its body), find_referencing_symbols to find each caller before you change, rename or remove a \
function, and get_symbols_overview before you read a whole file. Find a file by its name with Glob (or find, in a \
shell). Use grep for strings, comments and config. \
When Serena finds nothing, check with grep before you decide the code is not there."
SERENAMISS='Serena rule on, but serena is not installed'
# Serena's tools a session may call: its search tools. Every other one writes, runs a command or changes Serena
# itself (SERENAWRITE, the ones Serena 2.1 has), which the card's hooks would not see: a Codex or Antigravity session
# and a Claude review or judge get SERENAREAD alone (agy/mcp.mjs reads it from the file serenaagy()
# writes), and a Claude build, fix or testfix session (bypass mode, where only a refusal holds) is refused SERENAWRITE.
# Both lists load from data/serena-tools.json (serenatools()), shared with codex/guard.mjs.
SERENAREAD=() SERENAWRITE=() SERENALOAD='' SERENA_ERR=''
# The shared JSON file that lists SERENAREAD and SERENAWRITE: from CODE (a card's pinned copy), else HERE, else beside
# this file (a test that sources lib/serena.sh directly).
serenatoolsfile() {
  if [ -n "${CODE:-}" ]; then printf '%s\n' "$CODE/data/serena-tools.json"
  elif [ -n "${HERE:-}" ]; then printf '%s\n' "$HERE/data/serena-tools.json"
  else printf '%s\n' "${BASH_SOURCE[0]%/*}/../data/serena-tools.json"; fi
}
# Reads and validates SERENAREAD and SERENAWRITE from data/serena-tools.json (one JSON object with only those two keys,
# each a nonempty array of unique [a-z_]+ names, disjoint between the lists). Clears all three globals and sets
# SERENA_ERR on failure so callers fail closed without emitting an empty tool restriction.
# A Claude session gets MCP tools deferred, by name alone, until a ToolSearch call loads them: a session that is not
# told so never calls them (#1823's first cards made no Serena call). SERENALOAD gives the one call that loads them. A
# Claude review or judge gets no such line: its tools (reviewtools(), lib/review.sh) hold no ToolSearch, so Serena's
# tools load at its start. Nor does a session through a proxy whose toolSearch is "false" (proxytoolsearch(),
# lib/control.sh): it gets no ToolSearch either (serenaargs()).
serenatools() {
  local f out r=() w=()
  f=$(serenatoolsfile)
  SERENAREAD=() SERENAWRITE=() SERENALOAD='' SERENA_ERR=''
  [ -f "$f" ] && [ -r "$f" ] || { SERENA_ERR="$f is missing or unreadable"; return 1; }
  out=$(jq -ser '
    def check($k):
      if (.[$k] | type) != "array" then error($k + " must be an array")
      elif (.[$k] | length) == 0 then error($k + " must not be empty")
      elif any(.[$k][]; (type != "string") or (test("\\A[a-z_]+\\z") | not)) then error($k + " has an invalid tool name")
      elif (.[$k] | length) != (.[$k] | unique | length) then error($k + " has duplicate tool names")
      else .[$k] end;
    if length != 1 then error("must contain exactly one JSON value")
    elif (.[0] | type) != "object" then error("top-level value must be an object")
    elif (.[0] | keys_unsorted | sort) != ["SERENAREAD", "SERENAWRITE"] then error("keys must be SERENAREAD and SERENAWRITE")
    else
      (.[0] | check("SERENAREAD")) as $r | (.[0] | check("SERENAWRITE")) as $w |
      if any($r[]; . as $x | any($w[]; . == $x)) then error("SERENAREAD and SERENAWRITE overlap")
      else ($r | join(" ")), ($w | join(" ")) end
    end
  ' "$f" 2>&1) || { SERENA_ERR="$f: ${out//$'\n'/; }"; return 1; }
  IFS=' ' read -r -a r <<<"${out%%$'\n'*}"
  IFS=' ' read -r -a w <<<"${out#*$'\n'}"
  SERENAREAD=("${r[@]}") SERENAWRITE=("${w[@]}")
  SERENALOAD="Serena's tools start deferred: before your first search of code, load them with one ToolSearch call, query \"select:$(printf 'mcp__serena__%s,' "${SERENAREAD[@]}" | sed 's/,$//')\"."
}
serenatools || :

# The serena on PATH, as one JSON object: {installed, path, version}; version is the first line `serena --version`
# prints within 10 seconds, null when it prints none. The snapshot's key serena (snapshot()) and doctor read it.
serenastatus() {
  local p v=''
  p=$(type -P serena) || p=''
  [ -z "$p" ] || v=$(timeout 10 "$p" --version 2>/dev/null < /dev/null) || :
  jq -cn --arg p "$p" --arg v "${v%%$'\n'*}" '{installed: ($p != ""), path: (if $p == "" then null else $p end), version: (if $v == "" then null else $v end)}'
}
# What serenastatus depends on, for the snapshot's kept copy (snappart()): the serena on PATH, and the size and times
# of the file it leads to (a uv upgrade writes that file again and keeps the link).
serenakey() { local p; p=$(type -P serena) || p=''; printf 'serena %s %s' "$p" "$([ -z "$p" ] || p_filekey "$(p_realpath "$p")")"; }
# The roles the rule names, comma-separated; nothing when it is off or the control record cannot be read.
serenarule() { local c; c=$(ctl 2>/dev/null) && jq -r '(.rules.serena | arrays) // [] | join(",")' <<<"$c"; }
# A build session's role for the rule (session1(), lib/session.sh): testfix on the testFix seat, build for a build,
# and fix for any other step (a fix or a rebase).
serenarole() { # <step> <seat>
  if [ "$2" = testFix ]; then echo testfix; elif [ "$1" = build ]; then echo build; else echo fix; fi
}
# Serena keeps a project's files (project.yml, memories, caches) in <project>/.serena unless its config names another
# place, and a card's staged change is the whole worktree (git add -A, emptychange() in lib/card.sh): git's exclude
# file for the repository (read by every worktree of it) names /.serena/, once, so those files never join a change. A
# file the project tracks there is not touched, as an exclude names untracked files alone.
serenaexclude() { excludeadd "$1" /.serena/; } # <worktree>
# Adds the line <pattern> once to git's exclude file for the repository of <worktree>, read by every worktree of it
# (serenaexclude(); the bug-card lock, bugproof.sh buglock()).
excludeadd() { # <worktree> <pattern>
  local x; x=$(git -C "$1" rev-parse --path-format=absolute --git-path info/exclude) && mkdir -p "${x%/*}" \
    && { grep -qxF -- "$2" "$x" 2>/dev/null || { { [ ! -s "$x" ] || [ -z "$(tail -c 1 "$x")" ] || echo >> "$x"; } && printf '%s\n' "$2" >> "$x"; }; }
}
# The session's Serena, when the rule names <role> and the agent is Claude, Codex or Antigravity: SERENA_A,
# the arguments that start it, and SERENA_SAY, the line its prompt gets (SERENATIP); SERENA_NO,
# the tools a Claude build, fix or testfix session is refused (",mcp__serena__<tool>", added to its --disallowedTools);
# all empty when it gets none. A Claude session gets <worktree>.mcp.json, the one server serena, by --mcp-config, beside
# its --strict-mcp-config (a Claude review or judge also gets Serena's search tools allowed: in REVIEW_TOOLS's
# --allowedTools, reviewtools(), lib/review.sh). A Codex session, of any role, gets the same command by -c settings,
# with Serena's search tools (SERENAREAD) its only enabled_tools, and its guard hook (codex/guard.mjs) refuses any
# other MCP tool all the same; these -c settings come after the -c
# settings that turn off every other server (codexmcpoff(), lib/control.sh). An Antigravity session gets it in the
# worktree's .agents/mcp_config.json (serenaagy()), and no arguments. When the rule names <role> and serena is
# not on PATH, the session starts without it and the card's log says so.
# shellcheck disable=SC2034 # SERENA_NO and SERENA_SAY are read by builder() (lib/session.sh) and the reviews (lib/review.sh)
serenaargs() { # <worktree> <role> <agent>
  local p a h i o='' t=()
  SERENA_A=() SERENA_SAY='' SERENA_NO=''; rm -f "$1.mcp.json"
  [ "$3" != antigravity ] || serenaagyoff "$1"
  [ -n "$2" ] && [ "$3" != opencode ] && [[ ,$(serenarule), == *",$2,"* ]] || return 0
  serenatools || { echo "conveyor: card ${1##*/}: Serena tool list is invalid ($SERENA_ERR): its $2 session starts without Serena" >&2; return 0; }
  p=$(type -P serena) || { echo "conveyor: card ${1##*/}: $SERENAMISS: its $2 session starts without it" >&2; return 0; }
  serenaexclude "$1" || { echo "conveyor: card ${1##*/}: .serena/ could not be added to git's exclude file, so Serena's project files would join the change: its $2 session starts without Serena" >&2; return 0; }
  # --agent-interface tools only for a Serena whose start-mcp-server lists it (read within 10 seconds): Serena 1.x has
  # no REPL interface and refuses the option, so it would not start.
  h=$(timeout 10 "$p" start-mcp-server --help 2>/dev/null < /dev/null) || :
  [[ $h != *--agent-interface* ]] || o=tools
  a=$(jq -cn --arg w "$1" --arg o "$o" '["start-mcp-server", "--context", "claude-code", "--project", $w] + (if $o == "" then [] else ["--agent-interface", $o] end) + ["--enable-web-dashboard", "false", "--enable-gui-log-window", "false"]')
  if [ "$3" = codex ]; then
    SERENA_A=(-c "mcp_servers.serena.command=$(jq -cn --arg p "$p" '$p')" -c "mcp_servers.serena.args=$a"
      -c "mcp_servers.serena.enabled_tools=$(jq -cn '$ARGS.positional' --args "${SERENAREAD[@]}")" -c mcp_servers.serena.enabled=true)
  elif [ "$3" = antigravity ]; then
    h=$(serenaagy "$1" "$p" "$a") || { echo "conveyor: card ${1##*/}: $h: its $2 session starts without Serena" >&2; return 0; }
  else
    jq -n --arg p "$p" --argjson a "$a" '{mcpServers: {serena: {command: $p, args: $a}}}' 2>/dev/null > "$1.mcp.json" \
      || { rm -f "$1.mcp.json"; echo "conveyor: card ${1##*/}: $1.mcp.json could not be written: its $2 session starts without Serena" >&2; return 0; }
    SERENA_A=(--mcp-config "$1.mcp.json")
    if [[ $2 == @(review|judge) ]]; then
      for i in "${SERENAREAD[@]}"; do t+=("mcp__serena__$i"); done
      for i in "${!REVIEW_TOOLS[@]}"; do [ "${REVIEW_TOOLS[i]}" != --allowedTools ] || { REVIEW_TOOLS=("${REVIEW_TOOLS[@]:0:i+1}" "${t[@]}" "${REVIEW_TOOLS[@]:i+1}"); t=(); break; }; done
      [ ${#t[@]} = 0 ] || SERENA_A+=(--allowedTools "${t[@]}")
    else SERENA_NO=$(printf ',mcp__serena__%s' "${SERENAWRITE[@]}"); fi
  fi
  if [[ $3 == @(codex|antigravity) || $2 == @(review|judge) ]] || [ "$(serenatoolsearch)" = false ]; then SERENA_SAY=$'\n\n'$SERENATIP; else SERENA_SAY=$'\n\n'"$SERENALOAD $SERENATIP"; fi
}
# The ENABLE_TOOL_SEARCH the Claude session about to start gets on its route now (proxyroute(), as cltools() reads it in
# the same shell): the proxy's (proxytoolsearch(), lib/control.sh) on the proxy route, else none.
serenatoolsearch() { local r; proxypack; r=$(proxyroute) && [ "$r" = proxy ] || return 0; proxytoolsearch "$(claudeproxy)"; }
# An Antigravity session's Serena (serenaargs()): <worktree>/.agents/mcp_config.json, the workspace MCP file
# agy reads, with the one server serena, started by <serena> <its arguments>, and its tools SERENAREAD alone
# (enabledTools). The same bytes go to <worktree>.mcp.json, beside the worktree, where no session can write: the
# guard hook (agy/guard.mjs, agy/mcp.mjs) lets through only an MCP call of a tool that file names,
# and only while the file agy reads is the same. git's exclude file names /.agents/mcp_config.json once, and the file
# is written only when git then ignores it, so it never joins a change. Serena follows symbolic links, and the guard
# cannot see which files a search reads, so the file is written only when no symbolic link git sees in the worktree
# (tracked, or one in the change) leads out of the worktree and <worktree>.rv, and no such link leads to a folder
# that holds a link git does not list (an ignored one, which Serena reads through the link): a read-only session
# cannot make one. Refused, printing why, when the worktree has that file of its own, git does not ignore it (tracked,
# or a .gitignore line with !), .agents or the file is a symbolic link (the write would leave the worktree), or a
# link leads out or to such a folder.
serenaagy() { # <worktree> <serena> <its arguments, a JSON array>
  local f=$1/.agents/mcp_config.json c l q r w v ls=() in=()
  local -A seen=()
  [ ! -L "$1/.agents" ] && [ ! -L "$f" ] || { echo "$1/.agents or its mcp_config.json is a symbolic link, so Serena's MCP file would be written outside the worktree"; return 1; }
  [ ! -e "$f" ] || { echo "the worktree has its own .agents/mcp_config.json, which Serena's MCP file would replace"; return 1; }
  { excludeadd "$1" /.agents/mcp_config.json; git -C "$1" check-ignore -q -- .agents/mcp_config.json; } 2>/dev/null \
    || { echo "git does not ignore .agents/mcp_config.json (the project tracks it, or its .gitignore names it with !), so Serena's MCP file would join the change"; return 1; }
  w=$(p_realpath "$1") && v=$(p_realpath "$1.rv") && mapfile -d '' ls < <(git -C "$1" ls-files -z -co --exclude-standard) && wait $! \
    || { echo "git could not list the worktree's files, to find a symbolic link Serena would follow"; return 1; }
  for l in "${ls[@]}"; do seen[x$l]=1; done
  for l in "${ls[@]}"; do
    [ -L "$1/$l" ] || continue
    # The x keeps a newline that ends the target's name, which $( ) would drop.
    r=$(p_realpath "$1/$l" && echo x) && r=${r%x} && r=${r%$'\n'} && [[ $r == "$w" || $r == "$w"/* || $r == "$v" || $r == "$v"/* ]] \
      || { echo "the worktree's $l is a symbolic link out of the worktree, which Serena would follow"; return 1; }
    [ -d "$1/$l" ] || continue
    [ -d "$r" ] || { echo "the worktree's $l is a symbolic link to a folder whose path could not be read, which Serena would follow"; return 1; }
    # Through the link Serena reads the folder's ignored paths too, so each link in it must be one git lists (checked here).
    mapfile -d '' in < <(find "$r" -type l -print0) && wait $! || { echo "the folder the worktree's $l links to could not be searched for symbolic links Serena would follow"; return 1; }
    for q in "${in[@]}"; do
      [[ $q == "$w"/* && -n ${seen[x${q#"$w"/}]:-} ]] \
        || { echo "the worktree's $l is a symbolic link to a folder that holds ${q#"$w"/}, a symbolic link git does not list, which Serena would follow"; return 1; }
    done
  done
  c=$(jq -n --arg p "$2" --argjson a "$3" '{mcpServers: {serena: {command: $p, args: $a, enabledTools: $ARGS.positional}}}' --args "${SERENAREAD[@]}") \
    && { mkdir -p "$1/.agents" && printf '%s\n' "$c" > "$f" && printf '%s\n' "$c" > "$1.mcp.json"; } 2>/dev/null \
    || { rm -f "$f" "$1.mcp.json"; echo "$f could not be written"; return 1; }
}
# Takes away the MCP file serenaagy() wrote for an earlier agy session in <worktree>, so a session the rule does not
# name starts no Serena: only one git ignores (never a tracked file, one in the change, or one past a symbolic link).
serenaagyoff() { # <worktree>
  [ ! -L "$1/.agents" ] && [ ! -L "$1/.agents/mcp_config.json" ] && [ -f "$1/.agents/mcp_config.json" ] \
    && git -C "$1" check-ignore -q -- .agents/mcp_config.json 2>/dev/null && rm -f "$1/.agents/mcp_config.json"
  return 0
}
# doctor's line for Serena: where it is and its version; else whether the rule names a session that now starts without it.
serenadoctor() {
  local s r; s=$(serenastatus); r=$(serenarule)
  if jq -e .installed <<<"$s" >/dev/null; then jq -r --arg r "${r:-off}" '"ok: serena \(.version // "(its version could not be read)") at \(.path), for the card sessions the rule Serena names: \($r)"' <<<"$s"
  elif [ -n "$r" ]; then echo "warning: $SERENAMISS: the sessions it names ($r) start without it; conveyor.sh setup --serena yes installs it"
  else echo "note: serena is not installed (it is optional, and the rule Serena is off); conveyor.sh setup --serena yes installs it"; fi
}
# setup's step for Serena (`setup --serena yes|no`, commands/setup.md). With yes: when serena is not on PATH and uv is,
# `uv tool install serena-agent`; then, with serena on PATH, the rule Serena set to build, fix and testfix. With yes and
# no uv, the one command that installs it is printed and the rule is left as it is. No, or no answer, changes nothing.
# Serena's own config file is not changed here.
serenasetup() { # <yes|no|"">
  local b
  [ "$1" = yes ] || return 0
  if ! type -P serena >/dev/null; then
    type -P uv >/dev/null || { echo "conveyor: Serena is not installed, and uv is not on PATH; install it with: uv tool install serena-agent (https://docs.astral.sh/uv/ installs uv), then run setup --serena yes again. The rule Serena stays as it is"; return 0; }
    timeout 600 uv tool install serena-agent || { echo "conveyor: Serena could not be installed (uv tool install serena-agent); the rule Serena stays as it is" >&2; return 0; }
    type -P serena >/dev/null || { b=$(uv tool dir --bin 2>/dev/null) || b='the folder uv tool dir --bin names'; echo "conveyor: installed Serena, but $b is not on PATH, so card sessions cannot start it: add it (uv tool update-shell), then run setup --serena yes again. The rule Serena stays as it is"; return 0; }
    echo "conveyor: installed Serena (uv tool install serena-agent)"
  fi
  control rules serena=build,fix,testfix >/dev/null && echo "conveyor: set the rule Serena to build, fix and testfix: those card sessions start with Serena, its web dashboard off"
}
