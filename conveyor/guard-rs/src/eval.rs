// SPDX-License-Identifier: Apache-2.0
// `eval` mode: exact parity with conveyor/opencode/guard.sh.

use std::env;
use std::fs;
use std::io::{self, Read, Write};
use std::path::Path;
use std::process;

use crate::exec;
use crate::glob;
use crate::guardfail;
use crate::json::{self, Value};
use crate::regex;

fn refuse(msg: &str) -> ! {
    let _ = writeln!(io::stderr(), "{msg}");
    process::exit(2);
}

struct HookSpec {
    timeout_secs: u64,
    on_failure: String,
    command: String,
}

/// Parses a `Tool(glob)` deny rule matching jq's `capture("^(?<t>[A-Za-z]+)\\((?<g>.+)\\)$")`.
fn parse_deny_rule(rule: &str) -> Option<(&str, &str)> {
    if rule.contains('\n') || rule.contains('\r') {
        return None;
    }
    let open = rule.find('(')?;
    let tool = &rule[..open];
    if tool.is_empty() || !tool.bytes().all(|b| b.is_ascii_alphabetic()) {
        return None;
    }
    if !rule.ends_with(')') {
        return None;
    }
    let glob = &rule[open + 1..rule.len() - 1];
    if glob.is_empty() {
        return None;
    }
    Some((tool, glob))
}

fn extract_call_path(call: &Value) -> Option<&str> {
    let ti = call.get("tool_input")?.as_object()?;
    let fp = ti.iter().find(|(k, _)| k == "file_path").map(|(_, v)| v);
    let chosen = match fp {
        Some(v) if v.is_truthy() => v,
        _ => ti.iter().find(|(k, _)| k == "path").map(|(_, v)| v)?,
    };
    let s = chosen.as_str()?;
    if s.is_empty() {
        None
    } else {
        Some(s)
    }
}

fn jq_hooks_error(settings_path: &str, tool: &str, fallback: String) -> String {
    const FILTER: &str = r#".hooks.PreToolUse // [] | .[] | objects
    | select((.matcher // "") as $m | $m == "" or $m == "*" or ($t | test("^(" + $m + ")$")))
    | .hooks // [] | .[] | objects | select(.type == "command" and (.command | type) == "string")
    | "\(.timeout // 60)\t\(.onFailure // "-")\t\(.command)""#;
    let Ok(out) = process::Command::new("jq")
        .args(["-r", "--arg", "t", tool, FILTER, settings_path])
        .stdin(process::Stdio::null())
        .stdout(process::Stdio::piped())
        .stderr(process::Stdio::piped())
        .output()
    else {
        return fallback;
    };
    if out.status.success() {
        return fallback;
    }
    // jq writes errors to unbuffered stderr and flushes buffered stdout at exit, matching guard.sh's `2>&1`.
    let mut combined = Vec::with_capacity(out.stderr.len() + out.stdout.len());
    combined.extend_from_slice(&out.stderr);
    combined.extend_from_slice(&out.stdout);
    let text = String::from_utf8_lossy(&combined);
    let trimmed = text.trim_end_matches('\n');
    if trimmed.is_empty() {
        fallback
    } else {
        trimmed.to_string()
    }
}

fn extract_hooks(settings: &Value, tool: &str, settings_path: &str) -> Result<Vec<HookSpec>, String> {
    let hooks_val = match settings.get("hooks") {
        None | Some(Value::Null) => return Ok(Vec::new()),
        Some(v) => v,
    };
    if hooks_val.as_object().is_none() {
        return Err(format!(
            "conveyor: the PreToolUse hooks of the guard settings file {settings_path} cannot be read (hooks is not an object): the call is refused"
        ));
    }
    let pre = match hooks_val.get("PreToolUse") {
        None | Some(Value::Null) => return Ok(Vec::new()),
        Some(Value::Array(items)) => items,
        Some(_) => {
            return Err(format!(
                "conveyor: the PreToolUse hooks of the guard settings file {settings_path} cannot be read (PreToolUse is not an array): the call is refused"
            ));
        }
    };
    let mut out = Vec::new();
    for group in pre {
        if group.as_object().is_none() {
            continue;
        }
        let matcher = match group.get("matcher") {
            None | Some(Value::Null) => "",
            Some(Value::String(s)) => s.as_str(),
            Some(_) => {
                return Err(format!(
                    "conveyor: the PreToolUse hooks of the guard settings file {settings_path} cannot be read (matcher is not a string): the call is refused"
                ));
            }
        };
        let matched = regex::matches_tool_matcher(matcher, tool).map_err(|e| {
            let detail = jq_hooks_error(settings_path, tool, e);
            format!(
                "conveyor: the PreToolUse hooks of the guard settings file {settings_path} cannot be read ({detail}): the call is refused"
            )
        })?;
        if !matched {
            continue;
        }
        let group_hooks = match group.get("hooks") {
            None | Some(Value::Null) => continue,
            Some(Value::Array(items)) => items,
            Some(_) => {
                return Err(format!(
                    "conveyor: the PreToolUse hooks of the guard settings file {settings_path} cannot be read (group hooks is not an array): the call is refused"
                ));
            }
        };
        for h in group_hooks {
            if h.as_object().is_none() {
                continue;
            }
            if h.get("type").and_then(Value::as_str) != Some("command") {
                continue;
            }
            let Some(cmd) = h.get("command").and_then(Value::as_str) else {
                continue;
            };
            if cmd.is_empty() {
                continue;
            }
            let timeout_secs = match h.get("timeout") {
                None | Some(Value::Null) | Some(Value::Bool(false)) => 60u64,
                Some(Value::Number(raw)) => raw.parse::<u64>().map_err(|_| {
                    format!(
                        "conveyor: the PreToolUse hooks of the guard settings file {settings_path} cannot be read (invalid timeout {raw}): the call is refused"
                    )
                })?,
                Some(other) => {
                    return Err(format!(
                        "conveyor: the PreToolUse hooks of the guard settings file {settings_path} cannot be read (invalid timeout {}): the call is refused",
                        other.to_compact_string()
                    ));
                }
            };
            let on_failure = match h.get("onFailure").filter(|v| v.is_truthy()) {
                Some(v) => v.to_raw_string(),
                None => "-".to_string(),
            };
            out.push(HookSpec {
                timeout_secs,
                on_failure,
                command: cmd.to_string(),
            });
        }
    }
    Ok(out)
}

fn refuse_reason_for_json(obj: &Value) -> Option<String> {
    if obj.get("continue").and_then(Value::as_bool) == Some(false) {
        let candidates = [
            obj.get("stopReason"),
            obj.get("hookSpecificOutput")
                .and_then(|h| h.get("permissionDecisionReason")),
            obj.get("reason"),
        ];
        for c in candidates {
            if let Some(s) = c.and_then(Value::as_str) {
                if !s.is_empty() {
                    return Some(s.to_string());
                }
            }
        }
        return Some("stopped by a guard, with no reason given".to_string());
    }
    let decision_block = obj.get("decision").and_then(Value::as_str) == Some("block");
    let perm_refuse = matches!(
        obj.get("hookSpecificOutput")
            .and_then(|h| h.get("permissionDecision"))
            .and_then(Value::as_str),
        Some("deny" | "ask")
    );
    if decision_block || perm_refuse {
        let reason = obj
            .get("hookSpecificOutput")
            .and_then(|h| h.get("permissionDecisionReason"))
            .filter(|v| v.is_truthy())
            .or_else(|| obj.get("reason").filter(|v| v.is_truthy()))
            .map(Value::to_raw_string)
            .unwrap_or_else(|| "refused, with no reason given".to_string());
        return Some(reason);
    }
    None
}

fn tail_400_trimmed(bytes: &[u8]) -> String {
    let start = bytes.len().saturating_sub(400);
    let s = String::from_utf8_lossy(&bytes[start..]);
    s.trim_end_matches('\n').to_string()
}

pub fn run(args: &[String]) -> ! {
    let s_path = args.first().map(String::as_str).unwrap_or("");
    let settings_ok = !s_path.is_empty()
        && fs::metadata(s_path).map(|m| m.is_file()).unwrap_or(false);
    let settings = if settings_ok {
        fs::read(s_path)
            .ok()
            .and_then(|b| json::parse_one(&b).ok())
            .filter(|v| v.as_object().is_some())
    } else {
        None
    };
    let Some(settings) = settings else {
        let shown = if s_path.is_empty() {
            "(none named)"
        } else {
            s_path
        };
        refuse(&format!(
            "conveyor: the guard settings file {shown} cannot be read, so no guard can run on this call: it is refused"
        ));
    };

    let dir = env::var("CONVEYOR_PROJECT_DIR")
        .ok()
        .filter(|v| !v.is_empty())
        .or_else(|| {
            env::var("CLAUDE_PROJECT_DIR")
                .ok()
                .filter(|v| !v.is_empty())
        })
        .unwrap_or_default();
    if dir.is_empty() || !Path::new(&dir).is_dir() {
        refuse("conveyor: no worktree is named for the guards (CONVEYOR_PROJECT_DIR): the call is refused");
    }

    let mut payload_bytes = Vec::new();
    if io::stdin().read_to_end(&mut payload_bytes).is_err() {
        refuse("conveyor: the call given to the guards names no tool: it is refused");
    }
    let Ok(mut call) = json::parse_one(&payload_bytes) else {
        refuse("conveyor: the call given to the guards names no tool: it is refused");
    };
    let Some(tool) = call.get("tool_name").and_then(Value::as_str).map(str::to_string) else {
        refuse("conveyor: the call given to the guards names no tool: it is refused");
    };

    // permissions.deny globs matching across `/` (absolute and worktree-relative).
    if let Some(p) = extract_call_path(&call).map(str::to_string) {
        let prefix = format!("{dir}/");
        let rel = p.strip_prefix(&prefix).unwrap_or(p.as_str());
        if let Some(deny) = settings
            .get("permissions")
            .and_then(|pm| pm.get("deny"))
            .and_then(Value::as_array)
        {
            for item in deny {
                let Some(rule) = item.as_str() else { continue };
                let Some((rule_tool, pat)) = parse_deny_rule(rule) else {
                    continue;
                };
                if rule_tool != tool {
                    continue;
                }
                if glob::bash_glob_match(pat, &p) || glob::bash_glob_match(pat, rel) {
                    refuse(&format!(
                        "conveyor: the card's settings deny {tool}({pat}): {p} is not to be read or written in a card session"
                    ));
                }
            }
        }
    }

    let hooks = match extract_hooks(&settings, &tool, s_path) {
        Ok(list) => list,
        Err(msg) => refuse(&msg),
    };

    let env_vars = vec![
        ("CONVEYOR_PROJECT_DIR".to_string(), dir.clone()),
        ("CLAUDE_PROJECT_DIR".to_string(), dir.clone()),
    ];
    let dir_path = Path::new(&dir);
    let mut changed = false;

    for hook in hooks {
        let res = exec::run_hook(
            hook.timeout_secs,
            &hook.command,
            &payload_bytes,
            Some(dir_path),
            &env_vars,
        );
        let name = guardfail::guardname(&hook.command);
        if res.rc == 2 {
            let msg = String::from_utf8_lossy(&res.stderr);
            refuse(msg.trim_end_matches('\n'));
        }
        if res.rc == 0 && !res.stdout.is_empty() {
            if let Ok(out_val) = json::parse_one(&res.stdout) {
                if out_val.as_object().is_some() {
                    if let Some(why) = refuse_reason_for_json(&out_val) {
                        refuse(&why);
                    }
                    if let Some(ui) = out_val
                        .get("hookSpecificOutput")
                        .and_then(|h| h.get("updatedInput"))
                        .filter(|v| v.as_object().is_some())
                    {
                        call.insert("tool_input".to_string(), ui.clone());
                        payload_bytes = call.to_compact_string().into_bytes();
                        changed = true;
                    }
                }
            }
        }
        if res.rc != 0 && hook.on_failure == "block" {
            let timeout_note = if res.rc == 124 {
                format!(" (it ran past its {}s)", hook.timeout_secs)
            } else {
                String::new()
            };
            let tail = tail_400_trimmed(&res.stderr);
            refuse(&format!(
                "conveyor: the guard {name} exited {}{timeout_note} and the guard settings mark its failure as blocking: the call is refused. {tail}",
                res.rc
            ));
        }
    }

    if changed {
        let ti = call.get("tool_input").cloned().unwrap_or(Value::Null);
        let wrapped = Value::Object(vec![("updatedInput".to_string(), ti)]);
        let _ = writeln!(io::stdout(), "{}", wrapped.to_compact_string());
    }
    process::exit(0);
}
