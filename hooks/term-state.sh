#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Write live agent activity state to conveyor-term tmux session options.
# Usage:
#   term-state.sh set [--session <id>] [--start] [--stop] [--note <text>] <idle|working|done|waiting|clear> [detail]
#   term-state.sh claude <event>   (reads Claude hook JSON on stdin)
set -uo pipefail

guard_socket() {
  local mid
  [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] || return 1
  sock=${TMUX%%,*}
  [ -n "$sock" ] && [[ $sock == /* ]] &&
    [[ $sock != */.. && $sock != */../* && $sock != *$'\n'* && $sock != *$'\r'* ]] || return 1
  case $sock in
    */conveyor-term/tmux.sock) ;;
    /tmp/ct-*/tmux.sock)
      mid=${sock#/tmp/ct-}
      mid=${mid%/tmux.sock}
      [ -n "$mid" ] && [[ $mid != */* ]] || return 1 ;;
    *)
      [ -n "${CONVEYOR_TERM_SOCKET:-}" ] && [ "$sock" = "$CONVEYOR_TERM_SOCKET" ] || return 1 ;;
  esac
  [ ! -L "$sock" ] && [ -S "$sock" ] && [ -O "$sock" ]
}

resolve_tmux() {
  local here=${BASH_SOURCE[0]%/*}
  [ "$here" != "${BASH_SOURCE[0]}" ] || here=.
  # shellcheck source=../.claude/scripts/dashboard_term_service.sh
  . "$here/../.claude/scripts/dashboard_term_service.sh" >/dev/null 2>&1 || return 1
  term_tmux_bin 2>/dev/null
}

load_portable() {
  [ "$(type -t p_procs 2>/dev/null)" = function ] && return 0
  local here=${BASH_SOURCE[0]%/*}
  [ "$here" != "${BASH_SOURCE[0]}" ] || here=.
  # shellcheck source=../conveyor/lib/portable.sh
  . "$here/../conveyor/lib/portable.sh" >/dev/null 2>&1 || return 1
}

cli_kind_from_cmd() {
  local b=${1##*/}
  case $b in
    *.sh | *.py | *.js | *.mjs | *.ts) return 1 ;;
    claude | claude-*) printf claude ;;
    codex | codex-*) printf codex ;;
    opencode | opencode-*) printf opencode ;;
    agy | agy-* | antigravity | antigravity-*) printf antigravity ;;
    *) return 1 ;;
  esac
}

read_pane_meta() {
  env -u TMUX "$1" -N -S "$sock" \
    display-message -p -t "$TMUX_PANE" $'#{pane_pid}\t#{@conveyor_cli}' 2>/dev/null
}

owner_cache_file() {
  [[ $TMUX_PANE =~ ^%[0-9]+$ ]] || return 1
  local cdir="${sock%/*}/owner-cache"
  [ ! -L "$cdir" ] || return 1
  printf '%s/p%s\n' "$cdir" "${TMUX_PANE#%}"
}

# Returns 0=allow, 1=deny, 2=miss. Exact caller_pid match keeps an inner CLI that reuses
# the parent's session_id from hitting the parent's allow entry.
owner_cache_get() {
  local sid=$1 cpid=$2 file c_sid c_pid c_v
  [ -n "$sid" ] && [ -n "$cpid" ] || return 2
  file=$(owner_cache_file) || return 2
  [ -f "$file" ] && [ ! -L "$file" ] && [ -O "$file" ] || return 2
  while IFS=$'\t' read -r c_sid c_pid c_v || [ -n "${c_sid:-}" ]; do
    [ "$c_sid" = "$sid" ] && [ "$c_pid" = "$cpid" ] || continue
    case $c_v in
      allow) return 0 ;;
      deny) return 1 ;;
    esac
  done < "$file"
  return 2
}

owner_cache_put() {
  local sid=$1 cpid=$2 verdict=$3 file cdir c_sid c_pid c_v i start out=''
  local -a kept=()
  [ -n "$sid" ] && [ -n "$cpid" ] || return 0
  case $verdict in allow | deny) ;; *) return 0 ;; esac
  file=$(owner_cache_file) || return 0
  cdir=${file%/*}
  [ ! -L "$cdir" ] || return 0
  mkdir -m 0700 -p "$cdir" 2>/dev/null || return 0
  load_portable || return 0
  if [ -f "$file" ] && [ ! -L "$file" ] && [ -O "$file" ]; then
    while IFS=$'\t' read -r c_sid c_pid c_v || [ -n "${c_sid:-}" ]; do
      [ -n "${c_sid:-}" ] || continue
      if [ "$c_sid" = "$sid" ] && [ "${c_pid:-}" = "$cpid" ]; then
        continue
      fi
      kept+=("${c_sid}"$'\t'"${c_pid:-}"$'\t'"${c_v:-}")
    done < "$file"
  fi
  start=$(( ${#kept[@]} > 31 ? ${#kept[@]} - 31 : 0 ))
  for ((i = start; i < ${#kept[@]}; i++)); do
    out+="${kept[i]}"$'\n'
  done
  out+="${sid}"$'\t'"${cpid}"$'\t'"${verdict}"
  p_write_atomic "$file" "owner cache" "$out" >/dev/null 2>&1 || true
}

# Walk parent processes from start_pid up to pane_pid (inclusive) using portable.sh p_procs.
# Prints: allow | deny (>1 CLI seen, or ancestor CLI above a non-CLI caller) | fail | miss.
walk_pane_clis() {
  local start_pid=$1 pane_pid=$2 procs
  load_portable || { printf 'fail\n'; return 0; }
  procs=$(p_procs) || { printf 'fail\n'; return 0; }
  [ -n "$procs" ] || { printf 'fail\n'; return 0; }
  awk -v sp="$start_pid" -v tp="$pane_pid" '
    {
      pid = $1; ppid = $2
      if (pid !~ /^[0-9]+$/ || ppid !~ /^[0-9]+$/) next
      par[pid] = ppid
      line = $0
      sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+/, "", line)
      split(line, tok, /[ \t]+/)
      n = split(tok[1], seg, "/")
      b = seg[n]
      if (b ~ /\.(sh|py|js|mjs|ts)$/) k = ""
      else if (b == "claude" || b ~ /^claude-/) k = "claude"
      else if (b == "codex" || b ~ /^codex-/) k = "codex"
      else if (b == "opencode" || b ~ /^opencode-/) k = "opencode"
      else if (b == "agy" || b ~ /^agy-/ || b == "antigravity" || b ~ /^antigravity-/) k = "antigravity"
      else k = ""
      kind[pid] = k
    }
    END {
      if (!(sp in par)) { print "fail"; exit }
      p = sp; clis = 0; hops = 0; sp_cli = (kind[sp] != "")
      while (p in par && hops < 64) {
        if (seen[p]) break
        seen[p] = 1
        if (kind[p] != "") {
          if (!sp_cli) { print "deny"; exit }
          clis++
          if (clis > 1) { print "deny"; exit }
        }
        if (p == tp) { print "allow"; exit }
        pp = par[p]
        if (pp == p || pp <= 1) break
        p = pp; hops++
      }
      if (clis > 1) print "deny"
      else print "miss"
    }
  ' <<<"$procs"
}

# Enforce that claims (start, bind) and state writes come only from the pane's own CLI process.
# Uses a per-session cache on non-start hooks; falls back to @conveyor_cli comparison when the walk fails.
pane_owner_ok() {
  local tmux_bin=$1 caller_cli=$2 sid=$3 start_pid=$4 is_start=${5:-0}
  local pmeta='' pane_pid='' pane_cli='' verdict='' norm_caller='' norm_pane=''
  if [ "$is_start" != 1 ] && [ -n "$sid" ] && [ -n "$start_pid" ]; then
    owner_cache_get "$sid" "$start_pid"
    case $? in
      0) return 0 ;;
      1) return 1 ;;
    esac
  fi
  pmeta=$(read_pane_meta "$tmux_bin") || pmeta=''
  pane_pid=${pmeta%%$'\t'*}
  if [[ $pmeta == *$'\t'* ]]; then
    pane_cli=${pmeta#*$'\t'}
  fi
  if [[ $pane_pid =~ ^[1-9][0-9]*$ ]] && [[ ${start_pid:-} =~ ^[1-9][0-9]*$ ]]; then
    verdict=$(walk_pane_clis "$start_pid" "$pane_pid")
    case $verdict in
      allow)
        owner_cache_put "$sid" "$start_pid" allow
        return 0
        ;;
      deny)
        owner_cache_put "$sid" "$start_pid" deny
        return 1
        ;;
    esac
  fi
  # Process read failed or pane_pid unreachable: compare CLI with @conveyor_cli and never cache.
  norm_caller=$(cli_kind_from_cmd "$caller_cli" 2>/dev/null || true)
  norm_pane=$(cli_kind_from_cmd "$pane_cli" 2>/dev/null || true)
  if [ -n "$norm_caller" ] && [ -n "$norm_pane" ] && [ "$norm_caller" != "$norm_pane" ]; then
    return 1
  fi
  return 0
}

read_opt() {
  env -u TMUX "$1" -N -S "$sock" \
    show-option -p -t "$TMUX_PANE" -qv "$2" 2>/dev/null
}

read_owner() {
  read_opt "$1" @conveyor_agent_session
}

sanitize_note_jq='
  def cap_bytes($max):
    if utf8bytelength <= $max then .
    else
      reduce (explode[]) as $cp ({s:"", b:0, stop:false};
        if .stop then .
        else
          ([$cp] | implode) as $c | ($c | utf8bytelength) as $cb |
          if .b + $cb <= $max then {s:(.s + $c), b:(.b + $cb), stop:false}
          else {s:.s, b:.b, stop:true} end
        end) | .s | sub("[ \n]+$"; "")
    end;
  def clean_text($max):
    if type != "string" then ""
    else
      gsub("\u001b\\][^\u0007\u001b]*(\u0007|\u001b\\\\)"; "") |
      gsub("\u001b\\[[0-?]*[ -/]*[@-~]"; "") |
      gsub("[\t\r\n]+"; " ") |
      gsub("[\u0000-\u001f\u007f-\u009f\u061c\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufeff]"; "") |
      gsub("  +"; " ") |
      sub("^ +"; "") | sub(" +$"; "") |
      cap_bytes($max)
    end;
  def clean_multiline($max):
    if type != "string" then ""
    else
      gsub("\r\n?"; "\n") |
      split("\n") | map(clean_text($max)) | join("\n") |
      gsub("\n{3,}"; "\n\n") |
      sub("^\n+"; "") | sub("\n+$"; "") |
      cap_bytes($max)
    end;
  def clean_note: clean_text(80);
'

sanitize_note() {
  local raw=${1:-}
  [ -n "$raw" ] || return 0
  jq -r "${sanitize_note_jq} clean_note" <<<"$(jq -Rn --arg v "$raw" '$v')" 2>/dev/null || true
}

# Reject headless -p/--print runs of Claude Code and Antigravity and `opencode run` (Codex checks itself in codex-hook.sh).
# Sets CLI_PID (first non-shell process reached, or initial pid if ps fails) and CLI_KIND (when matched).
cli_interactive_session() {
  local p=${CONVEYOR_FOREMAN_SESSION_PID:-$PPID} ppid _ cli args i hops=0
  local -a words
  CLI_PID=$p
  CLI_KIND=''
  while [[ ${p:-1} =~ ^[1-9][0-9]*$ ]] && [ "$p" -gt 1 ] && [ "$hops" -lt 8 ]; do
    read -r ppid _ cli args < <(ps -ww -o ppid= -o tty= -o args= -p "$p" 2>/dev/null) || return 0
    CLI_PID=$p
    case ${cli##*/} in
      bash | sh | dash | zsh | -bash | -sh | -zsh)
        [ -z "${CONVEYOR_FOREMAN_SESSION_PID:-}" ] || break
        [[ ${ppid:-} =~ ^[1-9][0-9]*$ ]] && [ "$ppid" != "$p" ] || break
        p=$ppid
        hops=$((hops + 1))
        continue
        ;;
      claude | claude-* | agy | agy-*)
        CLI_KIND=$(cli_kind_from_cmd "$cli" 2>/dev/null || true)
        read -ra words <<<"$args"
        for ((i=0; i<${#words[@]}; i++)); do
          case ${words[i]} in
            -p | --print) return 1 ;;
            -- | -) break ;;
            --model | --fallback-model | --permission-mode | --allowedTools | --allowed-tools | \
            --disallowedTools | --disallowed-tools | --tools | --append-system-prompt | \
            --append-system-prompt-file | --system-prompt | --system-prompt-file | --mcp-config | \
            --output-format | --input-format | --max-turns | --max-budget-usd | --json-schema | \
            --session-id | --resume | -r | --add-dir | --plugin-dir | --settings | --setting-sources | \
            --agent | --agents | --debug-file | --effort | --betas | --print-timeout) ((++i)) ;;
            -*) ;;
            *) break ;;
          esac
        done
        ;;
      opencode | opencode-*)
        CLI_KIND=opencode
        read -ra words <<<"$args"
        for ((i=0; i<${#words[@]}; i++)); do
          case ${words[i]} in
            # A shared service can inherit a pane from an unrelated interactive client.
            run | service) return 1 ;;
            -- | -) break ;;
            --server | --session | -s | --prompt | -p | --log-level | --completions) ((++i)) ;;
            -*) ;;
            *) break ;;
          esac
        done
        ;;
      *)
        CLI_KIND=$(cli_kind_from_cmd "$cli" 2>/dev/null || true)
        ;;
    esac
    break
  done
  return 0
}

tmux_escape_semi() {
  local v=$1
  # tmux treats a trailing unescaped ';' in an argv token as a command separator.
  case $v in
    *';') printf '%s\\;' "${v%';'}" ;;
    *) printf '%s' "$v" ;;
  esac
}

valid_transcript_path() {
  local p=$1
  [ -n "$p" ] && [[ $p == /* ]] &&
    [[ $p != */.. && $p != */../* && $p != *$'\n'* && $p != *$'\r'* && $p != *$'\t'* ]]
}

normalize_prompt_json() {
  local raw=$1 rev=$2 out='' qhash='' full=''
  [ -n "$raw" ] || return 1
  out=$(jq -ce --argjson rev "$rev" --arg transcript "$3" "${sanitize_note_jq}"'
    def auto_prefix:
      (if .cli == "antigravity" then "agy" else .cli end) + "-" +
      (if .kind == "permission" then "perm" elif .kind == "pick" then "pick" else "ask" end) + "-";
    def clean_id:
      if type == "string" and test("^[A-Za-z0-9._:-]{1,128}$") then . else "" end;
    (.cli == "claude" and .kind == "question") as $claude_question |
    def cut_description($max):
      if length > $max then .[:$max - 1] + "…" else . end;
    def clean_choice($idx; $keep_nl):
      if type == "string" then
        (clean_text(200)) as $l |
        if $l == "" then empty else {id: ($idx | tostring), label: $l, description: ""} end
      elif type == "object" then
        ((.label // "") | clean_text(200)) as $l |
        if $l == "" then empty
        else {
          id: (if (.id | type) == "string" and (.id | test("^[A-Za-z0-9._:-]{1,64}$")) then .id else ($idx | tostring) end),
          label: $l,
          description: ((.description // "") |
            if $claude_question then clean_multiline(infinite) | cut_description(600)
            elif $keep_nl then clean_multiline(200) else clean_text(200) end)
        } end
      else empty end;
    def clean_choices($keep_nl):
      if type == "array" then [(.[:12] | to_entries[]) | (.value | clean_choice(.key + 1; $keep_nl))] else [] end;
    # The same limit and ending as dashboard_server_term_prompt.py and terminal-chat-prompt.js.
    def more: "…\nThe rest is in Term.";
    def cut_chars($max):
      if length <= $max then . else rtrimstr(more) | .[:$max - (more | length)] | sub("[ \n]+$"; "") + more end;
    def cut_bytes($max):
      if utf8bytelength <= $max then . else rtrimstr(more) | cap_bytes($max - (more | utf8bytelength)) + more end;
    def cut_question(limit_body):
      .body as $before | .body |= limit_body |
      if .body != $before then .bodyCut = true else . end;
    def clean_question:
      if type != "object" then empty
      else {
        header: ((.header // "") | clean_text(120)),
        body: ((.body // "") | clean_multiline(infinite)),
        choices: ((.choices // []) | clean_choices(true)),
        multiSelect: (.multiSelect == true),
        allowOther: (.allowOther == true)
      } | cut_question(cut_chars(8000)) end;
    select(type == "object") |
    select((.kind // "") | IN("permission", "question", "pick")) |
    select((.cli // "") | IN("claude", "codex", "opencode", "antigravity", "foreman")) |
    (.kind != "permission") as $keep_nl |
    (if ((.id // "") | clean_id) != "" then .id else auto_prefix + ($rev | tostring) end) as $pid |
    (if .kind == "permission" then "Permission requested" elif .kind == "pick" then "Select an option" else "Question" end) as $dtitle |
    (if (.questions | type) == "array" and (.questions | length) >= 2 and (.questions | length) <= 4
     then [.questions[] | clean_question]
     else null end) as $norm_qs |
    ((.body // "") | if $keep_nl then clean_multiline(infinite) else clean_text(800) end) as $full |
    {
      id: $pid,
      rev: $rev,
      kind: .kind,
      cli: .cli,
      title: (if ((.title // "") | clean_text(120)) != "" then (.title | clean_text(120)) else $dtitle end),
      command: ((.command // "") | clean_text(500)),
      body: ($full | if $keep_nl then cut_chars(8000) else . end),
      choices: ((.choices // []) | clean_choices($keep_nl)),
      multiSelect: (.multiSelect == true),
      allowOther: (.allowOther == true)
    } |
    # bodySha: the place of the SHA-256 of a question whose text is cut. Only this hook can say what the whole text was.
    (if $norm_qs != null and ($norm_qs | length) >= 2 then . + {questions: $norm_qs}
     elif $keep_nl then . + {bodySha: ("0" * 64)} else . end) |
    def has_multi: (.questions | type) == "array" and (.questions | length) >= 2;
    def size: (if has_multi then .id = ((.id[:119]) + ":00000000") else . end) | tojson | utf8bytelength;
    # tmux refuses a whole command over about 16,000 bytes ("command too long"), and write_state sends its other options in
    # the same one. So each step below leaves it room: a prompt at the server limit of 16,384 would be lost whole.
    # The escaped transcript path goes in that command too and has no fixed length.
    (14000 - ($transcript | utf8bytelength)) as $budget |
    def has_room: size <= $budget;
    def cut_descriptions($max):
      (.choices[], .questions[]?.choices[]) |= (.description |= cut_description($max));
    # Find the largest common cap that fits. Shorter descriptions stay whole.
    def fit_descriptions($lo; $hi):
      if $hi - $lo <= 1 then cut_descriptions($lo)
      else ((($lo + $hi) / 2) | floor) as $mid |
        if (cut_descriptions($mid) | has_room) then fit_descriptions($mid; $hi)
        else fit_descriptions($lo; $mid) end
      end;
    def cut_bodies($max):
      .body |= cut_bytes($max) | if has_multi then .questions |= map(cut_question(cut_bytes($max))) else . end;
    # The longest bodies give way first: the highest limit, to 64 bytes, that leaves room, and never below 800.
    def body_limit($lo; $hi):
      if $hi - $lo <= 64 then $lo
      else ((($lo + $hi) / 2) | floor) as $mid |
        if (cut_bodies($mid) | has_room) then body_limit($mid; $hi) else body_limit($lo; $mid) end
      end;
    # With several questions, .body is a copy of the first one and the card does not show it, so it gives way before them.
    (if has_multi and (has_room | not) then .body |= cut_bytes(800) else . end) |
    (if has_room then . else cut_bodies(body_limit(800; 16384)) end) |
    (if $claude_question and (has_room | not) then fit_descriptions(3; 600) else . end) |
    def cut_200: if $keep_nl then cut_chars(200) else .[:200] end;
    (if has_room then .
    else
      (if $claude_question then .
       else (.choices[], .questions[]?.choices[]) |= (.description = "") end) |
      if has_room then .
      else
        .body |= cut_200 |
        .command |= (if length > 200 then .[:200] else . end) |
        (if has_multi then .questions |= map(cut_question(cut_200)) else . end) |
        if has_room then .
        else del(.questions) | .choices = [] end
      end
    end) |
    # Decide after sizing: dropping .questions makes the top-level body visible again.
    if has_multi or ($keep_nl | not) then . elif .body == $full then del(.bodySha) else ., $full end
  ' <<<"$raw" 2>/dev/null) || return 1
  if [[ $out == *$'\n'* ]]; then # the whole text of a cut question is on a second line
    full=${out#*$'\n'}
    load_portable || return 1
    qhash=$(jq -j . <<<"$full" | p_sha256) || return 1
    out=$(jq -ce --arg h "$qhash" '.bodySha = $h' <<<"${out%%$'\n'*}" 2>/dev/null) || return 1
  elif jq -e '(.questions | type) == "array" and (.questions | length) >= 2' <<<"$out" >/dev/null 2>&1; then
    load_portable || return 1
    qhash=$(jq -c '.questions' <<<"$out" | p_sha256) || return 1
    qhash=${qhash:0:8}
    [[ $qhash =~ ^[0-9a-f]{8}$ ]] || return 1
    out=$(jq -ce --arg h "$qhash" '.id = ((.id[:119]) + ":" + $h)' <<<"$out" 2>/dev/null) || return 1
  fi
  printf '%s\n' "$out"
}

prompt_matches_clear() {
  local cur=$1 clear_id=$2 clear_rev=$3 clear_kind=$4 clear_tool=$5 clear_cmd=$6
  jq -e \
    --arg id "$clear_id" \
    --arg rev "$clear_rev" \
    --arg kind "$clear_kind" \
    --arg tool "$clear_tool" \
    --arg cmd "$clear_cmd" '
    select(type == "object") |
    if $id != "" and $rev != "" then
      (.id == $id) and ((.rev | tostring) == $rev)
    elif $id != "" and (
      .id == $id or
      ((.questions | type) == "array" and (.questions | length) >= 2 and
       (.id | sub(":[0-9a-f]{8}$"; "")) == ($id[:119]))
    ) then
      true
    elif $rev == "" and $tool != "" and .cli == "claude" and
         ((.id // "") | test("^claude-(perm|ask)-[0-9]+$")) and
         (
           (.title == $tool and ((.command // "") == "" or (.command // "") == $cmd)) or
           (.choices == [] and .title == (if .kind == "permission" then "Permission requested" else "Question" end) and
            ((.kind == "permission" and $tool != "AskUserQuestion") or (.kind == "question" and $tool == "AskUserQuestion")))
         ) then
      true
    elif $id == "" and $kind != "" then
      (($kind | split(":")) as [$c, $k] |
       .cli == $c and .kind == $k and
       ((.id // "") | test("^(opencode|agy|claude|foreman)-(perm|ask|pick)-[0-9]+$")))
    else false end
  ' <<<"$cur" >/dev/null 2>&1
}

write_state() {
  local state=$1 detail=${2:-} sid=${3:-} is_start=${4:-0} check_owner=${5:-0} note=${6:-} from_stop=${7:-0} transcript=${8:-} tmux_bin=${9:-}
  local now owner='' cur_state='' cur_prompt='' cur_rev=0 next_rev=0 norm_prompt='' write_owner=0
  local prompt_op=''
  case $detail in
    permission | question | auth) ;;
    *) detail='' ;;
  esac
  [ -n "$tmux_bin" ] || tmux_bin=$(resolve_tmux) || return 0
  if [ "$check_owner" = 1 ]; then
    if [ "$is_start" = 1 ] && [ -n "$sid" ]; then
      write_owner=1
    else
      owner=$(read_owner "$tmux_bin") || return 0
      if [ -n "$owner" ] && [ "$owner" != "$sid" ]; then
        return 0
      fi
      [ -z "$owner" ] && [ -n "$sid" ] && write_owner=1
    fi
  fi
  if [ -n "$transcript" ]; then
    if valid_transcript_path "$transcript"; then
      transcript=$(tmux_escape_semi "$transcript")
    else
      transcript=''
    fi
  fi
  if [ -n "$prompt_raw" ]; then
    cur_prompt=$(read_opt "$tmux_bin" @conveyor_agent_prompt) || cur_prompt=''
    if [ "$prompt_if_empty" = 1 ] && [ -n "$cur_prompt" ]; then
      prompt_op=keep
    else
      cur_rev=$(read_opt "$tmux_bin" @conveyor_agent_prompt_rev) || cur_rev=0
      [[ $cur_rev =~ ^[0-9]+$ ]] || cur_rev=0
      next_rev=$((cur_rev + 1))
      if norm_prompt=$(normalize_prompt_json "$prompt_raw" "$next_rev" "$transcript"); then
        norm_prompt=$(tmux_escape_semi "$norm_prompt")
        prompt_op=set
      elif [ "$prompt_if_empty" = 1 ]; then
        prompt_op=keep
      fi
    fi
  elif [ "$is_start" = 1 ] || [ "$from_stop" = 1 ] || [ "$clear_prompt" = '*' ]; then
    prompt_op=clear
  elif [ -n "$clear_prompt" ] || [ -n "$clear_prompt_kind" ] || [ -n "$clear_prompt_tool" ]; then
    cur_prompt=$(read_opt "$tmux_bin" @conveyor_agent_prompt) || cur_prompt=''
    if [ -n "$cur_prompt" ]; then
      if prompt_matches_clear "$cur_prompt" "$clear_prompt" "$prompt_rev" "$clear_prompt_kind" "$clear_prompt_tool" "$clear_prompt_cmd"; then
        prompt_op=clear
      else
        # A late clear for an earlier prompt must not clear its replacement or clobber waiting state.
        return 0
      fi
    fi
  elif [ "$state" = working ]; then
    cur_prompt=$(read_opt "$tmux_bin" @conveyor_agent_prompt) || cur_prompt=''
    if [ -n "$cur_prompt" ]; then
      return 0
    fi
  fi
  if [ "$from_stop" = 1 ]; then
    cur_state=$(read_opt "$tmux_bin" @conveyor_agent_state) || cur_state=''
    if [ "$cur_state" = working ]; then
      state=done
    else
      state=idle
    fi
  fi
  now=${EPOCHSECONDS:-$(date +%s 2>/dev/null)}
  [ -n "$now" ] || return 0
  if [ -n "$note" ]; then
    note=$(sanitize_note "$note")
    note=$(tmux_escape_semi "$note")
  fi
  local -a cmd=(
    set-option -p -t "$TMUX_PANE" @conveyor_agent_state "$state" \;
    set-option -p -t "$TMUX_PANE" @conveyor_agent_detail "$detail" \;
    set-option -p -t "$TMUX_PANE" @conveyor_agent_at "$now" \;
  )
  if [ "$is_start" = 1 ] || [ "$from_stop" = 1 ]; then
    cmd+=(set-option -p -t "$TMUX_PANE" @conveyor_background "${10:-$now:0}" \;)
  fi
  # done_at is the end of the turn just finished: idle keeps it, and a new turn or session empties it. last_done_at stays
  # then too: the Board's unread mark needs it until the session is opened. A pane from before last_done_at has its end in
  # done_at alone, so tmux copies it (-F) in the same call that empties it.
  if [ "$state" = done ]; then
    cmd+=(
      set-option -p -t "$TMUX_PANE" @conveyor_agent_done_at "$now" \;
      set-option -p -t "$TMUX_PANE" @conveyor_agent_last_done_at "$now" \;
    )
  elif [ "$state" != idle ] || [ "$is_start" = 1 ]; then
    cmd+=(
      set-option -p -F -t "$TMUX_PANE" @conveyor_agent_last_done_at
      '#{?@conveyor_agent_done_at,#{@conveyor_agent_done_at},#{@conveyor_agent_last_done_at}}' \;
      set-option -p -t "$TMUX_PANE" @conveyor_agent_done_at '' \;
    )
  fi
  cmd+=( set-option -p -t "$TMUX_PANE" @conveyor_agent_note "$note" )
  if [ "$write_owner" = 1 ]; then
    cmd+=( \; set-option -p -t "$TMUX_PANE" @conveyor_agent_session "$sid" )
  fi
  if [ -n "$transcript" ]; then
    cmd+=( \; set-option -p -t "$TMUX_PANE" @conveyor_agent_transcript "$transcript" )
  elif [ "$write_owner" = 1 ]; then
    cmd+=( \; set-option -p -u -t "$TMUX_PANE" @conveyor_agent_transcript )
  fi
  case $prompt_op in
    set)
      cmd+=( \; set-option -p -t "$TMUX_PANE" @conveyor_agent_prompt "$norm_prompt"
             \; set-option -p -t "$TMUX_PANE" @conveyor_agent_prompt_rev "$next_rev" )
      ;;
    clear)
      cmd+=( \; set-option -p -u -t "$TMUX_PANE" @conveyor_agent_prompt )
      ;;
  esac
  env -u TMUX "$tmux_bin" -N -S "$sock" "${cmd[@]}" >/dev/null 2>&1 || true
}

write_bind() {
  local sid=$1 cli=$2 fdir=$3 tmux_bin=${4:-}
  case $cli in
    claude | codex | opencode | antigravity) ;;
    *) return 0 ;;
  esac
  valid_transcript_path "$fdir" || return 0
  [ -n "$tmux_bin" ] || tmux_bin=$(resolve_tmux) || return 0
  fdir=$(tmux_escape_semi "$fdir")
  env -u TMUX "$tmux_bin" -N -S "$sock" \
    set-option -p -t "$TMUX_PANE" @conveyor_foreman_dir "$fdir" \; \
    set-option -p -t "$TMUX_PANE" @conveyor_foreman_cli "$cli" \; \
    set-option -p -t "$TMUX_PANE" @conveyor_foreman_session "$sid" \; \
    set-option -p -t "$TMUX_PANE" @conveyor_agent_session "$sid" \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_transcript \
    >/dev/null 2>&1 || true
}

write_unbind() {
  local sid=$1 tmux_bin owner='' agent_owner=''
  local -a cmd
  tmux_bin=$(resolve_tmux) || return 0
  owner=$(read_opt "$tmux_bin" @conveyor_foreman_session) || return 0
  if [ -n "$sid" ] && [ -n "$owner" ] && [ "$owner" != "$sid" ]; then
    return 0
  fi
  cmd=(
    set-option -p -u -t "$TMUX_PANE" @conveyor_foreman_dir \;
    set-option -p -u -t "$TMUX_PANE" @conveyor_foreman_cli \;
    set-option -p -u -t "$TMUX_PANE" @conveyor_foreman_session
  )
  agent_owner=$(read_opt "$tmux_bin" @conveyor_agent_session) || agent_owner=''
  if [ -z "$agent_owner" ] || { [ -n "$owner" ] && [ "$agent_owner" = "$owner" ]; } || { [ -n "$sid" ] && [ "$agent_owner" = "$sid" ]; }; then
    cmd+=( \; set-option -p -u -t "$TMUX_PANE" @conveyor_agent_session )
  fi
  env -u TMUX "$tmux_bin" -N -S "$sock" "${cmd[@]}" >/dev/null 2>&1 || true
}

write_clear() {
  local sid=${1:-} tmux_bin=${2:-} owner=''
  [ -n "$tmux_bin" ] || tmux_bin=$(resolve_tmux) || return 0
  if [ -n "$sid" ]; then
    owner=$(read_owner "$tmux_bin") || return 0
    if [ -n "$owner" ] && [ "$owner" != "$sid" ]; then
      return 0
    fi
  fi
  env -u TMUX "$tmux_bin" -N -S "$sock" \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_state \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_detail \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_at \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_session \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_background \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_done_at \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_last_done_at \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_note \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_transcript \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_prompt \
    >/dev/null 2>&1 || true
}

claude_mode() {
  local snapshot=$EPOCHREALTIME
  local event=$1 input parsed state='' detail='' sid='' transcript='' note=''
  local p_json='' p_clear='' p_tool='' p_cmd='' p_if_empty=0 is_start=0 from_stop=0 background=0
  input=$(cat 2>/dev/null) || return 0
  [ -n "$input" ] || return 0
  cli_interactive_session || return 0
  parsed=$(jq -r --arg event "$event" "${sanitize_note_jq}"'
    def non_empty: if . == null or . == false or . == "" then false else (tostring | length > 0) end;
    def valid_sid:
      if . == null or . == "" then ""
      elif type == "string" and (test("[\t\r\n]") | not) then .
      else error("bad session_id") end;
    def valid_transcript:
      if type == "string" and startswith("/") and (test("[\t\r\n]") | not) then .
      else "" end;
    def valid_tuid:
      if type == "string" and test("^[A-Za-z0-9._:-]{1,120}$") then . else "" end;
    def basename: if type == "string" and length > 0 then (split("/") | last) else "" end;
    def tool_note:
      (.tool_name // "" | strings) as $t |
      (if (.tool_input | type) == "object" then .tool_input else {} end) as $ti |
      if $t == "AskUserQuestion" then
        ((($ti.questions | arrays | first | objects | .header) // $ti.question // "") | strings) as $q |
        if $q != "" then "Ask: \($q)" else "AskUserQuestion" end
      elif $t == "Bash" then
        (($ti.command // "") | strings) as $c |
        if $c != "" then "Bash: \($c)" else "Bash" end
      elif ($t == "Edit" or $t == "Write" or $t == "MultiEdit" or $t == "Read" or $t == "NotebookEdit") then
        (($ti.file_path // $ti.notebook_path // $ti.path // "") | basename) as $f |
        if $f != "" then "\($t): \($f)" else $t end
      elif $t != "" then $t
      else "" end;
    def claude_prompt($tuid):
      (.tool_name // "" | strings) as $t |
      (if (.tool_input | type) == "object" then .tool_input else {} end) as $ti |
      (if $tuid != "" then "claude:\($tuid)" else "" end) as $pid |
      if $event == "PermissionRequest" then
        (if $t == "Bash" then (($ti.command // "") | strings) else "" end) as $cmd |
        (if $t == "Bash" then ""
         elif ($t == "Edit" or $t == "Write" or $t == "MultiEdit" or $t == "Read" or $t == "NotebookEdit") then
           (($ti.file_path // $ti.notebook_path // $ti.path // "") | strings)
         else "" end) as $body |
        {
          id: $pid, kind: "permission", cli: "claude",
          title: (if $t != "" then $t else "Permission requested" end),
          command: $cmd, body: $body,
          choices: (if $t != "" then [
            {id:"allow_once", label:"Allow once", description:""},
            {id:"allow_session", label:"Allow session", description:""},
            {id:"deny", label:"Deny", description:""}
          ] else [] end),
          multiSelect: false, allowOther: false
        } | tojson
      elif $event == "PreToolUse" and $t == "AskUserQuestion" then
        def clean_opts:
          if type == "array" then
            [(.[:12] | to_entries[]) |
              if (.value | type) == "object" then
                {id: ((.key + 1) | tostring), label: (.value.label // ""), description: (.value.description // "")}
              elif (.value | type) == "string" then
                {id: ((.key + 1) | tostring), label: .value, description: ""}
              else empty end]
          else [] end;
        (if ($ti.questions | type) == "array" then $ti.questions else [] end) as $qs |
        (if ($qs | length) > 0 and ($qs[0] | type) == "object" then $qs[0] else null end) as $q |
        (if ($qs | length) >= 2 and ($qs | length) <= 4 then
           [$qs[] |
             if type == "object" then {
               header: ((.header // "") | strings),
               body: ((.question // "") | strings),
               choices: ((.options // []) | clean_opts),
               multiSelect: (.multiSelect == true or .multiple == true),
               allowOther: true
             } else {
               header: "", body: "", choices: [], multiSelect: false, allowOther: true
             } end]
         else null end) as $multi_qs |
        (if ($qs | length) == 1 and $q != null then (($q.options // []) | clean_opts)
         elif $multi_qs != null then $multi_qs[0].choices
         else [] end) as $choices |
        {
          id: $pid, kind: "question", cli: "claude",
          title: (if $q != null and (($q.header // "") | strings) != "" then $q.header else "Question" end),
          command: "",
          body: (if $q != null then (($q.question // "") | strings) else (($ti.question // "") | strings) end),
          choices: $choices,
          multiSelect: ($q != null and ($q.multiSelect == true or $q.multiple == true)),
          allowOther: (($qs | length) <= 4)
        } |
        (if $multi_qs != null then . + {questions: $multi_qs} else . end) |
        tojson
      elif $event == "Notification" and ((.notification_type // "") | IN("permission_prompt", "elicitation_dialog")) then
        {
          id: "", kind: (if .notification_type == "permission_prompt" then "permission" else "question" end),
          cli: "claude",
          title: (if .notification_type == "permission_prompt" then "Permission requested" else "Question" end),
          command: "",
          body: ((.message // "") | strings),
          choices: [], multiSelect: false, allowOther: false
        } | tojson
      else "" end;
    if type != "object" then empty
    elif (.agent_id | non_empty) or (.parent_session_id | non_empty) or ((.source // "") == "subagent") then empty
    elif $event == "PermissionRequest" and ((.tool_name // "") | strings) == "AskUserQuestion" then empty
    else
      (.tool_use_id | valid_tuid) as $tuid |
      (.tool_name // "" | strings) as $t |
      (if $event == "PermissionRequest" or ($event == "PreToolUse" and $t == "AskUserQuestion") then ""
       elif $event == "UserPromptSubmit" or $event == "SessionStart" or $event == "Stop" then "*"
       elif $event == "Notification" and (.notification_type // "") == "idle_prompt" then "*"
       elif ($event == "PostToolUse" or $event == "PostToolUseFailure" or $event == "PreToolUse") and $tuid != "" then "claude:\($tuid)"
       else "" end) as $clr |
      (if ($event == "PostToolUse" or $event == "PostToolUseFailure") and $t != "" then $t else "" end) as $ctool |
      (if $ctool == "Bash" and (.tool_input | type) == "object" then ((.tool_input.command // "") | clean_text(500)) else "" end) as $ccmd |
      (if $event == "SessionStart" or $event == "Stop" then ["idle", ""]
       elif $event == "UserPromptSubmit" or $event == "PostToolUse" or $event == "PostToolUseFailure" then ["working", ""]
       elif $event == "PreToolUse" then
         if $t == "AskUserQuestion" then ["waiting", "question"] else ["working", ""] end
       elif $event == "PermissionRequest" then ["waiting", "permission"]
       elif $event == "Notification" then
         (.notification_type // "") as $nt |
         if $nt == "permission_prompt" then ["waiting", "permission"]
         elif $nt == "elicitation_dialog" then ["waiting", "question"]
         elif $nt == "idle_prompt" then ["idle", ""]
         else empty end
       else empty end) as [$s, $d] |
      (if $event == "PreToolUse" or $event == "PostToolUse" or $event == "PostToolUseFailure" or $event == "PermissionRequest" then tool_note
       elif $event == "Notification" and ((.notification_type // "") | IN("permission_prompt", "elicitation_dialog")) then ((.message // "") | strings)
       elif $event == "Stop" then ((.last_assistant_message // "") | strings)
       else "" end | clean_note) as $n |
      (claude_prompt($tuid)) as $pj |
      (if $event == "Notification" and ((.notification_type // "") | IN("permission_prompt", "elicitation_dialog")) then "1" else "0" end) as $ife |
      (if $event != "Stop" or (has("background_tasks") | not) then 0
       else .background_tasks |
         if type == "array" then length
         elif type == "number" and . >= 0 and . == floor and . < 1000000000 then .
         else "invalid" end
       end) as $bg |
      "\($s)\n\($d)\n\(.session_id | valid_sid)\n\(.transcript_path | valid_transcript)\n\($n)\n\($pj)\n\($clr)\n\($ctool)\n\($ccmd)\n\($ife)\n\($bg)"
    end
  ' <<<"$input" 2>/dev/null) || return 0
  [ -n "$parsed" ] || return 0
  {
    IFS= read -r state
    IFS= read -r detail
    IFS= read -r sid
    IFS= read -r transcript
    IFS= read -r note
    IFS= read -r p_json
    IFS= read -r p_clear
    IFS= read -r p_tool
    IFS= read -r p_cmd
    IFS= read -r p_if_empty || true
    IFS= read -r background || true
  } <<<"$parsed"
  [ -n "$state" ] || return 0
  [ "$event" != SessionStart ] || is_start=1
  [ "$event" != Stop ] || from_stop=1
  prompt_raw=$p_json
  clear_prompt=$p_clear
  clear_prompt_tool=$p_tool
  clear_prompt_cmd=$p_cmd
  prompt_if_empty=${p_if_empty:-0}
  tmux_bin=$(resolve_tmux) || return 0
  pane_owner_ok "$tmux_bin" claude "$sid" "${CLI_PID:-}" "$is_start" || return 0
  write_state "$state" "${detail:-}" "$sid" "$is_start" 1 "$note" "$from_stop" "$transcript" "$tmux_bin" "${snapshot/,/.}:$background"
}

sock=''
guard_socket || exit 0
CLI_PID=''
CLI_KIND=''
sid=''
note=''
transcript=''
prompt_raw=''
prompt_if_empty=0
clear_prompt=''
clear_prompt_kind=''
clear_prompt_tool=''
clear_prompt_cmd=''
prompt_rev=''
foreman_cli=''
foreman_dir=''
is_start=0
from_stop=0
check_owner=0
case ${1:-} in
  set)
    shift
    while [ $# -gt 0 ]; do
      case $1 in
        --session)
          [ $# -ge 2 ] || exit 0
          sid=$2
          check_owner=1
          shift 2
          ;;
        --start)
          is_start=1
          shift
          ;;
        --stop)
          from_stop=1
          shift
          ;;
        --note)
          [ $# -ge 2 ] || exit 0
          note=$2
          shift 2
          ;;
        --transcript)
          [ $# -ge 2 ] || exit 0
          transcript=$2
          shift 2
          ;;
        --prompt)
          [ $# -ge 2 ] || exit 0
          prompt_raw=$2
          shift 2
          ;;
        --if-empty-prompt)
          prompt_if_empty=1
          shift
          ;;
        --clear-prompt)
          [ $# -ge 2 ] || exit 0
          clear_prompt=$2
          shift 2
          ;;
        --clear-prompt-kind)
          [ $# -ge 2 ] || exit 0
          clear_prompt_kind=$2
          shift 2
          ;;
        --clear-prompt-tool)
          [ $# -ge 2 ] || exit 0
          clear_prompt_tool=$2
          shift 2
          ;;
        --clear-prompt-cmd)
          [ $# -ge 2 ] || exit 0
          clear_prompt_cmd=$2
          shift 2
          ;;
        --prompt-rev)
          [ $# -ge 2 ] || exit 0
          [[ $2 =~ ^[1-9][0-9]*$ ]] || exit 0
          prompt_rev=$2
          shift 2
          ;;
        *) break ;;
      esac
    done
    [[ $sid != *$'\n'* && $sid != *$'\r'* && $sid != *$'\t'* ]] || exit 0
    [ "$check_owner" = 1 ] && [ -z "$sid" ] && exit 0
    _owner_checked=0
    _cached_ok=0
    if [ "$check_owner" = 1 ] && [ "$is_start" = 0 ] && [ -n "${CONVEYOR_FOREMAN_SESSION_PID:-}" ]; then
      owner_cache_get "$sid" "$CONVEYOR_FOREMAN_SESSION_PID"
      case $? in
        0) _owner_checked=1; _cached_ok=1 ;;
        1) exit 0 ;;
      esac
    fi
    if [ "$_owner_checked" = 0 ] && [ "$check_owner" = 1 ]; then
      cli_interactive_session || exit 0
    fi
    case ${1:-} in
      clear | idle | working | done | waiting)
        tmux_bin=$(resolve_tmux) || exit 0
        if [ "$_cached_ok" = 0 ]; then
          _caller_cli=$(cli_kind_from_cmd "${CONVEYOR_INTERACTIVE_CLI:-}" 2>/dev/null || true)
          [ -n "$_caller_cli" ] || _caller_cli=${CLI_KIND:-}
          pane_owner_ok "$tmux_bin" "$_caller_cli" "$sid" "${CLI_PID:-${CONVEYOR_FOREMAN_SESSION_PID:-$PPID}}" "$is_start" || exit 0
        fi
        if [ "$1" = clear ]; then
          write_clear "$sid" "$tmux_bin"
        else
          write_state "$1" "${2:-}" "$sid" "$is_start" "$check_owner" "$note" "$from_stop" "$transcript" "$tmux_bin"
        fi
        ;;
    esac
    ;;
  bind)
    shift
    while [ $# -gt 0 ]; do
      case $1 in
        --session)
          [ $# -ge 2 ] || exit 0
          sid=$2
          shift 2
          ;;
        --cli)
          [ $# -ge 2 ] || exit 0
          foreman_cli=$2
          shift 2
          ;;
        --foreman-dir)
          [ $# -ge 2 ] || exit 0
          foreman_dir=$2
          shift 2
          ;;
        *) break ;;
      esac
    done
    [ -n "$sid" ] && [[ $sid != *$'\n'* && $sid != *$'\r'* && $sid != *$'\t'* ]] || exit 0
    case $foreman_cli in
      claude | codex | opencode | antigravity) ;;
      *) exit 0 ;;
    esac
    tmux_bin=$(resolve_tmux) || exit 0
    pane_owner_ok "$tmux_bin" "$foreman_cli" "$sid" "${CONVEYOR_FOREMAN_SESSION_PID:-$PPID}" 1 || exit 0
    write_bind "$sid" "$foreman_cli" "$foreman_dir" "$tmux_bin"
    ;;
  unbind)
    shift
    while [ $# -gt 0 ]; do
      case $1 in
        --session)
          [ $# -ge 2 ] || exit 0
          sid=$2
          shift 2
          ;;
        *) break ;;
      esac
    done
    [ -n "$sid" ] && [[ $sid != *$'\n'* && $sid != *$'\r'* && $sid != *$'\t'* ]] || exit 0
    write_unbind "$sid"
    ;;
  claude)
    claude_mode "${2:-}"
    ;;
esac
exit 0
