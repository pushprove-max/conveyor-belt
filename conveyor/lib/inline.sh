# SPDX-License-Identifier: Apache-2.0
# Tests inside product files (#140): inlinekinds(), INLINEMARKS and inlinesplit(). Sourced by lib/bugproof.sh.
# The pack's tests.inline (the schema's default kinds, with the pack's added; one of the same name replaces the
# default's). Of the staged change's added or changed files against <base> (default HEAD, in index <index> when given)
# that are not test files (testpaths()), each that a kind's files match, as <path> NUL <kind json> NUL. Fails when the
# pack or diff cannot be read.
inlinekinds() { # <worktree> [<base>] [<index>]
  local t a=(-C "$1" -c core.quotePath=false diff --cached --name-only --no-renames --diff-filter=AM -z "${2:-HEAD}" --)
  packget tests.inline t || return 1
  { if [ -n "${3:-}" ]; then GIT_INDEX_FILE=$3 git "${a[@]}"; else git "${a[@]}"; fi; } | testpaths -vz \
    | jq -jRs --argjson t "$t" --argjson d "$(jq -c '.properties.tests.properties.inline.default' <<<"$SCHEMA_T")" "$GLOBRX"'
      ($d + $t) as $k | split("\u0000")[] | select(. != "") as $f
      | first($k[] | (.files | globsrx) as $r | select($f | test($r))) | ($f, tojson) | . + "\u0000"'
}
# Each line of a file (stdin) as T (in a test block of the kind IS, IE, IH: start, end and has), N (not in one) or S (in
# one, and holding code outside it: before its start or after its end); with ITEXT set, prints each line's test-block
# text instead (multiple blocks on a line joined with \001). A block starts at IS's match; with IE "braces" it ends
# where the brackets opened after the start close, or at a ; before any opens; else it ends at IE's match. A block none
# of whose lines match IH (when set) is no test. With "braces", a bracket or ; inside a string ("...", its escapes kept,
# over more than one line too), a character literal ('}', '\u{7d}'), a // comment or a /* */ comment (nested ones too,
# over more than one line, a quote in it opening no string) is not counted: assert_eq!(f(), "}"); does not close the
# block (R337). A raw string (r"...", r#"..."#, br"...") ends only at a quote followed by as many # as it opened with; a
# backslash in it escapes nothing: r"\" is one whole string.
# shellcheck disable=SC2016 # awk's own $0 and fields
INLINEMARKS='BEGIN { s = ENVIRON["IS"]; e = ENVIRON["IE"]; h = ENVIRON["IH"]; br = (e == "braces"); ot = (ENVIRON["ITEXT"] != "") }
function shut(last, tail, en,   i, u, t, ok) {
  ok = (h == "")
  for (i = b; i <= last; i++) {
    u[i] = (i == b && i == last) ? substr(ln[i], sb, en - sb + 1) : (i == b ? substr(ln[i], sb) : (i == last ? substr(ln[i], 1, en) : ln[i]))
    if (!ok && u[i] ~ h) ok = 1
  }
  t = ok ? "T" : "N"
  for (i = b; i <= last; i++) {
    if (c[i] == "N") c[i] = t
    if (t == "T") tx[i] = (i in tx) ? tx[i] "\001" u[i] : u[i]
  }
  if (t == "T") {
    if (lead[b]) c[b] = "S"
    if (tail) c[last] = "S"
  }
  inb = 0
}
{ ln[NR] = $0; c[NR] = "N"; pos = 1; nlen = length($0); hascode = 0
  while (pos <= nlen) {
    if (!inb) {
      seg = substr($0, pos)
      if (!match(seg, s)) break
      b = NR; sb = pos + RSTART - 1; d = 0; op = 0; q = 0; rq = 0; cm = 0
      lead[b] = hascode || (substr(seg, 1, RSTART - 1) ~ /[^[:space:]]/)
      inb = 1; pos = sb + RLENGTH
    }
    rest = substr($0, pos)
    if (br) {
      closed = 0
      for (i = 1; i <= length(rest); i++) {
        ch = substr(rest, i, 1)
        if (rq) { if (ch == "\"" && substr(rest, i + 1, rh) == hs) { rq = 0; i += rh } continue }
        if (q) { if (ch == "\\") i++; else if (ch == "\"") q = 0; continue }
        if (cm) { if (ch == "/" && substr(rest, i + 1, 1) == "*") { cm++; i++ } else if (ch == "*" && substr(rest, i + 1, 1) == "/") { cm--; i++ } continue }
        if (ch == "/" && substr(rest, i + 1, 1) == "*") { cm = 1; i++; continue }
        if (ch == "r") {
          p1 = (pos + i - 2 >= 1) ? substr($0, pos + i - 2, 1) : ""
          p2 = (pos + i - 3 >= 1) ? substr($0, pos + i - 3, 2) : p1
          if ((p1 !~ /[A-Za-z0-9_]/ || p2 ~ /^[^A-Za-z0-9_]?b$/) && match(substr(rest, i + 1), /^#*"/)) {
            rq = 1; rh = RLENGTH - 1; hs = substr(rest, i + 1, rh); i += RLENGTH; continue }
        }
        if (ch == "\"") { q = 1; continue }
        if (ch == "/" && substr(rest, i + 1, 1) == "/") break
        if (ch == "\047" && substr(rest, i + 1, 1) == "\\" && (j = index(substr(rest, i + 3), "\047"))) { i += j + 2; continue }
        if (ch == "\047" && substr(rest, i + 2, 1) == "\047") { i += 2; continue }
        if (ch == "{") { d++; op = 1 } else if (ch == "}") d--
        if ((op && d <= 0) || (ch == ";" && !op)) {
          en = pos + i - 1; t = substr($0, en + 1); closed = 1
          if (t !~ /[^[:space:]]/ || t ~ /^[[:space:]]*\/\//) { shut(NR, 0, en); pos = nlen + 1; break }
          gap = match(t, s) ? (substr(t, 1, RSTART - 1) ~ /[^[:space:]]/) : 1
          shut(NR, gap, en); pos = en + 1; if (gap) hascode = 1; break
        }
      }
      if (!closed) break
    } else if (match(rest, e)) {
      en = pos + RSTART + RLENGTH - 2; t = substr($0, en + 1)
      if (t !~ /[^[:space:]]/) { shut(NR, 0, en); break }
      gap = match(t, s) ? (substr(t, 1, RSTART - 1) ~ /[^[:space:]]/) : 1
      shut(NR, gap, en); pos = en + 1; if (gap) hascode = 1
    } else break
  }
}
END {
  if (inb) shut(NR, 0, length(ln[NR]))
  if (ot) { for (i = 1; i <= NR; i++) if (i in tx) print tx[i] }
  else { for (i = 1; i <= NR; i++) print c[i] }
}'
# The staged file <path> of <worktree> with the fix taken out. Each line of main's file (HEAD, or <base>) and of the
# staged one (or index <index>) is marked (INLINEMARKS, by <kind json>). The fix is the diff of main's code lines (N)
# to the staged code lines; the staged file with that diff undone keeps the change's test lines and none of its code.
# Exit 0 when the change adds, changes or removes a test line (T), printing that file (unless the 6th arg is check);
# 1 when it changes none; 2 when a file, kind or scan fails (printing why on stderr); 3, printing nothing, when a line
# it changes is shared by a test block and code (S): the fix cannot be taken out alone. With the 6th arg check, a shared
# line whose test-block text (ITEXT) is unchanged between old and staged counts as 1 (no changed test).
inlinesplit() { # <worktree> <path> <kind json> [<base>] [<index>] [check]
  local w=$1 f=$2 base=${4:-HEAD} idx=${5:-} mode=${6:-} d k=() rc
  mapfile -d '' -t k < <(jq -j '.start, .end, (.has // "") | . + "\u0000"' <<<"$3") && [ ${#k[@]} = 3 ] && d=$(mktemp -d) \
    || { echo "inlinesplit: $f: could not read tests.inline kind" >&2; return 2; }
  { git -C "$w" show "$base:$f" 2>/dev/null || :; } > "$d/old" \
    || { rm -rf "$d"; echo "inlinesplit: $f: could not write base file" >&2; return 2; }
  if [ -n "$idx" ]; then GIT_INDEX_FILE=$idx git -C "$w" show ":$f"; else git -C "$w" show ":$f"; fi > "$d/new" \
    || { rm -rf "$d"; echo "inlinesplit: $f: could not read staged file" >&2; return 2; }
  IS=${k[0]} IE=${k[1]} IH=${k[2]} awk "$INLINEMARKS" < "$d/old" > "$d/old.m" \
    && IS=${k[0]} IE=${k[1]} IH=${k[2]} awk "$INLINEMARKS" < "$d/new" > "$d/new.m" \
    || { rm -rf "$d"; echo "inlinesplit: $f: could not scan inline test blocks" >&2; return 2; }
  # Which kinds of line the change touches: a test line it adds, changes or removes, or a shared line.
  # A diff --no-index exits 1 when the files differ: only a higher exit is an error.
  { git diff --no-index --no-color --no-ext-diff -U"$(( $(wc -l < "$d/old") + $(wc -l < "$d/new") + 1 ))" -- "$d/old" "$d/new"; [ $? -le 1 ]; } > "$d/diff" \
    || { rm -rf "$d"; echo "inlinesplit: $f: could not diff base and staged files" >&2; return 2; }
  awk 'FILENAME == ARGV[1] { o[FNR] = $0; next } FILENAME == ARGV[2] { n[FNR] = $0; next }
    /^@@/ { h = 1; next } !h || /^\\/ { next }
    { t = substr($0, 1, 1) } t == " " { oi++; ni++ }
    t == "-" { oi++; if (o[oi] == "S") sh = 1; else if (o[oi] == "T") nt++ }
    t == "+" { ni++; if (n[ni] == "S") sh = 1; else if (n[ni] == "T") nt++ }
    END { exit sh ? 3 : nt ? 0 : 1 }' "$d/old.m" "$d/new.m" "$d/diff"
  rc=$?
  case $rc in
    0|1|3) ;;
    *) rm -rf "$d"; echo "inlinesplit: $f: could not classify inline test changes" >&2; return 2 ;;
  esac
  if [ "$mode" = check ]; then
    if [ $rc = 3 ]; then
      if IS=${k[0]} IE=${k[1]} IH=${k[2]} ITEXT=1 awk "$INLINEMARKS" < "$d/old" > "$d/old.t" \
        && IS=${k[0]} IE=${k[1]} IH=${k[2]} ITEXT=1 awk "$INLINEMARKS" < "$d/new" > "$d/new.t"; then
        ! cmp -s "$d/old.t" "$d/new.t" || rc=1
      else
        echo "inlinesplit: $f: could not compare inline test text" >&2; rc=2
      fi
    fi
    rm -rf "$d"; return $rc
  fi
  if [ $rc = 0 ]; then
    awk 'FILENAME == ARGV[1] { m[FNR] = $0; next } m[FNR] == "N"' "$d/old.m" "$d/old" > "$d/old.c"
    awk 'FILENAME == ARGV[1] { m[FNR] = $0; next } m[FNR] == "N"' "$d/new.m" "$d/new" > "$d/new.c"
    # Each hunk of the fix (-U0: staged code lines c to c+n-1 were main's lines, or main's lines go after line c when n
    # is 0) undone in the staged file, its test lines kept where they are.
    { git diff --no-index --no-color --no-ext-diff -U0 -- "$d/old.c" "$d/new.c"; [ $? -le 1 ]; } \
      | awk 'function put(x,   i) { for (i = 1; i <= on[x]; i++) print ol[x, i] }
        FILENAME == ARGV[1] { m[FNR] = $0; next } FILENAME == ARGV[2] { nl[FNR] = $0; nn = FNR; next }
        /^@@/ { split($3, p, ","); h++; hs[h] = substr(p[1], 2) + 0; hd[h] = (p[2] == "" ? 1 : p[2] + 0); next }
        h && /^-/ { ol[h, ++on[h]] = substr($0, 2) }
        END {
          for (x = 1; x <= h; x++) if (hd[x]) { for (j = hs[x]; j < hs[x] + hd[x]; j++) rep[j] = x } else ins[hs[x]] = x
          if (0 in ins) put(ins[0])
          j = 0
          for (i = 1; i <= nn; i++) {
            if (m[i] != "N") { print nl[i]; continue }
            j++
            if (j in rep) { if (!(rep[j] in done)) { done[rep[j]] = 1; put(rep[j]) } } else print nl[i]
            if (j in ins) put(ins[j])
          }
        }' "$d/new.m" "$d/new" - || { echo "inlinesplit: $f: could not separate inline tests from code" >&2; rc=2; }
  fi
  rm -rf "$d"; return $rc
}
