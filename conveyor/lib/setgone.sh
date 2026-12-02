# SPDX-License-Identifier: Apache-2.0
# The pack settings a staged change takes away, and the page lines that name one. Sourced by lib/donewhen.sh, for
# docdrift(): a setting key that another property of the schema still has (the `on` of each rule, beside
# test.rules.on) is checked by the dotted name of each property with that key.

# The properties keyed <key> that HEAD's conveyor/schema/pack.schema.json has and the index's (the one in use) has
# not, one a line: `<dotted name><TAB><item>`. The dotted name leaves out the `properties` and `items` steps
# (test.rules.on, test.rules.list.on); <item> is true when the path has an `items` step (a field of a list's item,
# which a page names by its key alone, setnamed()), else false. Fails when git cannot read either file or either is
# not JSON.
setgone() { # <worktree> <key>
  local a b q='[paths(objects) | select(length > 1 and .[-1] == $k and .[-2] == "properties")
    | {n: (map(tostring | select(. != "properties" and . != "items")) | join(".")), i: any(.[]; . == "items")}]'
  a=$(git -C "$1" show HEAD:conveyor/schema/pack.schema.json) && a=$(jq -c --arg k "$2" "$q" <<<"$a") || return 1
  b=$(git -C "$1" show :conveyor/schema/pack.schema.json) && b=$(jq -c --arg k "$2" "$q" <<<"$b") || return 1
  jq -rn --argjson a "$a" --argjson b "$b" '$a - $b | unique[] | "\(.n)\t\(.i)"'
}

# Each line of the pages (paths from <worktree>) that names the field of a list's item <dotted name>
# (test.rules.list.on), as `<page>:<line>:`: a line that names the whole dotted name, and a line that names its key as
# code (`on` or "on", as a field list or a JSON example does) in a section (heading to heading, a heading in a code
# fence left out) that names a parent of two or more steps (test.rules.list or test.rules). A name is matched as a
# whole word, as grep -w does. Fails when a page cannot be read.
setnamed() { # <worktree> <dotted name> <page>...
  local d=$1 n=$2; shift 2
  (cd "$d" && awk -v n="$n" '
    function word(l, w,   i, j) { j = 0
      while ((i = index(substr(l, j + 1), w)) > 0) { j += i
        if ((j == 1 || substr(l, j - 1, 1) !~ /[A-Za-z0-9_]/) && substr(l, j + length(w), 1) !~ /[A-Za-z0-9_]/) return 1 }
      return 0 }
    function flush(  i) { for (i = 1; i <= c; i++) if (full[i] || (sec && (index(L[i], "`" k "`") || index(L[i], "\"" k "\"")))) print f ":" N[i] ":"
      c = 0; sec = 0 }
    BEGIN { m = split(n, s, "."); k = s[m]; p = s[1]; for (i = 2; i < m; i++) { p = p "." s[i]; par[p] = 1 } }
    FNR == 1 { flush(); f = FILENAME; fence = 0 }
    /^[ \t]*```/ { fence = !fence }
    !fence && /^#+[ \t]/ { flush() }
    { L[++c] = $0; N[c] = FNR; full[c] = word($0, n); for (p in par) if (word($0, p)) sec = 1 }
    END { flush() }' "$@")
}
