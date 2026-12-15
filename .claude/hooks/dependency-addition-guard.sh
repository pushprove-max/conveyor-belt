#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
exec "$(dirname "$0")/../../conveyor/guards/dependency-addition-guard.sh" "$@"
