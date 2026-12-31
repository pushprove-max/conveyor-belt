# SPDX-License-Identifier: Apache-2.0
# Review caller dossier (reviewcallers()): extracts changed, renamed, and deleted function/method declarations
# from both sides of the staged diff, resolves syntactic call sites (including member calls such as obj.name(),
# this.name(), and self.name()) via briefsg --member (lib/briefsg.sh), ranks member-call candidates into two
# affinity tiers, and emits a bounded (<= 1536 bytes) section appended to review()'s brief (lib/review.sh).
# Missing or failing ast-grep degrades cleanly to empty output with exit 0 so reviews never block.
declare -F briefsgbin >/dev/null || . "${BASH_SOURCE[0]%/*}/testmap.sh" || return 1

# Combined syntactic member-call rules (mcall-<lang>) passed to ast-grep via briefsg --member.
# Each rule was verified against ast-grep 0.51.3 to match member/qualified calls without comments or strings.
callersmemberrules() { # <space-separated languages> <match expr>
  local want=" $1 " r=$2 l rule x REPLY
  while IFS='|' read -r l rule; do
    for x in $l; do
      [[ $want == *" $x "* ]] || continue
      briefsgsub "$rule" "$r"
      printf 'id: mcall-%s\nlanguage: %s\nrule: %s\n---\n' "$x" "$x" "$REPLY"
    done
  done <<EOF
javascript typescript tsx|{kind: call_expression, has: {field: function, kind: member_expression, has: {field: property, @}}}
python|{kind: call, has: {field: function, kind: attribute, has: {field: attribute, @}}}
go|{kind: call_expression, has: {field: function, kind: selector_expression, has: {field: field, @}}}
rust|{kind: call_expression, has: {field: function, any: [{kind: field_expression, has: {field: field, @}}, {kind: scoped_identifier, has: {field: name, @}}]}}
java|{kind: method_invocation, all: [{has: {field: name, @}}, {has: {field: object, regex: ''}}]}
cpp|{kind: call_expression, has: {field: function, any: [{kind: field_expression, has: {field: field, @}}, {kind: qualified_identifier, has: {field: name, @}}]}}
c|{kind: call_expression, has: {field: function, kind: field_expression, has: {field: field, @}}}
csharp|{kind: invocation_expression, has: {field: function, kind: member_access_expression, has: {field: name, @}}}
ruby|{kind: call, all: [{has: {field: method, @}}, {has: {field: receiver, regex: ''}}]}
php|{any: [{kind: member_call_expression}, {kind: nullsafe_member_call_expression}, {kind: scoped_call_expression}], has: {field: name, @}}
dart|{kind: call_expression, has: {field: function, kind: member_expression, has: {field: property, @}}}
kotlin swift|{kind: call_expression, has: {kind: navigation_expression, has: {kind: navigation_suffix, has: {kind: simple_identifier, @}}}}
lua|{kind: function_call, has: {field: name, any: [{kind: dot_index_expression, has: {field: field, @}}, {kind: method_index_expression, has: {field: method, @}}]}}
zig|{kind: call_expression, has: {field: function, kind: field_expression, has: {field: member, @}}}
scala|{kind: call_expression, has: {field: function, kind: field_expression, has: {field: field, @}}}
elixir|{kind: call, has: {field: target, kind: dot, has: {field: right, @}}}
EOF
}

# Extract changed declarations from both - and + sides of the staged diff, plus hunk-header hints.
# Emits TSV records:
#   sym\t<prio>\t<status>\t<name>\t<file>\t<line>\t<enclosing_class>
#   decl\t<name>\t<file>\t<plus_line>
# prio: 0 = renamed/deleted, 1 = signature changed (- and +), 2 = body-only hint or added decl.
callersdiff() { # <worktree>
  git -C "$1" -c core.quotePath=false diff --cached --no-renames --no-color --no-ext-diff --no-textconv -U0 2>/dev/null |
    awk '
      function is_skip(n) {
        if (length(n) < 3) return 1
        if (n ~ /^(main|init|run|get|set|if|for|while|switch|catch|return|function|def|defp|func|fun|fn|class|struct|impl|enum|new|else|elif|try|finally|typeof|await|throw|delete|with|super|constructor|match|when|case|select|defer|yield|echo|printf|require|assert)$/) return 1
        return 0
      }
      function set_decl(n, c) {
        if (is_skip(n)) return 0
        decl_name = n
        decl_cls = c
        return 1
      }
      function extract(raw,    s, t, m, r, pre, cls, nm) {
        decl_name = ""; decl_cls = ""
        s = raw
        sub(/^[ \t]+/, "", s)
        if (s == "" || s ~ /^(#|\/\/|\/\*|\*|--|"""|'\'''\'''\'')/) return 0
        # Go method declaration with receiver: func (r *TypeName) MethodName(
        if (match(s, /^func[ \t]+\([^)]*[ \t]+\*?[A-Za-z_][A-Za-z0-9_]*\)[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*\(/)) {
          t = substr(s, 1, RLENGTH)
          sub(/[ \t]*\($/, "", t)
          nm = t; sub(/^.*[ \t]/, "", nm)
          pre = t; sub(/\)[ \t]+[A-Za-z_][A-Za-z0-9_]*$/, "", pre)
          cls = pre; sub(/^.*[* \t(]/, "", cls)
          return set_decl(nm, cls)
        }
        # Go function declaration: func Name(
        if (match(s, /^func[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*(\(|\[)/)) {
          t = substr(s, 1, RLENGTH); sub(/^func[ \t]+/, "", t); sub(/[ \t]*(\(|\[)$/, "", t)
          return set_decl(t, "")
        }
        # Bash function: name() { or name () {
        if (match(s, /^[A-Za-z_][A-Za-z0-9_]*[ \t]*\(\)[ \t]*\{/)) {
          t = substr(s, 1, RLENGTH); sub(/[ \t]*\(\)[ \t]*\{$/, "", t)
          return set_decl(t, "")
        }
        # Bash/Lua/JS/TS/PHP/Solidity: [modifiers] function [*] [&] [Obj[:.]]name
        if (match(s, /^((export|default|async|local|public|private|protected|static|final|abstract)[ \t]+)*function[ \t]+(\*[ \t]*)?&?([A-Za-z_][A-Za-z0-9_]*[:.])?[A-Za-z_][A-Za-z0-9_]*[ \t]*(\(|<|\{|$)/)) {
          t = substr(s, 1, RLENGTH)
          sub(/[ \t]*(\(|<|\{)$/, "", t)
          sub(/^.*function[ \t]+(\*[ \t]*)?&?/, "", t)
          cls = ""
          if (t ~ /[:.]/) {
            cls = t; sub(/[:.][^:.]*$/, "", cls)
            nm = t; sub(/^.*[:.]/, "", nm)
          } else {
            nm = t
          }
          return set_decl(nm, cls)
        }
        # JS/TS arrow or function expression: [export] (const|let|var) name = [async] (...|ident) => / function
        if (match(s, /^(export[ \t]+)?(const|let|var)[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*(:[^=]+)?=[ \t]*(async[ \t]+)?(\([^)]*\)|[A-Za-z_][A-Za-z0-9_]*)[ \t]*(:[^=]+)?=>/) ||
            match(s, /^(export[ \t]+)?(const|let|var)[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*=[ \t]*(async[ \t]+)?function([ \t*]|\()/)) {
          t = s
          sub(/^(export[ \t]+)?(const|let|var)[ \t]+/, "", t)
          sub(/[^A-Za-z0-9_].*$/, "", t)
          return set_decl(t, "")
        }
        # Python / Ruby / Elixir / Scala: [async] def[p] [self.]name
        if (match(s, /^(override[ \t]+|private[ \t]+|protected[ \t]+|async[ \t]+)*defp?[ \t]+(self\.)?[A-Za-z_][A-Za-z0-9_]*/)) {
          t = substr(s, 1, RLENGTH)
          sub(/^.*defp?[ \t]+(self\.)?/, "", t)
          return set_decl(t, "")
        }
        # Rust / Zig: [pub[(...)]] [async] [unsafe] [const] [extern "..."] fn name
        if (match(s, /^(pub(\([^)]*\))?[ \t]+)?(async[ \t]+|unsafe[ \t]+|const[ \t]+|extern[ \t]+"[^"]*"[ \t]+)*fn[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*(<|\()/)) {
          t = substr(s, 1, RLENGTH)
          sub(/^.*fn[ \t]+/, "", t); sub(/[ \t]*(<|\()$/, "", t)
          return set_decl(t, "")
        }
        # Kotlin / Swift: [modifiers] fun/func name
        if (match(s, /^((public|private|protected|internal|open|override|suspend|static|class|final|mutating|inline|external)[ \t]+)*fun(c)?[ \t]+(<[^>]+>[ \t]+)?[A-Za-z_][A-Za-z0-9_]*[ \t]*(<|\()/)) {
          t = substr(s, 1, RLENGTH)
          sub(/^.*fun(c)?[ \t]+(<[^>]+>[ \t]+)?/, "", t); sub(/[ \t]*(<|\()$/, "", t)
          return set_decl(t, "")
        }
        # C++ out-of-line qualified method: [quals] <ret> Class::Method(
        if (s !~ /=/ && s !~ /^(return|throw|await|yield|new|delete|if|for|while|switch|catch|else|class|struct|enum|interface|trait|impl|package|namespace|module|typedef|using)[ \t(]/ &&
            match(s, /^([A-Za-z_][A-Za-z0-9_<>:*&,\[\] \t]+[ \t*&])?[A-Za-z_][A-Za-z0-9_]*::[A-Za-z_][A-Za-z0-9_]*[ \t]*\(/)) {
          t = substr(s, 1, RLENGTH)
          sub(/[ \t]*\($/, "", t)
          sub(/^.*[ \t*&]/, "", t)
          cls = t; sub(/::.*$/, "", cls)
          nm = t; sub(/^.*::/, "", nm)
          return set_decl(nm, cls)
        }
        # JS/TS class or object method: [modifiers] name(...) [: Type] {
        if (s !~ /=/ && s !~ /^(return|throw|await|yield|new|delete|if|for|while|switch|catch|else|elif|with|super|constructor|case|select|class|struct|interface|trait|impl|enum|package|namespace|module)[ \t(]/ &&
            match(s, /^((export|async|static|public|private|protected|readonly|override|virtual|abstract|get|set)[ \t]+)*[A-Za-z_][A-Za-z0-9_]*[ \t]*\([^)]*\)[ \t]*(:[^{]+)?\{/)) {
          t = s
          sub(/^((export|async|static|public|private|protected|readonly|override|virtual|abstract|get|set)[ \t]+)+/, "", t)
          sub(/[ \t]*\(.*$/, "", t)
          return set_decl(t, "")
        }
        # Java / C# / C / C++ / Dart typed method/function: [modifiers] <type> name( ... ({|=>|;|$)
        if (s !~ /=/ && s !~ /^(return|throw|await|yield|new|delete|if|for|while|switch|catch|else|elif|with|super|constructor|case|select|class|struct|interface|trait|impl|enum|package|namespace|module|typedef|using|import|export)[ \t(]/ &&
            s ~ /[ \t]*(\{|=>|;|\))[ \t]*$/ &&
            match(s, /^((public|private|protected|static|final|abstract|override|virtual|async|inline|extern|constexpr|const|readonly|internal|sealed|synchronized|native|default)[ \t]+)*[A-Za-z_][A-Za-z0-9_<>:.,\[\]?*&]+[ \t*&]+[A-Za-z_][A-Za-z0-9_]*[ \t]*\(/)) {
          t = substr(s, 1, RLENGTH)
          sub(/[ \t]*\($/, "", t)
          nm = t; sub(/^.*[ \t*&]/, "", nm)
          # Guard against bare calls preceded by . or ->
          if (t ~ /(\.|->)[A-Za-z_][A-Za-z0-9_]*$/) return 0
          return set_decl(nm, "")
        }
        return 0
      }
      function extract_params(raw,    s, d, i, ch, p) {
        s = raw
        i = index(s, "(")
        if (!i) return ""
        d = 0; p = ""
        for (; i <= length(s); i++) {
          ch = substr(s, i, 1)
          p = p ch
          if (ch == "(") d++
          else if (ch == ")") { d--; if (d == 0) { gsub(/[ \t]+/, "", p); return p } }
        }
        return ""
      }
      function is_comment(raw,    s) {
        s = raw
        sub(/^[ \t]+/, "", s)
        return (s == "" || s ~ /^(#|\/\/|\/\*|\*|--|"""|'\'''\'''\'')/)
      }
      function record_hint(hint, f, id,    nm) {
        if (extract(hint)) {
          nm = decl_name
          hint_list[++nhint] = f SUBSEP id SUBSEP nm SUBSEP decl_cls
        }
      }
      /^diff --git / { h = 0; old_f = ""; new_f = ""; cur_f = ""; next }
      /^--- / {
        if ($0 == "--- /dev/null") old_f = ""
        else { old_f = substr($0, 5); sub(/^a\//, "", old_f) }
        next
      }
      /^\+\+\+ / {
        if ($0 == "+++ /dev/null") new_f = ""
        else { new_f = substr($0, 5); sub(/^b\//, "", new_f) }
        cur_f = (new_f != "" ? new_f : old_f)
        next
      }
      /^@@ / {
        h = 1; hid++
        t = $0
        if (match(t, /-[0-9]+/)) old_ln = substr(t, RSTART + 1, RLENGTH - 1) + 0
        else old_ln = 0
        if (match(t, /\+[0-9]+/)) new_ln = substr(t, RSTART + 1, RLENGTH - 1) + 0
        else new_ln = 0
        sub(/^@@ [^@]* @@[ \t]*/, "", t)
        if (t != "" && cur_f != "") record_hint(t, cur_f, hid)
        next
      }
      !h || cur_f == "" { next }
      /^\\/ { next }
      /^-/ {
        raw = substr($0, 2)
        if (!is_comment(raw)) hunk_code[cur_f SUBSEP hid] = 1
        if (extract(raw)) {
          k = cur_f SUBSEP decl_name
          rem_file[k] = 1
          hk = cur_f SUBSEP hid
          rem_cnt[hk]++
          rem_hunk_nm[hk, rem_cnt[hk]] = decl_name
          rem_hunk_pr[hk, rem_cnt[hk]] = extract_params(raw)
          if (!(k in rem_line)) rem_line[k] = old_ln
          if (decl_cls != "" && !(k in sym_cls)) sym_cls[k] = decl_cls
          if (!(k in order_seen)) { order_seen[k] = 1; order[++norder] = k }
        }
        old_ln++
        next
      }
      /^\+/ {
        raw = substr($0, 2)
        if (!is_comment(raw)) hunk_code[cur_f SUBSEP hid] = 1
        if (extract(raw)) {
          k = cur_f SUBSEP decl_name
          add_file[k] = 1
          hk = cur_f SUBSEP hid
          add_cnt[hk]++
          add_hunk_nm[hk, add_cnt[hk]] = decl_name
          add_hunk_pr[hk, add_cnt[hk]] = extract_params(raw)
          if (!(k in add_line)) add_line[k] = new_ln
          if (decl_cls != "" && !(k in sym_cls)) sym_cls[k] = decl_cls
          if (!(k in order_seen)) { order_seen[k] = 1; order[++norder] = k }
          printf "decl\t%s\t%s\t%d\n", decl_name, cur_f, new_ln
        }
        new_ln++
        next
      }
      { old_ln++; new_ln++ }
      END {
        # Detect renamed declarations per hunk:
        # 1. If a hunk has equal counts of unmatched - and + declarations, pair them as renamed.
        # 2. Otherwise pair removed declarations whose parameter list matches an unmatched + declaration.
        for (hk in rem_cnt) {
          split(hk, p, SUBSEP)
          f = p[1]
          nr = 0; na = 0
          delete ur; delete urp; delete ua; delete uap
          for (i = 1; i <= rem_cnt[hk]; i++) {
            nm = rem_hunk_nm[hk, i]
            if (!((f SUBSEP nm) in add_file)) {
              nr++; ur[nr] = nm; urp[nr] = rem_hunk_pr[hk, i]
            }
          }
          for (j = 1; j <= add_cnt[hk]; j++) {
            nm = add_hunk_nm[hk, j]
            if (!((f SUBSEP nm) in rem_file)) {
              na++; ua[na] = nm; uap[na] = add_hunk_pr[hk, j]
            }
          }
          if (nr == 0 || na == 0) continue
          if (nr == na) {
            for (i = 1; i <= nr; i++) renamed[f SUBSEP ur[i]] = 1
          } else {
            for (i = 1; i <= nr; i++) {
              if (urp[i] == "") continue
              for (j = 1; j <= na; j++) {
                if (uap[j] == urp[i] && ua[j] != ur[i]) {
                  renamed[f SUBSEP ur[i]] = 1
                  break
                }
              }
            }
          }
        }
        for (i = 1; i <= norder; i++) {
          k = order[i]
          split(k, p, SUBSEP)
          f = p[1]; nm = p[2]
          if (k in rem_file && !(k in add_file)) {
            st = (k in renamed) ? "renamed" : "deleted"
            pr = 0
            ln = rem_line[k] + 0
          } else if (k in rem_file && k in add_file) {
            st = "changed"
            pr = 1
            ln = add_line[k] + 0
          } else {
            st = "changed"
            pr = 2
            ln = add_line[k] + 0
          }
          printf "sym\t%d\t%s\t%s\t%s\t%d\t%s\n", pr, st, nm, f, ln, sym_cls[k]
        }
        # Only emit hunk-header body-only edits when the hunk touched at least one non-comment line.
        for (i = 1; i <= nhint; i++) {
          split(hint_list[i], p, SUBSEP)
          f = p[1]; id = p[2]; nm = p[3]; cls = p[4]
          if (!((f SUBSEP id) in hunk_code)) continue
          k = f SUBSEP nm
          if (!(k in order_seen)) {
            order_seen[k] = 1
            printf "sym\t%d\t%s\t%s\t%s\t%d\t%s\n", 2, "changed", nm, f, 0, cls
          }
        }
      }
    '
}

# Find enclosing class/type name for a declaration at <line> in <worktree>/<file> when diff line lacked one.
callersenclosing() { # <worktree> <file> <line>
  local p=$1/$2 ln=$3
  case $2 in /*|*../*|../*|*/..) return 0 ;; esac
  [ -f "$p" ] || return 0
  awk -v target="$ln" '
    {
      raw = $0
      sub(/[ \t]+$/, "", raw)
      ind = 0
      while (ind < length(raw) && substr(raw, ind + 1, 1) ~ /[ \t]/) {
        ind += (substr(raw, ind + 1, 1) == "\t" ? 4 : 1)
      }
      s = substr(raw, 1)
      sub(/^[ \t]+/, "", s)
      if (target > 0 && NR == target) { t_ind = ind; have = 1; exit }
      nm = ""
      # Rust impl [Trait for] TypeName
      if (match(s, /^impl(<[^>]*>)?[ \t]+([A-Za-z_][A-Za-z0-9_:<>]*[ \t]+for[ \t]+)?[A-Za-z_][A-Za-z0-9_]*/)) {
        t = substr(s, 1, RLENGTH)
        sub(/^.*[ \t]/, "", t)
        nm = t
      } else if (match(s, /^(export[ \t]+)?(default[ \t]+)?(abstract[ \t]+|public[ \t]+|private[ \t]+|internal[ \t]+|final[ \t]+|sealed[ \t]+|open[ \t]+|data[ \t]+|pub(\([^)]*\))?[ \t]+)*(class|struct|interface|trait|enum|module)[ \t]+[A-Za-z_][A-Za-z0-9_]*/)) {
        t = substr(s, 1, RLENGTH)
        sub(/^.*[ \t]/, "", t)
        nm = t
      }
      if (nm != "" && length(nm) >= 3) {
        c[++nc] = nm
        ci[nc] = ind
      }
    }
    END {
      if (!have) t_ind = 999999
      for (i = nc; i >= 1; i--) {
        if (ci[i] < t_ind || (ci[i] == 0 && t_ind == 0)) { print c[i]; exit }
      }
    }
  ' "$p" 2>/dev/null
}

# Build a <= 1536-byte caller dossier for changed declarations in the staged diff of <worktree>.
# Always exits 0 with empty output when ast-grep is unavailable/fails or no callers are found.
reviewcallers() { # <worktree>
  local wt=$1 sg diff_out sym_rows decl_rows pr st nm f ln cls
  local -a names=() grep_args=()
  local -A seen_name=() sym_prio=() sym_stat=() sym_files=() sym_toks=()
  [ -n "$wt" ] && [ -d "$wt" ] || return 0
  # Fail closed to empty output if ast-grep is unavailable.
  sg=$(briefsgbin 2>/dev/null) && [ -n "$sg" ] || return 0
  diff_out=$(callersdiff "$wt") || return 0
  [ -n "$diff_out" ] || return 0
  sym_rows=$(LC_ALL=C awk -F'\t' '$1 == "sym" { print }' <<<"$diff_out" | LC_ALL=C sort -t$'\t' -k2,2n)
  [ -n "$sym_rows" ] || return 0
  decl_rows=$(awk -F'\t' '$1 == "decl" { print $2 "\t" $3 "\t" $4 }' <<<"$diff_out")
  local stem base low_stem tok
  while IFS=$'\t' read -r _ pr st nm f ln cls; do
    [ -n "$nm" ] || continue
    if [ -z "${seen_name[$nm]:-}" ]; then
      [ "${#names[@]}" -lt 12 ] || continue
      seen_name[$nm]=1
      names+=("$nm")
      sym_prio[$nm]=$pr
      sym_stat[$nm]=$st
      grep_args+=(-e "$nm")
    else
      if [ "$pr" -lt "${sym_prio[$nm]}" ]; then
        sym_prio[$nm]=$pr
        sym_stat[$nm]=$st
      fi
    fi
    sym_files[$nm]+="${sym_files[$nm]:+$'\n'}$f"
    # Defining file stem (skip generic stems that would pollute Tier 1).
    base=${f##*/}
    stem=${base%.*}
    stem=${stem%.test}
    stem=${stem%.spec}
    low_stem=${stem,,}
    if [ "${#stem}" -ge 3 ] && [[ ! $low_stem =~ ^(index|init|__init__|main|lib|mod|app|util|utils|helper|helpers|common|base|core|types|config|test|spec)$ ]]; then
      tok=$stem
      [[ $'\n'${sym_toks[$nm]:-}$'\n' == *$'\n'"$tok"$'\n'* ]] || sym_toks[$nm]+="${sym_toks[$nm]:+$'\n'}$tok"
    fi
    [ -n "$cls" ] || cls=$(callersenclosing "$wt" "$f" "$ln")
    if [ -n "$cls" ] && [ "${#cls}" -ge 3 ]; then
      [[ $'\n'${sym_toks[$nm]:-}$'\n' == *$'\n'"$cls"$'\n'* ]] || sym_toks[$nm]+="${sym_toks[$nm]:+$'\n'}$cls"
    fi
  done <<<"$sym_rows"
  [ "${#names[@]}" -gt 0 ] || return 0

  local matches syntax
  matches=$(git -C "$wt" -c core.quotePath=false grep --cached -InwF "${grep_args[@]}" -- . ':(exclude)*.min.js' ':(exclude)*.min.css' 2>/dev/null) || return 0
  [ -n "$matches" ] || return 0
  syntax=$(briefsg --member "$wt" "$matches" "${names[@]}" 2>/dev/null) || return 0
  [ -n "$syntax" ] || return 0

  # Deduplicate (sym, file, line), exclude defs and +-side declaration lines, prefer direct call over mcall.
  local hits
  hits=$(awk -F'\t' '
    FILENAME == ARGV[1] { if ($1 != "" && $2 != "") decl[$1 SUBSEP $2 SUBSEP $3] = 1; next }
    NF >= 4 && ($2 == "call" || $2 == "mcall") {
      sym = $1; kind = $2
      rest = $0
      sub(/^[^\t]*\t[^\t]*\t[^\t]*\t/, "", rest)
      if (!match(rest, /:[0-9]+:/)) next
      file = substr(rest, 1, RSTART - 1)
      line = substr(rest, RSTART + 1, RLENGTH - 2) + 0
      text = substr(rest, RSTART + RLENGTH)
      if ((sym SUBSEP file SUBSEP line) in decl) next
      k = sym SUBSEP file SUBSEP line
      if (!(k in seen) || (seen[k] == "mcall" && kind == "call")) {
        seen[k] = kind
        txt[k] = text
      }
    }
    END {
      for (k in seen) {
        split(k, p, SUBSEP)
        printf "%s\t%s\t%s\t%d\t%s\n", p[1], seen[k], p[2], p[3], txt[k]
      }
    }
  ' <(printf '%s\n' "$decl_rows") <(printf '%s\n' "$syntax"))
  [ -n "$hits" ] || return 0

  # Compute Tier-1 affinity only across candidate files that actually matched member calls.
  local mfiles_raw cf tok_map='' t1_hits=''
  mfiles_raw=$(awk -F'\t' '$2 == "mcall" { print $1 "\t" $3 }' <<<"$hits" | LC_ALL=C sort -u)
  if [ -n "$mfiles_raw" ]; then
    local -A file_toks=()
    while IFS=$'\t' read -r nm cf; do
      [ -n "${sym_toks[$nm]:-}" ] || continue
      while IFS= read -r tok; do
        [ -n "$tok" ] || continue
        file_toks[$cf]+="${file_toks[$cf]:+$'\n'}$nm"$'\t'"$tok"
      done <<<"${sym_toks[$nm]}"
    done <<<"$mfiles_raw"
    for cf in "${!file_toks[@]}"; do
      case $cf in /*|*../*|../*|*/..) continue ;; esac
      [ -f "$wt/$cf" ] || continue
      tok_map=$(awk -F'\t' -v cf="$cf" '
        FILENAME == ARGV[1] {
          n++
          sy[n] = $1
          tk[n] = $2
          next
        }
        {
          for (i = 1; i <= n; i++) {
            if (hit[i]) continue
            pos = 1
            s = $0
            tl = length(tk[i])
            while ((idx = index(substr(s, pos), tk[i])) > 0) {
              abs = pos + idx - 1
              prev = (abs > 1) ? substr(s, abs - 1, 1) : ""
              nxt = substr(s, abs + tl, 1)
              if (prev !~ /[A-Za-z0-9_]/ && nxt !~ /[A-Za-z0-9_]/) {
                hit[i] = 1
                break
              }
              pos = abs + 1
            }
          }
        }
        END {
          for (i = 1; i <= n; i++) if (hit[i]) printf "%s\t%s\n", sy[i], cf
        }
      ' <(printf '%s\n' "${file_toks[$cf]}") "$wt/$cf" 2>/dev/null)
      [ -z "$tok_map" ] || t1_hits+="${t1_hits:+$'\n'}$tok_map"
    done
  fi

  # Format with strict <= 1536-byte cap, <= 8 symbols, <= 8 matches per symbol, honest M of N counts.
  local max_bytes=1536 max_syms=8 max_hits=8 max_line=100 reserve=64
  local head=$'\n\n## Callers of changed declarations\nSyntactic ast-grep matches; member calls are possible candidates.\n'
  local out=$head emitted_syms=0 total_with_hits=0 truncated=0 stopped=0 byte_trunc=0
  local ranked total kind file line text disp note sym_lines sym_head
  local -a c_lines=() c_is_m=()
  local LC_ALL=C

  for nm in "${names[@]}"; do
    ranked=$(RC_DEFS="${sym_files[$nm]}" awk -F'\t' -v sym="$nm" '
      BEGIN {
        nd = split(ENVIRON["RC_DEFS"], da, "\n")
        for (i = 1; i <= nd; i++) if (da[i] != "") isdef[da[i]] = 1
      }
      FILENAME == ARGV[1] {
        if ($1 == sym && $2 != "") t1[$2] = 1
        next
      }
      $1 == sym {
        kind = $2; file = $3; line = $4 + 0
        text = $0
        sub(/^[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t/, "", text)
        if (file in isdef) r = 0
        else if (kind == "call" || (file in t1)) r = 1
        else r = 2
        printf "%d\t%s\t%d\t%s\t%s\n", r, file, line, kind, text
      }
    ' <(printf '%s\n' "$t1_hits") <(printf '%s\n' "$hits") | LC_ALL=C sort -t$'\t' -k1,1n -k2,2 -k3,3n)
    [ -n "$ranked" ] || continue
    total_with_hits=$((total_with_hits + 1))
    if [ "$stopped" = 1 ] || [ "$emitted_syms" -ge "$max_syms" ]; then
      truncated=1
      continue
    fi
    total=$(wc -l <<<"$ranked" | tr -d ' ')
    c_lines=()
    c_is_m=()
    local idx=0
    while IFS=$'\t' read -r _ file line kind text; do
      idx=$((idx + 1))
      [ "$idx" -le "$max_hits" ] || break
      text=${text//$'\t'/ }
      text=${text//$'\r'/}
      text="${text#"${text%%[![:space:]]*}"}"
      text="${text%"${text##*[![:space:]]}"}"
      if [ "${#text}" -gt "$max_line" ]; then
        text="${text:0:$((max_line - 3))}..."
      fi
      disp="  - $file:$line: $text"
      c_lines+=("$disp")
      c_is_m+=("$([ "$kind" = mcall ] && echo 1 || echo 0)")
    done <<<"$ranked"

    # Try fitting the largest M (down from #c_lines to 1) while reserving space for the truncation note.
    local best_m=0 m any_m block cand_bytes
    for ((m = ${#c_lines[@]}; m >= 1; m--)); do
      any_m=0
      sym_lines=''
      for ((idx = 0; idx < m; idx++)); do
        [ "${c_is_m[idx]}" = 0 ] || any_m=1
        sym_lines+="${c_lines[idx]}"$'\n'
      done
      if [ "$any_m" = 1 ]; then
        sym_head="- \`$nm\` (${sym_stat[$nm]}, showing $m of $total; possible candidates):"$'\n'
      else
        sym_head="- \`$nm\` (${sym_stat[$nm]}, showing $m of $total):"$'\n'
      fi
      block="$sym_head$sym_lines"
      cand_bytes=$(( ${#out} + ${#block} ))
      if [ "$cand_bytes" -le "$((max_bytes - reserve))" ]; then
        best_m=$m
        break
      fi
    done

    if [ "$best_m" -eq 0 ]; then
      truncated=1
      byte_trunc=1
      continue
    fi
    any_m=0
    sym_lines=''
    for ((idx = 0; idx < best_m; idx++)); do
      [ "${c_is_m[idx]}" = 0 ] || any_m=1
      sym_lines+="${c_lines[idx]}"$'\n'
    done
    if [ "$any_m" = 1 ]; then
      sym_head="- \`$nm\` (${sym_stat[$nm]}, showing $best_m of $total; possible candidates):"$'\n'
    else
      sym_head="- \`$nm\` (${sym_stat[$nm]}, showing $best_m of $total):"$'\n'
    fi
    out+="$sym_head$sym_lines"
    emitted_syms=$((emitted_syms + 1))
    if [ "$best_m" -lt "${#c_lines[@]}" ]; then
      truncated=1
      byte_trunc=1
      stopped=1
    fi
  done

  [ "$emitted_syms" -gt 0 ] || return 0
  if [ "$truncated" = 1 ]; then
    local omitted=$((total_with_hits - emitted_syms))
    if [ "$byte_trunc" = 1 ] && [ "$omitted" -gt 0 ]; then
      note="... (truncated at $max_bytes bytes; $omitted more symbol(s) omitted)"$'\n'
    elif [ "$byte_trunc" = 1 ]; then
      note="... (truncated at $max_bytes bytes)"$'\n'
    else
      note="... (truncated at $max_syms symbols; $omitted more symbol(s) omitted)"$'\n'
    fi
    out+="$note"
  fi
  printf '%s' "${out%$'\n'}"
}
