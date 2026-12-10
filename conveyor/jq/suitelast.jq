# SPDX-License-Identifier: Apache-2.0
# The newest whole-suite run of the lines of suiteruns.jsonl (an array of them): the newest line with a number in wall,
# by its time; null with none. A run of chosen files, a run by hand and a line written by hand have no wall. SPTIMED
# (lib/testfiles.sh) and mapsuitesec() (lib/testmap.sh) put it before their own program.
def suitelast: map(objects | select(.wall | numbers)) | max_by(.time // "");
