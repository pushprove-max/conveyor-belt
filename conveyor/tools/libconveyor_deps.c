// SPDX-License-Identifier: Apache-2.0
// The read-manifest tracer of a test run: an LD_PRELOAD library (Linux, glibc) that writes, one a line, each path a
// process and its children read to $CONVEYOR_DEPS_OUT. lib/testcache.sh cachedeps() builds it; with no
// $CONVEYOR_DEPS_OUT it records nothing. The repository is $CONVEYOR_DEPS_ROOT (when unset, the folder each traced process
// starts in, so a run sets it). Lines:
//   F <relpath>  a file in the repository that was read, run, or looked at (stat, access, readlink) and exists
//   M <relpath>  a path in the repository that was looked for and is missing (ENOENT, ENOTDIR)
//   D <relpath>  a folder in the repository that was opened or listed (opendir, scandir, open of a folder): a file added to it
//                can change the run
//   F <link>     a read under a CONVEYOR_DEPS_LINKS target. tc_store adds the package inputs.
//   L <relpath>  a code load. S is a metadata probe, counted whole unless paired with L.
//   N <offset>   end of an append to .calls (B Bash bindings, P Python module, C call, I inspection).
//   B <pid>, A <pid>  Bubblewrap launch and acknowledgement from the traced payload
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
#include <stdint.h>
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

static char root[PATH_MAX], tmp[PATH_MAX], out[PATH_MAX], out_real[PATH_MAX];
static char *links, *links_end, *binds, *binds_end;
static void sandbox(int argc, char **argv);
static int ready;
static __thread int busy;
enum { STATUS_SIZE = 160 };
static char *failed;
static void functions_init(void);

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
}

static void real_path(const char *in, char *res) { // the path with links followed, else as given
  if (!realpath(in, res)) snprintf(res, PATH_MAX, "%s", in);
}

__attribute__((constructor)) static void deps_init(int argc, char **argv) {
  const char *o = getenv("CONVEYOR_DEPS_OUT"), *r = getenv("CONVEYOR_DEPS_ROOT"), *t = getenv("TMPDIR");
  char cwd[PATH_MAX];
  if (!o || !*o) return;
  snprintf(out, sizeof out, "%s", o);
  real_path(out, out_real);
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
  sandbox(argc, argv);
  // The launcher builds a temporary root. Its inputs are the parsed sources below.
  if (getenv("CONVEYOR_DEPS_LAUNCH")) return;
  ready = 1;
  if (!binds) functions_init();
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
    if (kind != 'f' || (!under(path, "/sys") && !under(path, "/run") && strncmp(path, "/var/run/", 9) != 0))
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

// Keep call records separate. The read manifest carries the end offset of each
// append so even a truncation on a line boundary loses all fine-grained hits.
static void mark(const char *event) {
  char path[sizeof out + 8], line[2 * PATH_MAX], end[32];
  int n = snprintf(line, sizeof line, "%s\n", event);
  if (n >= sizeof line || strchr(event, '\n')) { trace_error("invalid function mark", 0); return; }
  if (repeated(line, n)) return;
  snprintf(path, sizeof path, "%s.calls", out);
  int fd = syscall(SYS_openat, AT_FDCWD, path, O_CREAT | O_APPEND | O_WRONLY | O_CLOEXEC, 0600);
  if (fd < 0) { trace_error("open function marks", errno); return; }
  off_t pos = syscall(SYS_write, fd, line, n) == n ? lseek(fd, 0, SEEK_CUR) : -1;
  if (syscall(SYS_close, fd) || pos < 0) { trace_error("append function mark", errno); return; }
  snprintf(end, sizeof end, "%lld", (long long)pos);
  emit('N', end, NULL);
}

// Bash 5 loadable builtin ABI. Only a successful source with all definitions
// accounted for can narrow a read. The mark precedes even exit, exec and forks.
typedef struct word { char *text; int flags; } Word;
typedef struct words { struct words *next; Word *word; } Words;
typedef int Builtin(Words *);
enum { cm_simple = 4, cm_connection = 6, cm_function_def = 7, CMD_IGNORE_RETURN = 8 };
struct builtin { char *name; Builtin *run; int flags; void *doc, *help, *handle; };
typedef struct command { int type, flags, line; void *redirects; union {
  struct { int flags, line; Words *words; } *simple;
  struct { int flags, line; Word *name; struct command *body; char *source; } *def;
  struct { int flags; struct command *first, *second; int connector; } *pair;
}; } Command;
typedef struct { char *name; Command *body; } Variable;
#define BASH_API __attribute__((weak))
extern struct builtin static_shell_builtins[] BASH_API;
extern char *shell_version_string(void) BASH_API;
extern int last_command_exit_value BASH_API;
extern void *temporary_env BASH_API;
extern int posixly_correct BASH_API;
extern void push_scope(int, void *) BASH_API;
extern void pop_scope(int) BASH_API;
extern void begin_unwind_frame(char *) BASH_API;
extern void add_unwind_protect(void (*)(void *), void *) BASH_API;
extern void run_unwind_frame(char *) BASH_API;
typedef struct bucket { struct bucket *next; char *name; void *value; } Bucket;
extern struct { Bucket **buckets; int size; } *shell_function_defs BASH_API;
extern Variable *find_function(char *) BASH_API;
extern Command *make_bare_simple_command(void) BASH_API;
extern Words *make_word_list(Word *, Words *) BASH_API;
extern Word *make_bare_word(const char *) BASH_API;
extern Command *command_connect(Command *, Command *, int) BASH_API;
extern void dispose_command(Command *) BASH_API;
// tcparse runs in a disposable Bash. Read commands without evaluating any.
extern int parse_command(void) BASH_API;
extern int line_number BASH_API, EOF_Reached BASH_API;
extern Command *global_command BASH_API;
extern void with_input_from_string(char *, const char *) BASH_API;
static int parse_files(Words *args) {
  char *buf = NULL;
  size_t cap = 0;
  while (getdelim(&buf, &cap, 0, stdin) > 0) {
    with_input_from_string(buf, "test cache");
    line_number = EOF_Reached = 0;
    while (!EOF_Reached) {
      if (parse_command()) _exit(1);
      Command *cmd = global_command;
      if (!cmd) continue;
      if (cmd->type == cm_function_def && !cmd->redirects && !cmd->def->body->redirects)
        printf("%d %d %s\n", cmd->def->line, line_number, cmd->def->name->text);
      else puts("-");
      dispose_command(cmd);
      global_command = NULL;
    }
    puts(".");
  }
  _exit(ferror(stdin) || fflush(stdout));
}
struct builtin tcparse_struct = {"tcparse", parse_files, 1, NULL, "tcparse", NULL};
static Builtin *source_run, *colon_run, *declare_run, *type_run, *set_run, *export_run;
static const char prefix[] = "__conveyor_call__";
static char *loading;
static int shell, python;

static int colon(Words *args) {
  if (args && !strncmp(args->word->text, prefix, sizeof prefix - 1)) {
    mark(args->word->text + sizeof prefix - 1);
    return last_command_exit_value;
  }
  return colon_run(args);
}

static void uw_pop_scope(void *arg) { pop_scope((int)(uintptr_t)arg); }

static int source(Words *args) {
  char path[PATH_MAX] = "", *previous = loading;
  int rc, scoped = 0;
  loading = path;
  if (temporary_env) {
    // Bash checks b->run == source_builtin to keep temporary_env for the whole sourced file.
    int is_special = &posixly_correct && posixly_correct;
    push_scope(8, temporary_env); // VC_BLTNENV
    temporary_env = NULL;
    begin_unwind_frame("conveyor_source");
    add_unwind_protect(uw_pop_scope, (void *)(uintptr_t)is_special);
    scoped = 1;
  }
  rc = source_run(args);
  if (scoped) run_unwind_frame("conveyor_source");
  loading = previous;
  if (!*path) return rc;
  // The label becomes a literal Bash word. Leave paths with expansions alone.
  if (rc || strpbrk(path, "$\x60*?[]{}!~'\"")) { emit('F', path, NULL); return rc; }
  char event[2 * PATH_MAX];
  int used = snprintf(event, sizeof event, "B %s", path);
  // all_shell_functions sorts every previously loaded name on every source.
  for (int i = 0; shell_function_defs && i < shell_function_defs->size; i++) {
    for (Bucket *b = shell_function_defs->buckets[i]; b; b = b->next) {
      Command tmp = {.def = b->value};
      if (!tmp.def || !tmp.def->source || !args || strcmp(tmp.def->source, args->word->text)) continue;
      Variable *v = find_function(b->name);
      if (!v || !v->body || v->name[strspn(v->name, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")]) continue;
      char label[2 * PATH_MAX];
      if (snprintf(label, sizeof label, "%sC %s\t%s", prefix, path, v->name) >= sizeof label) continue;
      Command *first = make_bare_simple_command();
      // Preserve $? at entry without firing errexit on the previous status.
      first->flags |= CMD_IGNORE_RETURN;
      first->simple->words = make_word_list(make_bare_word(":"), make_word_list(make_bare_word(label), NULL));
      v->body = command_connect(first, v->body, ';');
      used += snprintf(event + used, sizeof event - used, "\t%s", v->name);
      if (used >= sizeof event) { emit('F', path, NULL); return rc; }
    }
  }
  mark(event);
  return rc;
}

// Return the original body to Bash before it prints or exports a definition.
static void inspect_var(Variable *v) {
  if (!v) return;
  Command *body = v->body;
  if (!body || body->type != cm_connection || body->pair->first->type != cm_simple) return;
  Words *w = body->pair->first->simple->words;
  if (!w || strcmp(w->word->text, ":") || !w->next ||
      strncmp(w->next->word->text, prefix, sizeof prefix - 1)) return;
  char *event = w->next->word->text + sizeof prefix - 1;
  if (strncmp(event, "C ", 2) || !strchr(event, '\t')) return;
  *event = 'I';
  mark(event);
  v->body = body->pair->second;
  body->pair->second = NULL;
  dispose_command(body);
}
static void inspect(Words *names) {
  if (names) {
    for (Words *n = names; n; n = n->next) inspect_var(find_function(n->word->text));
    return;
  }
  for (int i = 0; shell_function_defs && i < shell_function_defs->size; i++)
    for (Bucket *b = shell_function_defs->buckets[i]; b; b = b->next)
      inspect_var(find_function(b->name));
}
static void inspect_functions(Words *args) {
  Words *w = args;
  int funcs = 0;
  for (; w && *w->word->text && strchr("-+", w->word->text[0]); w = w->next)
    if (strchr(w->word->text, 'f')) funcs = 1;
  if (funcs) inspect(w);
}
static int declaration(Words *args) {
  inspect_functions(args);
  return declare_run(args);
}
static int exporting(Words *args) {
  inspect_functions(args);
  return export_run(args);
}
static int describe(Words *args) {
  Words *w = args;
  for (; w && *w->word->text == '-'; w = w->next)
    if (strpbrk(w->word->text, "tpP")) return type_run(args);
  if (w) inspect(w);
  return type_run(args);
}
static int settings(Words *args) {
  if (!args) inspect(NULL);
  return set_run(args);
}

// Install before the script, including python -S. The import loader's open
// alone is a code read. inspect, open() and native readers retain their F.
extern int PySys_AddAuditHook(int (*)(const char *, void *, void *), void *) BASH_API;
extern int PyRun_SimpleString(const char *) BASH_API;
extern int PyArg_ParseTuple(void *, const char *, ...) BASH_API;
static __thread char importing[PATH_MAX];
static int audit(const char *event, void *args, void *data) {
  if (!python && !strncmp(event, "cpython.run_", 12)) {
    python = 1;
    if (PyRun_SimpleString(
      "exec('''import sys\n"
      "def start(code, offset):\n"
      "    path = code.co_filename\n"
      "    if path.endswith('.py'):\n"
      "        sys.audit('conveyor.start', path, code.co_name)\n"
      "    return sys.monitoring.DISABLE\n"
      "def opened(event, args):\n"
      "    if event == 'open' and isinstance(args[0], str) and args[0].endswith('.py'):\n"
      "        caller = sys._getframe().f_back\n"
      "        if caller and caller.f_code.co_name == 'get_data' and caller.f_code.co_filename == '<frozen importlib._bootstrap_external>':\n"
      "            sys.audit('conveyor.import', args[0])\n"
      "if hasattr(sys, 'monitoring') and sys.monitoring.get_tool(4) is None:\n"
      "    sys.monitoring.use_tool_id(4, 'conveyor')\n"
      "    sys.monitoring.register_callback(4, sys.monitoring.events.PY_START, start)\n"
      "    sys.monitoring.set_events(4, sys.monitoring.events.PY_START)\n"
      "    sys.addaudithook(opened)\n"
      "''', {})")) trace_error("install Python function monitor", 0);
  } else if (!strcmp(event, "conveyor.import")) {
    const char *path;
    if (!PyArg_ParseTuple(args, "s", &path)) return -1;
    if (!absolute(AT_FDCWD, path, importing)) *importing = 0;
  } else if (!strcmp(event, "conveyor.start")) {
    const char *path, *name;
    if (!PyArg_ParseTuple(args, "ss", &path, &name)) return -1;
    char normalized[PATH_MAX];
    if (strstr(path, "/.") && absolute(AT_FDCWD, path, normalized)) path = normalized;
    size_t r = under(path, root);
    if (r && path[r] && !strpbrk(path, "\n\t\\")) {
      char line[2 * PATH_MAX];
      if (!strcmp(name, "<module>")) {
        emit('L', path + r + 1, NULL);
        snprintf(line, sizeof line, "P %s", path + r + 1);
      } else snprintf(line, sizeof line, "C %s\t%s", path + r + 1, name);
      mark(line);
    }
  }
  return 0;
}
static void functions_init(void) {
  if (PySys_AddAuditHook && PyRun_SimpleString && PyArg_ParseTuple)
    PySys_AddAuditHook(audit, NULL);
  if (!static_shell_builtins || !shell_version_string || !&shell_function_defs || !find_function ||
      !&last_command_exit_value || !&temporary_env || !push_scope || !pop_scope ||
      !begin_unwind_frame || !add_unwind_protect || !run_unwind_frame ||
      !make_bare_simple_command || !make_bare_word || !make_word_list ||
      !command_connect || !dispose_command ||
      strncmp(shell_version_string(), "5.", 2)) return;
  shell = 1;
  for (struct builtin *b = static_shell_builtins; b->name; b++) {
    if (!strcmp(b->name, ".") || !strcmp(b->name, "source")) { source_run = b->run; b->run = source; }
    if (!strcmp(b->name, ":")) { colon_run = b->run; b->run = colon; }
    if (!strcmp(b->name, "declare") || !strcmp(b->name, "typeset")) { declare_run = b->run; b->run = declaration; }
    if (!strcmp(b->name, "type")) { type_run = b->run; b->run = describe; }
    if (!strcmp(b->name, "set")) { set_run = b->run; b->run = settings; }
    if (!strcmp(b->name, "export")) { export_run = b->run; b->run = exporting; }
  }
}

static int trace_out_match(const char *p, const char *base) {
  size_t n = strlen(base);
  return n && !strncmp(p, base, n) &&
         (!p[n] || !strcmp(p + n, ".status") || !strcmp(p + n, ".calls") || !strcmp(p + n, ".failed"));
}

static int is_trace_out(const char *p) {
  return trace_out_match(p, out) || trace_out_match(p, out_real);
}

// Records the absolute path <a> after a call that succeeded (<ok>) or failed with errno <err>; busy is set. <listed>:
// the call opens a folder to list it, so a folder there is a D line; else a folder is none. A link is looked at itself
// (no follow): a link to a folder is a file, F.
static void record_abs(const char *inside, int ok, int err, int listed, int follow) {
  struct stat st;
  char mapped[PATH_MAX];
  const char *a = inside;
  // Later mounts cover earlier ones. Stat in the namespace, classify and hash outside it.
  for (const char *dest = binds; dest && dest < binds_end;) {
    const char *src = dest + strlen(dest) + 1;
    size_t n = under(inside, dest);
    if (n && !*src) {
      if (inside[n]) trace_error("unknown path below sandbox file", 0);
      return; // A copied fd was recorded whole before the sandbox started.
    }
    if (n) {
      if (src[0] == '?' && !src[1]) a = NULL;
      else if (snprintf(mapped, sizeof mapped, "%s%s", src, inside + n) >= PATH_MAX) {
        trace_error("sandbox path too long", 0);
        return;
      } else a = mapped;
    }
    dest = src + strlen(src) + 1;
  }
  if (!a) return;
  static const char objects[] = "/.git/objects";
  size_t alen = strlen(a), olen = sizeof objects - 1;
  if (strstr(a, "/.git/objects/") || (alen >= olen && strcmp(a + alen - olen, objects) == 0)) return;
  // The tracer's own live manifest files change during the run (e.g. a bwrap wrapper checks -e on them).
  if (is_trace_out(a)) return;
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
  int found = ok && fstatat(AT_FDCWD, inside, &st, AT_SYMLINK_NOFOLLOW) == 0;
  int dir = found && S_ISDIR(st.st_mode);
  if (dir && !listed) return;
  if (r) {
    const char *rel = a[r] ? a + r + 1 : ".";
    if (r == 1) rel = a[1] ? a + 1 : ".";
    char kind = !ok ? 'M' : dir ? 'D' : 'F';
    if (found && S_ISREG(st.st_mode) && alen > 3 && !strpbrk(rel, "\n\t\\")) {
      if (shell && !strcmp(a + alen - 3, ".sh")) {
        if (!follow) kind = 'S';
        else if (loading && !*loading) { strcpy(loading, rel); kind = 'L'; }
      }
      if (python && !strcmp(a + alen - 3, ".py")) {
        if (!follow) kind = 'S';
        else if (!strcmp(importing, a)) { *importing = 0; kind = 'L'; }
      }
    }
    emit(kind, rel, NULL);
  } else if (!allowed(a)) emit(!ok ? 'm' : dir ? 'd' : 'f', a, found ? &st : NULL);
}

// Records the path <p> (from <dirfd>) after a call that succeeded (<ok>) or failed with errno <err>. <listed>: the
// call opens a folder to list it (opendir, scandir, open with O_DIRECTORY). <follow>: the call reads what the path leads to
// (an open, a run), so when a link is on the path, the file it leads to is recorded too.
static void record(int dirfd, const char *p, int ok, int err, int listed, int follow) {
  char a[PATH_MAX], target[PATH_MAX];
  if (!ready || busy) return;
  busy = 1;
  if (absolute(dirfd, p, a)) {
    record_abs(a, ok, err, listed, follow);
    if (ok && follow && realpath(a, target) && strcmp(target, a) != 0)
      record_abs(target, 1, 0, listed, follow);
  } else if (binds && p && *p) trace_error("unknown sandbox path", 0);
  busy = 0;
}

// Only the payload can prove that exec preserved LD_PRELOAD and a writable manifest.
static void sandbox(int argc, char **argv) {
  const char *launch = getenv("CONVEYOR_DEPS_LAUNCH"), *map = getenv("CONVEYOR_DEPS_BINDS");
  if (map) {
    binds = strdup(map);
    if (!binds) { trace_error("copy sandbox binds", errno); return; }
    binds_end = binds + strlen(map);
    for (char *s = binds; s < binds_end;) {
      char *tab = strchr(s, '\t'), *end = strchr(s, '\n');
      if (*s != '/' || !tab || !end || tab >= end || (tab[1] != '/' && tab + 1 != end && (tab[1] != '?' || tab + 2 != end))) {
        binds = NULL;
        trace_error("invalid sandbox bind", 0);
        return;
      }
      *tab = *end = 0;
      if (launch) {
        char actual[PATH_MAX];
        struct stat st;
        int ok = realpath(s, actual) && !strcmp(s, actual);
        // A --symlink entry maps to "?" and is a symlink itself, so check its parent is canonical.
        if (!ok && tab[1] == '?' && !lstat(s, &st) && S_ISLNK(st.st_mode)) {
          char parent[PATH_MAX];
          if (strlen(s) < sizeof parent) {
            memcpy(parent, s, strlen(s) + 1);
            char *slash = strrchr(parent, '/');
            if (slash) *(slash == parent ? slash + 1 : slash) = 0;
            ok = realpath(parent, actual) && !strcmp(parent, actual);
          }
        }
        if (!ok) {
          trace_error("unknown sandbox mount point", 0);
          return;
        }
      }
      s = end + 1;
    }
    if (launch) {
      if (strlen(launch) > 20) { trace_error("invalid sandbox launch", 0); return; }
      emit('A', launch, NULL);
      unsetenv("CONVEYOR_DEPS_LAUNCH");
    }
  }
  char exe[PATH_MAX];
  ssize_t n = syscall(SYS_readlinkat, AT_FDCWD, "/proc/self/exe", exe, sizeof exe - 1);
  if (launch) {
    if (n <= 0 || n == sizeof exe - 1) { trace_error("unknown sandbox program", 0); return; }
    exe[n] = 0;
    record_abs(exe, 1, 0, 0, 1);
  }
  if (n < 6 || memcmp(exe + n - 6, "/bwrap", 6)) {
    if (n < 0 && !strcmp(program_invocation_short_name, "bwrap")) trace_error("unknown sandbox executable", errno);
    return;
  }
  if (binds) { trace_error("nested sandbox", 0); return; }
  char pid[32], *paths = NULL;
  snprintf(pid, sizeof pid, "%d", getpid());
  emit('B', pid, NULL);
  size_t len;
  FILE *stream = open_memstream(&paths, &len);
  if (!stream) { trace_error("create sandbox map", errno); return; }
  int i = 1;
  for (; i < argc; i++) {
    const char *opt = argv[i];
    if (!strcmp(opt, "--")) { i++; break; }
    if (*opt != '-') break;
    if (!strcmp(opt, "--die-with-parent") || !strcmp(opt, "--new-session") ||
        !strcmp(opt, "--unshare-pid") || !strcmp(opt, "--unshare-user") ||
        !strcmp(opt, "--unshare-net") || !strcmp(opt, "--unshare-all")) continue;
    if (!strcmp(opt, "--chdir")) { i++; continue; }
    if ((!strcmp(opt, "--dev") && i + 1 < argc && !strcmp(argv[i+1], "/dev")) ||
        (!strcmp(opt, "--proc") && i + 1 < argc && !strcmp(argv[i+1], "/proc"))) { i++; continue; }
    if (!strcmp(opt, "--tmpfs")) {
      if (i + 1 >= argc) { trace_error("unsupported sandbox option", 0); break; }
      char dest[PATH_MAX];
      const char *to = argv[++i];
      if (!absolute(AT_FDCWD, to, dest) || *to != '/' || strpbrk(dest, "\t\n")) {
        trace_error("unknown sandbox tmpfs", 0);
        break;
      }
      if (!strcmp(dest, "/") || fprintf(stream, "%s\t?\n", dest) < 0) {
        trace_error("cannot map sandbox tmpfs", 0);
        break;
      }
      continue;
    }
    if (!strcmp(opt, "--symlink")) {
      if (i + 2 >= argc) { trace_error("unsupported sandbox option", 0); break; }
      char dest[PATH_MAX], target[PATH_MAX], source[PATH_MAX];
      const char *link_target = argv[++i];
      const char *to = argv[++i];
      if (!absolute(AT_FDCWD, to, dest) || *to != '/' || strpbrk(dest, "\t\n")) {
        trace_error("unknown sandbox symlink", 0);
        break;
      }
      target[0] = 0;
      if (*link_target == '/') {
        if (strlen(link_target) < sizeof target) memcpy(target, link_target, strlen(link_target) + 1);
      } else {
        char parent[PATH_MAX];
        snprintf(parent, sizeof parent, "%s", dest);
        char *slash = strrchr(parent, '/');
        if (slash) *(slash == parent ? slash + 1 : slash) = 0;
        if (snprintf(target, sizeof target, "%s/%s", parent, link_target) >= (int)sizeof target) target[0] = 0;
      }
      if (target[0] && realpath(target, source)) {
        struct stat st;
        if (!stat(source, &st) && S_ISREG(st.st_mode)) record_abs(source, 1, 0, 0, 1);
      }
      if (!strcmp(dest, "/") || fprintf(stream, "%s\t?\n", dest) < 0) {
        trace_error("cannot map sandbox symlink", 0);
        break;
      }
      continue;
    }
    int data = !strcmp(opt, "--ro-bind-data") || !strcmp(opt, "--bind-data");
    if ((!data && strcmp(opt, "--bind") && strcmp(opt, "--ro-bind") && strcmp(opt, "--dev-bind")) ||
        i + 2 >= argc) { trace_error("unsupported sandbox option", 0); break; }
    char source[PATH_MAX], dest[PATH_MAX], fd[64];
    const char *from = argv[++i];
    const char *to = argv[++i];
    if (data) {
      if (snprintf(fd, sizeof fd, "/proc/self/fd/%s", from) >= (int)sizeof fd) {
        trace_error("invalid sandbox fd", 0);
        break;
      }
      from = fd;
    }
    struct stat st;
    if (!realpath(from, source) || stat(source, &st) || !absolute(AT_FDCWD, to, dest) ||
        *to != '/' || strpbrk(source, "\t\n") || strpbrk(dest, "\t\n")) {
      trace_error("unknown sandbox bind", 0);
      break;
    }
    char original[PATH_MAX];
    if (!data && absolute(AT_FDCWD, from, original) && strcmp(original, source))
      record_abs(original, 1, 0, 0, 0);
    // A data bind copies an fd. Its new inode cannot identify the input.
    if (S_ISREG(st.st_mode)) record_abs(source, 1, 0, 0, 1);
    else if (data || !S_ISDIR(st.st_mode)) { trace_error("unknown sandbox source", 0); break; }
    if (!strcmp(dest, "/") && !strcmp(source, "/")) continue;
    if (!strcmp(dest, "/") || !strcmp(source, "/") ||
        fprintf(stream, "%s\t%s\n", dest, data ? "" : source) < 0) {
      trace_error("cannot map sandbox bind", 0);
      break;
    }
  }
  if (fclose(stream) || i >= argc || setenv("CONVEYOR_DEPS_BINDS", paths, 1) ||
      setenv("CONVEYOR_DEPS_LAUNCH", pid, 1)) trace_error("prepare sandbox trace", errno);
  free(paths);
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
// glibc scans open the folder internally, bypassing the opendir hook.
int scandir(const char *p, struct dirent ***list, int (*filter)(const struct dirent *),
            int (*compare)(const struct dirent **, const struct dirent **)) {
  REAL(scandir);
  int rc = real_(p, list, filter, compare);
  DONE(rc >= 0, p, AT_FDCWD, 1, 1, 1);
  return rc;
}
int scandir64(const char *p, struct dirent64 ***list, int (*filter)(const struct dirent64 *),
              int (*compare)(const struct dirent64 **, const struct dirent64 **)) {
  REAL(scandir64);
  int rc = real_(p, list, filter, compare);
  DONE(rc >= 0, p, AT_FDCWD, 1, 1, 1);
  return rc;
}
int scandirat(int dirfd, const char *p, struct dirent ***list, int (*filter)(const struct dirent *),
              int (*compare)(const struct dirent **, const struct dirent **)) {
  REAL(scandirat);
  int rc = real_(dirfd, p, list, filter, compare);
  DONE(rc >= 0, p, dirfd, 1, 1, 1);
  return rc;
}
int scandirat64(int dirfd, const char *p, struct dirent64 ***list, int (*filter)(const struct dirent64 *),
                int (*compare)(const struct dirent64 **, const struct dirent64 **)) {
  REAL(scandirat64);
  int rc = real_(dirfd, p, list, filter, compare);
  DONE(rc >= 0, p, dirfd, 1, 1, 1);
  return rc;
}
int execve(const char *p, char *const argv[], char *const envp[]) {
  REAL(execve);
  int err_ = errno, ok = syscall(SYS_faccessat, AT_FDCWD, p, F_OK) == 0; // the raw call: access() here is traced
  record(AT_FDCWD, p, ok, errno, 0, 1); // recorded before: a successful execve does not return
  errno = err_;
  return real_(p, argv, envp);
}
