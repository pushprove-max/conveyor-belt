// SPDX-License-Identifier: Apache-2.0
// The read-manifest tracer of a test run: an LD_PRELOAD library (Linux, glibc) that writes, one a line, each path a
// process and its children read to $CONVEYOR_DEPS_OUT. lib/testcache.sh cachedeps() builds it; with no
// $CONVEYOR_DEPS_OUT it records nothing. The repository is $CONVEYOR_DEPS_ROOT (when unset, the folder each traced process
// starts in, so a run sets it). Lines:
//   F <relpath>  a file in the repository that was read, run, or looked at (stat, access, readlink) and exists
//   M <relpath>  a path in the repository that was looked for and is missing (ENOENT, ENOTDIR)
//   D <relpath>  a folder in the repository that was opened or listed (opendir, open of a folder): a file added to it
//                can change the run
//   F <link>     a read under a CONVEYOR_DEPS_LINKS target. tc_store adds the package inputs.
//   f,m,d <abspath>  the same three kinds outside the repository. f and d append a tab and the observed version.
// Paths escape newline as \n and backslash as \\.
// Paths in .git/objects are ignored. Linked targets are recorded even in $TMPDIR. For other paths, the deeper of
// $TMPDIR (ignore) and the repository (record) wins when one holds the other.
// The allowed folders: /usr, /lib, /etc/ld.so*, /proc, /dev (and /dev/shm), /tmp; and the system
// files the owner allowed: /bin/sh (git runs it for a push to a local origin), /etc/ssl, /etc/ubuntu-fips and
// /var/lib/crypto-config (libssl reads them as python starts its hash module). runtime_probe also allows Node's
// program load with CONVEYOR_DEPS_NODE, its lock clock calibration and its isolate's initial memory sizing. A write-only
// open is not a read and is not recorded; a folder only looked at (stat) is not recorded. Paths are made
// absolute and cut of . and .. by their text, not by following links: a link counts as its own path, F even when it
// leads to a folder. An open or a run through a link records the file it leads to as well, as that is what it reads.
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>
#ifdef __GLIBC__
#include <execinfo.h>
#endif

static char root[PATH_MAX], tmp[PATH_MAX], out[PATH_MAX];
static char *links, *links_end;
static int ready;
static __thread int busy;
enum { STATUS_SIZE = 160 };
static char *failed;

static void trace_error(const char *reason, int error) {
  if (failed && __atomic_exchange_n(failed, '1', __ATOMIC_RELAXED) != ' ') return;
  char message[STATUS_SIZE];
  snprintf(message, sizeof message, "%.48s[%d]: %s%s%s", program_invocation_short_name,
           getpid(), reason, error ? ": " : "", error ? strerror(error) : "");
  for (char *p = message; *p; p++) if (*p == '\r' || *p == '\n') *p = ' ';
  if (failed) {
    failed[STATUS_SIZE - 1] = ' ';
    memcpy(failed + 1, message, strlen(message));
  } else {
    char path[sizeof out + sizeof ".failed"];
    snprintf(path, sizeof path, "%s.failed", out);
    int fd = syscall(SYS_openat, AT_FDCWD, path, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL, 0600);
    if (fd >= 0) {
      if (syscall(SYS_write, fd, message, strlen(message)) != (ssize_t)strlen(message))
        dprintf(STDERR_FILENO, "tc: %s\n", message);
      syscall(SYS_close, fd);
    } else if (errno != EEXIST) {
      mkdir(path, 0700);
      dprintf(STDERR_FILENO, "tc: %s\n", message);
    }
  }
}

// A fork can lose access to the entire trace directory and close every fd. Keep a shared message, never an fd.
static void trace_status(void) {
  char path[sizeof out + sizeof ".status"];
  snprintf(path, sizeof path, "%s.status", out);
  int flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW;
  int fd = syscall(SYS_openat, AT_FDCWD, path, flags | O_CREAT | O_EXCL, 0600);
  // Allocate the message before mapping it. A sparse page can fault on a full disk.
  if (fd >= 0) {
    char initial[STATUS_SIZE];
    memset(initial, ' ', sizeof initial);
    initial[STATUS_SIZE - 1] = '0'; // A short write cannot leave a success mark.
    if (syscall(SYS_write, fd, initial, sizeof initial) != sizeof initial) {
      syscall(SYS_close, fd);
      trace_error("initialize trace status", 0);
      return;
    }
  } else if (errno == EEXIST) fd = syscall(SYS_openat, AT_FDCWD, path, flags);
  if (fd >= 0) {
    struct stat st;
    if (!fstat(fd, &st) && st.st_size == STATUS_SIZE) {
      void *p = mmap(NULL, STATUS_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
      if (p != MAP_FAILED) failed = p;
    }
    syscall(SYS_close, fd);
  }
  if (!failed) {
    trace_error("cannot map trace status", 0);
    return;
  }
  // Bubblewrap can remount the trace read-only, then exec drops this mapping.
  char exe[PATH_MAX];
  ssize_t n = syscall(SYS_readlinkat, AT_FDCWD, "/proc/self/exe", exe, sizeof exe);
  if (n >= 6 && !memcmp(exe + n - 6, "/bwrap", 6)) trace_error("sandbox can hide reads", 0);
}

static void real_path(const char *in, char *res) { // the path with links followed, else as given
  if (!realpath(in, res)) snprintf(res, PATH_MAX, "%s", in);
}

__attribute__((constructor)) static void deps_init(void) {
  const char *o = getenv("CONVEYOR_DEPS_OUT"), *r = getenv("CONVEYOR_DEPS_ROOT"), *t = getenv("TMPDIR");
  char cwd[PATH_MAX];
  if (!o || !*o) return;
  snprintf(out, sizeof out, "%s", o);
  trace_status();
  if (r && *r) real_path(r, root);
  else if (getcwd(cwd, sizeof cwd)) real_path(cwd, root);
  else return;
  if (t && *t) real_path(t, tmp);
  const char *map = getenv("CONVEYOR_DEPS_LINKS");
  if (map && *map) {
    links = strdup(map);
    if (!links) { trace_error("copy links", errno); return; }
    links_end = links + strlen(map);
    for (char *s = links; *s; s++) if (*s == '\t' || *s == '\n') *s = 0;
  }
  ready = 1;
}

// The absolute path of <p> as seen from <dirfd>, cut of ., .. and repeated slashes; 0 when it cannot be made.
static int absolute(int dirfd, const char *p, char *res) {
  char base[PATH_MAX], joined[2 * PATH_MAX + 2], link[64];
  if (!p || !*p) return 0;
  if (p[0] == '/') snprintf(joined, sizeof joined, "%s", p);
  else {
    if (dirfd == AT_FDCWD) { if (!getcwd(base, sizeof base)) return 0; }
    else {
      ssize_t n;
      snprintf(link, sizeof link, "/proc/self/fd/%d", dirfd);
      n = syscall(SYS_readlinkat, AT_FDCWD, link, base, sizeof base - 1);
      if (n <= 0) return 0;
      base[n] = 0;
    }
    snprintf(joined, sizeof joined, "%s/%s", base, p);
  }
  size_t len = 0;
  char *s = joined, *e;
  for (; *s; s = e) {
    while (*s == '/') s++;
    if (!*s) break;
    e = strchr(s, '/');
    if (!e) e = s + strlen(s);
    size_t n = (size_t)(e - s);
    if (n == 1 && s[0] == '.') continue;
    if (n == 2 && s[0] == '.' && s[1] == '.') { while (len > 0 && res[--len] != '/') {} continue; }
    if (len + n + 2 > PATH_MAX) return 0;
    res[len++] = '/';
    memcpy(res + len, s, n);
    len += n;
  }
  if (!len) res[len++] = '/';
  res[len] = 0;
  return 1;
}

// The length of <dir> when <p> is it or is in it, else 0.
static size_t under(const char *p, const char *dir) {
  size_t n = strlen(dir);
  if (!n) return 0;
  if (n == 1 && *dir == '/') return 1;
  return strncmp(p, dir, n) == 0 && (p[n] == 0 || p[n] == '/') ? n : 0;
}

// Node sizes its heap in node::NewIsolate. Its locks use the CPU clock.
// A test opening the very same file is still an outside read. Without caller information, record it.
static int runtime_probe(const char *p) {
#ifdef __GLIBC__
  const char *name, *file = strrchr(p, '/') + 1;
  // Bash starts the node on PATH and V8 maps its own code. tc_digest keys on this tool's version.
  if (!strcmp(file, "node")) {
    const char *node = getenv("CONVEYOR_DEPS_NODE");
    char path[PATH_MAX];
    if (!node || !realpath(node, path) || strcmp(p, path)) return 0;
    name = "RemapPages";
  } else if (strcmp(program_invocation_short_name, "node")) return 0;
  else if (!strcmp(p, "/sys/devices/system/cpu/cpu0/tsc_freq_khz")) name = "NominalCPUFrequency";
  else if (under(p, "/sys/fs/cgroup") && (!strcmp(file, "memory.max") || !strcmp(file, "memory.high")))
    name = "_ZN4node10NewIsolateE"; // libuv alone also matches process.constrainedMemory() in a test.
  else return 0;
  void *frames[12];
  int n = backtrace(frames, 12);
  for (int i = 0; i < n; i++) {
    Dl_info info;
    if (!dladdr(frames[i], &info) || !info.dli_sname) continue;
    if (strstr(info.dli_sname, name) || (!strcmp(file, "node") && !strcmp(info.dli_sname, "execve"))) return 1;
  }
#endif
  return 0;
}

static int allowed(const char *p) {
  return under(p, "/usr") || under(p, "/lib") || strncmp(p, "/etc/ld.so", 10) == 0 || under(p, "/proc")
         || under(p, "/dev") || under(p, "/tmp") // /dev holds /dev/shm
         || strcmp(p, "/bin/sh") == 0 || under(p, "/etc/ssl") || strcmp(p, "/etc/ubuntu-fips") == 0
         || under(p, "/var/lib/crypto-config") || runtime_probe(p);
}

// Exact matches only. A collision, a long line or a busy slot costs another append.
static int repeated(const char *line, size_t n) {
  static struct slot { atomic_int busy; pid_t pid; char text[256]; } seen[256];
  if (n > sizeof seen[0].text) return 0;
  unsigned h = 0;
  for (size_t i = 0; i < n; i++) h = h * 31 + (unsigned char)line[i];
  struct slot *s = &seen[h % 256];
  if (atomic_exchange(&s->busy, 1)) return 0;
  pid_t pid = getpid();
  int same = s->pid == pid && !memcmp(s->text, line, n); // only the last byte can be a newline
  if (!same) {
    memcpy(s->text, line, n);
    s->pid = pid;
  }
  atomic_store(&s->busy, 0);
  return same;
}

static void emit(char kind, const char *p, const struct stat *st) {
  char line[2 * PATH_MAX + 128];
  const char *path = p;
  size_t n = 0;
  line[n++] = kind;
  line[n++] = ' ';
  for (; *p; p++) {
    if (*p == '\n' || *p == '\\') { line[n++] = '\\'; line[n++] = *p == '\n' ? 'n' : '\\'; }
    else line[n++] = *p;
  }
  // The suite can still be running when a writer replaces an earlier file's input.
  if (st) {
    n += snprintf(line + n, sizeof line - n, "\t%u", st->st_mode);
    if (kind != 'f' || (!under(path, "/sys") && !under(path, "/run")))
      n += snprintf(line + n, sizeof line - n, ":%llu:%llu:%lld:%lld:%ld",
                    (unsigned long long)st->st_dev, (unsigned long long)st->st_ino,
                    (long long)st->st_size, (long long)st->st_ctim.tv_sec, st->st_ctim.tv_nsec);
  }
  line[n++] = '\n';
  if (repeated(line, n)) return;
  int fd = (int)syscall(SYS_openat, AT_FDCWD, out, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0600);
  if (fd >= 0) {
    ssize_t w = syscall(SYS_write, fd, line, n); // one append keeps lines from different processes whole
    int error = errno;
    int closed = syscall(SYS_close, fd);
    if (w != (ssize_t)n) trace_error("incomplete append", w < 0 ? error : 0);
    else if (closed) trace_error("close manifest", errno);
  } else trace_error("open manifest", errno);
}

// Records the absolute path <a> after a call that succeeded (<ok>) or failed with errno <err>; busy is set. <listed>:
// the call opens a folder to list it, so a folder there is a D line; else a folder is none. A link is looked at itself
// (no follow): a link to a folder is a file, F.
static void record_abs(const char *a, int ok, int err, int listed) {
  struct stat st;
  static const char objects[] = "/.git/objects";
  size_t alen = strlen(a), olen = sizeof objects - 1;
  if (strstr(a, "/.git/objects/") || (alen >= olen && strcmp(a + alen - olen, objects) == 0)) return;
  size_t r = under(a, root), t = tmp[0] ? under(a, tmp) : 0;
  if (!ok && err != ENOENT && err != ENOTDIR) return;
  if (links) {
    for (const char *s = links; s < links_end;) {
      const char *rel = s + strlen(s) + 1;
      if (rel >= links_end) break;
      if (under(a, s) || (r && a[r] && under(a + r + 1, rel))) { emit('F', rel, NULL); return; }
      s = rel + strlen(rel) + 1;
    }
  }
  if (t && t >= r) return;
  // busy: this call records nothing
  int found = ok && fstatat(AT_FDCWD, a, &st, AT_SYMLINK_NOFOLLOW) == 0;
  int dir = found && S_ISDIR(st.st_mode);
  if (dir && !listed) return;
  if (r) {
    const char *rel = a[r] ? a + r + 1 : ".";
    if (r == 1) rel = a[1] ? a + 1 : ".";
    emit(!ok ? 'M' : dir ? 'D' : 'F', rel, NULL);
  } else if (!allowed(a)) emit(!ok ? 'm' : dir ? 'd' : 'f', a, found ? &st : NULL);
}

// Records the path <p> (from <dirfd>) after a call that succeeded (<ok>) or failed with errno <err>. <listed>: the
// call opens a folder to list it (opendir, open with O_DIRECTORY). <follow>: the call reads what the path leads to
// (an open, a run), so when a link is on the path, the file it leads to is recorded too.
static void record(int dirfd, const char *p, int ok, int err, int listed, int follow) {
  char a[PATH_MAX], target[PATH_MAX];
  if (!ready || busy) return;
  busy = 1;
  if (absolute(dirfd, p, a)) {
    record_abs(a, ok, err, listed);
    if (ok && follow && realpath(a, target) && strcmp(target, a) != 0)
      record_abs(target, 1, 0, listed);
  }
  busy = 0;
}

#define REAL(name) static __typeof__(name) *real_; if (!real_) real_ = (__typeof__(name) *)dlsym(RTLD_NEXT, #name)
#define DONE(call, path, dirfd, flags_read, listed, follow) \
  int err_ = errno; if (flags_read) record(dirfd, path, (call), err_, listed, follow); errno = err_

static int reads(int flags) { return (flags & O_ACCMODE) != O_WRONLY; }
// O_TMPFILE holds the O_DIRECTORY bit: such an open makes a file in the folder and lists nothing.
static int lists(int flags) { return (flags & O_DIRECTORY) && (flags & O_TMPFILE) != O_TMPFILE; }
// The mode argument is there only with O_CREAT or the whole of O_TMPFILE: an open with O_DIRECTORY alone has none.
static mode_t mode_of(int flags, va_list ap) {
  return (flags & O_CREAT) || (flags & O_TMPFILE) == O_TMPFILE ? (mode_t)va_arg(ap, int) : 0;
}

int open(const char *p, int flags, ...) {
  va_list ap; va_start(ap, flags); mode_t m = mode_of(flags, ap); va_end(ap);
  REAL(open);
  int rc = real_(p, flags, m);
  DONE(rc >= 0, p, AT_FDCWD, reads(flags), lists(flags), 1);
  return rc;
}
int open64(const char *p, int flags, ...) {
  va_list ap; va_start(ap, flags); mode_t m = mode_of(flags, ap); va_end(ap);
  REAL(open64);
  int rc = real_(p, flags, m);
  DONE(rc >= 0, p, AT_FDCWD, reads(flags), lists(flags), 1);
  return rc;
}
int openat(int dirfd, const char *p, int flags, ...) {
  va_list ap; va_start(ap, flags); mode_t m = mode_of(flags, ap); va_end(ap);
  REAL(openat);
  int rc = real_(dirfd, p, flags, m);
  DONE(rc >= 0, p, dirfd, reads(flags), lists(flags), 1);
  return rc;
}
int openat64(int dirfd, const char *p, int flags, ...) {
  va_list ap; va_start(ap, flags); mode_t m = mode_of(flags, ap); va_end(ap);
  REAL(openat64);
  int rc = real_(dirfd, p, flags, m);
  DONE(rc >= 0, p, dirfd, reads(flags), lists(flags), 1);
  return rc;
}
static int fopen_reads(const char *mode) { return mode && (mode[0] == 'r' || strchr(mode, '+')); }
FILE *fopen(const char *p, const char *mode) {
  REAL(fopen);
  FILE *f = real_(p, mode);
  DONE(f != NULL, p, AT_FDCWD, fopen_reads(mode), 0, 1);
  return f;
}
FILE *fopen64(const char *p, const char *mode) {
  REAL(fopen64);
  FILE *f = real_(p, mode);
  DONE(f != NULL, p, AT_FDCWD, fopen_reads(mode), 0, 1);
  return f;
}
int stat(const char *p, struct stat *st) {
  REAL(stat);
  int rc = real_(p, st);
  DONE(rc == 0, p, AT_FDCWD, 1, 0, 0);
  return rc;
}
int lstat(const char *p, struct stat *st) {
  REAL(lstat);
  int rc = real_(p, st);
  DONE(rc == 0, p, AT_FDCWD, 1, 0, 0);
  return rc;
}
int fstatat(int dirfd, const char *p, struct stat *st, int flags) {
  REAL(fstatat);
  int rc = real_(dirfd, p, st, flags);
  DONE(rc == 0, p, dirfd, p && *p, 0, 0); // an empty path with AT_EMPTY_PATH is the open file itself
  return rc;
}
// The names a program built for large files calls (dash's test, for one) in place of stat, lstat and fstatat.
int stat64(const char *p, struct stat64 *st) {
  REAL(stat64);
  int rc = real_(p, st);
  DONE(rc == 0, p, AT_FDCWD, 1, 0, 0);
  return rc;
}
int lstat64(const char *p, struct stat64 *st) {
  REAL(lstat64);
  int rc = real_(p, st);
  DONE(rc == 0, p, AT_FDCWD, 1, 0, 0);
  return rc;
}
int fstatat64(int dirfd, const char *p, struct stat64 *st, int flags) {
  REAL(fstatat64);
  int rc = real_(dirfd, p, st, flags);
  DONE(rc == 0, p, dirfd, p && *p, 0, 0);
  return rc;
}
int statx(int dirfd, const char *p, int flags, unsigned int mask, struct statx *st) {
  REAL(statx);
  int rc = real_(dirfd, p, flags, mask, st);
  DONE(rc == 0, p, dirfd, p && *p, 0, 0);
  return rc;
}
int access(const char *p, int mode) {
  REAL(access);
  int rc = real_(p, mode);
  DONE(rc == 0, p, AT_FDCWD, 1, 0, 0);
  return rc;
}
int faccessat(int dirfd, const char *p, int mode, int flags) { // bash's -r, -w and -x tests, dash's too
  REAL(faccessat);
  int rc = real_(dirfd, p, mode, flags);
  DONE(rc == 0, p, dirfd, 1, 0, 0);
  return rc;
}
ssize_t readlink(const char *p, char *buf, size_t size) {
  REAL(readlink);
  ssize_t rc = real_(p, buf, size);
  DONE(rc >= 0, p, AT_FDCWD, 1, 0, 0);
  return rc;
}
DIR *opendir(const char *p) {
  REAL(opendir);
  DIR *d = real_(p);
  DONE(d != NULL, p, AT_FDCWD, 1, 1, 1);
  return d;
}
int execve(const char *p, char *const argv[], char *const envp[]) {
  REAL(execve);
  int err_ = errno, ok = syscall(SYS_faccessat, AT_FDCWD, p, F_OK) == 0; // the raw call: access() here is traced
  record(AT_FDCWD, p, ok, errno, 0, 1); // recorded before: a successful execve does not return
  errno = err_;
  return real_(p, argv, envp);
}
