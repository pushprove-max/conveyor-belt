# SPDX-License-Identifier: Apache-2.0
# Combined ast-grep rules and scanner helpers for startbrief() (lib/testmap.sh) and reviewcallers() (lib/callers.sh).
# Sourced by lib/testmap.sh.

# The ast-grep the brief's searches use: the plugin's bin/ast-grep, when it runs (ast-grep is installed). Fails when not.
briefsgbin() { local b; b=$(sgbindir) && echo "$b/ast-grep"; } # sgbindir(): lib/agy.sh

# Load the extension-to-language table shared with hooks/ast-grep.sh.
# shellcheck source=ast-grep-langs.sh
. "${BASH_SOURCE[0]%/*}/ast-grep-langs.sh" || return 1 # AST_GREP_EXT_LANGS

# Combined def/call rule templates per language (<langs>|<def rule>|<call rule>).
# Each rule was checked against ast-grep 0.51.3 on a file of its language with a definition, call, comment and string.
read -r -d '' BRIEFSG_RULES <<'EOF' || true
bash|{kind: function_definition, has: {field: name, @}}|{kind: command_name, @}
c cpp|{kind: function_declarator, has: {field: declarator, @}}|{kind: call_expression, has: {field: function, @}}
csharp|{any: [{kind: method_declaration}, {kind: local_function_statement}], has: {field: name, @}}|{kind: invocation_expression, has: {field: function, @}}
dart|{kind: function_signature, has: {field: name, @}}|{kind: call_expression, has: {field: function, @}}
elixir|{kind: call, has: {field: target, @}, inside: {kind: arguments, inside: {kind: call, has: {field: target, regex: '^defp?$'}}}}|{kind: call, has: {field: target, @}, not: {inside: {kind: arguments, inside: {kind: call, has: {field: target, regex: '^defp?$'}}}}}
go|{any: [{kind: function_declaration}, {kind: method_declaration}], has: {field: name, @}}|{kind: call_expression, has: {field: function, @}}
haskell|{kind: function, has: {field: name, @}}|{kind: apply, has: {field: function, @}}
java|{kind: method_declaration, has: {field: name, @}}|{kind: method_invocation, has: {field: name, @}, not: {has: {field: object, regex: ''}}}
javascript typescript tsx|{any: [{kind: function_declaration}, {kind: generator_function_declaration}, {kind: method_definition}, {kind: variable_declarator, has: {field: value, any: [{kind: arrow_function}, {kind: function_expression}]}}], all: [{has: {field: name, @}}]}|{kind: call_expression, has: {field: function, @}}
kotlin|{kind: function_declaration, has: {kind: simple_identifier, @}}|{kind: call_expression, has: {kind: simple_identifier, @}}
lua|{kind: function_declaration, has: {field: name, @}}|{kind: function_call, has: {field: name, @}}
nix|{kind: binding, all: [{has: {field: expression, kind: function_expression}}, {has: {field: attrpath, @}}]}|{kind: apply_expression, has: {field: function, @}}
php|{any: [{kind: function_definition}, {kind: method_declaration}], has: {field: name, @}}|{kind: function_call_expression, has: {field: function, @}}
python|{kind: function_definition, has: {field: name, @}}|{kind: call, has: {field: function, @}}
ruby|{any: [{kind: method}, {kind: singleton_method}], has: {field: name, @}}|{kind: call, has: {field: method, @}, not: {has: {field: receiver, regex: ''}}}
rust|{kind: function_item, has: {field: name, @}}|{kind: call_expression, has: {field: function, @}}
scala|{kind: function_definition, has: {field: name, @}}|{kind: call_expression, has: {field: function, @}}
solidity|{kind: function_definition, has: {field: name, @}}|{kind: call_expression, has: {field: function, @}}
swift|{kind: function_declaration, has: {field: name, @}}|{kind: call_expression, has: {kind: simple_identifier, @}}
zig|{kind: function_declaration, has: {field: name, @}}|{kind: call_expression, has: {field: function, @}}
EOF

declare -gA BRIEFSG_EXT_LANG=() BRIEFSG_RULE_LANG=()
briefsg_init_langs() {
  local pair l d c x
  BRIEFSG_EXT_LANG=(); BRIEFSG_RULE_LANG=()
  for pair in $AST_GREP_EXT_LANGS; do
    BRIEFSG_EXT_LANG[${pair%%:*}]=${pair#*:}
  done
  while IFS='|' read -r l d c; do
    for x in $l; do BRIEFSG_RULE_LANG[$x]=1; done
  done <<<"$BRIEFSG_RULES"
}
briefsg_init_langs

# Map a file path to its ast-grep rule language using ast-grep-langs.sh, skipping languages with no rules.
briefsglang() { # <path>; sets REPLY, returns 1 if unmapped or without rules
  local b=${1##*/} e l
  [[ $b == ?*.* ]] || return 1
  e=${b##*.}
  l=${BRIEFSG_EXT_LANG[$e]:-}
  [ -n "$l" ] && [ -n "${BRIEFSG_RULE_LANG[$l]:-}" ] || return 1
  REPLY=$l
}

# Build one ast-grep $NAME regex match expression covering all requested symbol names.
# Exits 1 when all names are empty, 2 when briefesc() fails.
briefsgre() { # <name>...
  local esc n p=''
  esc=$(briefesc "$(printf '%s\n' "$@")") || return 2
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    p+="${p:+|}${n//"'"/"''"}"
  done <<<"$esc"
  [ -n "$p" ] || return 1
  printf "pattern: \$NAME, regex: '^(%s)\$'" "$p"
}

# Replace every @ in <text> with <replacement> without bash 5.2 patsub_replacement treating & specially.
briefsgsub() { local s=$1 r=$2; REPLY=''; while [[ $s == *@* ]]; do REPLY+=${s%%@*}$r; s=${s#*@}; done; REPLY+=$s; }

# Emit combined ast-grep rules (def-<lang>, call-<lang>) for the present <languages> and match expression <expr>,
# for each language ast-grep-langs.sh lists that has functions; CSS, HCL, HTML, JSON, Markdown and YAML have none,
# so their files keep the text search. A call is the name alone in the call's function place (not obj.name()).
briefsgrules() { # <space-separated languages> <match expr>
  local want=" $1 " r=$2 l d c x dr cr REPLY
  while IFS='|' read -r l d c; do
    for x in $l; do
      [[ $want == *" $x "* ]] || continue
      briefsgsub "$d" "$r"; dr=$REPLY
      briefsgsub "$c" "$r"; cr=$REPLY
      printf 'id: def-%s\nlanguage: %s\nrule: %s\n---\nid: call-%s\nlanguage: %s\nrule: %s\n---\n' "$x" "$x" "$dr" "$x" "$x" "$cr"
    done
  done <<<"$BRIEFSG_RULES"
}

# Scan tracked files matching mapped rule languages with one combined $NAME rule per (kind, language).
# Files with applied rules use syntax results in place of text matches.
briefsg() { # [--member] <worktree> <word matches> <name>...
  local wt matches s t files scan_files=() langs r rc=0 f REPLY mem=''
  local -A seen_file=() seen_lang=()
  [ "${1:-}" != --member ] || { mem=1; shift; }
  wt=$1 matches=$2
  [ -n "$matches" ] || return 0
  s=$(briefsgbin 2>/dev/null) || return 1
  shift 2
  [ $# -gt 0 ] || return 0
  mapfile -t files < <(cut -d: -f1 <<<"$matches" | uniq)
  for f in "${files[@]}"; do
    [ -n "$f" ] && [ -z "${seen_file[$f]:-}" ] || continue
    seen_file[$f]=1
    briefsglang "$f" || continue
    seen_lang[$REPLY]=1
    scan_files+=("$f")
  done
  [ "${#scan_files[@]}" -gt 0 ] || return 0
  langs="${!seen_lang[*]}"
  r=$(briefsgre "$@") || { rc=$?; [ "$rc" = 1 ] && return 0 || return 1; }
  t=$(mktemp -d) || return 1
  # A run that read its files ends its report with the file summary line and names no error (a missing file is an
  # ERROR line with exit 0).
  { briefsgrules "$langs" "$r"; [ -z "$mem" ] || callersmemberrules "$langs" "$r"; } > "$t/rules.yml" &&
    (cd "$wt" && "$s" scan --rule "$t/rules.yml" --json=stream --inspect entity -- "${scan_files[@]}" > "$t/out" 2> "$t/err") || rc=1
  if [ "$rc" = 0 ] && grep -q '^sg: summary|file:' "$t/err" && ! grep -q '^ERROR' "$t/err"; then
    sed -n 's/^sg: entity|file|\(.*\): language=[^,]*,appliedRuleCount=[1-9][0-9]*$/file\t\1/p' "$t/err"
    jq -r '(.ruleId | split("-")) as $r | .metaVariables.single.NAME.text as $name | if ($name | type) == "string" and $name != "" then "\($name)\t\($r[0])\t\($r[1])\t\(.file):\(.range.start.line + 1):\(.lines | split("\n")[0])" else error("missing NAME capture for \(.ruleId) at \(.file):\(.range.start.line + 1)") end' "$t/out" || rc=1
  else rc=1; fi
  rm -rf "$t"
  return "$rc"
}

# The lines of <git grep -n output> (stdin) in no file of <briefsg() output>: the files the syntax search covers.
briefsgout() { # <briefsg() output>
  awk -F'\t' 'FILENAME == ARGV[1] { if ($1 == "file") p[$2]; next } { f = $0; sub(/:[0-9]+:.*$/, "", f) } !(f in p)' <(printf '%s\n' "$1") -
}
