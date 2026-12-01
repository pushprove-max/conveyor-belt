# SPDX-License-Identifier: Apache-2.0
# Case helpers from machineend.test.sh that other case files use too: each file that uses one sources this file.

# <pid>...: those of them that still run (one that has ended and is not waited for yet does not), each with its command.
running() { ps -o pid=,stat=,args= -p "$(IFS=,; echo "$*")" 2>/dev/null | awk '$2 !~ /Z/'; }
