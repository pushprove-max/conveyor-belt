# SPDX-License-Identifier: Apache-2.0
# Shared question table and evaluation, prompt, and JSON helpers for setup() (lib/setup.sh) and
# `conveyor.sh setup --questions --json`. Sourced by lib/setup.sh.
#
# Each entry in SETUP_QUESTIONS is a single-line JSON object:
#   id           optional stable identifier
#   flag         CLI flag starting with -- (required)
#   kind         "text", "choice", or "list" (required)
#   choices      allowed string answers (non-empty for "choice", [] otherwise)
#   default      default answer string for choice and text questions (optional); setup takes the default of a text
#                question that has no answer, and says so (setup_q_take())
#   required     boolean: true when setup exits 2 without an answer (default true)
#   safeDefault  boolean: true when the question is advanced with a safe default (default false)
#   when         condition name from SETUP_Q_WHENS (default "always")
#   prompt       interactive prompt text (required)
#   need         non-interactive `setup needs:` text (optional; built from flag/choices/prompt when absent)
SETUP_QUESTIONS=(
  '{"id":"lint","flag":"--lint","kind":"text","choices":[],"default":"","required":false,"safeDefault":false,"when":"lint","prompt":"Lint command (no: no lint)"}'
  '{"id":"lint-files","flag":"--lint-files","kind":"list","choices":[],"default":"","required":true,"safeDefault":false,"when":"need_lint_files","prompt":"Lint files (git pathspec, comma-separated)","need":"--lint-files <a git pathspec of the files the lint command reads> (one for each)"}'
  '{"id":"size-files","flag":"--size-files","kind":"list","choices":[],"default":"","required":true,"safeDefault":false,"when":"need_size_files","prompt":"Size limit files (git pathspec, comma-separated)","need":"--size-files <a git pathspec of the files that the size limit reads> (one for each)"}'
  '{"id":"fast-lane","flag":"--fast-lane","kind":"choice","choices":["yes","no"],"default":"no","required":true,"safeDefault":true,"when":"always","prompt":"Make a fast lane (your own worktree for changes made by hand)?","need":"--fast-lane <yes or no: make a fast lane, your own worktree for changes made by hand?>"}'
  '{"id":"research-lane","flag":"--research-lane","kind":"choice","choices":["yes","no"],"default":"no","required":true,"safeDefault":true,"when":"always","prompt":"Make a research lane (a read-only sandboxed worktree)?","need":"--research-lane <yes or no: make a research lane, a read-only sandboxed worktree?>"}'
  '{"id":"claude-key","flag":"--claude-key","kind":"text","choices":[],"default":"none","required":false,"safeDefault":true,"when":"route_key","prompt":"Where is your Anthropic API key kept?"}'
  '{"id":"codex-key","flag":"--codex-key","kind":"text","choices":[],"default":"none","required":false,"safeDefault":true,"when":"route_key","prompt":"Where is your OpenAI API key kept?"}'
  '{"id":"builder-route","flag":"--builder-route","kind":"choice","choices":["subscription","fallback","proxy","api"],"default":"","required":true,"safeDefault":false,"when":"route_role","prompt":"Which route does the builder use?"}'
  '{"id":"reviewer-route","flag":"--reviewer-route","kind":"choice","choices":["subscription","fallback","proxy","api"],"default":"","required":true,"safeDefault":false,"when":"route_role","prompt":"Which route does the reviewer use?"}'
  '{"id":"fallback-route","flag":"--fallback-route","kind":"choice","choices":["proxy","api"],"default":"","required":true,"safeDefault":false,"when":"route_fallback","prompt":"Which second route does fallback use?"}'
  '{"id":"claude-proxy","flag":"--claude-proxy","kind":"text","choices":[],"default":"","required":true,"safeDefault":false,"when":"route_proxy","prompt":"Which local API proxy does Claude use?"}'
  '{"id":"codex-proxy","flag":"--codex-proxy","kind":"text","choices":[],"default":"","required":true,"safeDefault":false,"when":"route_proxy","prompt":"Which local API proxy does Codex use?"}'
  '{"id":"claude-proxy-key","flag":"--claude-proxy-key","kind":"text","choices":[],"default":"","required":true,"safeDefault":false,"when":"route_proxy_key","prompt":"Where is the Claude local API proxy key kept? (settings or a key file path)"}'
  '{"id":"codex-proxy-key","flag":"--codex-proxy-key","kind":"text","choices":[],"default":"","required":true,"safeDefault":false,"when":"route_proxy_key","prompt":"Where is the Codex local API proxy key kept? (settings or a key file path)"}'
  '{"id":"link","flag":"--link","kind":"choice","choices":["yes","no"],"default":"no","required":true,"safeDefault":true,"when":"link","prompt":"Link the dependency folders?"}'
  '{"id":"test-patterns","flag":"--test-patterns","kind":"choice","choices":["yes","no"],"default":"yes","required":true,"safeDefault":true,"when":"test_patterns","prompt":"Set the pack'\''s tests.patterns?"}'
  '{"id":"file-command","flag":"--file-command","kind":"choice","choices":["yes","no"],"default":"yes","required":true,"safeDefault":true,"when":"file_command","prompt":"Set the pack'\''s test.fileCommand?"}'
  '{"id":"spine","flag":"--spine","kind":"choice","choices":["yes","no","later"],"default":"later","required":true,"safeDefault":true,"when":"spine","prompt":"Run a short list of core tests on each card (the Card Spine), and every test at a release?","need":"--spine <yes, no or later: Run a short list of core tests on each card (the Card Spine), and every test at a release?>"}'
  '{"id":"spine-files","flag":"--spine-files","kind":"list","choices":[],"default":"","required":true,"safeDefault":false,"when":"spine_files","prompt":"Card Spine test files (comma-separated)"}'
  '{"id":"test-map","flag":"--test-map","kind":"choice","choices":["yes","no"],"default":"no","required":true,"safeDefault":true,"when":"test_map","prompt":"Make the test map?"}'
  '{"id":"lint-ready","flag":"--lint-ready","kind":"choice","choices":["yes","no"],"default":"yes","required":true,"safeDefault":true,"when":"lint_ready","prompt":"Write ready lint entries?"}'
  '{"id":"lint-shared","flag":"--lint-shared","kind":"choice","choices":["yes","no"],"default":"yes","required":true,"safeDefault":true,"when":"lint_shared","prompt":"Put pyproject.toml in lint.policy?"}'
  '{"id":"lint-workflows","flag":"--lint-workflows","kind":"choice","choices":["yes","no"],"default":"no","required":true,"safeDefault":false,"when":"lint_workflows","prompt":"Put .github/workflows in lint.policy so a card that changes CI workflows stops for your yes?"}'
  '{"id":"rule-files","flag":"--rule-files","kind":"choice","choices":["yes","no"],"default":"yes","required":false,"safeDefault":false,"when":"rule_files","prompt":"Give the project'\''s CLAUDE.md and AGENTS.md to each card?"}'
  '{"id":"owner","flag":"--owner","kind":"text","choices":[],"default":"owner","required":false,"safeDefault":true,"when":"no_pack","prompt":"Owner name (whose yes a visible change needs)"}'
  '{"id":"no-tests","flag":"--no-tests","kind":"choice","choices":["yes","no"],"default":"no","required":false,"safeDefault":false,"when":"no_tests","prompt":"No tests yet (yes: add the project with no test command and no product paths)"}'
  '{"id":"product","flag":"--product","kind":"list","choices":[],"default":"","required":true,"safeDefault":false,"when":"product","prompt":"Product path prefixes (comma-separated, e.g. src/)","need":"--product <a path prefix of product code> (one for each)"}'
  '{"id":"test","flag":"--test","kind":"text","choices":[],"default":"","required":true,"safeDefault":false,"when":"test","prompt":"Test command (runs a change'\''s tests)","need":"--test <the command that runs a change'\''s tests>"}'
)
SETUP_Q_WHENS='["always","no_pack","no_tests","product","test","lint","rule_files","need_lint_files","need_size_files","route_key","route_role","route_fallback","route_proxy","route_proxy_key","link","test_patterns","file_command","spine","spine_files","test_map","lint_ready","lint_shared","lint_workflows"]'

# Strict allowlist validator for SETUP_QUESTIONS. Rejects malformed JSON, unknown keys, unknown `when`,
# invalid flag/kind/choices/default, or missing prompt, naming the 1-based row number.
setup_q_validate() {
  local err
  [ "${#SETUP_QUESTIONS[@]}" -gt 0 ] || { echo "conveyor: SETUP_QUESTIONS is empty" >&2; return 1; }
  err=$(jq -rn --argjson whens "$SETUP_Q_WHENS" '
    def allowed: ["id","flag","kind","choices","default","required","safeDefault","when","prompt","need"];
    $ARGS.positional | to_entries[] | (.key + 1) as $n | .value as $raw
    | (try ($raw | fromjson) catch "__BAD_JSON__") as $o
    | if $o == "__BAD_JSON__" or ($o | type) != "object" then "row \($n): must be a JSON object"
      elif ($o | keys - allowed) != [] then "row \($n): unknown key(s): \($o | keys - allowed | join(", "))"
      elif ($o.id? // "ok") | (type != "string" or . == "") then "row \($n): id must be a non-empty string"
      elif ($o.flag? | type != "string" or test("^--[a-z][a-z0-9-]*$") | not) then "row \($n): flag must match ^--[a-z][a-z0-9-]*$"
      elif ($o.kind? | IN("text","choice","list") | not) then "row \($n): kind must be text, choice, or list"
      elif ($o.prompt? | type != "string" or . == "") then "row \($n): prompt must be a non-empty string"
      elif (($o.when? // "always") | (type != "string" or (IN($whens[]) | not))) then "row \($n): unknown when value: \($o.when)"
      elif ($o.choices? // []) | (type != "array" or any(type != "string" or . == "")) then "row \($n): choices must be an array of non-empty strings"
      elif $o.kind == "choice" and (($o.choices? // []) | length == 0) then "row \($n): choice question needs non-empty choices"
      elif $o.kind != "choice" and (($o.choices? // []) | length > 0) then "row \($n): non-choice question must have empty choices"
      elif ($o.default? // "") | type != "string" then "row \($n): default must be a string"
      elif $o.kind == "choice" and (($o.default? // "") != "") and (($o.choices // []) | index($o.default) == null) then "row \($n): default \(($o.default) | @json) is not in choices"
      elif ($o.required? // true) | type != "boolean" then "row \($n): required must be a boolean"
      elif ($o.safeDefault? // false) | type != "boolean" then "row \($n): safeDefault must be a boolean"
      elif ($o | has("need")) and (($o.need | type) != "string" or $o.need == "") then "row \($n): need must be a non-empty string"
      elif ($o.prompt | (contains("\n") or contains("\u001f"))) or (($o.need? // "") | (contains("\n") or contains("\u001f"))) then "row \($n): prompt and need must be single-line strings without unit separators"
      else empty end
  ' --args "${SETUP_QUESTIONS[@]}") || { echo "conveyor: failed to validate SETUP_QUESTIONS" >&2; return 1; }
  [ -z "$err" ] || { printf 'conveyor: SETUP_QUESTIONS %s\n' "${err//$'\n'/; }" >&2; return 1; }
}

# Prints `<kind>\t<choices_json>` when <flag> is a question in SETUP_QUESTIONS (used by setup() arg parser for custom rows).
# Returns 0 when found, 1 when not found, 2 when SETUP_QUESTIONS is invalid.
setup_q_flag_spec() { # <flag>
  local out
  setup_q_validate || return 2
  out=$(jq -rn --arg f "$1" '
    $ARGS.positional | map(fromjson) | map(select(.flag == $f)) | .[0] // empty
    | "\(.kind)\t\((.choices // []) | tojson)"
  ' --args "${SETUP_QUESTIONS[@]}") || return 2
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

# Prints the default of the question <flag>.
setup_q_default() { # <flag>
  jq -rn --arg f "$1" '$ARGS.positional | map(fromjson | select(.flag == $f)) | .[0].default // ""' --args "${SETUP_QUESTIONS[@]}"
}

# Answers the text question <flag> with its default. setup() prints each one in took before it writes anything.
setup_q_take() { # <flag> <default>
  case $1 in
    --owner) owner=$2 ;;
    --claude-key) keyarg[claude]=$2 ;;
    --codex-key) keyarg[codex]=$2 ;;
    *) _sq_extra_ans[$1]=$2 ;;
  esac
  took+=("$1: $2")
}

setup_q_tp_list() { # <tp json>
  jq -r 'map(.p + " (\(.n) tracked file" + (if .n == 1 then "" else "s" end)
    + (if .from == "default" then "" elif .from == "names" then ", by the names of tracked files" else ", from \(.from)" end) + ")") | join(", ")' <<<"$1"
}

# The test or lint commands the files of the project's checkout name. They are only read: nothing of the project runs. Prints
# {found: [{run, from, files}], note}: from is the file that names it, files the pathspecs a lint command reads, and note
# says that package.json could not be read.
setup_q_commands() { # <test|lint>
  local sc='{}' py='' note=''
  if [ -n "$(git -C "$MAIN" ls-files -- package.json)" ]; then
    sc=$(jq -ce '.scripts // {} | objects' "$MAIN/package.json" 2>/dev/null) \
      || { sc='{}'; note="package.json does not read as JSON with a scripts object, so its scripts are not offered"; }
  fi
  if [ -n "$(git -C "$MAIN" ls-files -- pytest.ini)" ]; then py=pytest.ini
  elif grep -qsE '^\[tool\.pytest[].]' "$MAIN/pyproject.toml"; then py=pyproject.toml
  elif grep -qsE '^\[tool:pytest\]' "$MAIN/setup.cfg"; then py=setup.cfg
  elif grep -qsE '^\[pytest\]' "$MAIN/tox.ini"; then py=tox.ini; fi
  git -C "$MAIN" ls-files -z | jq -Rsc --arg want "$1" --argjson sc "$sc" --arg py "$py" --arg note "$note" '
    split("\u0000") as $fs
    | def top($n): any($fs[]; . == $n);
      def script($n): $sc[$n] | strings | select(test("\\S"));
      (if top("pnpm-lock.yaml") then "pnpm" elif top("yarn.lock") then "yarn" elif top("bun.lock") or top("bun.lockb") then "bun" else "npm" end) as $pm
    | {note: $note, found: (if $want == "test" then
        [(script("test") | select(contains("no test specified") | not) | {run: "\($pm) \(if $pm == "bun" then "run " else "" end)test", from: "package.json scripts.test"}),
         (select(top("Cargo.toml")) | {run: "cargo test", from: "Cargo.toml"}),
         (select(top("go.mod")) | {run: "go test ./...", from: "go.mod"}),
         (($py | select(. != "")) // first($fs[] | select(test("(^|/)(test_[^/]*|[^/]*_test)\\.py$"))) | {run: "pytest", from: .})]
      else
        [(script("lint") | {run: "\($pm) run lint", from: "package.json scripts.lint",
           files: [("js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx", "vue", "svelte") as $e | select(any($fs[]; endswith("." + $e))) | "*." + $e]}),
         # Clippy exits 101 on a finding, and lintresult() (lib/lint.sh) reads findings only from an exit of 1.
         (select(top("Cargo.toml")) | {run: "cargo clippy --quiet --message-format=short -- -D warnings || exit 1", from: "Cargo.toml", files: ["*.rs"]})]
      end)}'
}

# Adds what setup found to the row's text and to its need text, inside the <...>.
setup_q_say() { # <text>
  _sq_text+=". $1"
  [ -z "$_sq_need" ] || _sq_need="${_sq_need%%>*}. $1>${_sq_need#*>}"
}

# Fills the row from setup_q_commands(): one command is the detected answer; of two or more, each is named and none picked.
setup_q_offer() { # <found json>
  local w
  _sq_detected=$(jq -c 'if .found | length == 1 then .found[0].run else null end' <<<"$1") || return 1
  w=$(jq -r '[(.found | select(. != []) | "Setup found " + (map("\(.run) (\(.from))") | join(" and ")) + (if length > 1 then ": choose one" else "" end)), (.note | select(. != ""))] | join(". ")' <<<"$1") || return 1
  [ -z "$w" ] || setup_q_say "$w"
}

setup_q_eval_test() {
  local found
  _sq_show=0
  [ ! -e "$PACK" ] || return 0
  found=$(setup_q_commands test) && setup_q_offer "$found" || return 1
  _sq_show=1
}

# The detected product paths: the top folders that hold a tracked file that is no test, no document and no data.
setup_q_eval_product() {
  local pats
  _sq_show=0
  [ ! -e "$PACK" ] || return 0
  pats=$(jq -c '.properties.tests.properties.patterns.default' "$SCHEMA") || return 1
  _sq_detected=$(git -C "$MAIN" ls-files -z | jq -Rsc --argjson pats "$pats" --arg doc "$TESTDOCRX" --arg data "$TESTDATARX" "$GLOBRX"'
    ($pats | globsrx) as $tests
    | [split("\u0000")[] | select(contains("/") and (startswith(".") | not)) | select(test($tests) or test($doc) or test($data; "i") | not) | split("/")[0]]
    | unique | map(select(test("^(docs?|documentation|tests?|specs?|e2e)$"; "i") | not) + "/")') || return 1
  [ "$_sq_detected" = '[]' ] || setup_q_say "Setup found $(jq -r 'join(", ")' <<<"$_sq_detected") (the top folders with code)"
  _sq_show=1
}

# The ready lint entries (lintready()) as lro, read once a run.
setup_q_lintready() {
  [ -z "${_sq_lro_done:-}" ] || return 0
  _sq_lro_done=1
  lro=$(lintready "$MAIN")
}

setup_q_eval_lint_command() {
  local found
  _sq_show=0
  [ "$lc" != no ] && ! jq -e '.lint' "$PACK" >/dev/null 2>&1 || return 0
  setup_q_lintready || return 1
  # A project with no tracked file has nothing to lint.
  [ "$lro" = '[]' ] && [ -n "$(git -C "$MAIN" ls-files | sed -n 1p)" ] || return 0
  found=$(setup_q_commands lint) && setup_q_offer "$found" || return 1
  ! jq -e '.found == []' <<<"$found" >/dev/null || _sq_detected='"no"'
  _sq_lint_shown=1
  _sq_show=1
}

# An inspection asks for the files beside the command, as the user answers both on one page.
setup_q_eval_lint_files() {
  local found
  _sq_show=0
  { [ -n "$lc" ] && [ "$lc" != no ]; } || [[ $_sq_inspect && $_sq_lint_shown ]] || return 0
  found=$(setup_q_commands lint) || return 1
  _sq_detected=$(jq -c --arg r "$lc" '.found | (if $r == "" then select(length == 1) else map(select(.run == $r)) end | .[0].files) // []' <<<"$found") || return 1
  [ "$_sq_detected" = '[]' ] || setup_q_say "Setup found $(jq -r 'join(", ")' <<<"$_sq_detected")"
  _sq_show=1
}

# Whether each card gets the project's CLAUDE.md and AGENTS.md. Sets rfs, the files --rule-files yes writes as ruleFiles,
# and rfx, why it cannot: cards read the files as cardstatic() (lib/prompts.sh) does, so its reader and limit decide.
setup_q_eval_rule_files() {
  local w
  _sq_show=0 rfs='' rfx=''
  [ "$rfa" != no ] && ! jq -e '.ruleFiles | arrays | length > 0' "$PACK" >/dev/null 2>&1 || return 0
  # Mode 100...: a regular file. A card refuses a link.
  rfs=$(git -C "$MAIN" ls-files -s -- CLAUDE.md AGENTS.md | jq -Rnc '[inputs | select(startswith("100")) | split("\t")[1]] as $f | ["CLAUDE.md", "AGENTS.md"] | map(select(IN($f[])))') || return 1
  if [ "$rfs" = '[]' ]; then rfx="git tracks no CLAUDE.md or AGENTS.md as a regular file at the root of $MAIN"; return 0; fi
  w=$(jq -r 'join(" and ")' <<<"$rfs")
  _sq_text="Give $w to each card? Each card then reads $([[ $w == *' and '* ]] && echo "these files" || echo "this file"), for the tokens of its text"
  if ! rfx=$(python3 -S -I "$HERE/pylib/nofollow.py" --rules "$MAIN" "$RULEFILES_MAX" <<<"$rfs" 2>&1 >/dev/null); then
    _sq_default=no _sq_detected='"no"'
    _sq_text="Give $w to each card? Cards cannot read it now: $rfx"
  fi
  _sq_show=1
}

setup_q_eval_link() {
  local lks
  local LOCKFILES=("${NODE_LOCKFILES[@]}" "${PYTHON_LOCKFILES[@]}" "${RUBY_LOCKFILES[@]}"
    "${PHP_LOCKFILES[@]}" "${RUST_LOCKFILES[@]}" "${POD_LOCKFILES[@]}")
  _sq_show=0
  if [ -z "${_sq_lf_done:-}" ]; then
    _sq_lf_done=1
    [ ! -e "$PACK" ] || packget linkFromMain lf worktree.setup wsx || return 1
  fi
  [ -z "$bo" ] && [ -z "$wsx" ] && [ "$(jq 'length' <<<"${lf:-[]}")" = 0 ] || return 0
  if [ -z "${_sq_dds_done:-}" ]; then
    _sq_dds_done=1
    # CONVEYOR_DEPDIRS_ROOT lets `project inspect` scan ignored dependency dirs in the source folder without pointing $MAIN at it.
    mapfile -t dds < <(depdirs "${CONVEYOR_DEPDIRS_ROOT:-$MAIN}")
  fi
  [ ${#dds[@]} -gt 0 ] || return 0
  lks=$(git -C "$MAIN" ls-files -z | tr '\0' '\n' | grep -xE "(.*/)?($(IFS='|'; echo "${LOCKFILES[*]//./\\.}"))" | awk 'NR <= 5' | paste -sd, - | sed 's/,/, /g')
  _sq_text="link the dependency folders of the main checkout ($(printf '%s, ' "${dds[@]}" | sed 's/, $//')) into each card's worktree (the pack's linkFromMain)?"
  _sq_text+=" Linking is not safe when a card may change $([ -n "$lks" ] && echo "a lockfile ($lks)" || echo "what they hold"): its tests would run on main's packages."
  _sq_need="--link <yes or no: $_sq_text Then pass --worktree-setup with the command that installs them in each card's worktree, such as npm ci, in place of --link>"
  _sq_show=1
}

setup_q_eval_test_patterns() {
  local x tc n tn old merged kept add drop dm
  _sq_show=0
  [ "$tpa" != no ] || return 0
  if [[ $_sq_pending_test ]]; then
    _sq_text="Use the test file patterns that setup finds for your test command?"
    _sq_show=1
    return 0
  fi
  if [ -e "$PACK" ] && jq -e '.tests.patterns' "$PACK" >/dev/null 2>&1; then
    tc=$(testcheck 2>/dev/null) && return 0
    packget tests.patterns old test.command x 2>/dev/null || { x=''; old='[]'; }
    [ -z "$x" ] || tp=$(testoffer "$x" default) || tp=''
    [ -n "$tp" ] || return 0
    merged=$(git -C "$MAIN" -c core.quotePath=false ls-files | jq -cRn --argjson old "$old" --argjson off "$tp" "$GLOBRX"'
      [inputs] as $fs
      | def cnt: map(.n = ((.p | globrx) as $x | [$fs[] | select(test($x))] | length));
      ($old | map({p: ., from: "tests.patterns"}) | cnt) as $o
      | ($o | map(select(.n > 0))) as $kept
      | ($o | map(select(.n == 0) | .p)) as $drop
      | ($kept | map(.p)) as $kp
      | (if $kp == [] then $fs else ($kp | globsrx) as $krx | [$fs[] | select(test($krx) | not)] end) as $uncov
      | ($off | map(select((.p as $p | $kp | index($p)) == null))
          | map(select((.p | globrx) as $x | any($uncov[]; test($x))))) as $add
      | {kept: $kept, drop: $drop, add: $add, merged: ($kept + $add)}') || return 1
    [ "$(jq -r '(.add | length) + (.drop | length)' <<<"$merged")" -gt 0 ] || return 0
    tp=$(jq -c '.merged' <<<"$merged") || return 1
    [ "$tp" != '[]' ] || return 0
    tn=$(testcount "$(jq -c 'map(.p)' <<<"$tp")") || return 1
    kept=$(jq -c '.kept' <<<"$merged")
    add=$(jq -c '.add' <<<"$merged")
    drop=$(jq -c '.drop' <<<"$merged")
    if [ "$drop" != '[]' ]; then
      _sq_default=no
      _sq_safe=false
      _sq_detected='"no"'
      [ "$(jq 'length' <<<"$drop")" = 1 ] && dm=matches || dm=match
      if [ "$kept" != '[]' ] && [ "$add" != '[]' ]; then
        _sq_text="${tc%%; fix:*}; keep $(setup_q_tp_list "$kept"), remove $(jq -r 'join(", ")' <<<"$drop") ($dm no tracked file), and add $(setup_q_tp_list "$add") to the pack's tests.patterns ($tn tracked files)?"
      elif [ "$kept" != '[]' ]; then
        _sq_text="${tc%%; fix:*}; keep $(setup_q_tp_list "$kept") and remove $(jq -r 'join(", ")' <<<"$drop") ($dm no tracked file) from the pack's tests.patterns ($tn tracked files)?"
      else
        _sq_text="${tc%%; fix:*}; remove $(jq -r 'join(", ")' <<<"$drop") ($dm no tracked file) and set the pack's tests.patterns to $(setup_q_tp_list "$add"), which match $tn tracked files?"
      fi
    else
      _sq_text="${tc%%; fix:*}; keep $(setup_q_tp_list "$kept") and add $(setup_q_tp_list "$add") to the pack's tests.patterns ($tn tracked files)?"
    fi
  else
    x=$test; [ ! -e "$PACK" ] || packget test.command x 2>/dev/null || x=''
    [ -z "$x" ] || tp=$(testoffer "$x") || tp=''
    [ -n "$tp" ] || return 0
    tn=$(testcount "$(jq -c 'map(.p)' <<<"$tp")") || return 1
    if jq -e 'any(.[]; .from == "default")' <<<"$tp" >/dev/null; then
      n=$(testcount "$(jq -c '.properties.tests.properties.patterns.default' "$SCHEMA")") || return 1
      _sq_text="the default test-file patterns miss $((tn - n)) tracked files that read as tests"
    else _sq_text="the test command and its runner's config name the project's test files"; fi
    _sq_text+="; set the pack's tests.patterns to $(setup_q_tp_list "$tp"), which match $tn tracked files?"
  fi
  _sq_need="--test-patterns <yes or no: $_sq_text>"
  _sq_show=1
}

setup_q_eval_file_command() {
  local x
  _sq_show=0
  [ "$tla" != no ] && ! jq -e '.test.fileCommand | strings | select(. != "")' "$PACK" >/dev/null 2>&1 || return 0
  # Inspection precedes the user's test command. Setup uses this answer only if listguess recognizes it.
  if [[ $_sq_pending_test ]]; then
    _sq_text="Use the test command for individual files if it accepts file names?"
    _sq_show=1
    return 0
  fi
  x=$test; [ ! -e "$PACK" ] || packget test.command x 2>/dev/null || x=''
  [ -z "$x" ] || tl=$(listguess "$x") || tl=''
  [ "${tl%% *}" = args ] || tl=''
  [ -n "$tl" ] || return 0
  _sq_text="the test command runs ${tl#* }, which takes test files as arguments; set the pack's test.fileCommand to the test command, so a card runs each of its test files alone through it?"
  _sq_need="--file-command <yes or no: $_sq_text>"
  _sq_show=1
}

setup_q_eval_spine() { # <spine|spine_files>
  local x w
  _sq_show=0
  [ -z "$bo" ] && ! jq -e '.test.cardSpine | arrays | length > 0' "$PACK" >/dev/null 2>&1 || return 0
  if [ -z "${_sq_spp_done:-}" ]; then
    _sq_spp_done=1
    x=$(jq -c '.tests.patterns // empty' "$PACK" 2>/dev/null) || x=''
    [ "$tpa" != yes ] || [ -z "$tp" ] || x=$(jq -c 'map(.p)' <<<"$tp") || return 1
    [ -n "$x" ] || x=$(jq -c '.properties.tests.properties.patterns.default' "$SCHEMA") || return 1
    # With no pack yet, the runners are those of --test, which the pack setup writes runs.
    w=''; [ -e "$PACK" ] || w=$test
    spp=$(spinepropose "$x" "$w") || return 1
  fi
  # The test command can identify files that the default patterns missed.
  if [[ ! $spp && $_sq_pending_test ]]; then
    _sq_show=1
    return 0
  fi
  [ -n "$spp" ] || return 0
  if [ "$1" = spine ]; then
    _sq_show=1
    return 0
  fi
  [[ $sp == yes || $_sq_inspect ]] || return 0
  case ${spp%%$'\n'*} in
    runs) w="the $(($(wc -l <<<"$spp") - 1)) fastest test files with a failure on record: $(sed 1d <<<"$spp" | paste -sd, - | sed 's/,/, /g')"
          _sq_detected=$(sed 1d <<<"$spp" | jq -Rsc 'split("\n") | map(select(. != ""))') ;;
    git) w="the $(($(wc -l <<<"$spp") - 1)) test files changed most often in git in the last 90 days: $(sed 1d <<<"$spp" | paste -sd, - | sed 's/,/, /g')"
         _sq_detected=$(sed 1d <<<"$spp" | jq -Rsc 'split("\n") | map(select(. != ""))') ;;
    *) w="no list, as no test file has a failure on record or a change in git in the last 90 days"
       _sq_detected='[]' ;;
  esac
  # With no list there is none to confirm: the owner types the files (bug: "confirm" added none, and setup asked again).
  if [ "${spp%%$'\n'*}" = none ]; then w+="; type the list"; else w+="; confirm the list or edit it"; fi
  _sq_need="--spine-files <a test file of the Card Spine> (one for each; setup proposes $w)"
  _sq_show=1
}

setup_q_eval_test_map() {
  _sq_show=0
  [ "$tma" != no ] && ! jq -e '.test.map' "$PACK" >/dev/null 2>&1 && [ ! -s "$(mappath)" ] || return 0
  if [ -z "${_sq_tm_done:-}" ]; then
    _sq_tm_done=1
    # shellcheck disable=SC2034 # tmw is read by setup() after setup_q_run
    if tmt=$(maptool "$(maplang "$MAIN")" "$MAIN"); then tmw=''; else tmw=$tmt; tmt=''; fi
  fi
  [ -n "$tmt" ] || return 0
  _sq_text="run the whole suite once with $tmt to make the test map (which test files cover which source files), so a card runs only the tests that cover its change? $(mapcost)"
  _sq_need="--test-map <yes or no: $_sq_text>"
  _sq_show=1
}

setup_q_eval_lint() { # <lint_ready|lint_shared>
  _sq_show=0
  [ -z "$bo" ] && ! jq -e '.lint' "$PACK" >/dev/null 2>&1 || return 0
  setup_q_lintready || return 1
  [ "$lro" != '[]' ] && [ "$lra" != no ] || return 0
  if [ "$1" = lint_ready ]; then
    _sq_text="write the ready lint entries, $(jq -r 'map("\(.tool) (for \(.entry.triggers | join(", ")))") | join(", ")' <<<"$lro"), in the pack's lint.commands? Each reads the files only, adds no rule, and is skipped while its tool is not installed"
    _sq_need="--lint-ready <yes or no: $_sq_text>"
    _sq_show=1
    return 0
  fi
  jq -e 'any(.[]; .shared != [])' <<<"$lro" >/dev/null || return 0
  _sq_text="pyproject.toml holds ruff's config: put it in the pack's lint.policy, so that a card that changes it stops for your yes?"
  _sq_need="--lint-shared <yes or no: $_sq_text>"
  _sq_show=1
}

setup_q_eval_lint_workflows() {
  local wfs protected
  _sq_show=0
  _sq_lwo_ok=0
  [ -z "$bo" ] && [ -e "$PACK" ] || return 0
  jq -e '.push.ci | arrays and length > 0 and all(type == "string" and length > 0)' "$PACK" >/dev/null 2>&1 || return 0
  wfs=$(git -C "$MAIN" ls-files --cached --others --exclude-standard -- .github/workflows) || return 1
  [ -n "$wfs" ] || return 0
  protected=$(python3 -IS -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from pylib.snapshot.snaptail import _workflow_protected
with open(sys.argv[2], encoding="utf-8") as fh:
    pack = json.load(fh)
lint = pack.get("lint") if isinstance(pack, dict) else None
pol = lint.get("policy") if isinstance(lint, dict) else None
print("yes" if _workflow_protected({"lint.policy": pol}) else "no")
' "$HERE" "$PACK") || return 1
  [ "$protected" = no ] || return 0
  _sq_lwo_ok=1
  _sq_text="the repository has workflow files under .github/workflows and push.ci is set: put .github/workflows in the pack's lint.policy so a card that changes a workflow file stops for your yes?"
  _sq_need="--lint-workflows <yes or no: $_sq_text>"
  _sq_show=1
}

# Evaluates the current row's `_sq_when` in setup()'s scope. Sets `_sq_show`, and updates `_sq_text`, `_sq_need`,
# and `_sq_detected` for dynamic questions.
setup_q_eval() {
  local k
  _sq_show=0
  # The wizard hides the same rows (TEST_FLAGS, .claude/dashboard/parts/project-wizard-state.js).
  if [ "$no_tests" = yes ]; then
    case $_sq_flag in --no-tests|--product|--test|--test-patterns|--file-command|--spine|--spine-files|--test-map) return 0 ;; esac
  fi
  case $_sq_when in
    always) _sq_show=1 ;;
    no_pack|no_tests) [ ! -e "$PACK" ] && _sq_show=1 || : ;;
    product) setup_q_eval_product ;;
    test) setup_q_eval_test ;;
    lint) setup_q_eval_lint_command ;;
    rule_files) setup_q_eval_rule_files ;;
    need_lint_files) setup_q_eval_lint_files ;;
    need_size_files) [ -n "$sz" ] && [ "$sz" != no ] && _sq_show=1 || : ;;
    route_key|route_role|route_fallback|route_proxy|route_proxy_key)
      [[ -n "${_sq_route_need[$_sq_flag]+x}" ]] || return 0
      _sq_need=${_sq_route_need[$_sq_flag]}
      [ -z "${_sq_route_choices[$_sq_flag]:-}" ] || _sq_choices=${_sq_route_choices[$_sq_flag]}
      # A key found only in this shell: the service cannot read it there, so where it is kept has no default.
      k=${_sq_flag#--}
      if [ "$_sq_when" = route_key ] && [ -n "${ak[${k%-key}]:-}" ] && [ -z "${akf[${k%-key}]:-}" ]; then _sq_default='' _sq_detected=null _sq_req=true _sq_safe=false; fi
      _sq_show=1 ;;
    link) setup_q_eval_link ;;
    test_patterns) setup_q_eval_test_patterns ;;
    file_command) setup_q_eval_file_command ;;
    spine) setup_q_eval_spine spine ;;
    spine_files) setup_q_eval_spine spine_files ;;
    test_map) setup_q_eval_test_map ;;
    lint_ready) setup_q_eval_lint lint_ready ;;
    lint_shared) setup_q_eval_lint lint_shared ;;
    lint_workflows) setup_q_eval_lint_workflows ;;
    *) echo "conveyor: unknown setup question condition: $_sq_when" >&2; return 1 ;;
  esac
}

# Overrides `_sq_detected` with the answer passed on the CLI for <flag>, when present.
setup_q_cli_detected() { # <flag>
  # shellcheck disable=SC2154 # lfs, szf, spf, prods, keyarg, pxarg, pkarg are declared local in setup()
  case $1 in
    --lint) [ -z "$lc" ] || _sq_detected=$(jq -cn --arg v "$lc" '$v') ;;
    --rule-files) [ -z "$rfa" ] || _sq_detected=$(jq -cn --arg v "$rfa" '$v') ;;
    --no-tests) [ -z "$no_tests" ] || _sq_detected=$(jq -cn --arg v "$no_tests" '$v') ;;
    --lint-files) [ ${#lfs[@]} = 0 ] || _sq_detected=$(jq -cn '$ARGS.positional' --args "${lfs[@]}") ;;
    --size-files) [ ${#szf[@]} = 0 ] || _sq_detected=$(jq -cn '$ARGS.positional' --args "${szf[@]}") ;;
    --fast-lane) [ -z "$fl" ] || _sq_detected=$(jq -cn --arg v "$fl" '$v') ;;
    --research-lane) [ -z "$rl" ] || _sq_detected=$(jq -cn --arg v "$rl" '$v') ;;
    --claude-key) [ -z "${keyarg[claude]:-}" ] || _sq_detected=$(jq -cn --arg v "${keyarg[claude]}" '$v') ;;
    --codex-key) [ -z "${keyarg[codex]:-}" ] || _sq_detected=$(jq -cn --arg v "${keyarg[codex]}" '$v') ;;
    --builder-route) [ -z "$br" ] || _sq_detected=$(jq -cn --arg v "$br" '$v') ;;
    --reviewer-route) [ -z "$rr" ] || _sq_detected=$(jq -cn --arg v "$rr" '$v') ;;
    --fallback-route) [ -z "$fr" ] || _sq_detected=$(jq -cn --arg v "$fr" '$v') ;;
    --claude-proxy) [ -z "${pxarg[claude]:-}" ] || _sq_detected=$(jq -cn --arg v "${pxarg[claude]}" '$v') ;;
    --codex-proxy) [ -z "${pxarg[codex]:-}" ] || _sq_detected=$(jq -cn --arg v "${pxarg[codex]}" '$v') ;;
    --claude-proxy-key) [ -z "${pkarg[claude]:-}" ] || _sq_detected=$(jq -cn --arg v "${pkarg[claude]}" '$v') ;;
    --codex-proxy-key) [ -z "${pkarg[codex]:-}" ] || _sq_detected=$(jq -cn --arg v "${pkarg[codex]}" '$v') ;;
    --link) [ -z "$lk" ] || _sq_detected=$(jq -cn --arg v "$lk" '$v') ;;
    --test-patterns) [ -z "$tpa" ] || _sq_detected=$(jq -cn --arg v "$tpa" '$v') ;;
    --file-command) [ -z "$tla" ] || _sq_detected=$(jq -cn --arg v "$tla" '$v') ;;
    --spine) [ -z "$sp" ] || _sq_detected=$(jq -cn --arg v "$sp" '$v') ;;
    --spine-files) [ ${#spf[@]} = 0 ] || _sq_detected=$(jq -cn '$ARGS.positional' --args "${spf[@]}") ;;
    --test-map) [ -z "$tma" ] || _sq_detected=$(jq -cn --arg v "$tma" '$v') ;;
    --lint-ready) [ -z "$lra" ] || _sq_detected=$(jq -cn --arg v "$lra" '$v') ;;
    --lint-shared) [ -z "$lsa" ] || _sq_detected=$(jq -cn --arg v "$lsa" '$v') ;;
    --lint-workflows) [ -z "$lwa" ] || _sq_detected=$(jq -cn --arg v "$lwa" '$v') ;;
    --owner) [ -z "$owner" ] || _sq_detected=$(jq -cn --arg v "$owner" '$v') ;;
    --product) [ ${#prods[@]} = 0 ] || _sq_detected=$(jq -cn '$ARGS.positional' --args "${prods[@]}") ;;
    --test) [ -z "$test" ] || _sq_detected=$(jq -cn --arg v "$test" '$v') ;;
    *)
      [ -n "${_sq_extra_ans[$1]+x}" ] || return 0
      if [ "$_sq_kind" = list ]; then _sq_detected=$(jq -cn --arg v "${_sq_extra_ans[$1]}" '[$v]')
      else _sq_detected=$(jq -cn --arg v "${_sq_extra_ans[$1]}" '$v'); fi ;;
  esac
}

setup_q_answered() { # <flag>
  # shellcheck disable=SC2154 # lfs, szf, spf, prods, keyarg, pxarg, pkarg are declared local in setup()
  case $1 in
    --lint) [ -n "$lc" ] ;;
    --rule-files) [ -n "$rfa" ] ;;
    --no-tests) [ -n "$no_tests" ] ;;
    --lint-files) [ ${#lfs[@]} -gt 0 ] ;;
    --size-files) [ ${#szf[@]} -gt 0 ] ;;
    --fast-lane) [ -n "$fl" ] ;;
    --research-lane) [ -n "$rl" ] ;;
    --claude-key) [ -n "${keyarg[claude]:-}" ] ;;
    --codex-key) [ -n "${keyarg[codex]:-}" ] ;;
    --builder-route) [ -n "$br" ] ;;
    --reviewer-route) [ -n "$rr" ] ;;
    --fallback-route) [ -n "$fr" ] ;;
    --claude-proxy) [ -n "${pxarg[claude]:-}" ] ;;
    --codex-proxy) [ -n "${pxarg[codex]:-}" ] ;;
    --claude-proxy-key) [ -n "${pkarg[claude]:-}" ] ;;
    --codex-proxy-key) [ -n "${pkarg[codex]:-}" ] ;;
    --link) [ -n "$lk$ws" ] ;;
    --test-patterns) [ -n "$tpa" ] ;;
    --file-command) [ -n "$tla" ] ;;
    --spine) [ -n "$sp" ] ;;
    --spine-files) [ ${#spf[@]} -gt 0 ] ;;
    --test-map) [ -n "$tma" ] ;;
    --lint-ready) [ -n "$lra" ] ;;
    --lint-shared) [ -n "$lsa" ] ;;
    --lint-workflows) [ -n "$lwa" ] ;;
    --owner) [ -n "$owner" ] ;;
    --product) [ ${#prods[@]} -gt 0 ] ;;
    --test) [ -n "$test" ] ;;
    *) [ -n "${_sq_extra_ans[$1]+x}" ] ;;
  esac
}

setup_q_need_text() {
  local opts
  if [ -n "$_sq_need" ]; then printf '%s' "$_sq_need"; return 0; fi
  case $_sq_kind in
    choice)
      opts=$(jq -r 'join(" or ")' <<<"$_sq_choices")
      printf '%s <%s: %s>' "$_sq_flag" "$opts" "$_sq_text" ;;
    list) printf '%s <%s> (one for each)' "$_sq_flag" "$_sq_text" ;;
    *) printf '%s <%s>' "$_sq_flag" "$_sq_text" ;;
  esac
}

setup_q_prompt_one() {
  local _sqp_var='' _sqp_req='' _sqp_val='' _sqp_arr=() _sqp_cs=() _sqp_def
  [ "$_sq_req" = true ] && _sqp_req=required
  _sqp_def=$(jq -r 'if type == "array" then join(", ") else . // "" end' <<<"$_sq_detected") || return 1
  case $_sq_flag in
    --link) setup_ask_link lk ws "$_sq_text Choose install to set worktree.setup instead."; return ;;
    --spine-files) setup_ask_spine spf "$spp"; return ;;
    --owner) _sqp_var=owner ;;
    --product) _sqp_var=prods ;;
    --test) _sqp_var='test' ;;
    --no-tests) _sqp_var=no_tests ;;
    --lint) _sqp_var=lc ;;
    --rule-files) _sqp_var=rfa ;;
    --lint-files) _sqp_var=lfs ;;
    --size-files) _sqp_var=szf ;;
    --fast-lane) _sqp_var=fl ;;
    --research-lane) _sqp_var=rl ;;
    --test-patterns) _sqp_var=tpa ;;
    --file-command) _sqp_var=tla ;;
    --spine) _sqp_var=sp ;;
    --test-map) _sqp_var=tma ;;
    --lint-ready) _sqp_var=lra ;;
    --lint-shared) _sqp_var=lsa ;;
    --lint-workflows) _sqp_var=lwa ;;
  esac
  case $_sq_kind in
    text)
      setup_ask_text _sqp_val "$_sq_text" "$_sqp_req" "$_sqp_def" || return 1
      if [ -n "$_sq_default" ] && [ "$_sqp_val" = "$_sq_default" ]; then setup_q_take "$_sq_flag" "$_sqp_val"
      elif [ -n "$_sqp_var" ]; then printf -v "$_sqp_var" '%s' "$_sqp_val"
      else _sq_extra_ans[$_sq_flag]=$_sqp_val; fi ;;
    choice)
      mapfile -t _sqp_cs < <(jq -r '.[]' <<<"$_sq_choices")
      if [ -n "$_sqp_var" ]; then setup_ask_choice "$_sqp_var" "$_sq_text" "${_sq_default:-${_sqp_cs[0]}}" "${_sqp_cs[@]}"
      else setup_ask_choice _sqp_val "$_sq_text" "${_sq_default:-${_sqp_cs[0]}}" "${_sqp_cs[@]}" && _sq_extra_ans[$_sq_flag]=$_sqp_val; fi ;;
    list)
      if [ -n "$_sqp_var" ]; then setup_ask_list "$_sqp_var" "$_sq_text" "$_sqp_req" "$_sqp_def"
      else setup_ask_list _sqp_arr "$_sq_text" "$_sqp_req" && _sq_extra_ans[$_sq_flag]=$(IFS=,; printf '%s' "${_sqp_arr[*]}"); fi ;;
  esac
}

setup_q_in_phase() { # <phase> <when>
  case $1 in
    project) case $2 in no_pack|no_tests|product|test) return 0 ;; *) return 1 ;; esac ;;
    early) case $2 in always|lint|need_lint_files|need_size_files) return 0 ;; *) return 1 ;; esac ;;
    route) case $2 in route_key|route_role|route_fallback|route_proxy|route_proxy_key) return 0 ;; *) return 1 ;; esac ;;
    late) case $2 in link|test_patterns|file_command|spine|spine_files|test_map|lint_ready|lint_shared|lint_workflows|rule_files) return 0 ;; *) return 1 ;; esac ;;
    *) return 1 ;;
  esac
}

# Drives SETUP_QUESTIONS in <mode> (`json`, `need`, or `interactive`) for one or more phases (`project`, `early`, `route`, `late`).
setup_q_run() { # <mode> <phase>...
  local _sq_mode=$1 _sq_raw _sq_rows=() _sq_out=() _sq_phases=() _sq_p lf='' _sq_lf_done=''
  local _sq_inspect='' _sq_pending_test='' _sq_lint_shown=''
  if [[ $_sq_mode == json && ${CONVEYOR_PROJECT_INSPECT:-} == 1 ]]; then
    _sq_inspect=1
    if [[ ! -e $PACK && -z $test ]]; then _sq_pending_test=1; fi
  fi
  local _sq_flag _sq_kind _sq_choices _sq_default _sq_req _sq_safe _sq_when _sq_text _sq_need _sq_show _sq_detected
  shift
  _sq_phases=("$@")
  setup_q_validate || return 1
  mapfile -d '' -t _sq_rows < <(jq -nj '
    $ARGS.positional[] | fromjson
    | [.flag, .kind, ((.choices // []) | tojson), (.default // ""),
       (if has("required") then (.required | tostring) else "true" end),
       (if has("safeDefault") then (.safeDefault | tostring) else "false" end),
       (.when // "always"), .prompt, (.need // "")]
    | join("\u001f") + "\u0000"
  ' --args "${SETUP_QUESTIONS[@]}") || return 1
  for _sq_p in "${_sq_phases[@]}"; do
    for _sq_raw in "${_sq_rows[@]}"; do
      IFS=$'\x1f' read -r _sq_flag _sq_kind _sq_choices _sq_default _sq_req _sq_safe _sq_when _sq_text _sq_need <<<"$_sq_raw"
      setup_q_in_phase "$_sq_p" "$_sq_when" || continue
      if [ "$_sq_kind" != list ] && [ -n "$_sq_default" ]; then
        _sq_detected=$(jq -cn --arg v "$_sq_default" '$v')
      elif [ "$_sq_kind" = list ]; then
        _sq_detected='[]'
      else
        _sq_detected='null'
      fi
      setup_q_eval || return 1
      [ "$_sq_show" = 1 ] || continue
      if [ "$_sq_mode" = json ]; then
        setup_q_cli_detected "$_sq_flag" || return 1
        _sq_out+=("$(jq -cn \
          --arg flag "$_sq_flag" --arg text "$_sq_text" --arg kind "$_sq_kind" \
          --argjson choices "$_sq_choices" --argjson detected "$_sq_detected" \
          --argjson required "$_sq_req" --argjson safeDefault "$_sq_safe" --arg ifKey "${_sq_route_if[$_sq_flag]:-}" \
          '{flag: $flag, text: $text, kind: $kind, choices: $choices, detected: $detected, required: $required, safeDefault: $safeDefault}
            + (if $ifKey == "" then {} else {ifKey: $ifKey} end)')") || return 1
        continue
      fi
      setup_q_answered "$_sq_flag" && continue
      if [ "$_sq_mode" = interactive ]; then
        setup_q_prompt_one || return 1
      elif [ "$_sq_kind" = text ] && [ -n "$_sq_default" ]; then
        setup_q_take "$_sq_flag" "$_sq_default"
      elif [ "$_sq_req" = true ]; then
        need+=("$(setup_q_need_text)")
      fi
    done
  done
  if [ "$_sq_mode" = json ]; then
    if [ ${#_sq_out[@]} = 0 ]; then echo '[]'
    else printf '%s\n' "${_sq_out[@]}" | jq -s '.'; fi
  fi
}
