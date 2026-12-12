# SPDX-License-Identifier: Apache-2.0
# Only a readable list can rule out a default in control.sh and Foreman setup.
.[$c]? // null |
if type == "array" and length > 0 and all(.[]; type == "string" and length > 0) and index($m) == null then
  ("conveyor: the default model \($m) is not in force; \(.[0]) is used\n" | stderr | empty), .[0]
else $m end
