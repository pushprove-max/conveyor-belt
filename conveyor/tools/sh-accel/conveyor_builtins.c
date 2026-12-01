// SPDX-License-Identifier: Apache-2.0
// Bash loadable builtins for Linux test runs, compiled and enabled by load.sh (next to this file):
//   subreaper                         makes this shell the child subreaper of all it starts (prctl), in-process: no
//                                     python3 start for each one.
//   stdb_rpc <sock> <folder> [<arg>...]  asks the daemon on the Unix socket <sock>, with no fork: it sends <folder>, each
//                                     <arg> and this shell's stdin, writes what the daemon sends to stdout and stderr,
//                                     and returns the daemon's exit code.
//   jq [<options>] <filter> [<file>...]  runs jq in-process, through the libjq.so.1 that the system jq uses, opened with
//                                     dlopen (no -dev headers). See "jq" below for what it runs itself and what it
//                                     gives to the jq on PATH.
//
// The stdb_rpc wire format, both ways: frames of one type byte, a 4-byte big-endian payload length, then the payload.
//   client to daemon: 'F' <folder>, once, first; 'A' <arg>, once for each arg, in order; 'D' with no payload, once,
//                     at the end of the args (a daemon can start before stdin comes); 'I' <bytes of stdin>, any
//                     number; 'E' with no payload, once, at the end of stdin.
//   daemon to client: 'O' <bytes for stdout> and 'R' <bytes for stderr>, any number, in order; then 'X' with a 4-byte
//                     big-endian exit code, last. A connection that ends before 'X' is an error (exit 1).
// Stdin is sent as it comes, while the answer is read: a daemon that answers before it has read all of stdin is
// never blocked by this client. Once 'X' comes, the rest of stdin is left unread.
//
// No bash headers are needed: the few types a loadable builtin uses are declared here, as bash 4 and 5 define them.
#define _GNU_SOURCE
#include <ctype.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdio_ext.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

typedef struct word_desc { char *word; int flags; } WORD_DESC;
typedef struct word_list { struct word_list *next; WORD_DESC *word; } WORD_LIST;
typedef int sh_builtin_func_t(WORD_LIST *);
struct builtin {
  char *name;
  sh_builtin_func_t *function;
  int flags;
  char *const *long_doc;
  const char *short_doc;
  char *handle;
};
#define BUILTIN_ENABLED 0x01
#define EX_OK 0
#define EX_FAIL 1
#define EX_USAGE 2

// Set by bash's own signal handlers: a SIGINT or a terminating signal that comes while stdb_rpc waits ends the call.
// Weak, so the builtin still loads in a bash that does not export them.
extern volatile sig_atomic_t interrupt_state __attribute__((weak));
extern volatile sig_atomic_t terminating_signal __attribute__((weak));

static int interrupted(void) {
  return (&interrupt_state && interrupt_state) || (&terminating_signal && terminating_signal);
}

// ---- subreaper ----

static int subreaper_builtin(WORD_LIST *list) {
  if (list) {
    fprintf(stderr, "subreaper: usage: subreaper (it takes no arguments)\n");
    return EX_USAGE;
  }
  if (prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) != 0) {
    fprintf(stderr, "subreaper: prctl(PR_SET_CHILD_SUBREAPER) failed: %s\n", strerror(errno));
    return EX_FAIL;
  }
  return EX_OK;
}

static char *const subreaper_doc[] = {
  "Make this shell the child subreaper of all it starts (prctl PR_SET_CHILD_SUBREAPER).",
  (char *)NULL
};

struct builtin subreaper_struct = {
  "subreaper", subreaper_builtin, BUILTIN_ENABLED, subreaper_doc, "subreaper", 0
};

// ---- stdb_rpc ----

// The bytes still to send to the daemon.
struct outq { unsigned char *buf; size_t len, off, cap; };

static int outq_frame(struct outq *q, char type, const void *data, size_t n) {
  if (n > UINT32_MAX) return -1;
  if (q->off && q->off == q->len) q->off = q->len = 0;
  if (q->len + 5 + n > q->cap) {
    size_t cap = q->cap ? q->cap : 4096;
    while (cap < q->len + 5 + n) cap *= 2;
    unsigned char *b = realloc(q->buf, cap);
    if (!b) return -1;
    q->buf = b; q->cap = cap;
  }
  unsigned char *p = q->buf + q->len;
  p[0] = (unsigned char)type;
  p[1] = (unsigned char)(n >> 24); p[2] = (unsigned char)(n >> 16); p[3] = (unsigned char)(n >> 8); p[4] = (unsigned char)n;
  if (n) memcpy(p + 5, data, n);
  q->len += 5 + n;
  return 0;
}

// Writes all of <n> bytes to <fd>, waiting when it is non-blocking and full. 0, or -1 with errno.
static int write_all(int fd, const unsigned char *p, size_t n) {
  while (n) {
    ssize_t w = write(fd, p, n);
    if (w < 0) {
      if (errno == EINTR) { if (interrupted()) return -1; continue; }
      if (errno == EAGAIN || errno == EWOULDBLOCK) {
        struct pollfd pf = { fd, POLLOUT, 0 };
        if (poll(&pf, 1, -1) < 0 && errno != EINTR) return -1;
        continue;
      }
      return -1;
    }
    p += w; n -= (size_t)w;
  }
  return 0;
}

// The answer as it is read: the header of the frame being read, then its payload.
struct inframe { unsigned char hdr[5]; size_t hdrlen; uint32_t left; unsigned char code[4]; size_t codelen; int done; int exitcode; };

// Takes <n> bytes read from the daemon. 0, or -1 after it has said why on stderr.
static int take(struct inframe *f, const unsigned char *p, size_t n) {
  while (n) {
    if (f->done) {
      fprintf(stderr, "stdb_rpc: the daemon sent bytes after its exit code\n");
      return -1;
    }
    if (f->hdrlen < 5) {
      size_t k = 5 - f->hdrlen < n ? 5 - f->hdrlen : n;
      memcpy(f->hdr + f->hdrlen, p, k);
      f->hdrlen += k; p += k; n -= k;
      if (f->hdrlen < 5) return 0;
      f->left = ((uint32_t)f->hdr[1] << 24) | ((uint32_t)f->hdr[2] << 16) | ((uint32_t)f->hdr[3] << 8) | f->hdr[4];
      switch (f->hdr[0]) {
        case 'O': case 'R': break;
        case 'X':
          if (f->left != 4) { fprintf(stderr, "stdb_rpc: the daemon sent an exit code of %u bytes, not 4\n", f->left); return -1; }
          f->codelen = 0;
          break;
        default:
          fprintf(stderr, "stdb_rpc: the daemon sent a frame of unknown type 0x%02x\n", f->hdr[0]);
          return -1;
      }
    }
    size_t k = f->left < n ? f->left : n;
    if (f->hdr[0] == 'X') {
      memcpy(f->code + f->codelen, p, k);
      f->codelen += k;
    } else if (k && write_all(f->hdr[0] == 'O' ? 1 : 2, p, k) < 0) {
      // stderr itself may be the stream that failed: the exit status says it too.
      fprintf(stderr, "stdb_rpc: could not write the daemon's %s: %s\n", f->hdr[0] == 'O' ? "stdout" : "stderr", strerror(errno));
      return -1;
    }
    p += k; n -= k; f->left -= (uint32_t)k;
    if (f->left == 0) {
      if (f->hdr[0] == 'X') {
        f->exitcode = (int)(((uint32_t)f->code[0] << 24) | ((uint32_t)f->code[1] << 16) | ((uint32_t)f->code[2] << 8) | f->code[3]);
        f->done = 1;
      }
      f->hdrlen = 0;
    }
  }
  return 0;
}

static int rpc_connect(const char *path) {
  struct sockaddr_un a;
  memset(&a, 0, sizeof a);
  a.sun_family = AF_UNIX;
  if (strlen(path) >= sizeof a.sun_path) {
    fprintf(stderr, "stdb_rpc: the socket path is %zu bytes, over the %zu a Unix socket allows: %s\n",
            strlen(path), sizeof a.sun_path - 1, path);
    return -1;
  }
  strcpy(a.sun_path, path);
  int s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (s < 0) { fprintf(stderr, "stdb_rpc: socket: %s\n", strerror(errno)); return -1; }
  while (connect(s, (struct sockaddr *)&a, sizeof a) != 0) {
    if (errno == EINTR && !interrupted()) continue;
    fprintf(stderr, "stdb_rpc: could not connect to %s: %s\n", path, strerror(errno));
    close(s);
    return -1;
  }
  if (fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK) < 0) {
    fprintf(stderr, "stdb_rpc: fcntl: %s\n", strerror(errno));
    close(s);
    return -1;
  }
  return s;
}

// Runs the exchange on the connected socket <s>: the exit code, or -1 after it has said why on stderr.
static int rpc_exchange(int s, struct outq *q) {
  static unsigned char buf[65536];
  struct inframe f;
  memset(&f, 0, sizeof f);
  int in_open = 1;
  while (!f.done) {
    struct pollfd pf[2];
    int n = 0;
    pf[n].fd = s; pf[n].events = POLLIN | (q->off < q->len ? POLLOUT : 0); pf[n].revents = 0; n++;
    // More stdin is read only once what was read before has gone.
    int want_in = in_open && q->off == q->len;
    if (want_in) { pf[n].fd = 0; pf[n].events = POLLIN; pf[n].revents = 0; n++; }
    if (poll(pf, (nfds_t)n, -1) < 0) {
      if (errno == EINTR && !interrupted()) continue;
      fprintf(stderr, "stdb_rpc: %s\n", errno == EINTR ? "interrupted" : strerror(errno));
      return -1;
    }
    if (pf[0].revents & POLLOUT) {
      ssize_t w = send(s, q->buf + q->off, q->len - q->off, MSG_NOSIGNAL);
      if (w < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
        // The daemon may have answered and closed: what it sent is still read below.
        if (errno != EPIPE && errno != ECONNRESET) { fprintf(stderr, "stdb_rpc: send: %s\n", strerror(errno)); return -1; }
        q->off = q->len; in_open = 0;
      } else if (w > 0) {
        q->off += (size_t)w;
      }
    }
    if (pf[0].revents & (POLLIN | POLLHUP | POLLERR)) {
      ssize_t r = recv(s, buf, sizeof buf, 0);
      if (r < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) continue;
      if (r < 0 && errno != ECONNRESET) { fprintf(stderr, "stdb_rpc: recv: %s\n", strerror(errno)); return -1; }
      if (r <= 0) { fprintf(stderr, "stdb_rpc: the daemon closed the connection before its exit code\n"); return -1; }
      if (take(&f, buf, (size_t)r) < 0) return -1;
      continue;
    }
    if (want_in && (pf[1].revents & (POLLIN | POLLHUP | POLLERR | POLLNVAL))) {
      ssize_t r = (pf[1].revents & POLLNVAL) ? 0 : read(0, buf, sizeof buf);
      if (r < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) continue;
      // A stdin that cannot be read (closed, a folder) is an empty one, as for any program.
      if (r <= 0) { in_open = 0; if (outq_frame(q, 'E', NULL, 0) < 0) goto nomem; }
      else if (outq_frame(q, 'I', buf, (size_t)r) < 0) goto nomem;
    }
  }
  return f.exitcode & 0xff;
nomem:
  fprintf(stderr, "stdb_rpc: out of memory\n");
  return -1;
}

static int stdb_rpc_builtin(WORD_LIST *list) {
  if (!list || !list->next) {
    fprintf(stderr, "stdb_rpc: usage: stdb_rpc <sock> <folder> [<arg>...]\n");
    return EX_USAGE;
  }
  const char *sock = list->word->word, *folder = list->next->word->word;
  struct outq q = { 0 };
  int rc = -1;
  if (outq_frame(&q, 'F', folder, strlen(folder)) < 0) goto nomem;
  for (WORD_LIST *w = list->next->next; w; w = w->next)
    if (outq_frame(&q, 'A', w->word->word, strlen(w->word->word)) < 0) goto nomem;
  if (outq_frame(&q, 'D', NULL, 0) < 0) goto nomem;
  // bash's own buffered output goes first, as it would before a child started.
  fflush(stdout); fflush(stderr);
  int s = rpc_connect(sock);
  if (s >= 0) { rc = rpc_exchange(s, &q); close(s); }
  free(q.buf);
  return rc < 0 ? EX_FAIL : rc;
nomem:
  free(q.buf);
  fprintf(stderr, "stdb_rpc: out of memory\n");
  return EX_FAIL;
}

static char *const stdb_rpc_doc[] = {
  "Ask the daemon on the Unix socket SOCK, sending FOLDER, each ARG and stdin, and return its exit code.",
  (char *)NULL
};

struct builtin stdb_rpc_struct = {
  "stdb_rpc", stdb_rpc_builtin, BUILTIN_ENABLED, stdb_rpc_doc, "stdb_rpc <sock> <folder> [<arg>...]", 0
};

// ---- jq ----
//
// The builtin runs a call itself only when the system jq (/usr/bin/jq, the jq that links libjq.so.1) is the first jq on
// PATH, and the call uses only -r -c -n -e -s -R -j -S -f (alone or joined, as -rc), --arg, --argjson, --slurpfile,
// --rawfile, --args and --. It runs it as jq's own main() does (jq 1.7 and 1.8 src/main.c): the same output, stderr and
// exit code. Any other call goes, with the same args, to the first jq on PATH, as `command jq` would run it: a jq shim
// a test puts first on PATH, another flag, a bad flag argument, no filter, a terminal on stdout (jq colours it), a
// JQ_COLORS setting, or a filter that reads what is not the same in this shell (see jq_delegated_words).
// Compiled filters are kept, 128 at most, the least recently used one dropped first: the key is the filter and its
// named and positional args, which jq binds when it compiles.

// The few libjq types it uses, as jq 1.6 to 1.8 define them (src/jv.h, src/jq.h).
typedef struct {
  unsigned char kind_flags;
  unsigned char pad_;
  unsigned short offset;
  int size;
  union { void *ptr; double number; } u;
} jv;
typedef struct jq_state jq_state;
typedef struct jq_util_input_state jq_util_input_state;
// The start of struct jq_util_input_state, the same in jq 1.6 to 1.8.1 (src/util.c): the file it reads now.
struct jq_util_input_head { void *err_cb, *err_cb_data, *parser; FILE *current_input; };
typedef struct jv_parser jv_parser;
typedef void (*jq_msg_cb)(void *, jv);
typedef jv (*jq_input_cb)(jq_state *, void *);
enum { JV_KIND_INVALID, JV_KIND_NULL, JV_KIND_FALSE, JV_KIND_TRUE, JV_KIND_NUMBER, JV_KIND_STRING };
#define JV_PRINT_PRETTY 1
#define JV_PRINT_SORTED 8
#define JV_PRINT_INDENT2 (2 << 8 | JV_PRINT_PRETTY)

// The libjq functions, found with dlsym when the builtin is enabled. The X list names each one once.
#define JQ_FUNCS \
  X(jq_state *, jq_init, (void)) \
  X(void, jq_teardown, (jq_state **)) \
  X(int, jq_compile_args, (jq_state *, const char *, jv)) \
  X(void, jq_start, (jq_state *, jv, int)) \
  X(jv, jq_next, (jq_state *)) \
  X(int, jq_halted, (jq_state *)) \
  X(jv, jq_get_exit_code, (jq_state *)) \
  X(jv, jq_get_error_message, (jq_state *)) \
  X(void, jq_set_attr, (jq_state *, jv, jv)) \
  X(void, jq_set_input_cb, (jq_state *, jq_input_cb, void *)) \
  X(void, jq_set_debug_cb, (jq_state *, jq_msg_cb, void *)) \
  X(void, jq_set_stderr_cb, (jq_state *, jq_msg_cb, void *)) \
  X(jq_util_input_state *, jq_util_input_init, (void *, void *)) \
  X(void, jq_util_input_set_parser, (jq_util_input_state *, jv_parser *, int)) \
  X(void, jq_util_input_free, (jq_util_input_state **)) \
  X(void, jq_util_input_add_input, (jq_util_input_state *, const char *)) \
  X(int, jq_util_input_errors, (jq_util_input_state *)) \
  X(jv, jq_util_input_next_input, (jq_util_input_state *)) \
  X(jv, jq_util_input_next_input_cb, (jq_state *, void *)) \
  X(jv, jq_util_input_get_position, (jq_state *)) \
  X(jv_parser *, jv_parser_new, (int)) \
  X(int, jv_get_kind, (jv)) \
  X(jv, jv_copy, (jv)) \
  X(void, jv_free, (jv)) \
  X(int, jv_invalid_has_msg, (jv)) \
  X(jv, jv_invalid_get_msg, (jv)) \
  X(jv, jv_null, (void)) \
  X(jv, jv_string, (const char *)) \
  X(const char *, jv_string_value, (jv)) \
  X(int, jv_string_length_bytes, (jv)) \
  X(double, jv_number_value, (jv)) \
  X(void, jv_dump, (jv, int)) \
  X(void, jv_dumpf, (jv, FILE *, int)) \
  X(jv, jv_dump_string, (jv, int)) \
  X(jv, jv_array, (void)) \
  X(jv, jv_array_append, (jv, jv)) \
  X(jv, jv_object, (void)) \
  X(jv, jv_object_set, (jv, jv, jv)) \
  X(int, jv_object_has, (jv, jv)) \
  X(jv, jv_parse, (const char *)) \
  X(jv, jv_load_file, (const char *, int))
#define X(ret, name, args) static ret (*p_##name) args;
JQ_FUNCS
#undef X
static void *jq_lib;

// bash's own: the value of a shell variable as a command sees it, and the environment it gives a command it starts.
// Weak, so the builtin still loads in a bash that does not export them.
extern char *get_string_value(const char *) __attribute__((weak));
extern void maybe_make_export_env(void) __attribute__((weak));
extern char **export_env __attribute__((weak));
extern void restore_original_signals(void) __attribute__((weak));
extern char **environ;

#define JQ_CACHE_SIZE 128
#define JQ_CACHE_KEY_MAX 65536 // a key over this (a large --slurpfile) is compiled for the call only, not kept
struct jq_entry { char *key; size_t len; jq_state *jq; unsigned long used; };
static struct jq_entry jq_cache[JQ_CACHE_SIZE];
static unsigned long jq_clock;

// A filter with one of these words reads something this shell does not have as jq's own process has it: the
// environment (env, $ENV: libjq reads environ, which bash does not keep up to date), a module (import, include,
// modulemeta, get_search_list and the like: jq finds them from its own path and the working folder), or the build
// configuration ($JQ_BUILD_CONFIGURATION). Such a filter goes to the jq on PATH.
static const char *const jq_delegated_words[] = {
  "env", "ENV", "import", "include", "modulemeta", "get_", "JQ_BUILD", (const char *)NULL
};

// The jq builtin's options, as jq's main() names them.
enum { O_SLURP = 1, O_RAW_IN = 2, O_NULL_IN = 4, O_RAW_OUT = 8, O_NO_LF = 16, O_SORTED = 32, O_FROM_FILE = 64,
       O_EXIT = 128, O_COMPACT = 256 };
enum { JQ_OK = 0, JQ_OK_NULL_KIND = -1, JQ_ERROR_SYSTEM = 2, JQ_ERROR_COMPILE = 3, JQ_OK_NO_OUTPUT = -4,
       JQ_ERROR_UNKNOWN = 5, JQ_DELEGATE = -100 };

static int jq_optish(const char *a) { return a[0] == '-' && (a[1] == '-' || isalpha((unsigned char)a[1])); }

// Reads the options of <argv> (the args after `jq`) as jq does, with no other work: the options, or JQ_DELEGATE for a
// call it does not run itself (a flag not in its list, a flag with too few args, no filter).
static int jq_scan(int argc, char **argv) {
  int options = 0, done = 0, prog = 0;
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (done || !jq_optish(a)) { prog = 1; continue; }
    if (!strcmp(a, "--")) { done = 1; continue; }
    if (a[1] == '-') {
      const char *t = a + 2;
      if (!strcmp(t, "arg") || !strcmp(t, "argjson") || !strcmp(t, "slurpfile") || !strcmp(t, "rawfile")) {
        if (i >= argc - 2) return JQ_DELEGATE;
        i += 2;
      } else if (strcmp(t, "args")) {
        return JQ_DELEGATE;
      }
      continue;
    }
    for (const char *t = a + 1; *t; t++) {
      switch (*t) {
        case 's': options |= O_SLURP; break;
        case 'r': options |= O_RAW_OUT; break;
        case 'j': options |= O_RAW_OUT | O_NO_LF; break;
        case 'c': options |= O_COMPACT; break;
        case 'S': options |= O_SORTED; break;
        case 'R': options |= O_RAW_IN; break;
        case 'n': options |= O_NULL_IN; break;
        case 'f': options |= O_FROM_FILE; break;
        case 'e': options |= O_EXIT; break;
        default: return JQ_DELEGATE;
      }
    }
  }
  return prog ? options : JQ_DELEGATE;
}

// The path of the first jq on PATH, as bash finds it (an empty entry is the working folder), in <buf>; 0, or -1 when
// there is none.
static int jq_on_path(char *buf, size_t size) {
  const char *path = get_string_value ? get_string_value("PATH") : getenv("PATH");
  struct stat st;
  if (!path) return -1;
  for (const char *p = path;; p++) {
    const char *e = strchr(p, ':');
    size_t n = e ? (size_t)(e - p) : strlen(p);
    if (n + 4 < size) {
      if (n) { memcpy(buf, p, n); buf[n] = 0; } else strcpy(buf, ".");
      strcat(buf, "/jq");
      if (stat(buf, &st) == 0 && S_ISREG(st.st_mode) && access(buf, X_OK) == 0) return 0;
    }
    if (!e) return -1;
    p = e;
  }
}

// Runs <argv> with the first jq on PATH, as bash runs a command it finds there: the path <path> (none: not found,
// 127), argv[0] `jq`, the shell's exported variables. Its exit code, or 128 and the signal that ended it.
static int jq_delegate(const char *path, int argc, char **argv) {
  if (!path) { fprintf(stderr, "jq: command not found\n"); return 127; }
  char **av = malloc(sizeof *av * (size_t)(argc + 2));
  if (!av) { fprintf(stderr, "jq: out of memory\n"); return EX_FAIL; }
  av[0] = "jq";
  memcpy(av + 1, argv, sizeof *av * (size_t)argc);
  av[argc + 1] = NULL;
  char **env = environ;
  if (maybe_make_export_env && &export_env) { maybe_make_export_env(); env = export_env; }
  fflush(stdout); fflush(stderr);
  // bash's SIGCHLD handler reaps any child it is told of: held off until this one is waited for.
  sigset_t chld, old;
  sigemptyset(&chld); sigaddset(&chld, SIGCHLD);
  sigprocmask(SIG_BLOCK, &chld, &old);
  pid_t pid = fork();
  if (pid == 0) {
    if (restore_original_signals) restore_original_signals();
    sigprocmask(SIG_SETMASK, &old, NULL);
    execve(path, av, env);
    fprintf(stderr, "jq: %s: %s\n", path, strerror(errno));
    _exit(errno == ENOENT ? 127 : 126);
  }
  int st = 0, rc;
  if (pid < 0) {
    fprintf(stderr, "jq: fork: %s\n", strerror(errno));
    rc = EX_FAIL;
  } else {
    while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    rc = WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st);
  }
  sigprocmask(SIG_SETMASK, &old, NULL);
  free(av);
  return rc;
}

// With the shell variable CONVEYOR_SH_ACCEL_JQ_LOG set to a file, each compile of a filter and each drop of one from
// the cache adds a line `compile <filter>` or `drop <filter>` to it: how a test sees what the cache keeps.
static void jq_cache_log(const char *what, const char *program) {
  const char *f = get_string_value ? get_string_value("CONVEYOR_SH_ACCEL_JQ_LOG") : getenv("CONVEYOR_SH_ACCEL_JQ_LOG");
  if (!f || !*f) return;
  FILE *o = fopen(f, "ae");
  if (!o) return;
  fprintf(o, "%s %s\n", what, program);
  fclose(o);
}

// The compiled filter for <key> from the cache, moved to most recently used; NULL when it is not there.
static jq_state *jq_cache_get(const char *key, size_t len) {
  for (int i = 0; i < JQ_CACHE_SIZE; i++)
    if (jq_cache[i].jq && jq_cache[i].len == len && !memcmp(jq_cache[i].key, key, len)) {
      jq_cache[i].used = ++jq_clock;
      return jq_cache[i].jq;
    }
  return NULL;
}

// Keeps <jq> under <key>, in a free slot or in place of the least recently used one. 0, or -1 when it is not kept
// (the caller then tears it down).
static int jq_cache_put(const char *key, size_t len, jq_state *jq) {
  if (len > JQ_CACHE_KEY_MAX) return -1;
  int v = 0;
  for (int i = 0; i < JQ_CACHE_SIZE; i++) {
    if (!jq_cache[i].jq) { v = i; break; }
    if (jq_cache[i].used < jq_cache[v].used) v = i;
  }
  char *k = malloc(len ? len : 1);
  if (!k) return -1;
  memcpy(k, key, len);
  if (jq_cache[v].jq) {
    jq_cache_log("drop", jq_cache[v].key); // the key starts with the filter and its NUL
    p_jq_teardown(&jq_cache[v].jq);
    free(jq_cache[v].key);
  }
  jq_cache[v] = (struct jq_entry){ k, len, jq, ++jq_clock };
  return 0;
}

static void jq_debug_cb(void *data, jv input) {
  int dumpopts = *(int *)data;
  p_jv_dumpf(p_jv_array_append(p_jv_array_append(p_jv_array(), p_jv_string("DEBUG:")), input), stderr,
             dumpopts & ~JV_PRINT_PRETTY);
  fprintf(stderr, "\n");
}

static void jq_stderr_cb(void *data, jv input) {
  (void)data;
  if (p_jv_get_kind(input) == JV_KIND_STRING) {
    fwrite(p_jv_string_value(input), 1, (size_t)p_jv_string_length_bytes(p_jv_copy(input)), stderr);
  } else {
    input = p_jv_dump_string(input, 0);
    fprintf(stderr, "%s", p_jv_string_value(input));
  }
  p_jv_free(input);
}

// jq's process(): runs <jq> on <value>, writes the results. JQ_OK, JQ_OK_NULL_KIND, JQ_OK_NO_OUTPUT, an error or the
// code of halt.
static int jq_process(jq_state *jq, jv value, int dumpopts, int options) {
  int ret = JQ_OK_NO_OUTPUT;
  jv result;
  p_jq_start(jq, value, 0);
  while (p_jv_get_kind(result = p_jq_next(jq)) != JV_KIND_INVALID) {
    if ((options & O_RAW_OUT) && p_jv_get_kind(result) == JV_KIND_STRING) {
      fwrite(p_jv_string_value(result), 1, (size_t)p_jv_string_length_bytes(p_jv_copy(result)), stdout);
      ret = JQ_OK;
      p_jv_free(result);
    } else {
      int k = p_jv_get_kind(result);
      ret = k == JV_KIND_FALSE || k == JV_KIND_NULL ? JQ_OK_NULL_KIND : JQ_OK;
      p_jv_dump(result, dumpopts);
    }
    if (!(options & O_NO_LF)) fputc('\n', stdout);
  }
  if (p_jq_halted(jq)) {
    jv code = p_jq_get_exit_code(jq);
    if (p_jv_get_kind(code) == JV_KIND_INVALID) ret = JQ_OK;
    else if (p_jv_get_kind(code) == JV_KIND_NUMBER) ret = (int)p_jv_number_value(code);
    else ret = JQ_ERROR_UNKNOWN;
    p_jv_free(code);
    jv msg = p_jq_get_error_message(jq);
    if (p_jv_get_kind(msg) == JV_KIND_STRING) {
      fwrite(p_jv_string_value(msg), 1, (size_t)p_jv_string_length_bytes(p_jv_copy(msg)), stderr);
    } else if (p_jv_get_kind(msg) != JV_KIND_NULL && p_jv_get_kind(msg) != JV_KIND_INVALID) {
      msg = p_jv_dump_string(msg, 0);
      fprintf(stderr, "%s\n", p_jv_string_value(msg));
    }
    fflush(stderr);
    p_jv_free(msg);
  } else if (p_jv_invalid_has_msg(p_jv_copy(result))) {
    jv msg = p_jv_invalid_get_msg(p_jv_copy(result));
    jv pos = p_jq_util_input_get_position(jq);
    if (p_jv_get_kind(msg) == JV_KIND_STRING) {
      fprintf(stderr, "jq: error (at %s): %s\n", p_jv_string_value(pos), p_jv_string_value(msg));
    } else {
      msg = p_jv_dump_string(msg, 0);
      fprintf(stderr, "jq: error (at %s) (not a string): %s\n", p_jv_string_value(pos), p_jv_string_value(msg));
    }
    ret = JQ_ERROR_UNKNOWN;
    p_jv_free(pos);
    p_jv_free(msg);
  }
  p_jv_free(result);
  return ret;
}

// A new jq state with <program> compiled with <args>, set up as jq's main() sets it; NULL when it does not compile
// (libjq has said why on stderr).
static jq_state *jq_compile(const char *program, jv args) {
  jq_state *jq = p_jq_init();
  if (!jq) { perror("jq_init"); p_jv_free(args); return NULL; }
  p_jq_set_attr(jq, p_jv_string("JQ_LIBRARY_PATH"),
                p_jv_array_append(p_jv_array_append(p_jv_array_append(p_jv_array(), p_jv_string("~/.jq")),
                                                    p_jv_string("$ORIGIN/../lib/jq")), p_jv_string("$ORIGIN/../lib")));
  p_jq_set_attr(jq, p_jv_string("JQ_ORIGIN"), p_jv_string("."));
  if (!p_jq_compile_args(jq, program, args)) { p_jq_teardown(&jq); return NULL; }
  return jq;
}

// Whether jq's own process would read <program> another way than this shell (see jq_delegated_words).
static int jq_delegated(const char *program) {
  for (const char *const *w = jq_delegated_words; *w; w++)
    if (strstr(program, *w)) return 1;
  return 0;
}

// Runs <argv> with <options> (from jq_scan) as jq's main() does: jq's exit code, or JQ_DELEGATE for a call that goes to
// the jq on PATH (an --argjson text jq refuses, a filter file that is not a regular file or that it cannot read, a
// filter that reads what this shell does not have the same). Each such call is known before any file is read: a
// --slurpfile, --rawfile or -f file can be a pipe (a process substitution) that only its first reader gets.
static int jq_run(int argc, char **argv, int options) {
  jv positional = p_jv_array(), named = p_jv_object(), text = p_jv_null();
  jq_util_input_state *input = NULL;
  jq_state *jq = NULL;
  char *key = NULL;
  size_t keylen = 0;
  int ret = JQ_OK_NO_OUTPUT, last = -1, done = 0, strings = 0, nfiles = 0, cached = 0, got = 0;
  const char *program = NULL;
  struct stat st;
  char **files = malloc(sizeof *files * (size_t)(argc + 1));
  if (!files) { fprintf(stderr, "jq: out of memory\n"); ret = JQ_ERROR_SYSTEM; goto out; }
  // The first pass reads no file: the filter, and whether each --argjson text parses.
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (done || !jq_optish(a)) {
      if (!program) program = a;
    } else if (!strcmp(a, "--")) {
      done = 1;
    } else if (a[1] == '-' && strcmp(a, "--args")) {
      if (!strcmp(a + 2, "argjson")) {
        jv v = p_jv_parse(argv[i + 2]);
        int bad = p_jv_get_kind(v) == JV_KIND_INVALID;
        p_jv_free(v);
        if (bad) { ret = JQ_DELEGATE; goto out; }
      }
      i += 2;
    }
  }
  if (options & O_FROM_FILE) {
    if (stat(program, &st) != 0 || !S_ISREG(st.st_mode)) { ret = JQ_DELEGATE; goto out; }
    text = p_jv_load_file(program, 1);
    // A file jq cannot read, or one that starts with #! (jq 1.7 skips that line, jq 1.8 reads it as a comment).
    if (p_jv_get_kind(text) != JV_KIND_STRING || !strncmp(p_jv_string_value(text), "#!", 2)) {
      ret = JQ_DELEGATE; goto out;
    }
    program = p_jv_string_value(text);
  }
  if (jq_delegated(program)) { ret = JQ_DELEGATE; goto out; }
  done = 0;
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (done || !jq_optish(a)) {
      if (!got) got = 1;
      else if (strings) positional = p_jv_array_append(positional, p_jv_string(a));
      else files[nfiles++] = argv[i];
    } else if (!strcmp(a, "--")) {
      done = 1;
    } else if (!strcmp(a, "--args")) {
      strings = 1;
    } else if (a[1] == '-') {
      // --arg, --argjson, --slurpfile or --rawfile (jq_scan let no other through): the first of a name is kept.
      const char *t = a + 2, *name = argv[i + 1], *val = argv[i + 2];
      i += 2;
      if (p_jv_object_has(p_jv_copy(named), p_jv_string(name))) continue;
      jv v;
      if (!strcmp(t, "arg")) v = p_jv_string(val);
      else if (!strcmp(t, "argjson")) v = p_jv_parse(val); // the first pass found that it parses
      else v = p_jv_load_file(val, !strcmp(t, "rawfile"));
      if (p_jv_get_kind(v) == JV_KIND_INVALID) {
        // A --slurpfile or --rawfile file it cannot open or parse: jq's own message and exit code.
        jv msg = p_jv_invalid_get_msg(v);
        fprintf(stderr, "jq: Bad JSON in --%s %s %s: %s\n", t, name, val,
                p_jv_get_kind(msg) == JV_KIND_STRING ? p_jv_string_value(msg) : "unknown error");
        p_jv_free(msg);
        ret = JQ_ERROR_SYSTEM;
        goto out;
      }
      named = p_jv_object_set(named, p_jv_string(name), v);
    }
  }
  {
    jv all = p_jv_object_set(p_jv_object_set(p_jv_object(), p_jv_string("positional"), positional),
                             p_jv_string("named"), p_jv_copy(named));
    positional = p_jv_null();
    named = p_jv_object_set(named, p_jv_string("ARGS"), all);
    jv dump = p_jv_dump_string(p_jv_copy(named), 0);
    size_t plen = strlen(program), alen = (size_t)p_jv_string_length_bytes(p_jv_copy(dump));
    keylen = plen + 1 + alen;
    key = malloc(keylen);
    if (!key) { p_jv_free(dump); fprintf(stderr, "jq: out of memory\n"); ret = JQ_ERROR_SYSTEM; goto out; }
    memcpy(key, program, plen + 1);
    memcpy(key + plen + 1, p_jv_string_value(dump), alen);
    p_jv_free(dump);
  }
  if ((jq = jq_cache_get(key, keylen))) {
    cached = 1;
  } else {
    jq = jq_compile(program, p_jv_copy(named));
    jq_cache_log("compile", program);
    if (!jq) { ret = JQ_ERROR_COMPILE; goto out; }
    cached = jq_cache_put(key, keylen, jq) == 0;
  }
  int dumpopts = (options & O_COMPACT) ? 0 : JV_PRINT_INDENT2;
  if (options & O_SORTED) dumpopts |= JV_PRINT_SORTED;
  input = p_jq_util_input_init(NULL, NULL);
  p_jq_util_input_set_parser(input, (options & O_RAW_IN) ? NULL : p_jv_parser_new(0), (options & O_SLURP) ? 1 : 0);
  p_jq_set_input_cb(jq, p_jq_util_input_next_input_cb, input);
  p_jq_set_debug_cb(jq, jq_debug_cb, &dumpopts);
  p_jq_set_stderr_cb(jq, jq_stderr_cb, &dumpopts);
  for (int i = 0; i < nfiles; i++) p_jq_util_input_add_input(input, files[i]);
  if (!nfiles) p_jq_util_input_add_input(input, "-");
  if (options & O_NULL_IN) {
    ret = jq_process(jq, p_jv_null(), dumpopts, options);
  } else {
    jv value;
    while (p_jq_util_input_errors(input) == 0
           && (p_jv_get_kind(value = p_jq_util_input_next_input(input)) != JV_KIND_INVALID
               || p_jv_invalid_has_msg(p_jv_copy(value)))) {
      if (p_jv_get_kind(value) != JV_KIND_INVALID) {
        ret = jq_process(jq, value, dumpopts, options);
        if (ret <= 0 && ret != JQ_OK_NO_OUTPUT) last = ret != JQ_OK_NULL_KIND;
        if (p_jq_halted(jq)) break;
        continue;
      }
      jv msg = p_jv_invalid_get_msg(value);
      ret = JQ_ERROR_UNKNOWN;
      fprintf(stderr, "jq: parse error: %s\n", p_jv_string_value(msg));
      p_jv_free(msg);
      break;
    }
  }
  if (p_jq_util_input_errors(input) != 0) ret = JQ_ERROR_SYSTEM;
  // The callbacks point at this call's input and options: cleared for the next call on this state.
  p_jq_set_input_cb(jq, NULL, NULL);
  p_jq_set_debug_cb(jq, NULL, NULL);
  p_jq_set_stderr_cb(jq, NULL, NULL);
out:
  if (ret != JQ_DELEGATE) {
    int bad = fflush(stdout) != 0 || ferror(stdout);
    if (bad) {
      fprintf(stderr, "jq: error: writing output failed: %s\n", strerror(errno));
      ret = JQ_ERROR_SYSTEM;
    }
    clearerr(stdout);
    fflush(stderr);
  }
  if (input) {
    // libjq closes a named file when it reads past its end, and jq_util_input_free does not: a filter that stops
    // before the end (first(inputs)) would leave it open in this shell. stdin stays open, as libjq leaves it.
    struct jq_util_input_head *h = (struct jq_util_input_head *)input;
    if (h->current_input && h->current_input != stdin) fclose(h->current_input);
    h->current_input = NULL;
    p_jq_util_input_free(&input);
  }
  if (jq && !cached) p_jq_teardown(&jq);
  p_jv_free(positional); p_jv_free(named); p_jv_free(text);
  free(key); free(files);
  if (ret == JQ_DELEGATE) return ret;
  if (options & O_EXIT) {
    if (ret == JQ_OK_NO_OUTPUT) ret = last == -1 ? JQ_OK_NO_OUTPUT : last == 0 ? JQ_OK_NULL_KIND : JQ_OK;
    return abs(ret) & 0xff;
  }
  return ret > 0 ? ret & 0xff : 0;
}

static int jq_builtin(WORD_LIST *list) {
  char path[4096], sys[] = "/usr/bin/jq";
  struct stat a, b;
  int argc = 0, rc;
  int found = jq_on_path(path, sizeof path) == 0;
  for (WORD_LIST *w = list; w; w = w->next) argc++;
  char **argv = malloc(sizeof *argv * (size_t)(argc + 1));
  if (!argv) { fprintf(stderr, "jq: out of memory\n"); return EX_FAIL; }
  argc = 0;
  for (WORD_LIST *w = list; w; w = w->next) argv[argc++] = w->word->word;
  argv[argc] = NULL;
  int options = jq_scan(argc, argv);
  const char *colors = getenv("JQ_COLORS");
  if (!found || stat(path, &a) != 0 || stat(sys, &b) != 0 || a.st_dev != b.st_dev || a.st_ino != b.st_ino
      || options == JQ_DELEGATE || isatty(STDOUT_FILENO) || colors) {
    rc = jq_delegate(found ? path : NULL, argc, argv);
  } else {
    // stdin is read through stdio: what an earlier call left in its buffer, or its end-of-file mark, is not this one's.
    fflush(stdout);
    __fpurge(stdin); clearerr(stdin);
    rc = jq_run(argc, argv, options);
    __fpurge(stdin); clearerr(stdin);
    if (rc == JQ_DELEGATE) rc = jq_delegate(path, argc, argv);
  }
  free(argv);
  return rc;
}

// Called by `enable -f`: opens libjq.so.1 and finds each function. 0 (bash then does not enable jq) when it cannot.
int jq_builtin_load(char *name) {
  (void)name;
  if (jq_lib) return 1;
  void *lib = dlopen("libjq.so.1", RTLD_NOW | RTLD_LOCAL);
  if (!lib) return 0;
#define X(ret, fn, args) if (!(p_##fn = (ret (*) args)dlsym(lib, #fn))) { dlclose(lib); return 0; }
  JQ_FUNCS
#undef X
  // jq 1.8's main() sets this lower regex depth limit, which keeps a deep pattern from overflowing the stack.
  int (*depth)(unsigned int) = (int (*)(unsigned int))dlsym(lib, "onig_set_parse_depth_limit");
  if (depth) depth(1024);
  jq_lib = lib;
  return 1;
}

// Called by `enable -d jq`: drops the compiled filters and closes libjq.
void jq_builtin_unload(char *name) {
  (void)name;
  for (int i = 0; i < JQ_CACHE_SIZE; i++)
    if (jq_cache[i].jq) { p_jq_teardown(&jq_cache[i].jq); free(jq_cache[i].key); jq_cache[i].key = NULL; }
  if (jq_lib) { dlclose(jq_lib); jq_lib = NULL; }
}

static char *const jq_doc[] = {
  "Run jq in-process through libjq.so.1, with its compiled filters kept; any call it does not run itself goes to the",
  "first jq on PATH.",
  (char *)NULL
};

struct builtin jq_struct = {
  "jq", jq_builtin, BUILTIN_ENABLED, jq_doc, "jq [options] <filter> [file...]", 0
};
