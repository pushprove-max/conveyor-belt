# SPDX-License-Identifier: Apache-2.0
# Case helpers from adopt.test.sh that other case files use too: each file that uses one sources this file.

# A stand-in process for a card, its review or a push, that runs until the case kills it: called with &, or as the
# last command of a job, it keeps the job's own pid, so killing that pid ends it.
standin() { exec sleep 120; } # sleep: a stand-in that runs until it is killed
pidended() { local s; s=$(ps -o stat= -p "$1" 2>/dev/null); [ -z "$s" ] || [[ $s == *Z* ]]; } # <pid>: ended (a zombie not yet reaped is ended too)
