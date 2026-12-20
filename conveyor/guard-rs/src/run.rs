// SPDX-License-Identifier: Apache-2.0
// `run` mode: exact parity with conveyor/guardrun.sh.

use std::io::{self, Read, Write};
use std::process;

use crate::exec;
use crate::guardfail;

fn refuse(msg: &str) -> ! {
    let _ = writeln!(io::stderr(), "{msg}");
    process::exit(2);
}

pub fn run(args: &[String]) -> ! {
    let t_str = args.first().map(String::as_str).unwrap_or("60");
    let cmd = args.get(1).map(String::as_str).unwrap_or("");
    if t_str.is_empty() || !t_str.bytes().all(|b| b.is_ascii_digit()) || cmd.is_empty() {
        refuse("conveyor: the guard runner was given no time-out or no hook command, so no guard ran: the call is refused");
    }
    let Ok(t_secs) = t_str.parse::<u64>() else {
        refuse("conveyor: the guard runner was given no time-out or no hook command, so no guard ran: the call is refused");
    };
    let mut payload = Vec::new();
    if io::stdin().read_to_end(&mut payload).is_err() {
        refuse("conveyor: the guard runner cannot read the call: the call is refused");
    }
    let res = exec::run_hook(t_secs, cmd, &payload, None, &[]);
    if res.rc == 0 || res.rc == 2 {
        let _ = io::stdout().write_all(&res.stdout);
        let _ = io::stderr().write_all(&res.stderr);
        process::exit(res.rc);
    }
    guardfail::guardfail(t_str, cmd, res.rc, &res.stderr, &payload);
}
