// SPDX-License-Identifier: Apache-2.0
// Stateless Rust prototype implementing conveyor guard dispatch, run, and eval modes.

mod dispatch;
mod eval;
mod exec;
mod fastpath;
mod glob;
mod guardfail;
mod json;
mod regex;
mod run;
mod shaccel;

use std::env;
use std::io::{self, Write};
use std::process;

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    let Some((mode, rest)) = args.split_first() else {
        let _ = writeln!(
            io::stderr(),
            "usage: conveyor-guard <dispatch|run|eval> ..."
        );
        process::exit(2);
    };
    match mode.as_str() {
        "dispatch" => dispatch::run(rest),
        "run" => run::run(rest),
        "eval" => eval::run(rest),
        other => {
            let _ = writeln!(
                io::stderr(),
                "conveyor-guard: unknown mode {other:?} (expected dispatch, run, or eval)"
            );
            process::exit(2);
        }
    }
}
