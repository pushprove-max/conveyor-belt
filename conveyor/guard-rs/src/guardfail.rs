// SPDX-License-Identifier: Apache-2.0
// Exact parity with conveyor/lib/guardfail.sh: guardname(), guardrefused(), and guardfail().

use std::env;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::process;

use crate::json::{self, Value};

const EXTS: &[&str] = &[".sh", ".py", ".mjs", ".js"];

/// Returns the last script basename (`[^/'" ]+\.(sh|py|mjs|js)`) in `cmd`, or the first 80 chars.
pub fn guardname(cmd: &str) -> String {
    let mut last: Option<&str> = None;
    for tok in cmd.split(['/', '\'', '"', ' ']) {
        if let Some(m) = last_script_in_token(tok) {
            last = Some(m);
        }
    }
    match last {
        Some(m) => m.to_string(),
        None => cmd.chars().take(80).collect(),
    }
}

/// Finds the last match of `.+\.(sh|py|mjs|js)` within a token that has no `/`, `'`, `"`, or ` `.
fn last_script_in_token(tok: &str) -> Option<&str> {
    let mut best_end = 0usize;
    for ext in EXTS {
        for (idx, _) in tok.match_indices(ext) {
            if idx > 0 {
                let end = idx + ext.len();
                if end > best_end {
                    best_end = end;
                }
            }
        }
    }
    if best_end > 0 {
        Some(&tok[..best_end])
    } else {
        None
    }
}

fn is_safe_script_name(name: &str) -> bool {
    let Some(ext) = EXTS.iter().find(|e| name.ends_with(**e)) else {
        return false;
    };
    let stem = &name[..name.len() - ext.len()];
    !stem.is_empty()
        && stem
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'))
}

/// Records a guard refusal basename in `$CLAUDE_PROJECT_DIR.refusals` (matches `guardrefused()`).
pub fn guardrefused(cmd: &str) {
    let dir = match env::var("CLAUDE_PROJECT_DIR") {
        Ok(v) if !v.is_empty() => v,
        _ => return,
    };
    let n = guardname(cmd);
    let recorded = if is_safe_script_name(&n) {
        n.as_str()
    } else {
        "other"
    };
    let path = format!("{dir}.refusals");
    if let Ok(mut f) = OpenOptions::new().create(true).append(true).open(path) {
        let _ = writeln!(f, "{recorded}");
    }
}

/// Formats the last non-blank line of `err` (capped at 300 chars) with NULs removed.
fn last_error_line(err: &[u8]) -> String {
    let cleaned: Vec<u8> = err.iter().copied().filter(|&b| b != 0).collect();
    let text = String::from_utf8_lossy(&cleaned);
    let found = text
        .split('\n')
        .rev()
        .find(|line| !line.chars().all(char::is_whitespace));
    match found {
        Some(line) => line.chars().take(300).collect(),
        None => "no error output".to_string(),
    }
}

/// Reads `.hook_event_name // "PreToolUse"` from `payload`, stripping NULs.
fn hook_event_name(payload: &[u8]) -> String {
    let cleaned: Vec<u8> = payload.iter().copied().filter(|&b| b != 0).collect();
    let Ok(val) = json::parse_one(&cleaned) else {
        return "PreToolUse".to_string();
    };
    if let Some(ev) = val.get("hook_event_name").filter(|v| v.is_truthy()) {
        let s = ev.to_raw_string();
        if !s.is_empty() {
            return s;
        }
    }
    "PreToolUse".to_string()
}

/// Handles a hook crash, timeout, or missing script identically to `guardfail()` in lib/guardfail.sh.
pub fn guardfail(timeout: &str, cmd: &str, rc: i32, err: &[u8], payload: &[u8]) -> ! {
    let name = guardname(cmd);
    let last = last_error_line(err);
    let why = match rc {
        124 | 137 => format!("it ran past its {timeout}s time-out"),
        127 => format!("its file is missing ({last})"),
        _ => format!("it crashed with exit {rc}: {last}"),
    };
    let mut msg = format!("conveyor: the guard {name} failed to run: {why}. The call is refused.");
    let dir = match env::var("CLAUDE_PROJECT_DIR") {
        Ok(v) if !v.is_empty() => v,
        _ => {
            let _ = writeln!(std::io::stderr(), "{msg}");
            process::exit(2);
        }
    };
    let path = format!("{dir}.guardfail");
    let wrote = OpenOptions::new()
        .create(true)
        .append(true)
        .open(&path)
        .and_then(|mut f| writeln!(f, "{name}\t{why}"))
        .is_ok();
    if !wrote {
        let _ = writeln!(std::io::stderr(), "{msg}");
        process::exit(2);
    }
    let count = fs::read_to_string(&path)
        .map(|s| {
            s.lines()
                .filter(|line| line.split('\t').next() == Some(name.as_str()))
                .count()
        })
        .unwrap_or(0);
    if count < 2 {
        let _ = writeln!(std::io::stderr(), "{msg}");
        process::exit(2);
    }
    msg.push_str(
        " It failed for the second time in this session, so the session stops and the card blocks.",
    );
    let ev = hook_event_name(payload);
    let mut obj = Value::Object(vec![
        ("continue".to_string(), Value::Bool(false)),
        ("stopReason".to_string(), Value::String(msg.clone())),
    ]);
    if ev == "PreToolUse" {
        obj.insert(
            "hookSpecificOutput".to_string(),
            Value::Object(vec![
                (
                    "hookEventName".to_string(),
                    Value::String("PreToolUse".to_string()),
                ),
                (
                    "permissionDecision".to_string(),
                    Value::String("deny".to_string()),
                ),
                ("permissionDecisionReason".to_string(), Value::String(msg)),
            ]),
        );
    }
    let _ = writeln!(std::io::stdout(), "{}", obj.to_compact_string());
    process::exit(0);
}

#[cfg(test)]
mod tests {
    use super::*;

    // Catches guardname extraction mismatches vs grep -oE "[^/'\" ]+\.(sh|py|mjs|js)" | tail -n 1.
    #[test]
    fn extracts_last_script_name_or_prefix() {
        assert_eq!(guardname("'/x/y/git-safety.sh'"), "git-safety.sh");
        assert_eq!(guardname("bash \"/a/b.sh\" \"/c/d.py\""), "d.py");
        assert_eq!(guardname("node /p/mod.mjs"), "mod.mjs");
        assert_eq!(guardname("foo.sh.bak"), "foo.sh");
        assert_eq!(guardname("foo.sh.py"), "foo.sh.py");
        assert_eq!(guardname("'.sh'"), "'.sh'");
        assert_eq!(guardname("echo nope >&2; exit 2"), "echo nope >&2; exit 2");
        let long = "a".repeat(120);
        assert_eq!(guardname(&long).len(), 80);
        assert!(is_safe_script_name("git-safety.sh"));
        assert!(!is_safe_script_name("bad name.sh"));
        assert!(!is_safe_script_name("other"));
    }

    // Catches last_error_line failing to skip trailing blank lines, strip NULs, or cap at 300 chars.
    #[test]
    fn picks_last_nonblank_error_line_and_caps() {
        assert_eq!(last_error_line(b"first\nbo\0om\n   \n\t\n"), "boom");
        assert_eq!(last_error_line(b"  \n\t\n"), "no error output");
        let long = "x".repeat(400);
        assert_eq!(last_error_line(long.as_bytes()).len(), 300);
    }
}
