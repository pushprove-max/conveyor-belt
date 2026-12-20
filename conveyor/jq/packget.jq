# SPDX-License-Identifier: Apache-2.0
# get's field ($f) of the pack ($v) by the schema ($s): the field's schema, walked by its keys, and none means the
# schema does not name it (exit 2).
($f | split(".")) as $p
| (reduce $p[] as $k ($s; if . == null then null else .properties[$k] // (.additionalProperties | if type == "object" then . else null end) end)) as $fs
| if $fs == null then "conveyor pack: \($f): not a field of the schema\n" | halt_error(2) end
| $v | getpath($p) | if . == null then (if $fs | has("default") then $fs.default else empty end) end | if type == "string" then . else tojson end
