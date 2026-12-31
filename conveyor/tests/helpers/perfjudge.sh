# SPDX-License-Identifier: Apache-2.0
# A judge's answer for perf-audit about app/store.py of the case's checkout (perfaudit.test.sh, perfprofile.test.sh).

perf_block() { # <pair id> <resource> <kind> <condition> <fix> <site line> <context line> <operation count>
  local site ctx
  site=$(sed -n "$6p" "$R/app/store.py") ctx=$(sed -n "$7p" "$R/app/store.py")
  cat <<EOF
FINDING: $1
RESOURCE: $2
KIND: $3
CONDITION: $4
FIX: $5
AMPLIFIER: the number of ids
COMPLEXITY: O(n) -> O(1)
INVARIANT: the rows keep their order
SITE: app/store.py:$6-$6 | load
SITE QUOTE:
$site
END QUOTE
CONTEXT: app/store.py:$7-$7 | load
CONTEXT QUOTE:
$ctx
END QUOTE
END FINDING
CARD: Fix the $3 in load
FOR: $1
## Cause
The cost grows with the ids.
## Design
Do the work once.
## Done when
- Operation count: $8
- Same result: a test compares all results and side effects of \`load\`, with their types, order and errors, before and after the fix
END CARD
EOF
}

perf_count() { # <operation> <site line> <limit>
  printf 'a test counts the %s by the code that does the work of `app/store.py:%s`: at most %s for 100 items with the fix, and more than %s without the fix' "$1" "$2" "$3" "$3"
}

# app/store.py committed: a query loop at line 4 and a linear lookup at line 7, both in load().
perf_store() {
  mkdir -p "$R/app"
  cat > "$R/app/store.py" <<'EOF'
def load(cur, ids):
    out = []
    for i in ids:
        out.append(cur.execute('SELECT v FROM t WHERE k = ?', (i,)))
    seen = []
    for i in ids:
        if i in seen:
            continue
        seen.append(i)
    return out, seen
EOF
  git -C "$R" add app && git -C "$R" commit -qm 'seed performance fixture' || fail "seed performance"
}
