# SPDX-License-Identifier: Apache-2.0
# <cli> <model> <effort> <worktree> [kind run-base run]: the CLI run read-only in the worktree, its prompt on stdin and its events on
# stdout, as a test action's session runs (tarun(), lib/testaction.sh), under PLANLIMIT. timeout is the process this
# subshell becomes, the leader of a process group with the CLI and all it starts. No run keeps a Claude transcript
# because the prompt supplies all context. A Codex run keeps its session file, where its usage is read (rollout()): as it runs
# for a plan's run (planwatch()), and after it for a review seat, also one that timed out before its turn ended. A
# seat's file is removed once it is priced, before another seat starts (prvgroup() of lib/planreview.sh). Bug: a seat
# run with --ephemeral that timed out left no usage, so its spend had no price and the plan ran nothing more.
planexec() {
  local d a partial=() thread='' roll total args=() stream=()
  if [ "${5:-}" = mockup ]; then partial=(--include-partial-messages); fi
  unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN
  case $1 in
    claude) a=$(planacct) && a=${a%%$'\n'*} && d=$(acctenv "$a") || { echo "${d:-$a}" >&2; exit 1; }; claudedyn
      cd "$4" && proxyenv && cacheenv && acctrun "$d" && exec timeout --kill-after=30 "$PLANLIMIT" claude -p --model "$2" --effort "$3" --permission-mode default \
        --tools Read,Grep,Glob --setting-sources "" --strict-mcp-config --no-session-persistence --output-format stream-json --verbose "${partial[@]}" "${CLAUDE_DYN[@]}" "${CLAUDE_HL[@]}" "${CLAUDE_RESTRICT[@]}" ;;
    codex) d=$(codexmodel "$2") || { echo "$d" >&2; exit 1; }
      cd "$4" && codexargs && codexsb read-only || exit 1
      args=(--json --skip-git-repo-check "${CODEX_SB[@]}")
      if [[ ${5:-} != resend && ${5:-} != repair && -n ${6:-} ]] && thread=$(cxthread "${6%/*}/$(($7 - 1)).out") && roll=$(cxroll "$thread") && [ -n "$roll" ]; then
        total=$(cxtotal "$roll")
        jq -cn --arg f "$roll" --argjson t "${total:-null}" '{file: $f, total: $t}' > "$6.out.cxbase" || exit 1
        args=("${CODEX_SB[@]}" resume "$thread" --json --skip-git-repo-check)
      else thread=''; fi
      if [[ ${5:-} = mockup ]]; then
        # Keep one timeout and the unread prompt across a setup failure.
        stream=(python3 -IS "$CODE/pylib/codexstream.py" "$ST" "$6" "$d" "$3" "$thread" "${CODEX_PX[@]}")
        stream=(bash -c '
          trap "exit 1" TERM
          n=$1
          shift
          "${@:1:n}"
          rc=$?
          [ "$rc" = 3 ] || exit "$rc"
          shift "$n"
          exec "$@"
        ' bash "${#stream[@]}" "${stream[@]}")
      fi
      exec timeout --kill-after=30 "$PLANLIMIT" "${stream[@]}" codex exec "${args[@]}" "${CODEX_PX[@]}" -m "$d" \
        -c "model_reasoning_effort=\"$3\"" -c 'web_search="disabled"' - ;;
    opencode) REVIEW_TIMEOUT=$PLANLIMIT ocrun "$4" "$2" "$3" ;;
    antigravity) REVIEW_TIMEOUT=$PLANLIMIT agyro "$4" "$2" "$3" ;;
  esac
  exit 1
}
