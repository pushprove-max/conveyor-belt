# SPDX-License-Identifier: Apache-2.0
# Sourced only by clis --smoke. Only smokepaid sends a prompt.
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

smokepaid() (
  local schema='{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"],"additionalProperties":false}'
  local prompt='Return only {"ok":true}.' readout
  mkdir "$cli" && cd "$cli" || exit 1
  case $cli in
    claude)
      timeout -k 1 60 claude -p "$prompt" --output-format json --json-schema "$schema" --tools '' > events || exit 1
      readout='select(length == 1) | .[0] | select(.type == "result" and .subtype == "success" and .is_error == false) | structured' ;;
    codex)
      echo "$schema" > schema.json || exit 1
      timeout -k 1 60 codex exec --skip-git-repo-check --sandbox read-only --output-schema schema.json -o events - <<<"$prompt" >/dev/null || exit 1
      readout='select(length == 1) | .[0]' ;;
    opencode)
      # OpenCode run has JSON events but no schema flag.
      OPENCODE_CONFIG_CONTENT='{"permission":{"*":"deny"}}' OPENCODE_DISABLE_PROJECT_CONFIG=1 \
        timeout -k 1 60 opencode run --standalone --archived --format json <<<"$prompt JSON schema: $schema" > events || exit 1
      readout='select(all(.type != "error") and .[-1].type == "step_finish" and .[-1].part.reason == "stop")
        | [.[] | select(.type == "text") | .part.text] | join("") | fromjson' ;;
    antigravity)
      . "$HERE/lib/agy.sh" || exit 1
      (agyexec 60 "" "" --json-schema "$schema" <<<"$prompt") > events || exit 1
      readout='.[-1] | select(.event == "result" and .result.status == "SUCCESS") | .result | structured' ;;
  esac
  jq -es 'def structured: .structured_output | if type == "string" then fromjson else . end;
    '"$readout"' | . == {ok:true}' events >/dev/null
)

(
  paid=$1
  shift
  d=$(mktemp -d) || exit 1
  trap 'rm -rf "$d"' EXIT
  cd "$d" || exit 1
  failed=0
  seen=''
  for cli; do
    [[ " $seen " != *" $cli "* ]] || continue
    seen+=" $cli"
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
    [ "$paid" = 0 ] || smokecheck paid smokepaid
  done
  exit "$failed"
)
