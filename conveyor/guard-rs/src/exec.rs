// SPDX-License-Identifier: Apache-2.0
// Subprocess execution in a dedicated process group with concurrent stdin/stdout/stderr draining
// and TERM -> 5s -> KILL reaping (parity with `timeout --kill-after=5 <t> bash -c <cmd>`).

use std::io::{Read, Write};
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

const KILL_AFTER: Duration = Duration::from_secs(5);

pub struct RunOutput {
    pub rc: i32,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
}

/// Runs `bash -c <cmd>` with `timeout_secs` (0 disables timeout), feeding `stdin_bytes` and
/// draining stdout/stderr concurrently on separate threads.
pub fn run_hook(
    timeout_secs: u64,
    cmd: &str,
    stdin_bytes: &[u8],
    cwd: Option<&Path>,
    env_vars: &[(String, String)],
) -> RunOutput {
    let mut command = Command::new("bash");
    command
        .arg("-c")
        .arg(cmd)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(dir) = cwd {
        command.current_dir(dir);
    }
    for (k, v) in env_vars {
        command.env(k, v);
    }
    // Put the hook in its own process group so timeout signals reach grandchildren too.
    unsafe {
        command.pre_exec(|| {
            if libc::setpgid(0, 0) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }

    let mut child = match command.spawn() {
        Ok(c) => c,
        Err(e) => {
            return RunOutput {
                rc: if e.kind() == std::io::ErrorKind::NotFound {
                    127
                } else {
                    126
                },
                stdout: Vec::new(),
                stderr: format!("bash: {e}\n").into_bytes(),
            };
        }
    };

    let mut child_stdin = child.stdin.take();
    let mut child_stdout = child.stdout.take();
    let mut child_stderr = child.stderr.take();

    let input_owned = stdin_bytes.to_vec();
    let writer = thread::spawn(move || {
        if let Some(mut sin) = child_stdin.take() {
            let _ = sin.write_all(&input_owned);
            let _ = sin.flush();
        }
    });
    let out_reader = thread::spawn(move || {
        let mut buf = Vec::new();
        if let Some(mut sout) = child_stdout.take() {
            let _ = sout.read_to_end(&mut buf);
        }
        buf
    });
    let err_reader = thread::spawn(move || {
        let mut buf = Vec::new();
        if let Some(mut serr) = child_stderr.take() {
            let _ = serr.read_to_end(&mut buf);
        }
        buf
    });

    let rc = wait_with_timeout(&mut child, timeout_secs);
    let _ = writer.join();
    let stdout = out_reader.join().unwrap_or_default();
    let stderr = err_reader.join().unwrap_or_default();

    RunOutput { rc, stdout, stderr }
}

fn wait_with_timeout(child: &mut Child, timeout_secs: u64) -> i32 {
    if timeout_secs == 0 {
        return match child.wait() {
            Ok(st) => exit_code_from_status(st),
            Err(_) => 1,
        };
    }

    let deadline = Instant::now() + Duration::from_secs(timeout_secs);
    if let Some(status) = wait_until_deadline(child, deadline) {
        return exit_code_from_status(status);
    }

    // Timeout reached: send SIGTERM to the entire process group, wait up to 5s, then SIGKILL.
    let pid = child.id() as libc::pid_t;
    signal_group(pid, libc::SIGTERM);

    let kill_deadline = Instant::now() + KILL_AFTER;
    if wait_until_deadline(child, kill_deadline).is_some() {
        return 124;
    }

    signal_group(pid, libc::SIGKILL);
    let _ = child.wait();
    137
}

struct OwnedFd(libc::c_int);

impl Drop for OwnedFd {
    fn drop(&mut self) {
        unsafe {
            libc::close(self.0);
        }
    }
}

/// Waits for `child` to exit until `deadline` using pidfd_open+poll on Linux or kqueue NOTE_EXIT
/// on BSD/macOS so exit is observed immediately without polling naps. Returns `None` on timeout.
fn wait_until_deadline(child: &mut Child, deadline: Instant) -> Option<std::process::ExitStatus> {
    if let Ok(Some(st)) = child.try_wait() {
        return Some(st);
    }
    let pid = child.id() as libc::pid_t;
    match wait_pid_event(pid, deadline) {
        EventWait::Exited => child.wait().ok(),
        EventWait::TimedOut => None,
        EventWait::Unavailable => wait_until_deadline_fallback(child, deadline),
    }
}

enum EventWait {
    Exited,
    TimedOut,
    Unavailable,
}

#[cfg(target_os = "linux")]
fn wait_pid_event(pid: libc::pid_t, deadline: Instant) -> EventWait {
    // SAFETY: SYS_pidfd_open returns a new fd referring to `pid` (still our unreaped child, so no PID reuse).
    let raw_fd = unsafe { libc::syscall(libc::SYS_pidfd_open, pid, 0 as libc::c_uint) };
    if raw_fd < 0 {
        let err = std::io::Error::last_os_error().raw_os_error().unwrap_or(0);
        return if err == libc::ESRCH {
            EventWait::Exited
        } else {
            EventWait::Unavailable
        };
    }
    let fd = OwnedFd(raw_fd as libc::c_int);
    loop {
        let now = Instant::now();
        if now >= deadline {
            return EventWait::TimedOut;
        }
        let rem = deadline - now;
        let timeout_ms =
            ((rem.as_nanos() + 999_999) / 1_000_000).min(i32::MAX as u128) as libc::c_int;
        let mut pfd = libc::pollfd {
            fd: fd.0,
            events: libc::POLLIN,
            revents: 0,
        };
        let rc = unsafe { libc::poll(&mut pfd, 1, timeout_ms) };
        if rc > 0 {
            return EventWait::Exited;
        }
        if rc == 0 {
            return EventWait::TimedOut;
        }
        let err = std::io::Error::last_os_error().raw_os_error().unwrap_or(0);
        if err != libc::EINTR {
            return EventWait::Unavailable;
        }
    }
}

#[cfg(any(
    target_os = "macos",
    target_os = "freebsd",
    target_os = "openbsd",
    target_os = "netbsd",
    target_os = "dragonfly"
))]
fn wait_pid_event(pid: libc::pid_t, deadline: Instant) -> EventWait {
    let raw_kq = unsafe { libc::kqueue() };
    if raw_kq < 0 {
        return EventWait::Unavailable;
    }
    let kq = OwnedFd(raw_kq);
    let change = libc::kevent {
        ident: pid as usize,
        filter: libc::EVFILT_PROC,
        flags: libc::EV_ADD | libc::EV_ONESHOT,
        fflags: libc::NOTE_EXIT,
        data: 0,
        udata: std::ptr::null_mut(),
    };
    let zero = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    let reg = unsafe { libc::kevent(kq.0, &change, 1, std::ptr::null_mut(), 0, &zero) };
    if reg < 0 {
        let err = std::io::Error::last_os_error().raw_os_error().unwrap_or(0);
        return if err == libc::ESRCH {
            EventWait::Exited
        } else {
            EventWait::Unavailable
        };
    }
    loop {
        let now = Instant::now();
        if now >= deadline {
            return EventWait::TimedOut;
        }
        let rem = deadline - now;
        let ts = libc::timespec {
            tv_sec: rem.as_secs().min(i64::MAX as u64) as libc::time_t,
            tv_nsec: rem.subsec_nanos() as libc::c_long,
        };
        let mut ev: libc::kevent = unsafe { std::mem::zeroed() };
        let rc = unsafe { libc::kevent(kq.0, std::ptr::null(), 0, &mut ev, 1, &ts) };
        if rc > 0 {
            return EventWait::Exited;
        }
        if rc == 0 {
            return EventWait::TimedOut;
        }
        let err = std::io::Error::last_os_error().raw_os_error().unwrap_or(0);
        if err != libc::EINTR {
            return EventWait::Unavailable;
        }
    }
}

#[cfg(not(any(
    target_os = "linux",
    target_os = "macos",
    target_os = "freebsd",
    target_os = "openbsd",
    target_os = "netbsd",
    target_os = "dragonfly"
)))]
fn wait_pid_event(_pid: libc::pid_t, _deadline: Instant) -> EventWait {
    EventWait::Unavailable
}

fn wait_until_deadline_fallback(
    child: &mut Child,
    deadline: Instant,
) -> Option<std::process::ExitStatus> {
    loop {
        match child.try_wait() {
            Ok(Some(st)) => return Some(st),
            Ok(None) => {}
            Err(_) => return None,
        }
        let now = Instant::now();
        if now >= deadline {
            return None;
        }
        thread::sleep(Duration::from_millis(1).min(deadline - now));
    }
}

fn signal_group(pid: libc::pid_t, sig: libc::c_int) {
    unsafe {
        if libc::killpg(pid, sig) != 0 {
            let _ = libc::kill(pid, sig);
        }
    }
}

fn exit_code_from_status(status: std::process::ExitStatus) -> i32 {
    if let Some(code) = status.code() {
        code
    } else if let Some(sig) = status.signal() {
        128 + sig
    } else {
        1
    }
}
