# SPDX-License-Identifier: Apache-2.0
# The instruction checks of `conveyor.sh tuning --json` (tn_budgets(), which tuning() in lib/tuning.sh calls; that file
# sources this one): the instruction files each coding CLI reads in the main checkout (MAIN, else the working folder,
# as tn_git() reads it), each held to that CLI's own unit and limit, and the size of the card rules and brief Conveyor
# gave its last card, as a fine row with no limit. Advice only: each item has defaultChecked false, and its step asks
# the user before any file changes. A size near a limit is named as a possible cut, never as a cut that took place.
# Claude Code: a CLAUDE.md of TN_CLAUDELINES lines or more (its guideline, not a cut). Codex: the project docs it reads
# in order (the one of each folder from the repository's top to MAIN; its global AGENTS.md is not a project doc and
# is not counted), from TN_CODEXNEAR percent of project_doc_max_bytes (the top-level value of config.toml, and of the
# project's .codex/config.toml files when the project is trusted, when it is a plain number, else TN_CODEXBYTES).
# Antigravity (agy): each rule file it reads (AGENTS.md, GEMINI.md, .agents/AGENTS.md, .agents/GEMINI.md,
# .agents/rules/*.md and .agent/rules/*.md of each folder from the repository's top to MAIN, and the global ones under
# ~/.gemini; a file in a rules folder only when its frontmatter has a valid trigger) over TN_AGYBYTES bytes once its
# `@[label](path)` includes are put in, with no frontmatter of an included file (a bare `@path` is not put in, so it
# is not counted); an include that cannot be read is named, and the size leaves it out. Each file is held to the limit alone: the
# check says that it does not add the layers together. lib/card.sh sources this file too, for tn_briefsize().
TN_CLAUDELINES=200 TN_CODEXBYTES=32768 TN_CODEXNEAR=90 TN_AGYBYTES=24000

tn_lines() { awk 'END { print NR }' "$1" 2> /dev/null; } # <file>: its lines, a last line with no newline counted too
tn_bytes() { local b; [ -f "$1" ] && b=$(wc -c < "$1" 2> /dev/null) && echo $((b)); } # <file>
# <folder>: in TN_UD, the repository's top (the folder itself when it is in no repository) and each folder below it
# down to <folder>, in that order: the folders Codex and agy read a project's instruction files in.
tn_updirs() {
  local top r p
  top=$(git -C "$1" rev-parse --show-toplevel 2> /dev/null) && [[ $1 == "$top" || $1 == "$top"/* ]] || top=$1
  TN_UD=("$top"); r=${1#"$top"}
  while [ -n "$r" ]; do r=${r#/}; p=${r%%/*}; r=${r:${#p}}; [ -z "$p" ] || TN_UD+=("${TN_UD[-1]}/$p"); done
}
tn_claudemd() {
  local id=claude-md-lines t="CLAUDE.md files of $TN_CLAUDELINES lines or more" d=${MAIN:-$PWD} f n top=0 seen=0 big=() files=()
  for f in "$d/CLAUDE.md" "$d/.claude/CLAUDE.md" "$TNC/CLAUDE.md"; do
    [ -f "$f" ] && n=$(tn_lines "$f") && [[ $n =~ ^[0-9]+$ ]] || continue
    seen=1; ((n <= top)) || top=$n
    ((n >= TN_CLAUDELINES)) || continue
    big+=("$(tn_tilde "$f") ($n lines)"); files+=("$(tn_tilde "$f")")
  done
  [ "$seen" = 1 ] || { tn_fine $id shared "$t" 'no CLAUDE.md'; return; }
  [ ${#big[@]} -gt 0 ] || { tn_fine $id shared "$t" "largest $top lines"; return; }
  tn_join "${big[@]}"; local found=$TN; tn_join "${files[@]}"
  tn_item $id shared instructions "$t" low "$top lines" \
    "These CLAUDE.md files have $TN_CLAUDELINES lines or more, the size Claude Code advises as the most: $found. Claude Code reads all of each one at the start of each session." \
    'Each session starts with less text to read, so more of the context is left for the work, and the rules the file keeps are followed more closely.' \
    'A rule that you move out of CLAUDE.md is read only when a session opens its new file.' false '' false \
    "Show the user the sections of each of these files and their line counts: $TN. Ask the user which sections to move to files that a session reads only when it needs them (a skill, or a doc that CLAUDE.md links). Change no file until the user agrees."
}
# <config.toml>: when its top-level keys set project_doc_max_bytes, that value in TNL (TN_CODEXBYTES, with the line
# in TNW, when it is not a plain number) and the file in TNF; else TNL, TNW and TNF stay as they are.
tn_codexkey() {
  local l v
  IFS=$'\t' read -r l v < <(awk '/^[[:space:]]*\[/ { exit } /^[[:space:]]*project_doc_max_bytes[[:space:]]*=/ {
    v = $0; sub(/^[^=]*=[[:space:]]*/, "", v); sub(/[[:space:]]*(#.*)?$/, "", v); print NR "\t" v; exit }' "$1" 2> /dev/null)
  [ -n "${l-}" ] || return 0
  TNF=$1
  if [[ $v =~ ^[0-9]{1,12}$ ]]; then TNL=$((10#$v)) TNW=''; else TNL=$TN_CODEXBYTES TNW="$(tn_tilde "$1") line $l"; fi
}
# <dir>...: 0 when Codex's config.toml marks one of them trusted, as a `[projects."<dir>"]` table (or one in single
# quotes) with the line `trust_level = "trusted"` (or `trust_level = 'trusted'`). Any other form is read as not trusted.
tn_codextrust() {
  # The folders, a line each, reach awk through the environment: the awk of macOS refuses a newline in a -v value.
  TN_DIRS=$(printf '%s\n' "$@") LC_ALL=C awk 'BEGIN { n = split(ENVIRON["TN_DIRS"], a, "\n"); for (i = 1; i <= n; i++) { w["projects.\"" a[i] "\""]; w["projects.\047" a[i] "\047"] } }
    /^[[:space:]]*\[/ { h = $0; sub(/^[[:space:]]*\[[[:space:]]*/, "", h); sub(/[[:space:]]*\][[:space:]]*(#.*)?$/, "", h); on = (h in w); next }
    on && /^[[:space:]]*trust_level[[:space:]]*=[[:space:]]*("trusted"|\047trusted\047)[[:space:]]*(#.*)?$/ { t = 1; exit }
    END { exit !t }' "$TNX/config.toml" 2> /dev/null
}
# Codex's project_doc_max_bytes in TNL, as tn_codexkey() reads it, and the file it came from in TNF: config.toml, then,
# when the project is trusted (tn_codextrust(), by its top or <folder>), each .codex/config.toml of TN_UD (tn_updirs()
# of <folder>), the closest to <folder> last, so it wins, as Codex reads its layers.
tn_codexmax() { # <folder>
  local p; TNL=$TN_CODEXBYTES TNW='' TNF=$TNX/config.toml
  tn_codexkey "$TNX/config.toml"
  tn_codextrust "${TN_UD[0]}" "$1" || return 0
  for p in "${TN_UD[@]}"; do tn_codexkey "$p/.codex/config.toml"; done
}
tn_codexdoc() {
  local id=codex-doc-bytes t='Codex project docs near project_doc_max_bytes' d=${MAIN:-$PWD} p f n sum=0 docs=() near
  tn_updirs "$d"
  tn_codexmax "$d"
  ((TNL > 0)) || { tn_fine $id shared "$t" 'project_doc_max_bytes 0: project docs off'; return; }
  for p in "${TN_UD[@]}"; do
    for f in "$p/AGENTS.override.md" "$p/AGENTS.md"; do
      [ -s "$f" ] && n=$(tn_bytes "$f") || continue
      sum=$((sum + n)); docs+=("$(tn_tilde "$f") ($n bytes)"); break
    done
  done
  local cap="project_doc_max_bytes $TNL" note=''
  [ -z "$TNW" ] || { cap+=" (the default: $TNW does not set it as a number)"; note=" The value at $TNW is not a plain number, so this check uses the default."; }
  [ ${#docs[@]} -gt 0 ] || { tn_fine $id shared "$t" 'no AGENTS.md'; return; }
  near=$((TNL * TN_CODEXNEAR / 100))
  ((sum >= near)) || { tn_fine $id shared "$t" "$sum of $TNL bytes"; return; }
  tn_join "${docs[@]}"
  tn_item $id shared instructions "$t" low "$sum of $TNL bytes" \
    "Codex reads these project instruction files in this order, $sum bytes in all: $TN. That is $TN_CODEXNEAR% or more of $cap, the most Codex reads, so Codex can cut the last of them.$note" \
    'Codex reads all of each instruction file, and no rule at the end of the last file is lost.' \
    'A rule that you move out of these files is read only when a session opens its new file. A higher project_doc_max_bytes puts more text in each session.' false '' false \
    "Show the user the size of each of these files, in the order Codex reads them: $TN. Ask the user whether to make them shorter or to set a higher project_doc_max_bytes in $(tn_tilde "$TNF"). Change no file until the user agrees."
}
# <file>: its YAML frontmatter (a first line `---` to the next line `---`) as `<lines><tab><bytes><tab><trigger>`, the
# bytes those lines take with their line ends, the trigger the value of its `trigger:` line (quotes and a comment
# removed). Prints nothing for a file that does not start with a whole frontmatter.
tn_agyfm() {
  LC_ALL=C awk 'NR == 1 { if ($0 !~ /^---\r?$/) exit; b = length($0) + 1; next }
    { b += length($0) + 1 }
    /^---\r?$/ { print NR "\t" b "\t" t; exit }
    /^trigger[[:space:]]*:/ { t = $0; sub(/^trigger[[:space:]]*:[[:space:]]*/, "", t); sub(/[[:space:]]*(#.*)?\r?$/, "", t)
      if (t ~ /^".*"$/ || t ~ /^\047.*\047$/) t = substr(t, 2, length(t) - 2) }' "$1" 2> /dev/null
}
# <file in a rules folder>: 0 when agy loads it: its frontmatter (tn_agyfm()) has a trigger agy knows. agy drops any other.
tn_agyrule() {
  local l b g
  IFS=$'\t' read -r l b g < <(tn_agyfm "$1") && [[ $g =~ ^(always_on|model_decision|glob|manual)$ ]]
}
# <rule file> <depth>: its bytes once each `@[label](path)` (a path from its folder, from /, or from ~/; not in a code
# fence) is replaced by that file's bytes so expanded, the frontmatter of an included file (depth over 0) left out, as
# agy strips it, in TN_AB. A bare `@path` is a link that agy does not put in, so it stays as it is. Each include that
# cannot be read goes in TN_AU once (TN_AUSEEN), and its own bytes stay in the size.
tn_agyexp() {
  local b ln len p q u fl=0 fb
  b=$(tn_bytes "$1") || b=0
  if (($2 > 0)) && IFS=$'\t' read -r fl fb _ < <(tn_agyfm "$1"); then b=$((b > fb ? b - fb : 0)); else fl=0; fi
  while IFS=$'\t' read -r ln len p; do
    case $p in /*) q=$p ;; \~/*) q=$HOME/${p:2} ;; *) q=${1%/*}/$p ;; esac
    u=''
    if [ ! -f "$q" ] || [ ! -r "$q" ]; then u="$(tn_tilde "$1") line $ln (include $p: no such file)"
    elif (($2 >= 5)); then u="$(tn_tilde "$1") line $ln (include $p: more than 5 includes deep, or a loop)"
    else b=$((b - len)); tn_agyexp "$q" $(($2 + 1)); b=$((b + TN_AB)); fi
    [ -z "$u" ] || [ -n "${TN_AUSEEN[$u]-}" ] || { TN_AU+=("$u"); TN_AUSEEN[$u]=1; }
  done < <(LC_ALL=C awk -v k="$fl" 'FNR <= k { next } /^[[:space:]]*(```|~~~)/ { c = !c; next } !c { s = $0
    while (match(s, /@\[[^]]*\]\([^)]+\)/)) { p = substr(s, RSTART, RLENGTH); n = RLENGTH; s = substr(s, RSTART + RLENGTH)
      sub(/^@\[[^]]*\]\(/, "", p); sub(/\)$/, "", p); print FNR "\t" n "\t" p } }' "$1" 2> /dev/null)
  TN_AB=$b
}
tn_agyrules() {
  local id=agy-rule-bytes t="Antigravity rule files over $TN_AGYBYTES bytes" d=${MAIN:-$PWD} g=$HOME/.gemini f p top=0 n=0 big=() files=() rf=() found=''
  local lay='This check holds each rule file to the limit alone: agy also adds the global and the workspace rules together, and this check does not add them up.'
  local -A rq=() # the files of a rules folder: agy loads one only with a valid trigger (tn_agyrule())
  TN_AU=(); declare -gA TN_AUSEEN=()
  tn_updirs "$d"
  for p in "${TN_UD[@]}"; do
    rf+=("$p/AGENTS.md" "$p/GEMINI.md" "$p/.agents/AGENTS.md" "$p/.agents/GEMINI.md")
    for f in "$p"/.agents/rules/*.md "$p"/.agent/rules/*.md; do rf+=("$f"); rq[$f]=1; done
  done
  rf+=("$g/AGENTS.md" "$g/GEMINI.md" "$g/config/AGENTS.md" "$g/config/GEMINI.md")
  for f in "$g"/config/rules/*.md "$g"/config/plugins/*/rules/*.md; do rf+=("$f"); rq[$f]=1; done
  for f in "${rf[@]}"; do
    [ -f "$f" ] || continue
    [ -z "${rq[$f]-}" ] || tn_agyrule "$f" || continue
    n=$((n + 1)); tn_agyexp "$f" 0; ((TN_AB <= top)) || top=$TN_AB
    ((TN_AB > TN_AGYBYTES)) || continue
    big+=("$(tn_tilde "$f") ($TN_AB bytes)"); files+=("$(tn_tilde "$f")")
  done
  [ "$n" -gt 0 ] || { tn_fine $id shared "$t" 'no rule file'; return; }
  [ ${#big[@]} -gt 0 ] || [ ${#TN_AU[@]} -gt 0 ] || { tn_fine $id shared "$t" "largest $top bytes; layers not added together"; return; }
  [ ${#big[@]} -eq 0 ] || { tn_join "${big[@]}"; found="These rule files are over $TN_AGYBYTES bytes once their includes are put in, the most agy reads of one rule file: $TN."; }
  if [ ${#TN_AU[@]} -gt 0 ]; then
    tn_join "${TN_AU[@]:0:5}"; found+="${found:+ }These includes cannot be read, so the size of their files after the includes is not known, and the sizes shown leave them out: $TN"
    [ ${#TN_AU[@]} -le 5 ] && found+=. || found+=", and $((${#TN_AU[@]} - 5)) more."
  fi
  found+=" $lay"
  local -A one=(); for f in "${files[@]}"; do one[$f]=1; done
  for f in "${TN_AU[@]%% line *}"; do [ -n "${one[$f]-}" ] || files+=("$f"); one[$f]=1; done
  tn_join "${files[@]}"
  tn_item $id shared instructions "$t" low "largest $top bytes" "$found" \
    'agy reads all of each rule file, and no rule at the end of a long file is lost.' \
    'A rule that you move out of these files is read only when a session opens its new file.' false '' false \
    "Show the user the size of each of these files and of each file it includes: $TN. For an include that cannot be read, show its line. Ask the user which parts to move out or which include to correct. Change no file until the user agrees."
}
# The sizes of the last card's prompt, written by tn_briefsize() and read by tn_cardrules(): brief-size.json beside the
# card records (STATE, lib/paths.sh). Fails with no STATE.
tn_brieffile() { [ -n "${STATE-}" ] && printf '%s/brief-size.json' "${STATE%/*}"; }
# <card> <its card rules> <its brief>, as cardopen() (lib/card.sh) hands them to cardprompt(): {card, time, rulesBytes,
# briefBytes} to tn_brieffile(), the rules as cardrules() put them together for this card's issue (the core rules, the
# pack's card-rules.md and the area rule files the issue names) and the brief, each in bytes (the prompt's `# Rules`
# heading and its separators are in neither). The last card's only, written whole (a file of its own moved in place),
# so two cards at once leave one whole file. Never fails: a size that cannot be written leaves the last one.
tn_briefsize() {
  local f r p
  f=$(tn_brieffile) && r=$(printf %s "$2" | wc -c) && p=$(printf %s "$3" | wc -c) || return 0
  jq -nc --arg c "$1" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson r $((r)) --argjson p $((p)) \
    '{card: $c, time: $t, rulesBytes: $r, briefBytes: $p}' > "$f.$1" 2> /dev/null && mv -f "$f.$1" "$f" 2> /dev/null \
    || rm -f "$f.$1" 2> /dev/null
  return 0
}
# The card rules Conveyor gave its last card, as tn_briefsize() wrote them (the rules and the brief apart, each in
# bytes), then the files cardrules() (lib/prompts.sh) puts them together from: the core rules (RULES, lib/paths.sh), the
# pack's .conveyor/card-rules.md, and the area rule files of the pack's areas, each file once however many areas map
# to it, of which a card gets those its issue names. A fine row: Conveyor makes these, and no CLI limit applies to them.
tn_cardrules() {
  local id=conveyor-card-rules t='Conveyor card rules' d=${MAIN:-$PWD} b c p a=0 k=0 f n m=() fs=''
  if ! b=$(tn_brieffile) || [ ! -e "$b" ]; then m+=('last card none')
  elif ! c=$(jq -ser 'if length == 1 and (.[0] | type == "object" and (.card | type == "string") and (.time | type == "string")
      and ([.rulesBytes, .briefBytes] | all(type == "number" and . >= 0)))
    then .[0] | "last card \(.card) at \(.time): rules \(.rulesBytes) bytes, brief \(.briefBytes) bytes" else error end' "$b" 2> /dev/null); then
    m+=("last card not read: $(tn_tilde "$b") is not one size record")
  else m+=("$c"); fi
  c=$(tn_bytes "${RULES:-${BASH_SOURCE[0]%/*}/../rules/card-core.md}") && m+=("core $c bytes") || m+=('core not found')
  p=$(tn_bytes "$d/.conveyor/card-rules.md") && m+=("pack $p bytes") || m+=('pack none')
  if [ -f "$d/.conveyor/project.json" ] && ! fs=$(jq -r '[.areas // {} | objects | to_entries[] | .value | strings] | unique[]' "$d/.conveyor/project.json" 2> /dev/null); then
    m+=("areas not read: $(tn_tilde "$d/.conveyor/project.json") is not JSON")
  else
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      n=$(tn_bytes "$d/$f") || { m+=("area file $f not found"); continue; }
      a=$((a + n)) k=$((k + 1))
    done <<< "$fs"
    m+=("areas $a bytes in $k files, of which a card gets the ones its issue names")
  fi
  tn_join "${m[@]}"; tn_fine $id shared "$t" "$TN"
}
tn_budgets() { tn_claudemd; tn_codexdoc; tn_agyrules; tn_cardrules; }
