// SPDX-License-Identifier: Apache-2.0
// Exact-stock-command fast-paths (parity with guard-dispatch.sh fast() and guards/lib/fast-screen.sh).

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use crate::json::{self, Value};

const STOCK_GUARDS: &[&str] = &[
    "git-safety.sh",
    "machine-service-guard.sh",
    "dependency-addition-guard.sh",
    "ruling-cite-gate.sh",
];

enum ParsedCall {
    Unparsed,
    Bad,
    Ok {
        tool: String,
        command: String,
        file_path: String,
    },
}

pub struct FastScreener {
    enabled: bool,
    root: PathBuf,
    conveyor_dir: PathBuf,
    stock_prefix: String,
    call: ParsedCall,
}

impl FastScreener {
    pub fn new(conveyor_dir: Option<&Path>) -> Self {
        let Some(here) = conveyor_dir else {
            return Self::disabled();
        };
        if !here.is_absolute() || !here.join("guards/lib/fast-screen.sh").is_file() {
            return Self::disabled();
        }
        let here_str = here.to_string_lossy();
        let root_str = match here_str.rsplit_once('/') {
            Some((prefix, _)) => prefix,
            None => "",
        };
        let escaped = root_str.replace('\'', "'\\''");
        let stock_prefix = format!("'{escaped}'/conveyor/guards/");
        Self {
            enabled: true,
            root: PathBuf::from(root_str),
            conveyor_dir: here.to_path_buf(),
            stock_prefix,
            call: ParsedCall::Unparsed,
        }
    }

    fn disabled() -> Self {
        Self {
            enabled: false,
            root: PathBuf::new(),
            conveyor_dir: PathBuf::new(),
            stock_prefix: String::new(),
            call: ParsedCall::Unparsed,
        }
    }

    /// Returns true only when `cmd` is an exact stock guard command and its shared fast-screen passes.
    pub fn can_skip(&mut self, cmd: &str, payload: &[u8]) -> bool {
        if !self.enabled {
            return false;
        }
        let Some(name) = cmd.strip_prefix(&self.stock_prefix) else {
            return false;
        };
        if !STOCK_GUARDS.contains(&name) {
            return false;
        }
        let guard_path = self.root.join("conveyor/guards").join(name);
        let Ok(meta) = fs::metadata(&guard_path) else {
            return false;
        };
        if !meta.is_file() || (meta.permissions().mode() & 0o111) == 0 {
            return false;
        }
        if matches!(self.call, ParsedCall::Unparsed) {
            self.call = parse_call_shape(payload);
        }
        let ParsedCall::Ok {
            tool,
            command,
            file_path,
        } = &self.call
        else {
            return false;
        };
        match name {
            "git-safety.sh" => fast_git(command),
            "machine-service-guard.sh" => fast_machine_service(command),
            "dependency-addition-guard.sh" => fast_dep(tool, command, file_path),
            "ruling-cite-gate.sh" => fast_ruling_cite(&self.conveyor_dir.join("guards"), file_path),
            _ => false,
        }
    }
}

fn parse_call_shape(payload: &[u8]) -> ParsedCall {
    let Ok(val) = json::parse_one(payload) else {
        return ParsedCall::Bad;
    };
    let Some(_) = val.as_object() else {
        return ParsedCall::Bad;
    };
    let Some(tool) = val.get("tool_name").and_then(Value::as_str) else {
        return ParsedCall::Bad;
    };
    let Some(ti) = val.get("tool_input").filter(|v| v.as_object().is_some()) else {
        return ParsedCall::Bad;
    };
    let command = match ti.get("command") {
        None => "",
        Some(Value::String(s)) => s.as_str(),
        Some(_) => return ParsedCall::Bad,
    };
    let file_path = match ti.get("file_path") {
        None => "",
        Some(Value::String(s)) => s.as_str(),
        Some(_) => return ParsedCall::Bad,
    };
    match ti.get("edits") {
        None | Some(Value::Null) => {}
        Some(Value::Array(items)) => {
            for item in items {
                if item.as_object().is_none() || item.has_key("file_path") {
                    return ParsedCall::Bad;
                }
            }
        }
        Some(_) => return ParsedCall::Bad,
    }
    if tool.contains('\0') || command.contains('\0') || file_path.contains('\0') {
        return ParsedCall::Bad;
    }
    ParsedCall::Ok {
        tool: tool.to_string(),
        command: command.to_string(),
        file_path: file_path.to_string(),
    }
}

fn fast_git(command: &str) -> bool {
    let plain: String = command
        .chars()
        .filter(|c| !matches!(c, '\'' | '"' | '\\'))
        .collect();
    !plain.contains("git")
}

fn fast_machine_service(command: &str) -> bool {
    if command.contains('$') && command.contains('\\') {
        return false;
    }
    let plain: String = command
        .chars()
        .filter(|c| !matches!(c, '\'' | '"' | '$' | '\\' | '\n'))
        .collect();
    !plain.contains("systemctl")
}

fn fast_dep(tool: &str, command: &str, file_path: &str) -> bool {
    if tool == "Bash" {
        let plain: String = command
            .chars()
            .filter(|c| !matches!(c, '\'' | '"' | '\\' | '$' | '`' | '\n'))
            .collect();
        !plain.contains("npm")
            && !plain.contains("yarn")
            && !plain.contains("bun")
            && !plain.contains("pip")
            && !plain.contains("uv")
    } else {
        !file_path.contains("package.json")
            && !file_path.contains("requirements")
            && !file_path.contains("pyproject")
    }
}

fn fast_ruling_cite(guards_dir: &Path, file_path: &str) -> bool {
    if !guards_dir.join("lib/edit-payload.sh").is_file() {
        return false;
    }
    if file_path.is_empty() {
        return true;
    }
    if !file_path.starts_with('/')
        || file_path.contains(".claude")
        || format!("/{file_path}/").contains("/../")
    {
        return false;
    }
    let mut p = file_path.trim_end_matches('/');
    while !p.is_empty() {
        if let Ok(meta) = fs::symlink_metadata(p) {
            if meta.file_type().is_symlink() {
                return false;
            }
        }
        p = match p.rsplit_once('/') {
            Some((prefix, _)) => prefix,
            None => "",
        };
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    // Catches fast-screen bypasses from quoted commands, $'...' escapes, and MultiEdit per-edit file_path.
    #[test]
    fn fast_screens_match_shell_contract() {
        assert!(fast_git("echo hello"));
        assert!(!fast_git("g'i't status"));
        assert!(fast_machine_service("echo hello"));
        assert!(!fast_machine_service("sys\"tem\"ctl status"));
        assert!(fast_machine_service("$'foo' bar"));
        assert!(!fast_machine_service(r"$'\x73ystemctl' status"));
        assert!(fast_dep("Bash", "echo ok", ""));
        assert!(!fast_dep("Bash", "n'p'm install foo", ""));
        assert!(fast_dep("Write", "", "/tmp/src/index.js"));
        assert!(!fast_dep("Write", "", "/tmp/package.json"));
        let multi = br#"{"tool_name":"MultiEdit","tool_input":{"file_path":"/tmp/ok.js","edits":[{"file_path":"/tmp/package.json"}]}}"#;
        assert!(matches!(parse_call_shape(multi), ParsedCall::Bad));
        let nul = br#"{"tool_name":"Bash","tool_input":{"command":"echo\u0000git"}}"#;
        assert!(matches!(parse_call_shape(nul), ParsedCall::Bad));
    }

    // Catches ruling-cite-gate fast-path skipping paths with .claude, .., or symlink segments.
    #[test]
    fn ruling_cite_rejects_dotdot_claude_and_symlinks() {
        let dir = std::env::temp_dir().join(format!("cg-fp-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join("guards/lib")).unwrap();
        fs::write(dir.join("guards/lib/edit-payload.sh"), "").unwrap();
        let real = dir.join("real");
        let link = dir.join("link");
        fs::create_dir_all(&real).unwrap();
        std::os::unix::fs::symlink(&real, &link).unwrap();

        let g = dir.join("guards");
        assert!(fast_ruling_cite(&g, ""));
        assert!(fast_ruling_cite(&g, &real.join("ok.rs").to_string_lossy()));
        assert!(!fast_ruling_cite(&g, &link.join("ok.rs").to_string_lossy()));
        assert!(!fast_ruling_cite(&g, "/tmp/.claude/x.md"));
        assert!(!fast_ruling_cite(&g, "/tmp/a/../b.rs"));
        assert!(!fast_ruling_cite(&g, "relative/path.rs"));

        let _ = fs::remove_dir_all(&dir);
    }
}
