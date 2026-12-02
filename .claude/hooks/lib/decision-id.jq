# The decisions-ledger id of one AskUserQuestion question: its header slug
# plus the day it was asked. ask-records-decision.sh adds the row under this id
# and ruling-log.sh answers it, so both derive it here and nowhere else.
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
