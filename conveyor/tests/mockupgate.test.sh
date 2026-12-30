#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Prose paths used to block both queue actions without a stored mockup.
t_mockupgate() {
  setup "$(jq -cs '.[0].body = "See reports/ui.png" | .[1].body = "See mockup.html"' \
    <(issue 7 2026-01-01) <(issue 8 2026-01-01))"
  echo '{"noMockup":[9]}' > "$ST/control.json"
  loop control | jq -e 'has("noMockup") | not' >/dev/null || fail "control kept a retired waiver"
  loop control hold 7 8 >/dev/null || fail "could not hold the batch"
  local rc=0
  loop control release --no-mockup 7 >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "release still accepted --no-mockup"
  loop control now 8 >/dev/null || fail "HTML path blocked now"
  loop control release 7 >/dev/null || fail "PNG path blocked release"
  jq -e '.held == [] and .now == [8]' "$ST/control.json" >/dev/null || fail "wrong queue"
}

# Missing files let builders invent layouts and reviewers pass them. The prompts are the engine output.
t_mockupfailloud() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in '
    rules=$(cardrules "{}") || exit 1
    missing="*cannot read*mockup*visual spec*in the worktree*<worktree>.mockup.html*"
    [[ $rules == $missing"stop and ask the owner"*"missing mockup file"*"Name the path"*"Do not invent layout"* ]] || { echo "build/fix"; exit 2; }
    for prompt in REVIEW REVIEWOFF; do
      [[ ${!prompt} == $missing"improvised UI markup"*"report a [P1]"* ]] || { echo "$prompt"; exit 3; }
    done'
  [ "$RC" = 0 ] || fail "missing mockup rule in $(cat "$T/$CASE/run.out") (exit $RC)"
}

# An HTML path in the issue used to block the card before resume.
t_mockupopen() {
  setup "[$(issue 7 2026-01-01 | jq '.body = "See mockup.html"')]"
  fx_in '
    # The engine still loaded the refusal helper after cardopen stopped calling it.
    if declare -F mockupmissing; then exit 1; fi
    block() { echo "$4"; exit 1; }
    resumeplan() { [ -z "$mline" ] && exit 0; exit 1; }
    c=c1-7 n=7 wt=$T/$CASE/nowt br="" tip="" vrule=on rv="" sf="" ib="" inh="" mline="" go=end
    cardopen
    exit 1'
  [ "$RC" = 0 ] || fail "card did not reach resume without a mockup line: $(cat "$T/$CASE/run.out")"
}

# Mixed releases used to check cached mockup references before releasing cards.
t_mockupmixed() {
  local id
  setup "[$(issue 7 2026-01-01)]"
  echo '[{"number":7,"body":"See reports/ui.png"}]' > "$ST/issues.json"
  loop control rules foremanissues=off >/dev/null || fail "could not enable cards without issues"
  loop card 'Make f cheaper' 'Make it cheaper.' >/dev/null || fail "could not create card"
  id=$(jq -er '.cards[0].id' "$ST/testactions/cards.json") || fail "missing card id"
  loop control hold 7 >/dev/null || fail "hold failed"
  loop control release 7 "$id" >/dev/null || fail "mixed release failed"
  jq -e '.held == []' "$ST/control.json" >/dev/null || fail "mixed release left #7 held"
}

# A <pre> that only a style comment names used to stop the frame search of a large mockup, and its card blocked (#4500).
t_mockuplargestyles() {
  setup '[]'
  local d=$T/$CASE css
  css=$(printf '.x%.0s { color: red; }\n' {1..22000})
  printf '<style>/* a <pre> here */\n%s</style><h2>Board</h2><p>x</p>' "$css" > "$d/none.html"
  printf '<style>/* a <pre> here */\n%s\n.ok { color: green; }</style><h2>Pulse</h2><pre><b class="ok">Pay</b></pre>' "$css" > "$d/pre.html"
  # E1: a </style inside a <pre> dropped the frame, and an unclosed <pre in <style> consumed </style> and hid the heading.
  printf '<pre><!-- </style -->Pay</pre>' > "$d/inpre.html"
  printf '<style>/* <pre class="ok" */</style><h2>Pulse</h2><pre>Pay</pre>' > "$d/eatstyle.html"
  # A <style> inside an HTML comment must not swallow headings or frames after it.
  printf '<!-- <style> --><h2>Pulse</h2><pre>Pay</pre>' > "$d/cmtstyle.html"
  # Bug caught (E1): a <style with attributes inside a CSS comment consumed </style>, and a quoted <style> inside
  # <script> opened style mode; both dropped frames after them.
  printf '<style>/* <style media="print" */</style><h2>Pulse</h2><pre>Pay</pre>' > "$d/cssstyle.html"
  printf '<script>const tag = "<style>";</script><h2>Pulse</h2><pre>Pay</pre>' > "$d/jsstyle.html"
  printf '<style>/* <script> */</style><h2>Pulse</h2><pre>Pay</pre>' > "$d/cssscript.html"
  # Bug caught (E3): a quoted attribute containing <script>, <style>, or <!-- opened raw-text/comment mode and hid
  # frames after it; an unmatched quote in a CSS comment must not hide </style> either.
  printf '<div title="<script>"></div><h2>Pulse</h2><pre>Pay</pre>' > "$d/attrscript.html"
  printf "<div title='<style>'></div><h2>Pulse</h2><pre>Pay</pre>" > "$d/attrstyle.html"
  printf '<div title="<!--"></div><h2>Pulse</h2><pre>Pay</pre>' > "$d/attrcmt.html"
  printf '<style>/* <div x=" */</style><img alt=""><h2>Pulse</h2><pre>Pay</pre>' > "$d/cssquote.html"
  # Bug caught (E3): a quoted attribute containing </script> or </style> on the opening tag closed raw-text mode early,
  # letting JS/CSS strings open style mode and hide frames after them.
  printf '<script data-x="</script>">const tag = "<style>";</script><h2>Pulse</h2><pre>Pay</pre>' > "$d/scriptattr.html"
  printf "<script data-x='</script>'>const tag = '<style>';</script><h2>Pulse</h2><pre>Pay</pre>" > "$d/scriptattrs.html"
  printf '<style data-x="</style>">body{}</style><h2>Pulse</h2><pre>Pay</pre>' > "$d/styleattr.html"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in "d=$d"'
    [ "$(wc -c < "$d/none.html")" -gt 400000 ] || { echo "the mockup is not large"; exit 1; }
    out=$(mockupframes "$d/none.html" 2>&1) && [ -z "$out" ] || { echo "no frame: $out"; exit 2; }
    out=$(mockupframes "$d/pre.html" 2>&1) || { echo "frame: $out"; exit 3; }
    [[ $out == *"ok: color: green"*"## Pulse"*"width 3"*"{ok}Pay{/}"* ]] || { echo "frame: ${out:0:400}"; exit 4; }
    out=$(mockupframes "$d/inpre.html" 2>&1) || { echo "inpre: $out"; exit 5; }
    [ "$out" = "$(printf "## \nwidth 3\nPay")" ] || { echo "inpre: $out"; exit 6; }
    out=$(mockupframes "$d/eatstyle.html" 2>&1) || { echo "eatstyle: $out"; exit 7; }
    [ "$out" = "$(printf "## Pulse\nwidth 3\nPay")" ] || { echo "eatstyle: $out"; exit 8; }
    out=$(mockupframes "$d/cmtstyle.html" 2>&1) || { echo "cmtstyle: $out"; exit 9; }
    [ "$out" = "$(printf "## Pulse\nwidth 3\nPay")" ] || { echo "cmtstyle: $out"; exit 10; }
    for f in cssstyle jsstyle cssscript attrscript attrstyle attrcmt cssquote scriptattr scriptattrs styleattr; do
      out=$(mockupframes "$d/$f.html" 2>&1) || { echo "$f: $out"; exit 11; }
      [ "$out" = "$(printf "## Pulse\nwidth 3\nPay")" ] || { echo "$f: $out"; exit 12; }
    done'
  [ "$RC" = 0 ] || fail "a large mockup: $(cat "$T/$CASE/run.out")"
}
