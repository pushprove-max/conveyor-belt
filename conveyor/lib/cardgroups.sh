# SPDX-License-Identifier: Apache-2.0
# Shared by the engine and report.sh. Standalone reviews and model calls have
# their own record keys, but no card that can close.
CARDGROUPS='map(select(.step | IN("push", "pushed", "issue", "bugproof", "whole", "ask") | not)) | group_by(.card)'
OPENCARDS='def opencards: '"$CARDGROUPS"'[] | select(all(.step | IN("landed", "closed", "blocked") | not));'
