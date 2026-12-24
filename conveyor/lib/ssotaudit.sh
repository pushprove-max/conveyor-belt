# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh testaction ssot-audit [--area <path>] [--model <cli>:<model>:<effort>]` (docs/commands.md): one bounded
# read-only session that judges deterministic SSOT drift candidates from tools/ssotaudit.py. Queued and started by
# taqueue() (lib/testaction.sh) with stop semantics matching suite-plan and pattern-scan (`testaction ssot-audit stop
# <id>`). The background runner (ssotrun()) writes its PID first so the pre-scanner never holds the queue lock, skips
# the model call at 0 actionable candidates, enforces pinned-SHA byte-for-byte quote, non-overlap, production-file,
# issueform() and psprivate() gates (ssotparse()), and persists findings under $TESTACTS/ssot/ (never top-level
# $TESTACTS/*.json). Lifecycle commands: `ssot-audit file <id>`, `ssot-audit dismiss <pairId> --why <reason>`,
# `ssot-audit restore <pairId>`, and `ssot-audit verify [<pairId>]`. Unreviewed findings are never injected into card
# build prompts.
. "${BASH_SOURCE[0]%/*}/codeaudit.sh" || return 1

ssotspec() { ca_spec ssot-audit; }
ssotspec || return 1

ssotaudit() { ssotspec && ca_audit "$@"; }
ssotcov() { ssotspec && ca_cov "$@"; }
ssotfinish() { ssotspec && ca_finish "$@"; }
ssotprompt() { ssotspec && ca_prompt "$@"; }
ssotmerge() { ssotspec && ca_merge "$@"; }
ssotwaves() { ssotspec && ca_waves "$@"; }
ssotrun() { ssotspec && ca_run "$@"; }
ssothandled() { ssotspec && ca_handled "$@"; }
ssotgone() { ssotspec && ca_gone "$@"; }
ssotdossier() { ssotspec && ca_dossier "$@"; }
ssotparse() { ssotspec && ca_parse "$@"; }
ssotend() { ssotspec && ca_end "$@"; }
ssotstore() { ssotspec && ca_store "$@"; }
ssotstopok() { ssotspec && ca_stopok "$@"; }
ssotheld() { ssotspec && ca_held "$@"; }
ssotcardok() { ssotspec && ca_cardok "$@"; }
ssotmark() { ssotspec && ca_mark "$@"; }
ssotfile() { ssotspec && ca_file "$@"; }
ssotbatchplan() { ssotspec && ca_batchplan "$@"; }
ssotfilebatch() { ssotspec && ca_filebatch "$@"; }
ssotdismiss() { ssotspec && ca_dismiss "$@"; }
ssotrestore() { ssotspec && ca_restore "$@"; }
ssotland() { ssotspec && ca_land "$@"; }
ssotverifyone() { ssotspec && ca_verifyone "$@"; }
ssotverify() { ssotspec && ca_verify "$@"; }
