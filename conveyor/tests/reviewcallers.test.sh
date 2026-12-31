#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: ast-grep review caller dossier (reviewcallers(), lib/callers.sh) and review() integration.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Helper: create a git repo in $T/$CASE/w with an initial commit.
rc_init() {
  local w=$T/$CASE/w
  rm -rf "$w"
  mkdir -p "$w"
  git init -q "$w" || fail "cannot init repo"
  git -C "$w" config user.email "test@example.com"
  git -C "$w" config user.name "Test"
}

# Helper: point XDG_DATA_HOME at a temp link to the real board-venv ast-grep so sgbindir() -> bin/ast-grep works
# inside conveyor.test.sh's hermetic HOME.
rc_sg_xdg() {
  local sg=${BOARDPY%/*}/ast-grep xdg=$T/$CASE/xdg
  [ -x "$sg" ] || sg=$(command -v ast-grep 2>/dev/null) || fail "ast-grep binary not available for reviewcallers tests"
  mkdir -p "$xdg/conveyor/board-venv/bin"
  ln -sf "$sg" "$xdg/conveyor/board-venv/bin/ast-grep"
  printf '%s' "$xdg"
}

# Helper: load callers.sh in a subshell with real sgbindir() pointing at the repo's bin/ast-grep.
rc_run() { # <worktree> [extra shell snippet before calling reviewcallers]
  local w=$1 extra=${2:-} xdg
  xdg=$(rc_sg_xdg)
  (
    HERE=$SRC CODE=$SRC
    export XDG_DATA_HOME=$xdg
    . "$SRC/lib/agy.sh"
    . "$SRC/lib/testmap.sh"
    . "$SRC/lib/callers.sh"
    eval "$extra"
    reviewcallers "$w"
  )
}

# Bug it catches: deleted and renamed declarations were skipped because brieffunctions() ignores - lines,
# or a call that moved into a deleted declaration's old line number was wrongly excluded as the declaration itself.
t_callersdelren() {
  local w=$T/$CASE/w out
  rc_init
  cat > "$w/mod.js" <<'EOF'
export function dropOld(x) {
  return x + 1;
}
export function oldName(y) {
  return y * 2;
}
EOF
  cat > "$w/use.js" <<'EOF'
import { dropOld, oldName } from './mod.js';
export function caller() {
  // dropOld(0)
  const s = "oldName(0)";
  return dropOld(1) + oldName(2);
}
EOF
  git -C "$w" add . && git -C "$w" commit -qm base || fail "commit base"

  cat > "$w/mod.js" <<'EOF'
export function newName(y) {
  return y * 2;
}
EOF
  git -C "$w" add mod.js || fail "stage mod.js"

  out=$(rc_run "$w") || fail "reviewcallers failed"
  [[ $out == *'## Callers of changed declarations'* ]] || fail "missing dossier heading: $out"
  [[ $out == *'- `dropOld` (deleted, showing 1 of 1):'* ]] || fail "missing deleted dropOld count: $out"
  [[ $out == *'- `oldName` (renamed, showing 1 of 1):'* ]] || fail "missing renamed oldName count: $out"
  [[ $out == *'use.js:5: return dropOld(1) + oldName(2);'* ]] || fail "missing caller line: $out"
  [[ $out != *'use.js:3:'* && $out != *'use.js:4:'* ]] || fail "matched comment or string literal: $out"
  [[ $out != *'mod.js:1:'* ]] || fail "matched +-side declaration line: $out"

  # Call moved into a deleted declaration's old line number (line 1) must still be reported.
  cat > "$w/mod.js" <<'EOF'
dropOld(99);
export function newName(y) {
  return y * 2;
}
EOF
  git -C "$w" add mod.js || fail "stage mod.js line 1 call"
  out=$(rc_run "$w") || fail "reviewcallers failed on line 1 call"
  [[ $out == *'mod.js:1: dropOld(99);'* ]] || fail "wrongly excluded call on deleted decl old line 1: $out"
}

# Bug it catches: member calls (obj.fn(), this.fn(), self.fn()) and Bash command calls were missed,
# or member calls were not labeled as possible candidates.
t_callersmemberbash() {
  local w=$T/$CASE/w out
  rc_init
  cat > "$w/worker.py" <<'EOF'
class Worker:
    def process(self, item):
        return item

    def run_all(self, items):
        return [self.process(x) for x in items]
EOF
  cat > "$w/pyuse.py" <<'EOF'
from worker import Worker
w = Worker()
w.process("ok")
# w.process("comment")
EOF
  cat > "$w/helper.sh" <<'EOF'
sync_items() {
  echo old
}
EOF
  cat > "$w/run.sh" <<'EOF'
# sync_items comment
sync_items arg1
EOF
  git -C "$w" add . && git -C "$w" commit -qm base || fail "commit base"

  cat > "$w/worker.py" <<'EOF'
class Worker:
    def process(self, item, extra=None):
        return item

    def run_all(self, items):
        return [self.process(x) for x in items]
EOF
  cat > "$w/helper.sh" <<'EOF'
sync_items() {
  echo new
}
EOF
  git -C "$w" add worker.py helper.sh || fail "stage changes"

  out=$(rc_run "$w") || fail "reviewcallers failed"
  [[ $out == *'member calls are possible candidates'* ]] || fail "missing possible-candidates note: $out"
  [[ $out == *'- `process` (changed, showing 2 of 2; possible candidates):'* ]] || fail "wrong process header: $out"
  [[ $out == *'worker.py:6: return [self.process(x) for x in items]'* ]] || fail "missing self.process match: $out"
  [[ $out == *'pyuse.py:3: w.process("ok")'* ]] || fail "missing w.process match: $out"
  [[ $out != *'pyuse.py:4:'* && $out != *'worker.py:2:'* ]] || fail "matched comment or def line in Python: $out"
  [[ $out == *'- `sync_items` (changed, showing 1 of 1):'* ]] || fail "wrong sync_items header: $out"
  [[ $out == *'run.sh:2: sync_items arg1'* ]] || fail "missing Bash caller: $out"
  [[ $out != *'run.sh:1:'* && $out != *'helper.sh:1:'* ]] || fail "matched comment or def line in Bash: $out"
}

# Bug it catches: alphabetically earlier unrelated obj.save() calls crowded out same-file and
# defining-module/class callers under the 8-match cap, or M of N lied about the total match count.
t_callersrank() {
  local w=$T/$CASE/w out i
  rc_init
  cat > "$w/billing.js" <<'EOF'
export class Ledger {
  saveRecord(rec) {
    return rec;
  }
  flush() {
    return this.saveRecord({});
  }
}
EOF
  # 8 alphabetically earlier unrelated files calling .saveRecord()
  for i in a1 a2 a3 a4 a5 a6 a7 a8; do
    printf 'other.saveRecord(%s);\n' "$i" > "$w/${i}_unrelated.js"
  done
  # Late-alphabetically files referencing the defining stem (billing) or enclosing class (Ledger)
  cat > "$w/z_by_stem.js" <<'EOF'
import * as billing from './billing.js';
billing.svc.saveRecord(1);
EOF
  cat > "$w/z_by_class.js" <<'EOF'
const x = new Ledger();
x.saveRecord(2);
EOF
  git -C "$w" add . && git -C "$w" commit -qm base || fail "commit base"

  cat > "$w/billing.js" <<'EOF'
export class Ledger {
  saveRecord(rec, opts) {
    return rec;
  }
  flush() {
    return this.saveRecord({});
  }
}
EOF
  git -C "$w" add billing.js || fail "stage billing.js"

  out=$(rc_run "$w") || fail "reviewcallers failed"
  # Total matches: 1 same-file + 2 Tier-1 + 8 Tier-2 = 11; showing 8 of 11.
  [[ $out == *'- `saveRecord` (changed, showing 8 of 11; possible candidates):'* ]] || fail "wrong ranked header/count: $out"
  [[ $out == *'billing.js:6: return this.saveRecord({});'* ]] || fail "same-file caller dropped: $out"
  [[ $out == *'z_by_stem.js:2: billing.svc.saveRecord(1);'* ]] || fail "stem-affinity caller dropped: $out"
  [[ $out == *'z_by_class.js:2: x.saveRecord(2);'* ]] || fail "class-affinity caller dropped: $out"
  # Same-file must appear before stem/class, which must appear before unrelated Tier-2.
  local pos_self pos_stem pos_class pos_tier2
  pos_self=$(grep -n 'billing.js:6:' <<<"$out" | cut -d: -f1)
  pos_stem=$(grep -n 'z_by_stem.js:2:' <<<"$out" | cut -d: -f1)
  pos_class=$(grep -n 'z_by_class.js:2:' <<<"$out" | cut -d: -f1)
  pos_tier2=$(grep -n 'a1_unrelated.js:1:' <<<"$out" | cut -d: -f1)
  [ -n "$pos_self" ] && [ -n "$pos_stem" ] && [ -n "$pos_class" ] && [ -n "$pos_tier2" ] &&
    [ "$pos_self" -lt "$pos_stem" ] && [ "$pos_class" -lt "$pos_tier2" ] ||
    fail "wrong Tier-1/Tier-2 order: $out"
}

# Bug it catches: generic/short names (main, init, run, get, set, <3 chars) wasted dossier slots,
# output exceeded 1536 bytes, or truncation reported dishonest M of N counts.
t_callerscap() {
  local w=$T/$CASE/w out i bytes
  rc_init
  cat > "$w/fns.js" <<'EOF'
export function main() {}
export function init() {}
export function run() {}
export function get() {}
export function set() {}
export function ab() {}
EOF
  for i in 1 2 3 4 5 6 7 8 9; do
    printf 'export function longSymbolNameNumber_%d(arg1, arg2, arg3) { return arg1; }\n' "$i" >> "$w/fns.js"
  done
  cat > "$w/use.js" <<'EOF'
main(); init(); run(); get(); set(); ab();
EOF
  for i in 1 2 3 4 5 6 7 8 9; do
    printf 'longSymbolNameNumber_%d("very_long_argument_value_padding_1234567890_abcdefghijklmnopqrstuvwxyz", 1, 2);\n' "$i" >> "$w/use.js"
    printf 'longSymbolNameNumber_%d("second_very_long_argument_value_padding_1234567890_abcdefghijklmnopqrstuvwxyz", 3, 4);\n' "$i" >> "$w/use.js"
    printf 'longSymbolNameNumber_%d("third_very_long_argument_value_padding_1234567890_abcdefghijklmnopqrstuvwxyz", 5, 6);\n' "$i" >> "$w/use.js"
  done
  git -C "$w" add . && git -C "$w" commit -qm base || fail "commit base"

  cat > "$w/fns.js" <<'EOF'
export function main(a) {}
export function init(a) {}
export function run(a) {}
export function get(a) {}
export function set(a) {}
export function ab(a) {}
EOF
  for i in 1 2 3 4 5 6 7 8 9; do
    printf 'export function longSymbolNameNumber_%d(arg1, arg2, arg3, extra) { return arg1; }\n' "$i" >> "$w/fns.js"
  done
  git -C "$w" add fns.js || fail "stage fns.js"

  out=$(rc_run "$w") || fail "reviewcallers failed"
  bytes=$(LC_ALL=C printf '%s' "$out" | wc -c | tr -d ' ')
  [ "$bytes" -gt 0 ] && [ "$bytes" -le 1536 ] || fail "dossier byte size $bytes outside (0, 1536]: $out"
  [[ $out == *'truncated at 1536 bytes'* ]] || fail "missing truncation note at $bytes bytes: $out"
  for g in main init run get set ab; do
    [[ $out != *"- \`$g\`"* ]] || fail "generic/short symbol $g leaked into dossier: $out"
  done
  # Every emitted symbol header must honestly report showing M of N where M equals actual bullet count.
  awk '
    /^- `/ {
      if (in_sym && actual != claimed) { print "mismatch: " sym " claimed=" claimed " actual=" actual; bad = 1 }
      in_sym = 1; sym = $0; actual = 0
      match($0, /showing [0-9]+ of [0-9]+/)
      s = substr($0, RSTART + 8, RLENGTH - 8)
      split(s, a, " of "); claimed = a[1] + 0; total = a[2] + 0
      if (claimed > total || claimed > 8 || claimed < 1) { print "invalid count: " $0; bad = 1 }
      next
    }
    in_sym && /^  - / { actual++; next }
    in_sym {
      if (actual != claimed) { print "mismatch: " sym " claimed=" claimed " actual=" actual; bad = 1 }
      in_sym = 0
    }
    END {
      if (in_sym && actual != claimed) { print "mismatch: " sym " claimed=" claimed " actual=" actual; bad = 1 }
      exit bad
    }
  ' <<<"$out" || fail "dishonest M of N counts in dossier: $out"
}

# Bug it catches: missing/failing ast-grep or a diff with no declarations failed or polluted the review brief.
t_callersgraceful() {
  local w=$T/$CASE/w out
  rc_init
  printf 'export function alpha(x) { return x; }\n' > "$w/a.js"
  printf 'alpha(1);\n' > "$w/b.js"
  git -C "$w" add . && git -C "$w" commit -qm base || fail "commit base"

  # 1. Diff touches no declarations (comment only) -> empty output, exit 0.
  printf 'export function alpha(x) { return x; }\n// harmless comment\n' > "$w/a.js"
  git -C "$w" add a.js || fail "stage comment"
  out=$(rc_run "$w") || fail "comment-only diff exited non-zero"
  [ -z "$out" ] || fail "comment-only diff emitted dossier: $out"

  # 2. Diff changes declaration, but briefsgbin() fails -> empty output, exit 0.
  printf 'export function alpha(x, y) { return x; }\n' > "$w/a.js"
  git -C "$w" add a.js || fail "stage decl change"
  out=$(rc_run "$w" 'briefsgbin() { return 1; }') || fail "missing ast-grep exited non-zero"
  [ -z "$out" ] || fail "missing ast-grep emitted dossier: $out"

  # 3. Diff changes declaration, but briefsg() returns error -> empty output, exit 0.
  out=$(rc_run "$w" 'briefsg() { return 1; }') || fail "failing briefsg exited non-zero"
  [ -z "$out" ] || fail "failing briefsg emitted dossier: $out"
}

# Bug it catches: review() failed to attach the dossier for all CLIs, broke rulesfirst() prefix caching,
# ran it on CONFIRM instructions, or changed reviewseen()'s cseen hash.
t_callersreview() {
  local w=$T/$CASE/w seen_before seen_after br_diff br_confirm p_with p_without
  rc_init
  printf 'export function targetCall(x) { return x; }\n' > "$w/t.js"
  printf 'targetCall(1);\n' > "$w/u.js"
  git -C "$w" add . && git -C "$w" commit -qm base || fail "commit base"

  printf 'export function targetCall(x, y) { return x + y; }\n' > "$w/t.js"
  git -C "$w" add t.js || fail "stage t.js"

  # Verify reviewseen() output and hash are identical before/after sourcing callers.sh / review.sh,
  # with XDG_DATA_HOME pointing at ast-grep so a leak into reviewseen() cannot hide behind briefsgbin().
  local cli xdg
  xdg=$(rc_sg_xdg)
  seen_before=$(
    . "$SRC/lib/portable.sh" && . "$SRC/lib/issueform.sh"
    eval "$(sed -n "/^REUSEREVIEW='/,/'\$/p; /^ASSUMEDREVIEW='/,/'\$/p; /^DONEWHENREVIEW='/,/'\$/p; /^CAUSEREVIEW='/,/'\$/p" "$SRC/lib/prompts.sh")"
    eval "$(sed -n '/^reviewseen() {/,/^}/p' "$SRC/lib/card.sh")"
    trailerview() { :; }
    reviewseen "$w" proof
  )
  seen_after=$(
    HERE=$SRC CODE=$SRC TRYFOLD=''
    export XDG_DATA_HOME=$xdg
    . "$SRC/lib/portable.sh" && . "$SRC/lib/issueform.sh"
    eval "$(sed -n "/^REUSEREVIEW='/,/'\$/p; /^ASSUMEDREVIEW='/,/'\$/p; /^DONEWHENREVIEW='/,/'\$/p; /^CAUSEREVIEW='/,/'\$/p" "$SRC/lib/prompts.sh")"
    eval "$(sed -n '/^reviewseen() {/,/^}/p' "$SRC/lib/card.sh")"
    . "$SRC/lib/agy.sh"
    . "$SRC/lib/review.sh"
    trailerview() { :; }
    reviewseen "$w" proof
  )
  [ "$(git -C "$w" hash-object --stdin <<<"$seen_before")" = "$(git -C "$w" hash-object --stdin <<<"$seen_after")" ] ||
    fail "reviewseen() cseen hash changed"

  local jqget_def
  jqget_def=$(sed -n '/^jqget() {/,/^}/p' "$SRC/lib/control.sh")
  # Verify review() passes dossier to all 4 CLIs and preserves rulesfirst() prefix, and skips CONFIRM.
  local base_brief=$'# Rules\n\nKEEP_PREFIX\n\nConveyor card w. Issue text'
  for cli in claude codex opencode antigravity; do
    br_diff=$(
      HERE=$SRC CODE=$SRC TRYFOLD=''
      export XDG_DATA_HOME=$xdg
      REVIEW='REVIEW_INS' REVIEWOFF='REVIEWOFF_INS' FIXREVIEW='FIX_INS' CONFIRM='CONFIRM_INS'
      # review() calls cxacct_norm (claudelast.sh) and acctsidecar_write/acctstate_sig (accounts.sh, using portable.sh).
      . "$SRC/lib/portable.sh"
      . "$SRC/lib/claudelast.sh"
      . "$SRC/lib/accounts.sh"
      . "$SRC/lib/agy.sh"
      . "$SRC/lib/review.sh"
      eval "$jqget_def"
      newtexts() { :; }
      seat() { printf '{"model":"m","effort":"low","agent":"%s"}\n' "$cli"; }
      seatwait() { :; }
      trustreview() { :; }
      donotraise() { :; }
      codexmodel() { echo "$1"; }
      apitries() { printf '%s' "$6"; }
      review "$w" "$base_brief" "$REVIEW"
    ) || fail "review() failed for $cli: $br_diff"
    [[ $br_diff == *'## Callers of changed declarations'* && $br_diff == *'u.js:1: targetCall(1);'* ]] ||
      fail "review() for $cli missing caller dossier: $br_diff"

    p_with=$(TRYFOLD=''; . "$SRC/lib/review.sh"; rulesfirst "$w" "REVIEW_INS" "$br_diff")
    p_without=$(TRYFOLD=''; . "$SRC/lib/review.sh"; rulesfirst "$w" "REVIEW_INS" "$base_brief")
    [[ ${p_with%%Conveyor card w. *} == "${p_without%%Conveyor card w. *}" ]] ||
      fail "rulesfirst() prefix changed for $cli"
  done

  br_confirm=$(
    HERE=$SRC CODE=$SRC TRYFOLD=''
    export XDG_DATA_HOME=$xdg
    REVIEW='REVIEW_INS' REVIEWOFF='REVIEWOFF_INS' FIXREVIEW='FIX_INS' CONFIRM='CONFIRM_INS'
    . "$SRC/lib/agy.sh"
    . "$SRC/lib/review.sh"
    eval "$jqget_def"
    newtexts() { :; }
    seat() { printf '{"model":"m","effort":"low","agent":"claude"}\n'; }
    seatwait() { :; }
    trustreview() { :; }
    donotraise() { :; }
    apitries() { printf '%s' "$6"; }
    review "$w" "$base_brief" "$CONFIRM"
  ) || fail "review() CONFIRM failed: $br_confirm"
  [[ $br_confirm != *'## Callers of changed declarations'* ]] || fail "CONFIRM review wrongly received dossier: $br_confirm"
}

# Bug it catches: body-only hunk-header hints lost their defining file and enclosing class (dropping same-file and
# affiliated callers behind unrelated matches), and tab-indented/tab-containing callers lost source text after the tab.
t_callersbodytab() {
  local w=$T/$CASE/w out i
  rc_init
  cat > "$w/billing.go" <<'EOF'
package p

type Ledger struct{}

func (l *Ledger) SaveRecord(rec int) int {
	a := rec + 1
	b := a + 1
	c := b + 1
	d := c + 1
	return d
}

func (l *Ledger) Flush() int {
	return l.SaveRecord(1)
}
EOF
  for i in a1 a2 a3 a4 a5 a6 a7 a8; do
    printf 'package p\nfunc u_%s(x interface{ SaveRecord(int) int }) {\n\tx.SaveRecord(1)\n}\n' "$i" > "$w/${i}_unrelated.go"
  done
  printf 'package p\nfunc zUse(l *Ledger) {\n\tl.SaveRecord(2)\t// class\n}\n' > "$w/z_class.go"
  git -C "$w" add . && git -C "$w" commit -qm base || fail "commit base"

  # Edit only the body deep inside SaveRecord so the @@ hunk header carries the receiver method declaration.
  cat > "$w/billing.go" <<'EOF'
package p

type Ledger struct{}

func (l *Ledger) SaveRecord(rec int) int {
	a := rec + 1
	b := a + 1
	c := b + 1
	d := c + 2
	return d
}

func (l *Ledger) Flush() int {
	return l.SaveRecord(1)
}
EOF
  git -C "$w" add billing.go || fail "stage billing.go"

  out=$(rc_run "$w") || fail "reviewcallers failed"
  # 1 same-file + 1 class-affinity + 8 unrelated = 10; showing 8 of 10.
  [[ $out == *'- `SaveRecord` (changed, showing 8 of 10; possible candidates):'* ]] || fail "wrong body-only header/count: $out"
  [[ $out == *'billing.go:14: return l.SaveRecord(1)'* ]] || fail "same-file caller dropped or tab text stripped: $out"
  [[ $out == *'z_class.go:3: l.SaveRecord(2) // class'* ]] || fail "class-affinity caller dropped or internal tab text stripped: $out"
}

# Bug it catches: hitting the 8-symbol cap under 1536 bytes falsely said "truncated at 1536 bytes".
t_callerssymcap() {
  local w=$T/$CASE/w out i bytes
  rc_init
  : > "$w/s.js"
  : > "$w/u.js"
  for i in 1 2 3 4 5 6 7 8 9; do
    printf 'export function fn%d(x) { return x; }\n' "$i" >> "$w/s.js"
    printf 'fn%d(1);\n' "$i" >> "$w/u.js"
  done
  git -C "$w" add . && git -C "$w" commit -qm base || fail "commit base"

  : > "$w/s.js"
  for i in 1 2 3 4 5 6 7 8 9; do
    printf 'export function fn%d(x, y) { return x; }\n' "$i" >> "$w/s.js"
  done
  git -C "$w" add s.js || fail "stage s.js"

  out=$(rc_run "$w") || fail "reviewcallers failed"
  bytes=$(LC_ALL=C printf '%s' "$out" | wc -c | tr -d ' ')
  [ "$bytes" -lt 1536 ] || fail "expected under 1536 bytes, got $bytes: $out"
  [[ $out == *'truncated at 8 symbols; 1 more symbol(s) omitted'* ]] || fail "wrong symbol-cap truncation note: $out"
  [[ $out != *'truncated at 1536 bytes'* ]] || fail "falsely blamed byte cap under 1536 bytes: $out"
}

# Bug it catches: combined rules failed to filter to present languages, dropped a cross-language caller or second
# symbol on the same line, truncated hyphenated bash names via ruleId splitting, or scanned *.min.js / *.min.css bundles.
t_callerscombined() {
  local w=$T/$CASE/w real_sg wrap=$T/$CASE/sgwrap log=$T/$CASE/sg.log out ids files
  real_sg=${BOARDPY%/*}/ast-grep
  [ -x "$real_sg" ] || real_sg=$(command -v ast-grep 2>/dev/null) || fail "ast-grep binary not available"
  rc_init
  cat > "$w/mod.js" <<'EOF'
export function firstFn(x) { return x; }
export function secondFn(x) { return x; }
EOF
  cat > "$w/use.js" <<'EOF'
// firstFn(0)
const s = "secondFn(0)";
firstFn(1) + secondFn(2);
obj.firstFn(3) + obj.secondFn(4);
EOF
  cat > "$w/cross.py" <<'EOF'
svc.firstFn(5)
secondFn(6)
EOF
  printf 'firstFn(7); obj.secondFn(8);\n' > "$w/bundle.min.js"
  printf '/* firstFn secondFn */\n' > "$w/style.min.css"
  printf 'firstFn(9)\n' > "$w/notes.md"
  printf 'firstFn(10)\n' > "$w/notes.txt"
  git -C "$w" add . && git -C "$w" commit -qm base || fail "commit base"

  cat > "$w/mod.js" <<'EOF'
export function firstFn(x, y) { return x + y; }
export function secondFn(x, y) { return x + y; }
EOF
  git -C "$w" add mod.js || fail "stage mod.js"

  cat > "$wrap" <<EOF
#!/usr/bin/env bash
rule=''
while [ \$# -gt 0 ]; do
  case \$1 in
    --rule) rule=\$2; shift 2 ;;
    --) shift; break ;;
    *) shift ;;
  esac
done
grep '^id: ' "\$rule" | sed 's/^id: //' | LC_ALL=C sort >> "$log.ids"
printf '%s\n' "\$@" | LC_ALL=C sort >> "$log.files"
exec "$real_sg" scan --rule "\$rule" --json=stream --inspect entity -- "\$@"
EOF
  chmod +x "$wrap"
  : > "$log.ids"; : > "$log.files"

  out=$(rc_run "$w" "briefsgbin() { printf '%s\n' '$wrap'; }") || fail "reviewcallers failed"
  ids=$(tr '\n' ' ' < "$log.ids")
  [ "$ids" = "call-javascript call-python def-javascript def-python mcall-javascript mcall-python " ] ||
    fail "expected combined rules only for javascript and python, got: $ids"
  files=$(tr '\n' ' ' < "$log.files")
  [ "$files" = "cross.py mod.js use.js " ] ||
    fail "expected only mapped non-minified source files passed to ast-grep, got: $files"
  [[ $out == *'- `firstFn` (changed, showing 3 of 3; possible candidates):'* ]] || fail "wrong firstFn callers: $out"
  [[ $out == *'- `secondFn` (changed, showing 3 of 3; possible candidates):'* ]] || fail "wrong secondFn callers: $out"
  [[ $out == *'use.js:3: firstFn(1) + secondFn(2);'* && $out == *'use.js:4: obj.firstFn(3) + obj.secondFn(4);'* ]] ||
    fail "missed same-line direct or member calls: $out"
  [[ $out == *'cross.py:1: svc.firstFn(5)'* && $out == *'cross.py:2: secondFn(6)'* ]] ||
    fail "missed cross-language callers: $out"
  [[ $out != *'bundle.min.js'* && $out != *'style.min.css'* && $out != *'notes.md'* && $out != *'notes.txt'* ]] ||
    fail "minified or non-source file leaked into dossier: $out"
  [[ $out != *'use.js:1:'* && $out != *'use.js:2:'* ]] || fail "matched comment or string literal: $out"

  # Direct briefsg() check: hyphenated bash symbol names survive exact $NAME recovery without ruleId splitting.
  printf 'alpha-one() { :; }\nbeta-two() { :; }\nalpha-one; beta-two\n' > "$w/h.sh"
  out=$(
    HERE=$SRC CODE=$SRC
    export XDG_DATA_HOME=$(rc_sg_xdg)
    . "$SRC/lib/agy.sh"; . "$SRC/lib/testmap.sh"; . "$SRC/lib/callers.sh"
    briefsg --member "$w" $'h.sh:1:alpha-one() { :; }\nh.sh:2:beta-two() { :; }\nh.sh:3:alpha-one; beta-two' alpha-one beta-two
  ) || fail "briefsg failed on hyphenated bash names: $out"
  grep -Fq $'alpha-one\tcall\tbash\th.sh:3:alpha-one; beta-two' <<<"$out" &&
    grep -Fq $'beta-two\tcall\tbash\th.sh:3:alpha-one; beta-two' <<<"$out" ||
    fail "hyphenated bash symbol names were not recovered exactly: $out"
}
