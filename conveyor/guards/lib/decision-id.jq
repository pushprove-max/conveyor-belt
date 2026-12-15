# ask-records-decision.sh and ruling-log.sh derive the base id from the
# question's header slug and day. With --terminal the hook adds 16 random
# hex digits after a hyphen. picker.py keeps the full id for the answer.
def slug: ascii_downcase | gsub("[^a-z0-9]+"; "-") | gsub("^-+|-+$"; "");
def decision_id($day):
  ((.header // "") | slug)
  | (if . == "" then "ask" else . end) + "-" + $day;
# The recommended option of a list of option labels: the first one marked "(Recommended)" at its end, without the
# mark, else "none"; recindex: its index, else null (a card tells two labels the same once unmarked apart by it);
# unmarked: the labels without the mark. ask-records-decision.sh reads a picker's options so, and
# askcards() (conveyor/lib/needsask.sh) a card's decision, so both derive it here and nowhere else.
def recmark: "\\s*\\(Recommended\\)\\s*$";
def recindex: [to_entries[] | select(.value | test(recmark)) | .key] | first;
def recommended: recindex as $i | if $i == null then "none" else .[$i] | sub(recmark; "") end;
def unmarked: map(sub(recmark; ""));
