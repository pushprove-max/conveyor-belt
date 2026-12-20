// SPDX-License-Identifier: Apache-2.0
// `dispatch` mode: exact parity with conveyor/guard-dispatch.sh.

use std::io::{self, Read, Write};
use std::path::Path;
use std::process;

use crate::exec;
use crate::fastpath::FastScreener;
use crate::guardfail;
use crate::json::{self, Value};
use crate::shaccel;

fn refuse(msg: &str) -> ! {
    let _ = writeln!(io::stderr(), "{msg}");
    process::exit(2);
}

enum OutKind {
    Refuse,
    Json(Value),
    Text,
}

/// Classifies a hook's stdout identically to guard-dispatch.sh:78-79.
fn classify(stdout: &[u8]) -> OutKind {
    let Ok(vals) = json::parse_stream(stdout) else {
        return OutKind::Text;
    };
    if vals.len() != 1 {
        return OutKind::Text;
    }
    let val = vals.into_iter().next().unwrap();
    if val.as_object().is_none() {
        return OutKind::Text;
    }
    // Match jq short-circuit: .decision == "block" or .continue == false checked before .hookSpecificOutput.permissionDecision.
    if val.get("decision").and_then(Value::as_str) == Some("block")
        || val.get("continue").and_then(Value::as_bool) == Some(false)
    {
        return OutKind::Refuse;
    }
    match val.get("hookSpecificOutput") {
        None | Some(Value::Null) => OutKind::Json(val),
        Some(Value::Object(_)) => {
            let pd = val
                .get("hookSpecificOutput")
                .and_then(|h| h.get("permissionDecision"))
                .and_then(Value::as_str);
            if matches!(pd, Some("deny" | "ask")) {
                OutKind::Refuse
            } else {
                OutKind::Json(val)
            }
        }
        // Non-null, non-object hookSpecificOutput makes jq error and fall back to k=text.
        Some(_) => OutKind::Text,
    }
}

struct Captured {
    kind: OutKind,
    raw: Vec<u8>,
    name: String,
}

fn join_strings(objs: &[&Value], get_fn: impl Fn(&Value) -> Option<&Value>) -> Option<String> {
    let mut parts: Vec<&str> = Vec::new();
    for obj in objs {
        if let Some(Value::String(s)) = get_fn(obj) {
            parts.push(s.as_str());
        }
    }
    if parts.is_empty() {
        None
    } else {
        Some(parts.join("\n"))
    }
}

pub fn run(args: &[String]) -> ! {
    let mut conveyor_dir: Option<&Path> = None;
    let mut i = 0usize;
    if args.get(i).map(String::as_str) == Some("--conveyor-dir") {
        let Some(dir) = args.get(i + 1).filter(|s| !s.is_empty()) else {
            refuse("conveyor: the guard dispatcher was given no time-out or no hook command, so no guard ran: the call is refused");
        };
        conveyor_dir = Some(Path::new(dir.as_str()));
        i += 2;
    }
    let rest = &args[i..];
    if rest.is_empty() || rest.len() % 2 != 0 {
        refuse("conveyor: the guard dispatcher was given no time-out or no hook command, so no guard ran: the call is refused");
    }
    let mut hooks: Vec<(&str, u64, &str)> = Vec::with_capacity(rest.len() / 2);
    for pair in rest.chunks_exact(2) {
        let t_str = pair[0].as_str();
        let cmd = pair[1].as_str();
        if t_str.is_empty() || !t_str.bytes().all(|b| b.is_ascii_digit()) || cmd.is_empty() {
            refuse("conveyor: the guard dispatcher was given no time-out or no hook command, so no guard ran: the call is refused");
        }
        let Ok(t_secs) = t_str.parse::<u64>() else {
            refuse("conveyor: the guard dispatcher was given no time-out or no hook command, so no guard ran: the call is refused");
        };
        hooks.push((t_str, t_secs, cmd));
    }

    let mut env_vars: Option<Vec<(String, String)>> = None;
    let mut payload = Vec::new();
    if io::stdin().read_to_end(&mut payload).is_err() {
        refuse("conveyor: the guard dispatcher cannot read the call: the call is refused");
    }

    let mut screener = FastScreener::new(conveyor_dir);
    let mut outs: Vec<Captured> = Vec::new();
    let mut errs: Vec<u8> = Vec::new();

    for (t_str, t_secs, cmd) in hooks {
        if screener.can_skip(cmd, &payload) {
            continue;
        }
        let vars = env_vars.get_or_insert_with(|| shaccel::cached_env(conveyor_dir));
        let res = exec::run_hook(t_secs, cmd, &payload, None, vars);
        if res.rc == 2 {
            guardfail::guardrefused(cmd);
            let _ = io::stdout().write_all(&res.stdout);
            let _ = io::stderr().write_all(&res.stderr);
            process::exit(2);
        }
        if res.rc != 0 {
            guardfail::guardfail(t_str, cmd, res.rc, &res.stderr, &payload);
        }
        if res.stdout.is_empty() {
            errs.extend_from_slice(&res.stderr);
            continue;
        }
        let kind = classify(&res.stdout);
        if matches!(kind, OutKind::Refuse) {
            guardfail::guardrefused(cmd);
            let _ = io::stdout().write_all(&res.stdout);
            let _ = io::stderr().write_all(&res.stderr);
            process::exit(0);
        }
        errs.extend_from_slice(&res.stderr);
        outs.push(Captured {
            kind,
            raw: res.stdout,
            name: guardfail::guardname(cmd),
        });
    }

    if outs.len() <= 1 {
        let _ = io::stderr().write_all(&errs);
        if let Some(one) = outs.first() {
            let _ = io::stdout().write_all(&one.raw);
        }
        process::exit(0);
    }

    let mut json_objs: Vec<&Value> = Vec::new();
    let mut text: Vec<u8> = Vec::new();
    let mut rewriters: Vec<&str> = Vec::new();
    let mut names: Vec<&str> = Vec::new();

    for item in &outs {
        names.push(&item.name);
        match &item.kind {
            OutKind::Text => text.extend_from_slice(&item.raw),
            OutKind::Json(val) => {
                json_objs.push(val);
                if let Some(ui) = val
                    .get("hookSpecificOutput")
                    .and_then(|h| h.get("updatedInput"))
                {
                    if !matches!(ui, Value::Null) {
                        rewriters.push(&item.name);
                    }
                }
            }
            OutKind::Refuse => {}
        }
    }

    if rewriters.len() >= 2 {
        refuse(&format!(
            "conveyor: the guards {} each rewrote the call, and only one rewrite can run: the call is refused",
            rewriters.join(" ")
        ));
    }

    let _ = io::stderr().write_all(&errs);
    if json_objs.is_empty() {
        let _ = io::stdout().write_all(&text);
        process::exit(0);
    }
    let _ = io::stderr().write_all(&text);

    let mut merged = Value::Object(Vec::new());
    for obj in &json_objs {
        merged.jq_merge((*obj).clone());
    }
    let ctx = join_strings(&json_objs, |o| {
        o.get("hookSpecificOutput")
            .and_then(|h| h.get("additionalContext"))
    });
    if let Some(joined) = ctx {
        if !matches!(merged.get("hookSpecificOutput"), Some(Value::Object(_))) {
            merged.insert("hookSpecificOutput".to_string(), Value::Object(Vec::new()));
        }
        if let Some(entries) = merged.as_object_mut() {
            if let Some((_, hso)) = entries.iter_mut().find(|(k, _)| k == "hookSpecificOutput") {
                hso.insert("additionalContext".to_string(), Value::String(joined));
            }
        }
    }
    if let Some(joined_sys) = join_strings(&json_objs, |o| o.get("systemMessage")) {
        merged.insert("systemMessage".to_string(), Value::String(joined_sys));
    }
    let _ = writeln!(io::stdout(), "{}", merged.to_compact_string());
    process::exit(0);
}
