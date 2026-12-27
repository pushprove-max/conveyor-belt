# SPDX-License-Identifier: Apache-2.0
# claim() in lib/claim.sh reads the card records on stdin and prints the wait or the cards passed.
$o[0] as $o | $raw[0] as $raw | ($un | split("\n") | map(select(. != ""))) as $un
| ($rdy | split("\n") | map(select(. != "") | split("\t") | {(.[0]): (.[1] | tonumber)}) | add // {}) as $rdy
| $ord.order as $ord | [inputs] as $all | [$all[] | select(.step == "picked")] as $p | ($p | map(.card)) as $order | ($ord | length) as $n
| [$all[] | select(.step | IN("landed", "closed", "blocked")) | .card] as $ended
| ($patch | split("\n") | map(select(. != "") | split("\t") | {(.[0]): .[1]}) | add // {}) as $patch
| def at($c): $order | index($c) // -1;
  def rank($c): ($p | map(select(.card == $c)) | first | .issue) as $i | ($ord | index($i)) // $n;
  def rs($c): if $c == $me then $ms else $rdy[$c] end;
  def key($c): [rank($c), (rs($c) == null), (rs($c) // 0), at($c)];
  def go($c):
    ([$all[] | select(.card == $c and .step == "review")] | last) as $review
    | $review.result == "GO" and ($patch[$c] // "") != "" and $review.patch == $patch[$c];
rank($me) as $r
# A holder it goes past as a ready card (fit): of its rank, its tests not passed, or passed after its own.
| def fit($c): $ms != null and rank($c) == $r and key($c) > key($me);
  # A current GO can take the turn of an away card without one. Order breaks this
  # priority only when both are listed. Equal verdicts keep the original fit check.
  def waits:
    if .away != true then true
    elif $ms == null and go($me) and (go(.card) | not) then $r < $n and rank(.card) < $r
    else $notready == 1 end;
  def leads($c; $k): ([$raw[] | select(.card == $c) | .after | strings] | first) as $a | $a != null and $k < 100 and ($a == $me or leads($a; $k + 1));
([$raw[] | select($af != "" and .card == $af and (.away != true or .back == true) and at(.card) >= 0 and (.card | IN($ended[]) | not) and (.card | IN($ap[]) | not) and (fit(.card) | not) and .shared != [])] | first) as $aw
| [$o[] | select(at(.card) >= 0 and (.card | IN($ended[]) | not) and (leads(.card; 0) | not) and .shared != [] and waits)] as $s
| ([$s[] | select(if .held == true then ($r == $n or rank(.card) < $n) and (fit(.card) | not) else key(.card) < key($me) and (rank(.card) < $r or (.card | IN($un[]) | not)) or (.card | IN($for[])) and rank(.card) <= $r end)]
  | min_by(key(.card))) as $w
# A holder cannot land until this retry gives up the turn. Mark it passed so it settles again.
| if $fixturn == "1" then {past: [$s[] | select(.held == true) | .card], fit: []}
  elif $aw then {on: $aw.card, paths: $aw.shared, after: $aw.card} elif $w then {on: $w.card, paths: $w.shared} + (if $w.card == $af then {after: $af} else {} end) else {past: [$s[] | select(.held == true and (fit(.card) | not)) | .card], fit: [$s[] | select(.held == true and fit(.card)) | .card]} end
