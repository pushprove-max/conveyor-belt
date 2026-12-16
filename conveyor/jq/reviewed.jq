# The rule for which landed lines of the card records a push reads as reviewed: the one source for
# conveyor_reviewed() in conveyor/guards/adversarial-review-gate.sh and for contractlanded() in lib/contract.sh, so the
# push gate and the landing check cannot disagree.
# A line that names follow-ups: followups is a list with at least one follow-up (issue number or card id).
def filedups: (.followups | type) == "array" and (.followups | length) > 0;
# A landed line that is reviewed by itself: no leftover finding, or each one filed as a follow-up named on it (a
# record written before the engine filed follow-ups after the landing).
def landreviewed: .leftover == null or (.leftover == true and filedups);
# The landed lines of the records $l (an array, in file order) that are reviewed: by themselves (landreviewed), or with
# a leftover finding and a later filed line of the same card that names its follow-ups (cardland(), lib/cardland.sh,
# files them once the card has landed). A filed line before the landed line was withdrawn when that landing did not
# land, so it counts for none.
def reviewedlanded($l):
  (reduce range(0; $l | length) as $i ({}; $l[$i] as $x
    | if $x.step == "filed" and $x.result == "ok" and ($x.card | type) == "string" and ($x | filedups) then .[$x.card] = $i else . end)) as $fl
  | range(0; $l | length) as $i | $l[$i]
  | select(.step == "landed" and .result == "ok")
  | select(landreviewed or (.leftover == true and (.card | type) == "string" and ($fl[.card] // -1) > $i));
# The landed lines of the records $l whose change the owner let past the persisted-contract check (contractWaived, which
# landone() in lib/claim.sh writes): the push's check (conveyor_waived() in the hook) does not refuse their writers.
def waivedlanded($l): $l[] | select(.step == "landed" and .result == "ok" and (.contractWaived | type) == "string" and .contractWaived != "");
