# SPDX-License-Identifier: Apache-2.0
# Case helpers from slices.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# An issue of three Done-when items that names src/app.sh, with the labels given; the pack's split thresholds ask the
# judge from three Done-when items (split.doneWhen 3), so this issue goes to the judge and a two-item one does not.
# Its items follow a "Done when:" line, which the split check reads and a card's own Done-when check (a heading) does
# not: the stub build ends with no D<n> lines. The owner opened it, so the queue does not hold it (OPENEDBY).
big() { # <number> [<label>...]
  local n=$1; shift
  jq -cn --argjson n "$n" '{number: $n, title: "big \($n)", body: "Change src/app.sh.\n\nDone when:\n- first\n- second\n- third",
    milestone: null, createdAt: "2026-11-01", labels: ($ARGS.positional | map({name: .})), authorAssociation: "OWNER"}' --args "$@"
}
# A valid split: slice 1 covers D1 and D2, slice 2 covers D3 and depends on slice 1.
SPLIT2='{"verdict":"split","why":"two parts","slices":[{"title":"part one","files":["src/app.sh"],"doneWhen":["one done"],"covers":[1,2]},{"title":"part two","files":["src/test.sh"],"doneWhen":["two done"],"covers":[3],"dependsOn":[1]}]}'
# The case's main with src/app.sh, the rule set to <rule>, the stub judge answering <answer>.
slices() { # <split rule> <answer> <issues json> [<grown rule>]
  setup "$3"; tune '.split.doneWhen = 3'
  mkdir -p "$R/src" && echo 'hello split' > "$R/src/app.sh" && git -C "$R" add src && git -C "$R" commit -qm app || fail "main's src/app.sh"
  jq -c --arg r "$1" --arg g "${4:-off}" '.rules.split = $r | .rules.grown = $g' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  printf '%s\n' "$2" > "$STUB/answer"
  export CONVEYOR_SPLIT_CMD='cat > "$STUB/prompt"; echo x >> "$STUB/judged"; cat "$STUB/answer"'
}
# Sets up a stand-in judge that answers from $STUB/a1 on call 1 and $STUB/a2 on call 2 (more calls answer $STUB/a2),
# recording each prompt in $STUB/p1, $STUB/p2, ... and the call count in $STUB/judged.
splitseq() { # <rule> <answer1> <answer2>
  slices "$1" "$2" "[$(big 7)]"
  printf '%s' "$2" > "$STUB/a1"
  printf '%s' "$3" > "$STUB/a2"
  export CONVEYOR_SPLIT_CMD='echo x >> "$STUB/judged"; n=$(wc -l < "$STUB/judged" | tr -d " "); cat > "$STUB/p$n"; [ "$n" = 1 ] && cat "$STUB/a1" || cat "$STUB/a2"'
}

judged() { [ -f "$STUB/judged" ] && wc -l < "$STUB/judged" | tr -d ' ' || echo 0; }
# A jq in $T/$CASE/bin, ahead of the real one on a PATH that a case gives one call alone, that adds each call's arguments
# as a line of $T/$CASE/args: the process list shows them to other local accounts, so a case greps a private text there.
argjq() {
  local j
  j=$(type -P jq) && [ -n "$j" ] && mkdir -p "$T/$CASE/bin" \
    && printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nexec %q "$@"\n' "$T/$CASE/args" "$j" > "$T/$CASE/bin/jq" && chmod +x "$T/$CASE/bin/jq" \
    || fail "the jq that keeps its arguments was not made"
}

# A change that grew while it was built (#448, growcheck()): issue 7 (two Done-when items, so under the split check,
# and the owner's visible-change approval GYES), the pack's split.growFiles 3, the rule <rule>, the stub judge
# answering GROWN. The five-file change FIVE edits src/s1.sh and adds src/c1.sh to c3.sh and src/s2.sh.
GROWN='{"verdict":"split","why":"the tests apart","core":["src/c1.sh"],"slices":[{"title":"the rest","doneWhen":["rest done"],"files":["src/c2.sh","src/c3.sh","src/s1.sh","src/s2.sh"]}]}'
FIVE='for f in c1 c2 c3; do echo "$f" > "src/$f.sh"; done; echo more >> src/s1.sh; echo new > src/s2.sh'
GYES='Visible change approved: yes, 2026-11-02'
grown() { # <rule>
  slices off "$GROWN" "[$(big 7 | jq -c --arg l "$GYES" '.body = "Change src/app.sh.\n\nDone when:\n- first\n- second\n\n" + $l')]" "$1"
  tune '.split.growFiles = 3'
}

# A later card (c7) of issue 7 whose change grows past split.growFiles again (FIVE: 5 files over 3), the judge splitting
# it (GROWN or <answer>). An earlier card (c6) filed an open slice for each <files>
# (splitfile(), so each has the body GitHub shows; no record names them, as after a restart between the filing and its
# grown line). growcheck() runs as card() calls it, after <shell>, its fix session and that session's checks left out.
grownagain() { # <answer or ''> <shell or ''> <files json>...
  local a=${1:-$GROWN} p=$2 s='' f; shift 2
  grown on; printf '%s\n' "$a" > "$STUB/answer"; fx_wt "$FIVE" src/s1.sh 'main s1'; : > "$STUB/list-filed"
  for f; do s+="splitfile c6 \"\$(big 7)\" '[{\"title\":\"old\",\"doneWhen\":[\"x\"],\"files\":$f,\"dependsOn\":[]}]' 0 >/dev/null; "; done
  fx_in "$s$p"'session() { echo "{}"; }; checked() { :; }; growcheck c7 7 "$FXWT" "$(big 7)" brief'
}
grownwhy() { st 'select(.step == "grown") | [.result, .grown.filed, .grown.withdrawn, .grown.why] | @json'; }
