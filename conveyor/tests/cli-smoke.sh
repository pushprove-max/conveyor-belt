# SPDX-License-Identifier: Apache-2.0
# Sourced only by clis --smoke. Never give a CLI a prompt, even on stdin.
smokecheck() {
  local label=$1
  shift
  if "$@" < /dev/null; then
    echo "PASS $cli $label"
  else
    echo "FAIL $cli $label"
    failed=1
  fi
}

smokeversion() {
  local v
  v=$(timeout -k 1 15 "$bin" --version) && [[ $v =~ [^[:space:]] ]]
}

smokehelp() {
  local help flag sub=$1
  shift
  help=$(timeout -k 1 15 "$bin" ${sub:+"$sub"} --help) || return 1
  for flag; do
    [[ $help =~ (^|[[:space:],])$flag([[:space:],=]|$) ]] || {
      echo "$bin $sub --help lacks $flag" >&2
      return 1
    }
  done
}

smokeguard() {
  local settings=$HERE/card-settings.json
  case $cli in
    claude)
      jq -es 'length == 1 and (.[0] | .disableAllHooks != true and
        any(.hooks.PreToolUse[] | .hooks[]; .type == "command" and (.command | strings | test("\\S"))))' \
        "$CARD_SETTINGS" >/dev/null &&
        timeout -k 1 15 claude --setting-sources "" --settings "$CARD_SETTINGS" --permission-mode plan --init-only >/dev/null ;;
    codex) timeout -k 1 15 node "$CX_GUARD" "$settings" "$PWD" <<< '{"tool_name":"view_image","tool_input":{"path":"sample.png"}}' ;;
    opencode) CLAUDE_PROJECT_DIR=$PWD timeout -k 1 15 "$OC_PLUGIN/../guard.sh" "$settings" <<< '{"tool_name":"Read","tool_input":{"file_path":"sample.png"}}' ;;
    antigravity)
      CONVEYOR_AGY_FORM=1 timeout -k 1 15 node "$AGY_GUARD" --readonly "$PWD" <<< '{"toolCall":{"name":"finish","args":{}}}' |
        jq -es 'length == 1 and .[0].decision == "auto_approve"' >/dev/null ;;
  esac
}

(
  d=$(mktemp -d) || exit 1
  trap 'rm -rf "$d"' EXIT
  cd "$d" || exit 1
  failed=0
  for cli; do
    bin=${CLIBIN[$cli]:-$cli}
    if ! command -v "$bin" >/dev/null; then
      echo "SKIP $cli ($bin missing)"
      continue
    fi
    smokecheck version smokeversion
    case $cli in
      claude) smokecheck flags smokehelp '' -p --output-format --resume ;;
      codex)
        smokecheck commands smokehelp '' exec
        smokecheck flags smokehelp exec resume --sandbox ;;
      opencode)
        smokecheck commands smokehelp '' run
        smokecheck flags smokehelp run --format --session ;;
      antigravity) smokecheck flags smokehelp '' --input-format --output-format --json-schema --conversation ;;
    esac
    smokecheck guard smokeguard
  done
  exit "$failed"
)
