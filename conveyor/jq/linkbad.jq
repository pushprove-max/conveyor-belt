# SPDX-License-Identifier: Apache-2.0
# A key of .conveyor/test-links.json (the input) whose ** is not a whole path part (a/b**, **c): no link reader can
# match it (LINKRX, lib/prompts.sh, which reads this def), and check_links() (pylib/pack.py) refuses it. linkparts:
# the key's path parts, two or more ** parts in a row as one, as they match the same paths (a/**/** is a/**, which matches a).
def linkbad: split("/") | any(.[]; contains("**") and . != "**");
  def linkparts: split("/") | reduce .[] as $x ([]; if $x == "**" and .[-1:] == ["**"] then . else . + [$x] end);
