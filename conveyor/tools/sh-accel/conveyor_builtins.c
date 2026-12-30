// SPDX-License-Identifier: Apache-2.0
// Bash loadable builtins for Linux test runs, compiled and enabled by load.sh (next to this file):
//   subreaper                         makes this shell the child subreaper of all it starts (prctl), in-process: no
//                                     python3 start for each one.
//   stdb_rpc [-m <module>] <sock> <folder> [<arg>...]  asks the daemon on the Unix socket <sock> (its module <module>,
//                                     else state), with no fork: it sends <module> (with -m alone), <folder>, each
//                                     <arg> and this shell's stdin, writes what the daemon sends to stdout and stderr,
//                                     and returns the daemon's exit code. If no daemon listens on <sock> or its user
//                                     cannot be verified as ours, it sends nothing, reads no stdin, says
//                                     nothing and returns 69, so the caller can run the module itself (stdbrpc() in
//                                     lib/records.sh).
//   jq [<options>] <filter> [<file>...]  runs jq in-process, through the libjq.so.1 that the system jq uses, opened with
//                                     dlopen (no -dev headers). See "jq" below for what it runs itself and what it
//                                     gives to the jq on PATH.
//   flock, rm, cat, mkdir, stat, mv, head, tail, wc, cksum
//                                     run the engine's common flags in-process when PATH finds the system program,
//                                     delegating any other flag, shape, stub or rare error to the program on PATH.
//   zygote_serve, zygote_call          a Zygote (tests/zygote.sh): a shell that forks a copy of itself for each call,
//                                     the copy run as if the caller had started it. See "zygote" below.
//
// The stdb_rpc wire format, both ways: frames of one type byte, a 4-byte big-endian payload length, then the payload.
//   client to daemon: 'M' <module>, once, with -m alone, first; 'F' <folder>, once, first after it; 'A' <arg>, once for each arg, in order; 'D' with no payload, once,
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
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdio_ext.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/prctl.h>
#include <sys/signalfd.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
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
#define EX_NODAEMON 69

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

// A connected socket to <path> (non-blocking with <nonblock>), or -1 after it has said why on stderr after <who>.
// With <gone>, no listener or a peer we cannot verify as our own user gives -2 with nothing on stderr.
static int rpc_connect(const char *who, const char *path, int nonblock, int gone) {
  struct sockaddr_un a;
  memset(&a, 0, sizeof a);
  a.sun_family = AF_UNIX;
  if (strlen(path) >= sizeof a.sun_path) {
    fprintf(stderr, "%s: the socket path is %zu bytes, over the %zu a Unix socket allows: %s\n",
            who, strlen(path), sizeof a.sun_path - 1, path);
    return -1;
  }
  strcpy(a.sun_path, path);
  int s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (s < 0) { fprintf(stderr, "%s: socket: %s\n", who, strerror(errno)); return -1; }
  while (connect(s, (struct sockaddr *)&a, sizeof a) != 0) {
    if (errno == EINTR && !interrupted()) continue;
    int nobody = gone && (errno == ENOENT || errno == ECONNREFUSED);
    if (!nobody) fprintf(stderr, "%s: could not connect to %s: %s\n", who, path, strerror(errno));
    close(s);
    return nobody ? -2 : -1;
  }
  // A card can outlive the loop. Another user could have recreated its socket path.
  if (gone) {
    struct ucred cred;
    socklen_t len = sizeof cred;
    if (getsockopt(s, SOL_SOCKET, SO_PEERCRED, &cred, &len) < 0 || len != sizeof cred || cred.uid != geteuid()) {
      close(s);
      return -2;
    }
  }
  if (nonblock && fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK) < 0) {
    fprintf(stderr, "%s: fcntl: %s\n", who, strerror(errno));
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
  const char *module = NULL;
  if (list && list->next && strcmp(list->word->word, "-m") == 0) { module = list->next->word->word; list = list->next->next; }
  if (!list || !list->next) {
    fprintf(stderr, "stdb_rpc: usage: stdb_rpc [-m <module>] <sock> <folder> [<arg>...]\n");
    return EX_USAGE;
  }
  const char *sock = list->word->word, *folder = list->next->word->word;
  struct outq q = { 0 };
  int rc = -1;
  if (module && outq_frame(&q, 'M', module, strlen(module)) < 0) goto nomem;
  if (outq_frame(&q, 'F', folder, strlen(folder)) < 0) goto nomem;
  for (WORD_LIST *w = list->next->next; w; w = w->next)
    if (outq_frame(&q, 'A', w->word->word, strlen(w->word->word)) < 0) goto nomem;
  if (outq_frame(&q, 'D', NULL, 0) < 0) goto nomem;
  // bash's own buffered output goes first, as it would before a child started.
  fflush(stdout); fflush(stderr);
  int s = rpc_connect("stdb_rpc", sock, 1, 1);
  if (s >= 0) { rc = rpc_exchange(s, &q); close(s); }
  free(q.buf);
  return s == -2 ? EX_NODAEMON : rc < 0 ? EX_FAIL : rc;
nomem:
  free(q.buf);
  fprintf(stderr, "stdb_rpc: out of memory\n");
  return EX_FAIL;
}

static char *const stdb_rpc_doc[] = {
  "Ask the daemon on the Unix socket SOCK (its module MODULE, with -m), sending MODULE (with -m), FOLDER, each ARG and",
  "stdin, and return its exit code; 69, with nothing sent, if no listener or its UID cannot be verified as ours.",
  (char *)NULL
};

struct builtin stdb_rpc_struct = {
  "stdb_rpc", stdb_rpc_builtin, BUILTIN_ENABLED, stdb_rpc_doc, "stdb_rpc [-m <module>] <sock> <folder> [<arg>...]", 0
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
// environment (env, $ENV: libjq reads environ, which bash does not keep up to date), the time zone (localtime,
// strflocaltime: glibc reads TZ once a process, and bash does not read it again for a TZ it exports, as in
// `(export TZ=<zone>; jq ...)`), a module (import, include, modulemeta, get_search_list and the like: jq finds them
// from its own path and the working folder), or the build configuration ($JQ_BUILD_CONFIGURATION). Such a filter goes
// to the jq on PATH.
static const char *const jq_delegated_words[] = {
  "env", "ENV", "localtime", "import", "include", "modulemeta", "get_", "JQ_BUILD", (const char *)NULL
};

// The jq builtin's options, as jq's main() names them.
enum { O_SLURP = 1, O_RAW_IN = 2, O_NULL_IN = 4, O_RAW_OUT = 8, O_NO_LF = 16, O_SORTED = 32, O_FROM_FILE = 64,
       O_EXIT = 128, O_COMPACT = 256 };
enum { JQ_OK = 0, JQ_OK_NULL_KIND = -1, JQ_ERROR_SYSTEM = 2, JQ_ERROR_COMPILE = 3, JQ_OK_NO_OUTPUT = -4,
       JQ_ERROR_UNKNOWN = 5, JQ_DELEGATE = -100 };

static int jq_optish(const char *a) { return a[0] == '-' && (a[1] == '-' || isalpha((unsigned char)a[1])); }

// Reads the options of <argv> (the args after `jq`) as jq does, reading no file: the options, with the filter (the first
// arg that is no option) in <program>, or JQ_DELEGATE for a call it does not run itself (a flag not in its list, a flag
// with too few args, an --argjson text jq refuses, no filter).
static int jq_scan(int argc, char **argv, const char **program) {
  int options = 0, done = 0;
  *program = NULL;
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (done || !jq_optish(a)) { if (!*program) *program = a; continue; }
    if (!strcmp(a, "--")) { done = 1; continue; }
    if (a[1] == '-') {
      const char *t = a + 2;
      if (!strcmp(t, "arg") || !strcmp(t, "argjson") || !strcmp(t, "slurpfile") || !strcmp(t, "rawfile")) {
        if (i >= argc - 2) return JQ_DELEGATE;
        if (!strcmp(t, "argjson")) {
          jv v = p_jv_parse(argv[i + 2]);
          int bad = p_jv_get_kind(v) == JV_KIND_INVALID;
          p_jv_free(v);
          if (bad) return JQ_DELEGATE;
        }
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
  return *program ? options : JQ_DELEGATE;
}

// The path of the first <name> on PATH, as bash finds it (an empty entry is the working folder), in <buf>; 0, or -1
// when there is none.
static int cmd_on_path(const char *name, char *buf, size_t size) {
  const char *path = get_string_value ? get_string_value("PATH") : getenv("PATH");
  size_t nlen = strlen(name);
  struct stat st;
  if (!path) return -1;
  for (const char *p = path;; p++) {
    const char *e = strchr(p, ':');
    size_t n = e ? (size_t)(e - p) : strlen(p);
    if (n + nlen + 2 < size) {
      if (n) { memcpy(buf, p, n); buf[n] = 0; } else strcpy(buf, ".");
      strcat(buf, "/");
      strcat(buf, name);
      if (stat(buf, &st) == 0 && S_ISREG(st.st_mode) && access(buf, X_OK) == 0) return 0;
    }
    if (!e) return -1;
    p = e;
  }
}

// True when <path> is the same file (st_dev, st_ino) as /usr/bin/<name> or /bin/<name>.
static int cmd_is_system(const char *name, const char *path) {
  struct stat a, b;
  char sys[128];
  if (stat(path, &a) != 0) return 0;
  snprintf(sys, sizeof sys, "/usr/bin/%s", name);
  if (stat(sys, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino) return 1;
  snprintf(sys, sizeof sys, "/bin/%s", name);
  return stat(sys, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino;
}

// Runs <argv> with the first <name> on PATH, as bash runs a command it finds there: the path <path> (none: not found,
// 127), argv[0] <name>, the shell's exported variables. Its exit code, or 128 and the signal that ended it.
static int cmd_delegate(const char *name, const char *path, int argc, char **argv) {
  if (!path) { fprintf(stderr, "%s: command not found\n", name); return 127; }
  char **av = malloc(sizeof *av * (size_t)(argc + 2));
  if (!av) { fprintf(stderr, "%s: out of memory\n", name); return EX_FAIL; }
  av[0] = (char *)name;
  if (argc > 0) memcpy(av + 1, argv, sizeof *av * (size_t)argc);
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
    fprintf(stderr, "%s: %s: %s\n", name, path, strerror(errno));
    _exit(errno == ENOENT ? 127 : 126);
  }
  int st = 0, rc;
  if (pid < 0) {
    fprintf(stderr, "%s: fork: %s\n", name, strerror(errno));
    rc = EX_FAIL;
  } else {
    while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    rc = WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st);
  }
  sigprocmask(SIG_SETMASK, &old, NULL);
  free(av);
  return rc;
}

static int cmd_delegate_one(const char *name, const char *path, const char *const *flags, int nflags, const char *arg) {
  char *av[8];
  int k = 0;
  for (int i = 0; i < nflags && k < 5; i++) av[k++] = (char *)flags[i];
  av[k++] = "--";
  av[k++] = (char *)arg;
  return cmd_delegate(name, path, k, av);
}

static int cmd_delegate_pair(const char *name, const char *path, const char *const *flags, int nflags,
                             const char *a, const char *b) {
  char *av[10];
  int k = 0;
  for (int i = 0; i < nflags && k < 6; i++) av[k++] = (char *)flags[i];
  av[k++] = "--";
  av[k++] = (char *)a;
  av[k++] = (char *)b;
  return cmd_delegate(name, path, k, av);
}

static int copy_fd_to_stdout(int fd, const char *who) {
  unsigned char buf[65536];
  for (;;) {
    ssize_t r = read(fd, buf, sizeof buf);
    if (r == 0) return 0;
    if (r < 0) {
      if (errno == EINTR && !interrupted()) continue;
      if (interrupted()) return 130;
      return -2;
    }
    if (write_all(STDOUT_FILENO, buf, (size_t)r) < 0) {
      if (interrupted()) return 130;
      fprintf(stderr, "%s: write error: %s\n", who, strerror(errno));
      return EX_FAIL;
    }
  }
}

static int parse_u64_digits(const char *s, uint64_t *out) {
  if (!s || !*s) return -1;
  uint64_t v = 0;
  for (const char *p = s; *p; p++) {
    if (*p < '0' || *p > '9') return -1;
    uint64_t d = (uint64_t)(*p - '0');
    if (v > (UINT64_MAX - d) / 10) return -1;
    v = v * 10 + d;
  }
  *out = v;
  return 0;
}

static int is_c_locale(void) {
  const char *v = get_string_value ? get_string_value("LC_ALL") : getenv("LC_ALL");
  if (!v || !*v) v = get_string_value ? get_string_value("LC_NUMERIC") : getenv("LC_NUMERIC");
  if (!v || !*v) v = get_string_value ? get_string_value("LANG") : getenv("LANG");
  if (!v || !*v) return 1;
  return !strcmp(v, "C") || !strcmp(v, "POSIX") || !strcmp(v, "C.UTF-8") || !strcmp(v, "C.utf8");
}

static char **cmd_collect_argv(WORD_LIST *list, const char *name, int *argc_out) {
  int argc = 0;
  for (WORD_LIST *w = list; w; w = w->next) argc++;
  char **argv = malloc(sizeof *argv * (size_t)(argc + 1));
  if (!argv) { fprintf(stderr, "%s: out of memory\n", name); return NULL; }
  argc = 0;
  for (WORD_LIST *w = list; w; w = w->next) argv[argc++] = w->word->word;
  argv[argc] = NULL;
  *argc_out = argc;
  return argv;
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

// Runs <argv> with <options> and <program> (from jq_scan) as jq's main() does: jq's exit code, or JQ_DELEGATE for a
// call that goes to the jq on PATH (a filter file that is not a regular file or that it cannot read, a filter that
// reads what this shell does not have the same; jq_scan delegates an --argjson text jq refuses). Each such call is
// known before any file is read: a --slurpfile, --rawfile or -f file can be a pipe (a process substitution) that only
// its first reader gets.
static int jq_run(int argc, char **argv, int options, const char *program) {
  jv positional = p_jv_array(), named = p_jv_object(), text = p_jv_null();
  jq_util_input_state *input = NULL;
  jq_state *jq = NULL;
  char *key = NULL;
  size_t keylen = 0;
  int ret = JQ_OK_NO_OUTPUT, last = -1, done = 0, strings = 0, nfiles = 0, cached = 0, got = 0;
  struct stat st;
  char **files = malloc(sizeof *files * (size_t)(argc + 1));
  if (!files) { fprintf(stderr, "jq: out of memory\n"); ret = JQ_ERROR_SYSTEM; goto out; }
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
      else if (!strcmp(t, "argjson")) v = p_jv_parse(val); // jq_scan found that it parses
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
  char path[PATH_MAX];
  int argc = 0, rc;
  int found = cmd_on_path("jq", path, sizeof path) == 0;
  char **argv = cmd_collect_argv(list, "jq", &argc);
  if (!argv) return EX_FAIL;
  const char *program;
  int options = jq_scan(argc, argv, &program);
  const char *colors = getenv("JQ_COLORS");
  if (!found || !cmd_is_system("jq", path)
      || options == JQ_DELEGATE || isatty(STDOUT_FILENO) || colors) {
    rc = cmd_delegate("jq", found ? path : NULL, argc, argv);
  } else {
    // stdin is read through stdio: what an earlier call left in its buffer, or its end-of-file mark, is not this one's.
    fflush(stdout);
    __fpurge(stdin); clearerr(stdin);
    // The call writes through a stream of its own on fd 1, fully buffered as jq's stdout is on a pipe or a file, and
    // closed (flushed) at its end. Bash makes its own stdout line-buffered, so written through it the output went a
    // line a write: in `jq -r .body f | grep -qx 'a line'` under pipefail, grep ended at its line and the next line's
    // write failed (SIGPIPE), so the check failed now and then. stdout is a plain variable in glibc, which libjq's
    // jv_dump also reads; with no such stream (a failed dup or fdopen), the call writes through the shell's.
    FILE *shell = stdout, *out = NULL;
    int fd = dup(STDOUT_FILENO);
    if (fd >= 0 && !(out = fdopen(fd, "w"))) close(fd);
    if (out) stdout = out;
    rc = jq_run(argc, argv, options, program);
    if (out) { stdout = shell; fclose(out); }
    __fpurge(stdin); clearerr(stdin);
    if (rc == JQ_DELEGATE) rc = cmd_delegate("jq", path, argc, argv);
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

// ---- flock ----
//
// Runs flock on a single numeric descriptor in-process for the flags the engine uses: -x, -s, -u, -n, -w <seconds>,
// and --. Any other flag, a file path or command, or an error such as EBADF goes to the flock on PATH.

static volatile sig_atomic_t flock_timed_out;
static volatile sig_atomic_t flock_got_sig;
static void (*flock_old_fn[3])(int);
static const int flock_sigs[3] = { SIGTERM, SIGINT, SIGHUP };

static void flock_on_alrm(int s) { (void)s; flock_timed_out = 1; }
static void flock_on_sig(int s) {
  flock_got_sig = s;
  for (int i = 0; i < 3; i++)
    if (flock_sigs[i] == s && flock_old_fn[i] && flock_old_fn[i] != SIG_DFL && flock_old_fn[i] != SIG_IGN)
      flock_old_fn[i](s);
}

static int flock_parse_fd(const char *s, int *out) {
  if (!*s) return -1;
  long v = 0;
  for (const char *p = s; *p; p++) {
    if (*p < '0' || *p > '9') return -1;
    v = v * 10 + (*p - '0');
    if (v > INT_MAX) return -1;
  }
  *out = (int)v;
  return 0;
}

static int flock_parse_wait(const char *s, struct timeval *tv, int *is_zero) {
  int dots = 0, digits = 0;
  if (!*s) return -1;
  for (const char *p = s; *p; p++) {
    if (*p >= '0' && *p <= '9') digits++;
    else if (*p == '.' && !dots) dots = 1;
    else return -1;
  }
  if (!digits) return -1;
  errno = 0;
  char *end = NULL;
  double secs = strtod(s, &end);
  if (errno == ERANGE || !end || *end || secs < 0 || secs > 1e8) return -1;
  *is_zero = (secs == 0.0);
  if (*is_zero) { tv->tv_sec = 0; tv->tv_usec = 0; return 0; }
  time_t whole = (time_t)secs;
  suseconds_t usec = (suseconds_t)((secs - (double)whole) * 1e6 + 0.5);
  if (usec >= 1000000) { whole++; usec -= 1000000; }
  if (whole == 0 && usec == 0) usec = 1;
  tv->tv_sec = whole; tv->tv_usec = usec;
  return 0;
}

static int flock_builtin(WORD_LIST *list) {
  char path[PATH_MAX];
  int argc = 0, rc = 0;
  int found = cmd_on_path("flock", path, sizeof path) == 0;
  char **argv = cmd_collect_argv(list, "flock", &argc);
  if (!argv) return EX_FAIL;
  if (!found || !cmd_is_system("flock", path)) {
    rc = cmd_delegate("flock", found ? path : NULL, argc, argv);
    free(argv);
    return rc;
  }
  int op = LOCK_EX, nb = 0, has_wait = 0, wait_zero = 0, done = 0, fd = -1, npos = 0;
  const char *wait_arg = NULL, *fd_arg = NULL;
  struct timeval tv = { 0, 0 };
  int delegate = 0;
  for (int i = 0; i < argc && !delegate; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) { done = 1; continue; }
      if (a[1] == '-') { delegate = 1; break; }
      for (const char *t = a + 1; *t; t++) {
        switch (*t) {
          case 'x': op = LOCK_EX; break;
          case 's': op = LOCK_SH; break;
          case 'u': op = LOCK_UN; break;
          case 'n': nb = 1; break;
          case 'w':
            has_wait = 1;
            if (t[1]) { wait_arg = t + 1; t = t + strlen(t) - 1; }
            else if (i + 1 < argc) wait_arg = argv[++i];
            else delegate = 1;
            break;
          default: delegate = 1; break;
        }
        if (delegate) break;
      }
    } else {
      npos++;
      fd_arg = a;
    }
  }
  if (!delegate && (npos != 1 || (nb && has_wait) || flock_parse_fd(fd_arg, &fd) != 0)) delegate = 1;
  if (!delegate && has_wait && flock_parse_wait(wait_arg, &tv, &wait_zero) != 0) delegate = 1;
  if (delegate) {
    rc = cmd_delegate("flock", path, argc, argv);
    free(argv);
    return rc;
  }
  if (nb || wait_zero) op |= LOCK_NB;
  int use_timer = has_wait && !wait_zero && op != LOCK_UN;
  int blocking = !(op & LOCK_NB) && op != LOCK_UN;
  struct itimerval old_it, zero_it;
  struct sigaction old_alrm, old_sa[3];
  int wrapped[3] = { 0, 0, 0 }, alrm_set = 0, timer_set = 0;
  memset(&zero_it, 0, sizeof zero_it);
  if (use_timer) {
    sigset_t mask;
    sigprocmask(SIG_BLOCK, NULL, &mask);
    if (sigismember(&mask, SIGALRM) == 1
        || getitimer(ITIMER_REAL, &old_it) != 0
        || old_it.it_value.tv_sec || old_it.it_value.tv_usec) {
      rc = cmd_delegate("flock", path, argc, argv);
      free(argv);
      return rc;
    }
  }
  if (blocking) {
    for (int i = 0; i < 3; i++) {
      if (sigaction(flock_sigs[i], NULL, &old_sa[i]) != 0) continue;
      if (old_sa[i].sa_handler == SIG_DFL || old_sa[i].sa_handler == SIG_IGN) continue;
      if (old_sa[i].sa_flags & SA_SIGINFO) {
        for (int j = 0; j < i; j++) if (wrapped[j]) sigaction(flock_sigs[j], &old_sa[j], NULL);
        rc = cmd_delegate("flock", path, argc, argv);
        free(argv);
        return rc;
      }
      flock_old_fn[i] = old_sa[i].sa_handler;
      struct sigaction sa;
      memset(&sa, 0, sizeof sa);
      sa.sa_handler = flock_on_sig;
      sa.sa_mask = old_sa[i].sa_mask;
      if (sigaction(flock_sigs[i], &sa, NULL) == 0) wrapped[i] = 1;
    }
  }
  flock_timed_out = 0;
  flock_got_sig = 0;
  if (use_timer) {
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_handler = flock_on_alrm;
    sigemptyset(&sa.sa_mask);
    if (sigaction(SIGALRM, &sa, &old_alrm) == 0) {
      alrm_set = 1;
      struct itimerval it;
      memset(&it, 0, sizeof it);
      it.it_value = tv;
      // Short repeat avoids hanging if SIGALRM fires in the window before flock() enters the kernel.
      it.it_interval.tv_usec = 10000;
      if (setitimer(ITIMER_REAL, &it, NULL) == 0) timer_set = 1;
    }
  }
  int err = 0;
  for (;;) {
    if (flock_timed_out) { rc = EX_FAIL; break; }
    if (flock_got_sig) { rc = 128 + flock_got_sig; break; }
    if (flock(fd, op) == 0) { rc = EX_OK; break; }
    err = errno;
    if (err == EWOULDBLOCK || err == EAGAIN) { rc = EX_FAIL; break; }
    if (err == EINTR) {
      if (flock_timed_out) { rc = EX_FAIL; break; }
      if (flock_got_sig) { rc = 128 + flock_got_sig; break; }
      if (interrupted()) {
        int s = (&terminating_signal && terminating_signal) ? terminating_signal : SIGINT;
        rc = 128 + s;
        break;
      }
      continue;
    }
    rc = -2;
    break;
  }
  if (timer_set) setitimer(ITIMER_REAL, &zero_it, NULL);
  if (alrm_set) sigaction(SIGALRM, &old_alrm, NULL);
  for (int i = 0; i < 3; i++) if (wrapped[i]) sigaction(flock_sigs[i], &old_sa[i], NULL);
  if (rc == -2) rc = cmd_delegate("flock", path, argc, argv);
  free(argv);
  return rc;
}

static char *const flock_doc[] = {
  "Run flock on a numeric file descriptor in-process; delegate other calls to the flock on PATH.",
  (char *)NULL
};

struct builtin flock_struct = {
  "flock", flock_builtin, BUILTIN_ENABLED, flock_doc, "flock [-x|-s|-u] [-n|-w seconds] <fd>", 0
};

// ---- cat ----
//
// Runs cat with no options (only - and --) in-process through libc open()/read()/write(), so LD_PRELOAD tracers
// (libconveyor_deps.c) still observe every opened and missing path. Delegates flags, directories and open errors to PATH.

static int cat_copy_fd(int fd) { return copy_fd_to_stdout(fd, "cat"); }

static int cat_builtin(WORD_LIST *list) {
  char path[PATH_MAX];
  int argc = 0, rc = EX_OK;
  int found = cmd_on_path("cat", path, sizeof path) == 0;
  char **argv = cmd_collect_argv(list, "cat", &argc);
  if (!argv) return EX_FAIL;
  if (!found || !cmd_is_system("cat", path)) {
    rc = cmd_delegate("cat", found ? path : NULL, argc, argv);
    free(argv);
    return rc;
  }
  int done = 0, npos = 0;
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) { done = 1; continue; }
      rc = cmd_delegate("cat", path, argc, argv);
      free(argv);
      return rc;
    }
    npos++;
  }
  fflush(stdout); fflush(stderr);
  struct stat out_st;
  int out_reg = fstat(STDOUT_FILENO, &out_st) == 0 && S_ISREG(out_st.st_mode);
  if (npos == 0) {
    int cr = cat_copy_fd(STDIN_FILENO);
    if (cr == -2) rc = cmd_delegate("cat", path, argc, argv);
    else if (cr != 0) rc = cr;
    free(argv);
    return rc;
  }
  done = 0;
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (!done && !strcmp(a, "--")) { done = 1; continue; }
    if (!strcmp(a, "-")) {
      int cr = cat_copy_fd(STDIN_FILENO);
      if (cr == -2) {
        int dr = cmd_delegate_one("cat", path, NULL, 0, "-");
        if (dr != 0) rc = dr;
      } else if (cr == 130 || (cr != 0 && cr != EX_OK)) {
        rc = cr;
        if (cr == 130) break;
      }
      continue;
    }
    int fd = open(a, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
      int dr = cmd_delegate_one("cat", path, NULL, 0, a);
      if (dr != 0) rc = dr;
      continue;
    }
    struct stat st;
    if (fstat(fd, &st) == 0 && (S_ISDIR(st.st_mode)
        || (out_reg && S_ISREG(st.st_mode) && st.st_dev == out_st.st_dev && st.st_ino == out_st.st_ino))) {
      close(fd);
      int dr = cmd_delegate_one("cat", path, NULL, 0, a);
      if (dr != 0) rc = dr;
      continue;
    }
    int cr = cat_copy_fd(fd);
    close(fd);
    if (cr == -2) {
      int dr = cmd_delegate_one("cat", path, NULL, 0, a);
      if (dr != 0) rc = dr;
    } else if (cr != 0) {
      rc = cr;
      if (cr == 130) break;
    }
  }
  free(argv);
  return rc;
}

static char *const cat_doc[] = {
  "Run cat with no options in-process; delegate flags, directories and errors to the cat on PATH.",
  (char *)NULL
};

struct builtin cat_struct = {
  "cat", cat_builtin, BUILTIN_ENABLED, cat_doc, "cat [--] [file...]", 0
};

// ---- rm ----
//
// Runs rm for -f, -r, -R and -- in-process. Delegates other flags, special operands, non-recursive dirs, and errors
// to the rm on PATH so coreutils diagnostics and protections stay exact.

struct rm_entry { size_t off; int is_dir; };

static int rm_is_special(const char *s) {
  size_t n = strlen(s);
  if (n == 0) return 1;
  if (!strcmp(s, "/") || !strcmp(s, ".") || !strcmp(s, "..")) return 1;
  if (n >= 2 && s[n - 1] == '.' && s[n - 2] == '/') return 1;
  if (n >= 3 && s[n - 1] == '.' && s[n - 2] == '.' && s[n - 3] == '/') return 1;
  if (n > 1 && s[n - 1] == '/') return 1;
  return 0;
}

static int rm_tree_at(int parent, const char *name, int force, int depth) {
  if (depth > 64) return -2;
  int dfd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  if (dfd < 0) return (force && errno == ENOENT) ? 0 : -1;
  DIR *d = fdopendir(dfd);
  if (!d) { close(dfd); return -1; }
  // Collect entry names before unlinking so readdir never skips entries across filesystems.
  char *names = NULL;
  size_t nlen = 0, ncap = 0, ecnt = 0, ecap = 0;
  struct rm_entry *ents = NULL;
  struct dirent *e;
  int fail = 0;
  while ((e = readdir(d))) {
    const char *en = e->d_name;
    if (en[0] == '.' && (en[1] == '\0' || (en[1] == '.' && en[2] == '\0'))) continue;
    int is_dir = 0;
    if (e->d_type == DT_DIR) is_dir = 1;
    else if (e->d_type == DT_UNKNOWN) {
      struct stat st;
      if (fstatat(dirfd(d), en, &st, AT_SYMLINK_NOFOLLOW) != 0) {
        if (force && errno == ENOENT) continue;
        fail = -1;
        break;
      }
      is_dir = S_ISDIR(st.st_mode);
    }
    size_t el = strlen(en) + 1;
    if (nlen + el > ncap) {
      size_t nc = ncap ? ncap * 2 : 1024;
      while (nc < nlen + el) nc *= 2;
      char *nb = realloc(names, nc);
      if (!nb) { fail = -1; break; }
      names = nb; ncap = nc;
    }
    if (ecnt == ecap) {
      size_t ec = ecap ? ecap * 2 : 32;
      struct rm_entry *ne = realloc(ents, ec * sizeof *ne);
      if (!ne) { fail = -1; break; }
      ents = ne; ecap = ec;
    }
    memcpy(names + nlen, en, el);
    ents[ecnt++] = (struct rm_entry){ nlen, is_dir };
    nlen += el;
  }
  if (!fail) {
    int rfd = dirfd(d);
    for (size_t i = 0; i < ecnt; i++) {
      const char *en = names + ents[i].off;
      if (ents[i].is_dir) {
        int rr = rm_tree_at(rfd, en, force, depth + 1);
        if (rr != 0) { fail = rr; break; }
      } else if (unlinkat(rfd, en, 0) != 0) {
        if (force && errno == ENOENT) continue;
        if (errno == EISDIR) {
          int rr = rm_tree_at(rfd, en, force, depth + 1);
          if (rr != 0) { fail = rr; break; }
          continue;
        }
        fail = -1;
        break;
      }
    }
  }
  free(names);
  free(ents);
  closedir(d);
  if (fail) return fail;
  if (unlinkat(parent, name, AT_REMOVEDIR) != 0) return (force && errno == ENOENT) ? 0 : -1;
  return 0;
}

static int rm_builtin(WORD_LIST *list) {
  char path[PATH_MAX];
  int argc = 0, rc = EX_OK;
  int found = cmd_on_path("rm", path, sizeof path) == 0;
  char **argv = cmd_collect_argv(list, "rm", &argc);
  if (!argv) return EX_FAIL;
  if (!found || !cmd_is_system("rm", path)) {
    rc = cmd_delegate("rm", found ? path : NULL, argc, argv);
    free(argv);
    return rc;
  }
  int force = 0, recursive = 0, done = 0, npos = 0;
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) { done = 1; continue; }
      if (a[1] == '-') { rc = cmd_delegate("rm", path, argc, argv); free(argv); return rc; }
      for (const char *t = a + 1; *t; t++) {
        if (*t == 'f') force = 1;
        else if (*t == 'r' || *t == 'R') recursive = 1;
        else { rc = cmd_delegate("rm", path, argc, argv); free(argv); return rc; }
      }
    } else {
      npos++;
    }
  }
  if (npos == 0) {
    rc = force ? EX_OK : cmd_delegate("rm", path, argc, argv);
    free(argv);
    return rc;
  }
  const char *flags[2];
  int nflags = 0;
  if (recursive) flags[nflags++] = "-r";
  if (force) flags[nflags++] = "-f";
  done = 0;
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) done = 1;
      continue;
    }
    if (a[0] == '\0' && force) continue;
    if (rm_is_special(a)) {
      int dr = cmd_delegate_one("rm", path, flags, nflags, a);
      if (dr != 0) rc = dr;
      continue;
    }
    struct stat st;
    if (lstat(a, &st) != 0) {
      if (force && (errno == ENOENT || errno == ENOTDIR)) continue;
      int dr = cmd_delegate_one("rm", path, flags, nflags, a);
      if (dr != 0) rc = dr;
      continue;
    }
    if (S_ISDIR(st.st_mode)) {
      if (!recursive || rm_tree_at(AT_FDCWD, a, force, 0) != 0) {
        int dr = cmd_delegate_one("rm", path, flags, nflags, a);
        if (dr != 0) rc = dr;
      }
      continue;
    }
    if (unlink(a) != 0) {
      if (force && (errno == ENOENT || errno == ENOTDIR)) continue;
      int dr = cmd_delegate_one("rm", path, flags, nflags, a);
      if (dr != 0) rc = dr;
    }
  }
  free(argv);
  return rc;
}

static char *const rm_doc[] = {
  "Run rm for -f, -r, -R and -- in-process; delegate other calls and errors to the rm on PATH.",
  (char *)NULL
};

struct builtin rm_struct = {
  "rm", rm_builtin, BUILTIN_ENABLED, rm_doc, "rm [-f] [-r|-R] [--] [file...]", 0
};

// ---- mkdir ----
//
// Runs mkdir for -p, -m <octal> (<= 0777) and -- in-process. Delegates other flags, symbolic modes, missing operands
// and errors to the mkdir on PATH so coreutils diagnostics stay exact.

static int mkdir_parse_mode(const char *s, mode_t *out) {
  if (!*s) return -1;
  unsigned int v = 0;
  int n = 0;
  for (const char *p = s; *p; p++, n++) {
    if (*p < '0' || *p > '7' || n >= 4) return -1;
    v = (v << 3) | (unsigned int)(*p - '0');
  }
  if (v > 0777) return -1;
  *out = (mode_t)v;
  return 0;
}

static int mkdir_one(const char *a, int parents, int has_mode, mode_t mode) {
  if (!a[0]) return -1;
  if (!parents) {
    if (has_mode) {
      mode_t old = umask(0);
      int r = mkdir(a, mode);
      int e = errno;
      umask(old);
      errno = e;
      return r;
    }
    return mkdir(a, 0777);
  }
  size_t len = strlen(a);
  if (len >= PATH_MAX) return -1;
  char buf[PATH_MAX];
  memcpy(buf, a, len + 1);
  while (len > 1 && buf[len - 1] == '/') buf[--len] = '\0';
  if (len == 1 && buf[0] == '/') return 0;
  char *p = buf;
  while (*p == '/') p++;
  while (*p) {
    while (*p && *p != '/') p++;
    char saved = *p;
    char *next = p;
    while (*next == '/') next++;
    int is_last = (*next == '\0');
    *p = '\0';
    int r, e;
    if (has_mode) {
      mode_t old = umask(0);
      r = mkdir(buf, is_last ? mode : ((0777 & ~old) | 0300));
      e = errno;
      umask(old);
    } else {
      r = mkdir(buf, 0777);
      e = errno;
    }
    if (r != 0) {
      struct stat st;
      if (e != EEXIST || stat(buf, &st) != 0 || !S_ISDIR(st.st_mode)) return -1;
    }
    *p = saved;
    p = next;
  }
  return 0;
}

static int mkdir_builtin(WORD_LIST *list) {
  char path[PATH_MAX];
  int argc = 0, rc = EX_OK;
  int found = cmd_on_path("mkdir", path, sizeof path) == 0;
  char **argv = cmd_collect_argv(list, "mkdir", &argc);
  if (!argv) return EX_FAIL;
  if (!found || !cmd_is_system("mkdir", path)) {
    rc = cmd_delegate("mkdir", found ? path : NULL, argc, argv);
    free(argv);
    return rc;
  }
  int parents = 0, has_mode = 0, done = 0, npos = 0, delegate = 0;
  const char *mode_arg = NULL;
  mode_t mode = 0777;
  for (int i = 0; i < argc && !delegate; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) { done = 1; continue; }
      if (a[1] == '-') { delegate = 1; break; }
      for (const char *t = a + 1; *t; t++) {
        if (*t == 'p') parents = 1;
        else if (*t == 'm') {
          has_mode = 1;
          if (t[1]) { mode_arg = t + 1; t = t + strlen(t) - 1; }
          else if (i + 1 < argc) mode_arg = argv[++i];
          else delegate = 1;
        } else {
          delegate = 1;
        }
        if (delegate) break;
      }
    } else {
      npos++;
    }
  }
  if (!delegate && has_mode && mkdir_parse_mode(mode_arg, &mode) != 0) delegate = 1;
  if (delegate || npos == 0) {
    rc = cmd_delegate("mkdir", path, argc, argv);
    free(argv);
    return rc;
  }
  const char *flags[3];
  int nflags = 0;
  if (parents) flags[nflags++] = "-p";
  if (has_mode) { flags[nflags++] = "-m"; flags[nflags++] = mode_arg; }
  done = 0;
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) { done = 1; continue; }
      for (const char *t = a + 1; *t; t++) {
        if (*t == 'm' && !t[1]) { i++; break; }
        if (*t == 'm') break;
      }
      continue;
    }
    if (mkdir_one(a, parents, has_mode, mode) != 0) {
      int dr = cmd_delegate_one("mkdir", path, flags, nflags, a);
      if (dr != 0) rc = dr;
    }
  }
  free(argv);
  return rc;
}

static char *const mkdir_doc[] = {
  "Run mkdir for -p, -m <octal> and -- in-process; delegate other calls and errors to the mkdir on PATH.",
  (char *)NULL
};

struct builtin mkdir_struct = {
  "mkdir", mkdir_builtin, BUILTIN_ENABLED, mkdir_doc, "mkdir [-p] [-m mode] [--] dir...", 0
};

// ---- stat ----
//
// Runs stat -c <fmt> (with optional -L and --) in-process for the format specifiers the engine uses (%s, %Y, %.9Y,
// %Z, %.9Z, %i, %d, %u, %g, %a, %n). Delegates other flags, specifiers, non-C decimal locales, negative fractional
// timestamps and stat errors to the stat on PATH.

static int stat_fmt_ok(const char *fmt, int *needs_c_locale) {
  *needs_c_locale = 0;
  for (const char *p = fmt; *p; p++) {
    if (*p == '\\') return 0;
    if (*p != '%') continue;
    p++;
    if (!*p) return 0;
    if (p[0] == '.' && p[1] == '9' && (p[2] == 'Y' || p[2] == 'Z')) {
      *needs_c_locale = 1;
      p += 2;
      continue;
    }
    switch (*p) {
      case 's': case 'Y': case 'Z': case 'i': case 'd':
      case 'u': case 'g': case 'a': case 'n':
        break;
      default:
        return 0;
    }
  }
  return 1;
}

static void stat_print(const char *fmt, const char *name, const struct stat *st) {
  for (const char *p = fmt; *p; p++) {
    if (*p != '%') { fputc(*p, stdout); continue; }
    p++;
    if (p[0] == '.' && p[1] == '9' && (p[2] == 'Y' || p[2] == 'Z')) {
      const struct timespec *ts = (p[2] == 'Y') ? &st->st_mtim : &st->st_ctim;
      fprintf(stdout, "%lld.%09ld", (long long)ts->tv_sec, (long)ts->tv_nsec);
      p += 2;
      continue;
    }
    switch (*p) {
      case 's': fprintf(stdout, "%lld", (long long)st->st_size); break;
      case 'Y': fprintf(stdout, "%lld", (long long)st->st_mtim.tv_sec); break;
      case 'Z': fprintf(stdout, "%lld", (long long)st->st_ctim.tv_sec); break;
      case 'i': fprintf(stdout, "%llu", (unsigned long long)st->st_ino); break;
      case 'd': fprintf(stdout, "%llu", (unsigned long long)st->st_dev); break;
      case 'u': fprintf(stdout, "%u", (unsigned int)st->st_uid); break;
      case 'g': fprintf(stdout, "%u", (unsigned int)st->st_gid); break;
      case 'a': fprintf(stdout, "%o", (unsigned int)(st->st_mode & 07777)); break;
      case 'n': fputs(name, stdout); break;
    }
  }
  fputc('\n', stdout);
}

static int stat_builtin(WORD_LIST *list) {
  char path[PATH_MAX];
  int argc = 0, rc = EX_OK;
  int found = cmd_on_path("stat", path, sizeof path) == 0;
  char **argv = cmd_collect_argv(list, "stat", &argc);
  if (!argv) return EX_FAIL;
  if (!found || !cmd_is_system("stat", path)) {
    rc = cmd_delegate("stat", found ? path : NULL, argc, argv);
    free(argv);
    return rc;
  }
  int deref = 0, has_fmt = 0, done = 0, npos = 0, delegate = 0;
  const char *fmt = NULL;
  for (int i = 0; i < argc && !delegate; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) { done = 1; continue; }
      if (a[1] == '-') { delegate = 1; break; }
      for (const char *t = a + 1; *t; t++) {
        if (*t == 'L') deref = 1;
        else if (*t == 'c') {
          has_fmt = 1;
          if (t[1]) { fmt = t + 1; t = t + strlen(t) - 1; }
          else if (i + 1 < argc) fmt = argv[++i];
          else delegate = 1;
        } else {
          delegate = 1;
        }
        if (delegate) break;
      }
    } else {
      npos++;
    }
  }
  int needs_c = 0;
  if (delegate || !has_fmt || !fmt || npos == 0 || !stat_fmt_ok(fmt, &needs_c)
      || (needs_c && !is_c_locale())) {
    rc = cmd_delegate("stat", path, argc, argv);
    free(argv);
    return rc;
  }
  const char *flags[3];
  int nflags = 0;
  if (deref) flags[nflags++] = "-L";
  flags[nflags++] = "-c";
  flags[nflags++] = fmt;
  fflush(stdout); fflush(stderr);
  done = 0;
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) { done = 1; continue; }
      for (const char *t = a + 1; *t; t++) {
        if (*t == 'c' && !t[1]) { i++; break; }
        if (*t == 'c') break;
      }
      continue;
    }
    struct stat st;
    int r = !strcmp(a, "-") ? fstat(STDIN_FILENO, &st) : deref ? stat(a, &st) : lstat(a, &st);
    if (r != 0 || (needs_c && (st.st_mtim.tv_sec < 0 || st.st_ctim.tv_sec < 0))) {
      int dr = cmd_delegate_one("stat", path, flags, nflags, a);
      if (dr != 0) rc = dr;
      continue;
    }
    stat_print(fmt, a, &st);
  }
  if (fflush(stdout) != 0 || ferror(stdout)) {
    fprintf(stderr, "stat: write error: %s\n", strerror(errno));
    clearerr(stdout);
    rc = EX_FAIL;
  }
  free(argv);
  return rc;
}

static char *const stat_doc[] = {
  "Run stat -c <fmt> (optional -L and --) in-process; delegate other calls and errors to the stat on PATH.",
  (char *)NULL
};

struct builtin stat_struct = {
  "stat", stat_builtin, BUILTIN_ENABLED, stat_doc, "stat [-L] -c <format> [--] file...", 0
};

// ---- mv ----
//
// Runs mv for -f, -T, -n and -- in-process via rename() / renameat2(RENAME_NOREPLACE). Delegates other flags,
// mixed -f/-n, special operands, same-file moves and rename errors to the mv on PATH.

static int mv_bad_operand(const char *s, int allow_trailing_slash) {
  size_t n = strlen(s);
  if (n == 0) return 1;
  if (!strcmp(s, ".") || !strcmp(s, "..")) return 1;
  if (n >= 2 && s[n - 1] == '.' && s[n - 2] == '/') return 1;
  if (n >= 3 && s[n - 1] == '.' && s[n - 2] == '.' && s[n - 3] == '/') return 1;
  if (!allow_trailing_slash && n > 1 && s[n - 1] == '/') return 1;
  if (n == 1 && s[0] == '/') return 1;
  return 0;
}

static const char *mv_basename(const char *s) {
  const char *p = strrchr(s, '/');
  return p ? p + 1 : s;
}

static int mv_join(const char *dir, const char *base, char *buf, size_t size) {
  size_t dlen = strlen(dir);
  while (dlen > 1 && dir[dlen - 1] == '/') dlen--;
  size_t blen = strlen(base);
  int need_slash = !(dlen == 1 && dir[0] == '/');
  if (dlen + (size_t)need_slash + blen + 1 > size) return -1;
  memcpy(buf, dir, dlen);
  size_t off = dlen;
  if (need_slash) buf[off++] = '/';
  memcpy(buf + off, base, blen + 1);
  return 0;
}

static int mv_builtin(WORD_LIST *list) {
  char path[PATH_MAX];
  int argc = 0, rc = EX_OK;
  int found = cmd_on_path("mv", path, sizeof path) == 0;
  char **argv = cmd_collect_argv(list, "mv", &argc);
  if (!argv) return EX_FAIL;
  if (!found || !cmd_is_system("mv", path)) {
    rc = cmd_delegate("mv", found ? path : NULL, argc, argv);
    free(argv);
    return rc;
  }
  int force = 0, no_target_dir = 0, no_clobber = 0, done = 0, delegate = 0;
  int npos = 0;
  for (int i = 0; i < argc && !delegate; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) { done = 1; continue; }
      if (a[1] == '-') { delegate = 1; break; }
      for (const char *t = a + 1; *t; t++) {
        if (*t == 'f') force = 1;
        else if (*t == 'T') no_target_dir = 1;
        else if (*t == 'n') no_clobber = 1;
        else { delegate = 1; break; }
      }
    } else {
      npos++;
    }
  }
  if (delegate || (force && no_clobber) || npos < 2 || (no_target_dir && npos != 2)) {
    rc = cmd_delegate("mv", path, argc, argv);
    free(argv);
    return rc;
  }
  const char **srcs = malloc(sizeof *srcs * (size_t)npos);
  if (!srcs) {
    fprintf(stderr, "mv: out of memory\n");
    free(argv);
    return EX_FAIL;
  }
  int ns = 0;
  done = 0;
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) done = 1;
      continue;
    }
    srcs[ns++] = a;
  }
  const char *dst = srcs[ns - 1];
  int nsrc = ns - 1;
  struct stat dst_st;
  int dst_exists = (!no_target_dir && stat(dst, &dst_st) == 0);
  int dst_is_dir = dst_exists && S_ISDIR(dst_st.st_mode);
  if ((nsrc > 1 && !dst_is_dir) || mv_bad_operand(dst, dst_is_dir)) {
    free(srcs);
    rc = cmd_delegate("mv", path, argc, argv);
    free(argv);
    return rc;
  }
  const char *flags[3];
  int nflags = 0;
  if (force) flags[nflags++] = "-f";
  if (no_target_dir) flags[nflags++] = "-T";
  if (no_clobber) flags[nflags++] = "-n";
  for (int i = 0; i < nsrc; i++) {
    const char *src = srcs[i];
    char target_buf[PATH_MAX];
    const char *target = dst;
    if (mv_bad_operand(src, 0)) {
      int dr = cmd_delegate_pair("mv", path, flags, nflags, src, dst);
      if (dr != 0) rc = dr;
      continue;
    }
    if (dst_is_dir) {
      if (mv_join(dst, mv_basename(src), target_buf, sizeof target_buf) != 0) {
        int dr = cmd_delegate_pair("mv", path, flags, nflags, src, dst);
        if (dr != 0) rc = dr;
        continue;
      }
      target = target_buf;
    }
    struct stat ss, ts;
    if (lstat(src, &ss) != 0) {
      int dr = cmd_delegate_pair("mv", path, flags, nflags, src, dst);
      if (dr != 0) rc = dr;
      continue;
    }
    if (lstat(target, &ts) == 0 && ss.st_dev == ts.st_dev && ss.st_ino == ts.st_ino) {
      int dr = cmd_delegate_pair("mv", path, flags, nflags, src, dst);
      if (dr != 0) rc = dr;
      continue;
    }
    int r = no_clobber ? renameat2(AT_FDCWD, src, AT_FDCWD, target, RENAME_NOREPLACE) : rename(src, target);
    if (r != 0) {
      if (no_clobber && errno == EEXIST) continue;
      int dr = cmd_delegate_pair("mv", path, flags, nflags, src, dst);
      if (dr != 0) rc = dr;
    }
  }
  free(srcs);
  free(argv);
  return rc;
}

static char *const mv_doc[] = {
  "Run mv for -f, -T, -n and -- in-process; delegate other calls and errors to the mv on PATH.",
  (char *)NULL
};

struct builtin mv_struct = {
  "mv", mv_builtin, BUILTIN_ENABLED, mv_doc, "mv [-f|-n] [-T] [--] src... dst", 0
};

// ---- head ----
//
// Runs head for -n <N>, -c <N>, -<digits> and -- on stdin or one file in-process. Delegates other flags, signed or
// suffixed counts, multiple files, directories (when N > 0) and open/read errors to the head on PATH.

static int head_bytes_fd(int fd, uint64_t count) {
  unsigned char buf[65536];
  uint64_t rem = count;
  while (rem > 0) {
    size_t want = rem < sizeof buf ? (size_t)rem : sizeof buf;
    ssize_t r = read(fd, buf, want);
    if (r == 0) return 0;
    if (r < 0) {
      if (errno == EINTR && !interrupted()) continue;
      if (interrupted()) return 130;
      return -2;
    }
    if (write_all(STDOUT_FILENO, buf, (size_t)r) < 0) {
      if (interrupted()) return 130;
      fprintf(stderr, "head: write error: %s\n", strerror(errno));
      return EX_FAIL;
    }
    rem -= (uint64_t)r;
  }
  return 0;
}

static int head_lines_fd(int fd, uint64_t count, int keep_pos) {
  if (count == 0) return 0;
  uint64_t rem = count;
  int seekable = keep_pos && lseek(fd, 0, SEEK_CUR) >= 0;
  if (keep_pos && !seekable) {
    // Non-seekable stdin: read 1 byte at a time so bytes after line N remain unread.
    unsigned char out[4096], ch;
    size_t olen = 0;
    while (rem > 0) {
      ssize_t r = read(fd, &ch, 1);
      if (r == 0) break;
      if (r < 0) {
        if (errno == EINTR && !interrupted()) continue;
        if (interrupted()) return 130;
        return -2;
      }
      out[olen++] = ch;
      if (ch == '\n') rem--;
      if (olen == sizeof out || rem == 0) {
        if (write_all(STDOUT_FILENO, out, olen) < 0) {
          if (interrupted()) return 130;
          fprintf(stderr, "head: write error: %s\n", strerror(errno));
          return EX_FAIL;
        }
        olen = 0;
      }
    }
    if (olen && write_all(STDOUT_FILENO, out, olen) < 0) {
      if (interrupted()) return 130;
      fprintf(stderr, "head: write error: %s\n", strerror(errno));
      return EX_FAIL;
    }
    return 0;
  }
  unsigned char buf[65536];
  while (rem > 0) {
    ssize_t r = read(fd, buf, sizeof buf);
    if (r == 0) return 0;
    if (r < 0) {
      if (errno == EINTR && !interrupted()) continue;
      if (interrupted()) return 130;
      return -2;
    }
    size_t n = (size_t)r;
    for (size_t i = 0; i < (size_t)r; i++) {
      if (buf[i] == '\n' && --rem == 0) { n = i + 1; break; }
    }
    if (write_all(STDOUT_FILENO, buf, n) < 0) {
      if (interrupted()) return 130;
      fprintf(stderr, "head: write error: %s\n", strerror(errno));
      return EX_FAIL;
    }
    if (rem == 0 && seekable && n < (size_t)r) lseek(fd, -(off_t)((size_t)r - n), SEEK_CUR);
  }
  return 0;
}

static int head_builtin(WORD_LIST *list) {
  char path[PATH_MAX];
  int argc = 0, rc = EX_OK;
  int found = cmd_on_path("head", path, sizeof path) == 0;
  char **argv = cmd_collect_argv(list, "head", &argc);
  if (!argv) return EX_FAIL;
  if (!found || !cmd_is_system("head", path)) {
    rc = cmd_delegate("head", found ? path : NULL, argc, argv);
    free(argv);
    return rc;
  }
  int bytes_mode = 0, done = 0, npos = 0, delegate = 0;
  uint64_t count = 10;
  const char *file = NULL;
  for (int i = 0; i < argc && !delegate; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) { done = 1; continue; }
      if (a[1] == '-') { delegate = 1; break; }
      if (a[1] >= '0' && a[1] <= '9') {
        if (i != 0 || parse_u64_digits(a + 1, &count) != 0) { delegate = 1; break; }
        bytes_mode = 0;
        continue;
      }
      for (const char *t = a + 1; *t; t++) {
        if (*t == 'n' || *t == 'c') {
          const char *val = t[1] ? t + 1 : (i + 1 < argc ? argv[++i] : NULL);
          if (!val || parse_u64_digits(val, &count) != 0) { delegate = 1; break; }
          bytes_mode = (*t == 'c');
          if (t[1]) break;
        } else {
          delegate = 1;
          break;
        }
      }
    } else {
      file = a;
      npos++;
    }
  }
  if (delegate || npos > 1) {
    rc = cmd_delegate("head", path, argc, argv);
    free(argv);
    return rc;
  }
  fflush(stdout); fflush(stderr);
  int is_stdin = (npos == 0 || !strcmp(file, "-"));
  int fd = is_stdin ? STDIN_FILENO : open(file, O_RDONLY | O_CLOEXEC);
  if (fd < 0) {
    rc = cmd_delegate("head", path, argc, argv);
    free(argv);
    return rc;
  }
  if (count == 0) {
    if (!is_stdin) close(fd);
    free(argv);
    return EX_OK;
  }
  struct stat st;
  if (fstat(fd, &st) == 0 && S_ISDIR(st.st_mode)) {
    if (!is_stdin) close(fd);
    rc = cmd_delegate("head", path, argc, argv);
    free(argv);
    return rc;
  }
  int cr = bytes_mode ? head_bytes_fd(fd, count) : head_lines_fd(fd, count, is_stdin);
  if (!is_stdin) close(fd);
  if (cr == -2) rc = cmd_delegate("head", path, argc, argv);
  else rc = cr;
  free(argv);
  return rc;
}

static char *const head_doc[] = {
  "Run head for -n, -c, -<digits> and -- on stdin or one file in-process; delegate other calls to PATH.",
  (char *)NULL
};

struct builtin head_struct = {
  "head", head_builtin, BUILTIN_ENABLED, head_doc, "head [-n N|-c N] [--] [file]", 0
};

// ---- tail ----
//
// Runs tail for -n [+]<N>, -c [+]<N>, -<digits> and -- on stdin or one file in-process. Delegates other flags,
// negative counts, suffixes, multiple files, huge non-seekable -c buffers, directories (when reading) and errors to
// the tail on PATH.

static int tail_parse_count(const char *s, uint64_t *out, int *from_start) {
  if (!s || !*s) return -1;
  if (*s == '+') { *from_start = 1; s++; }
  else *from_start = 0;
  if (parse_u64_digits(s, out) != 0) return -1;
  if (*out > (uint64_t)INT64_MAX) return -1;
  return 0;
}

static int tail_skip_bytes(int fd, uint64_t skip, int is_reg, off_t cur, off_t size) {
  if (skip == 0) return copy_fd_to_stdout(fd, "tail");
  if (is_reg && size > 0 && cur >= 0) {
    if (cur >= size || skip >= (uint64_t)(size - cur)) return 0;
    if (lseek(fd, cur + (off_t)skip, SEEK_SET) >= 0) return copy_fd_to_stdout(fd, "tail");
  }
  unsigned char buf[65536];
  uint64_t rem = skip;
  while (rem > 0) {
    size_t want = rem < sizeof buf ? (size_t)rem : sizeof buf;
    ssize_t r = read(fd, buf, want);
    if (r == 0) return 0;
    if (r < 0) {
      if (errno == EINTR && !interrupted()) continue;
      if (interrupted()) return 130;
      return -2;
    }
    rem -= (uint64_t)r;
  }
  return copy_fd_to_stdout(fd, "tail");
}

static int tail_skip_lines(int fd, uint64_t skip) {
  unsigned char buf[65536];
  uint64_t rem = skip;
  while (rem > 0) {
    ssize_t r = read(fd, buf, sizeof buf);
    if (r == 0) return 0;
    if (r < 0) {
      if (errno == EINTR && !interrupted()) continue;
      if (interrupted()) return 130;
      return -2;
    }
    for (ssize_t i = 0; i < r; i++) {
      if (buf[i] == '\n' && --rem == 0) {
        size_t rest = (size_t)(r - (i + 1));
        if (rest && write_all(STDOUT_FILENO, buf + i + 1, rest) < 0) {
          if (interrupted()) return 130;
          fprintf(stderr, "tail: write error: %s\n", strerror(errno));
          return EX_FAIL;
        }
        return copy_fd_to_stdout(fd, "tail");
      }
    }
  }
  return copy_fd_to_stdout(fd, "tail");
}

static int tail_last_bytes(int fd, uint64_t count, int is_reg, off_t cur, off_t size) {
  if (count == 0) return 0;
  if (is_reg && size > 0 && cur >= 0) {
    if (cur >= size) return 0;
    off_t avail = size - cur;
    off_t start = avail > (off_t)count ? size - (off_t)count : cur;
    if (lseek(fd, start, SEEK_SET) >= 0) return copy_fd_to_stdout(fd, "tail");
  }
  if (count > 16u * 1024u * 1024u) return -2;
  size_t cap = (size_t)count;
  unsigned char *ring = malloc(cap);
  if (!ring) return -2;
  size_t pos = 0, filled = 0;
  unsigned char buf[65536];
  for (;;) {
    ssize_t r = read(fd, buf, sizeof buf);
    if (r == 0) break;
    if (r < 0) {
      if (errno == EINTR && !interrupted()) continue;
      free(ring);
      if (interrupted()) return 130;
      return -2;
    }
    size_t n = (size_t)r, off = 0;
    if (n >= cap) {
      memcpy(ring, buf + (n - cap), cap);
      pos = 0;
      filled = cap;
      continue;
    }
    size_t tail_room = cap - pos;
    if (n <= tail_room) {
      memcpy(ring + pos, buf, n);
      pos = (pos + n) % cap;
    } else {
      memcpy(ring + pos, buf, tail_room);
      off = tail_room;
      memcpy(ring, buf + off, n - off);
      pos = n - off;
    }
    filled = (filled + n >= cap) ? cap : filled + n;
  }
  int rc = 0;
  if (filled == cap && pos < cap && write_all(STDOUT_FILENO, ring + pos, cap - pos) < 0) rc = EX_FAIL;
  if (rc == 0 && pos > 0 && write_all(STDOUT_FILENO, ring, pos) < 0) rc = EX_FAIL;
  if (rc != 0) {
    if (interrupted()) rc = 130;
    else fprintf(stderr, "tail: write error: %s\n", strerror(errno));
  }
  free(ring);
  return rc;
}

struct tail_line { char *data; size_t len; };

static int tail_last_lines_stream(int fd, uint64_t count) {
  struct tail_line *lines = NULL;
  size_t cap = 0, head = 0, used = 0;
  char *cur = NULL;
  size_t clen = 0, ccap = 0;
  unsigned char buf[65536];
  int rc = 0;
  for (;;) {
    ssize_t r = read(fd, buf, sizeof buf);
    if (r == 0) break;
    if (r < 0) {
      if (errno == EINTR && !interrupted()) continue;
      rc = interrupted() ? 130 : -2;
      goto out;
    }
    size_t off = 0, n = (size_t)r;
    while (off < n) {
      unsigned char *nl = memchr(buf + off, '\n', n - off);
      size_t piece = nl ? (size_t)(nl - (buf + off)) + 1 : (n - off);
      if (clen + piece > ccap) {
        size_t nc = ccap ? ccap * 2 : 256;
        while (nc < clen + piece) nc *= 2;
        char *nb = realloc(cur, nc);
        if (!nb) { rc = -2; goto out; }
        cur = nb; ccap = nc;
      }
      memcpy(cur + clen, buf + off, piece);
      clen += piece;
      off += piece;
      if (nl) {
        if (used < count) {
          if (used == cap) {
            size_t nc = cap ? cap * 2 : 16;
            if ((uint64_t)nc > count) nc = (size_t)count;
            struct tail_line *nlarr = realloc(lines, nc * sizeof *nlarr);
            if (!nlarr) { rc = -2; goto out; }
            lines = nlarr; cap = nc;
          }
          lines[used++] = (struct tail_line){ cur, clen };
        } else {
          free(lines[head].data);
          lines[head] = (struct tail_line){ cur, clen };
          head = (head + 1) % used;
        }
        cur = NULL; clen = 0; ccap = 0;
      }
    }
  }
  if (clen > 0) {
    if (used < count) {
      if (used == cap) {
        size_t nc = cap ? cap * 2 : 16;
        if ((uint64_t)nc > count) nc = (size_t)count;
        struct tail_line *nlarr = realloc(lines, nc * sizeof *nlarr);
        if (!nlarr) { rc = -2; goto out; }
        lines = nlarr; cap = nc;
      }
      lines[used++] = (struct tail_line){ cur, clen };
    } else {
      free(lines[head].data);
      lines[head] = (struct tail_line){ cur, clen };
      head = (head + 1) % used;
    }
    cur = NULL; clen = 0; ccap = 0;
  }
  for (size_t i = 0; i < used; i++) {
    size_t idx = (head + i) % used;
    if (write_all(STDOUT_FILENO, (const unsigned char *)lines[idx].data, lines[idx].len) < 0) {
      if (interrupted()) { rc = 130; break; }
      fprintf(stderr, "tail: write error: %s\n", strerror(errno));
      rc = EX_FAIL;
      break;
    }
  }
out:
  free(cur);
  for (size_t i = 0; i < used; i++) free(lines[i].data);
  free(lines);
  return rc;
}

static int tail_last_lines(int fd, uint64_t count, int is_reg, off_t cur, off_t size) {
  if (count == 0) return 0;
  if (!is_reg || size <= 0 || cur < 0) return tail_last_lines_stream(fd, count);
  if (cur >= size) return 0;
  unsigned char buf[65536];
  off_t pos = size, start = cur;
  uint64_t seen = 0;
  int last_chunk = 1;
  while (pos > cur) {
    size_t chunk = (pos - cur) > (off_t)sizeof buf ? sizeof buf : (size_t)(pos - cur);
    pos -= (off_t)chunk;
    if (lseek(fd, pos, SEEK_SET) < 0) {
      if (lseek(fd, cur, SEEK_SET) >= 0) return tail_last_lines_stream(fd, count);
      return -2;
    }
    size_t got = 0;
    while (got < chunk) {
      size_t want = chunk - got;
      if (want > sizeof buf - got) want = sizeof buf - got;
      ssize_t r = read(fd, buf + got, want);
      if (r <= 0) {
        if (r < 0 && errno == EINTR && !interrupted()) continue;
        return interrupted() ? 130 : -2;
      }
      got += (size_t)r;
    }
    for (size_t i = got; i > 0; i--) {
      if (last_chunk && i == got && buf[i - 1] == '\n') continue;
      if (buf[i - 1] == '\n' && ++seen == count) {
        start = pos + (off_t)i;
        goto found;
      }
    }
    last_chunk = 0;
  }
found:
  if (lseek(fd, start, SEEK_SET) < 0) return -2;
  return copy_fd_to_stdout(fd, "tail");
}

static int tail_builtin(WORD_LIST *list) {
  char path[PATH_MAX];
  int argc = 0, rc = EX_OK;
  int found = cmd_on_path("tail", path, sizeof path) == 0;
  char **argv = cmd_collect_argv(list, "tail", &argc);
  if (!argv) return EX_FAIL;
  if (!found || !cmd_is_system("tail", path)) {
    rc = cmd_delegate("tail", found ? path : NULL, argc, argv);
    free(argv);
    return rc;
  }
  int bytes_mode = 0, from_start = 0, done = 0, npos = 0, delegate = 0, obsolete = 0;
  uint64_t count = 10;
  const char *file = NULL;
  for (int i = 0; i < argc && !delegate; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) { done = 1; continue; }
      if (obsolete) { delegate = 1; break; }
      if (a[1] == '-') { delegate = 1; break; }
      if (a[1] >= '0' && a[1] <= '9') {
        if (i != 0 || parse_u64_digits(a + 1, &count) != 0 || count > (uint64_t)INT64_MAX) { delegate = 1; break; }
        bytes_mode = 0; from_start = 0; obsolete = 1;
        continue;
      }
      for (const char *t = a + 1; *t; t++) {
        if (*t == 'n' || *t == 'c') {
          const char *val = t[1] ? t + 1 : (i + 1 < argc ? argv[++i] : NULL);
          if (!val || tail_parse_count(val, &count, &from_start) != 0) { delegate = 1; break; }
          bytes_mode = (*t == 'c');
          if (t[1]) break;
        } else {
          delegate = 1;
          break;
        }
      }
    } else {
      file = a;
      npos++;
    }
  }
  if (delegate || npos > 1) {
    rc = cmd_delegate("tail", path, argc, argv);
    free(argv);
    return rc;
  }
  fflush(stdout); fflush(stderr);
  int is_stdin = (npos == 0 || !strcmp(file, "-"));
  int fd = is_stdin ? STDIN_FILENO : open(file, O_RDONLY | O_CLOEXEC);
  if (fd < 0) {
    rc = cmd_delegate("tail", path, argc, argv);
    free(argv);
    return rc;
  }
  if (!from_start && count == 0) {
    if (!is_stdin) close(fd);
    free(argv);
    return EX_OK;
  }
  struct stat st;
  int has_st = (fstat(fd, &st) == 0);
  if (has_st && S_ISDIR(st.st_mode)) {
    if (!is_stdin) close(fd);
    rc = cmd_delegate("tail", path, argc, argv);
    free(argv);
    return rc;
  }
  int is_reg = has_st && S_ISREG(st.st_mode);
  off_t cur = is_reg ? lseek(fd, 0, SEEK_CUR) : -1;
  off_t size = is_reg ? st.st_size : 0;
  int cr;
  if (bytes_mode) {
    if (from_start) cr = tail_skip_bytes(fd, count > 0 ? count - 1 : 0, is_reg, cur, size);
    else cr = tail_last_bytes(fd, count, is_reg, cur, size);
  } else {
    if (from_start) cr = tail_skip_lines(fd, count > 0 ? count - 1 : 0);
    else cr = tail_last_lines(fd, count, is_reg, cur, size);
  }
  if (!is_stdin) close(fd);
  if (cr == -2) rc = cmd_delegate("tail", path, argc, argv);
  else rc = cr;
  free(argv);
  return rc;
}

static char *const tail_doc[] = {
  "Run tail for -n [+]<N>, -c [+]<N>, -<digits> and -- on stdin or one file in-process; delegate other calls to PATH.",
  (char *)NULL
};

struct builtin tail_struct = {
  "tail", tail_builtin, BUILTIN_ENABLED, tail_doc, "tail [-n [+]N|-c [+]N] [--] [file]", 0
};

// ---- wc ----
//
// Runs wc -l / -c (alone or combined) and -- on stdin or one file in-process. Delegates other flags, no flags,
// multiple files, directories and open/read errors to the wc on PATH.

static int wc_count_fd(int fd, int want_lines, uint64_t *lines_out, uint64_t *bytes_out) {
  unsigned char buf[65536];
  uint64_t lines = 0, bytes = 0;
  for (;;) {
    ssize_t r = read(fd, buf, sizeof buf);
    if (r == 0) break;
    if (r < 0) {
      if (errno == EINTR && !interrupted()) continue;
      if (interrupted()) return 130;
      return -2;
    }
    bytes += (uint64_t)r;
    if (want_lines) {
      const unsigned char *p = buf, *end = buf + r;
      while ((p = memchr(p, '\n', (size_t)(end - p)))) { lines++; p++; }
    }
  }
  *lines_out = lines;
  *bytes_out = bytes;
  return 0;
}

static int wc_builtin(WORD_LIST *list) {
  char path[PATH_MAX];
  int argc = 0, rc = EX_OK;
  int found = cmd_on_path("wc", path, sizeof path) == 0;
  char **argv = cmd_collect_argv(list, "wc", &argc);
  if (!argv) return EX_FAIL;
  if (!found || !cmd_is_system("wc", path)) {
    rc = cmd_delegate("wc", found ? path : NULL, argc, argv);
    free(argv);
    return rc;
  }
  int show_l = 0, show_c = 0, done = 0, npos = 0, delegate = 0;
  const char *file = NULL;
  for (int i = 0; i < argc && !delegate; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) { done = 1; continue; }
      if (a[1] == '-') { delegate = 1; break; }
      for (const char *t = a + 1; *t; t++) {
        if (*t == 'l') show_l = 1;
        else if (*t == 'c') show_c = 1;
        else { delegate = 1; break; }
      }
    } else {
      file = a;
      npos++;
    }
  }
  if (delegate || (!show_l && !show_c) || npos > 1) {
    rc = cmd_delegate("wc", path, argc, argv);
    free(argv);
    return rc;
  }
  fflush(stdout); fflush(stderr);
  int is_stdin = (npos == 0 || !strcmp(file, "-"));
  int fd = is_stdin ? STDIN_FILENO : open(file, O_RDONLY | O_CLOEXEC);
  if (fd < 0) {
    rc = cmd_delegate("wc", path, argc, argv);
    free(argv);
    return rc;
  }
  struct stat st;
  int has_st = (fstat(fd, &st) == 0);
  if (has_st && S_ISDIR(st.st_mode)) {
    if (!is_stdin) close(fd);
    rc = cmd_delegate("wc", path, argc, argv);
    free(argv);
    return rc;
  }
  uint64_t lines = 0, bytes = 0;
  int cr = wc_count_fd(fd, show_l, &lines, &bytes);
  if (!is_stdin) close(fd);
  if (cr == -2) {
    rc = cmd_delegate("wc", path, argc, argv);
    free(argv);
    return rc;
  }
  if (cr != 0) {
    free(argv);
    return cr;
  }
  if (show_l && show_c) {
    int width = 7;
    if (has_st && S_ISREG(st.st_mode)) {
      uint64_t sz = st.st_size > 0 ? (uint64_t)st.st_size : 0;
      width = 1;
      while (sz >= 10) { sz /= 10; width++; }
    }
    fprintf(stdout, "%*llu %*llu", width, (unsigned long long)lines, width, (unsigned long long)bytes);
  }
  else if (show_l) fprintf(stdout, "%llu", (unsigned long long)lines);
  else fprintf(stdout, "%llu", (unsigned long long)bytes);
  if (npos == 1) fprintf(stdout, " %s\n", file);
  else fputc('\n', stdout);
  if (fflush(stdout) != 0 || ferror(stdout)) {
    fprintf(stderr, "wc: write error: %s\n", strerror(errno));
    clearerr(stdout);
    rc = EX_FAIL;
  }
  free(argv);
  return rc;
}

static char *const wc_doc[] = {
  "Run wc -l / -c and -- on stdin or one file in-process; delegate other calls and errors to the wc on PATH.",
  (char *)NULL
};

struct builtin wc_struct = {
  "wc", wc_builtin, BUILTIN_ENABLED, wc_doc, "wc [-l] [-c] [--] [file]", 0
};

// ---- cksum ----
//
// Runs POSIX cksum (no flags, optional --) in-process. Delegates flags, directories and open/read errors to the
// cksum on PATH.

static uint32_t cksum_tab[256];
static int cksum_tab_ready;

static void cksum_init_tab(void) {
  if (cksum_tab_ready) return;
  for (uint32_t i = 0; i < 256; i++) {
    uint32_t c = i << 24;
    for (int j = 0; j < 8; j++)
      c = (c & 0x80000000u) ? ((c << 1) ^ 0x04C11DB7u) : (c << 1);
    cksum_tab[i] = c;
  }
  cksum_tab_ready = 1;
}

static int cksum_fd(int fd, uint32_t *crc_out, uint64_t *len_out) {
  unsigned char buf[65536];
  uint32_t crc = 0;
  uint64_t len = 0;
  cksum_init_tab();
  for (;;) {
    ssize_t r = read(fd, buf, sizeof buf);
    if (r == 0) break;
    if (r < 0) {
      if (errno == EINTR && !interrupted()) continue;
      if (interrupted()) return 130;
      return -2;
    }
    len += (uint64_t)r;
    for (ssize_t i = 0; i < r; i++)
      crc = (crc << 8) ^ cksum_tab[((crc >> 24) ^ buf[i]) & 0xffu];
  }
  uint64_t n = len;
  while (n) {
    crc = (crc << 8) ^ cksum_tab[((crc >> 24) ^ (uint32_t)(n & 0xffu)) & 0xffu];
    n >>= 8;
  }
  *crc_out = ~crc;
  *len_out = len;
  return 0;
}

static int cksum_builtin(WORD_LIST *list) {
  char path[PATH_MAX];
  int argc = 0, rc = EX_OK;
  int found = cmd_on_path("cksum", path, sizeof path) == 0;
  char **argv = cmd_collect_argv(list, "cksum", &argc);
  if (!argv) return EX_FAIL;
  if (!found || !cmd_is_system("cksum", path)) {
    rc = cmd_delegate("cksum", found ? path : NULL, argc, argv);
    free(argv);
    return rc;
  }
  int done = 0, npos = 0;
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (!done && a[0] == '-' && a[1] != '\0') {
      if (!strcmp(a, "--")) { done = 1; continue; }
      rc = cmd_delegate("cksum", path, argc, argv);
      free(argv);
      return rc;
    }
    npos++;
  }
  fflush(stdout); fflush(stderr);
  if (npos == 0) {
    uint32_t crc = 0;
    uint64_t len = 0;
    int cr = cksum_fd(STDIN_FILENO, &crc, &len);
    if (cr == -2) rc = cmd_delegate("cksum", path, argc, argv);
    else if (cr != 0) rc = cr;
    else fprintf(stdout, "%u %llu\n", (unsigned int)crc, (unsigned long long)len);
    if (rc == EX_OK && (fflush(stdout) != 0 || ferror(stdout))) {
      fprintf(stderr, "cksum: write error: %s\n", strerror(errno));
      clearerr(stdout);
      rc = EX_FAIL;
    }
    free(argv);
    return rc;
  }
  done = 0;
  for (int i = 0; i < argc; i++) {
    const char *a = argv[i];
    if (!done && !strcmp(a, "--")) { done = 1; continue; }
    int is_stdin = !strcmp(a, "-");
    int fd = is_stdin ? STDIN_FILENO : open(a, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
      int dr = cmd_delegate_one("cksum", path, NULL, 0, a);
      if (dr != 0) rc = dr;
      continue;
    }
    struct stat st;
    if (fstat(fd, &st) == 0 && S_ISDIR(st.st_mode)) {
      if (!is_stdin) close(fd);
      int dr = cmd_delegate_one("cksum", path, NULL, 0, a);
      if (dr != 0) rc = dr;
      continue;
    }
    uint32_t crc = 0;
    uint64_t len = 0;
    int cr = cksum_fd(fd, &crc, &len);
    if (!is_stdin) close(fd);
    if (cr == -2) {
      int dr = cmd_delegate_one("cksum", path, NULL, 0, a);
      if (dr != 0) rc = dr;
      continue;
    }
    if (cr != 0) { rc = cr; if (cr == 130) break; continue; }
    fprintf(stdout, "%u %llu %s\n", (unsigned int)crc, (unsigned long long)len, a);
  }
  if (fflush(stdout) != 0 || ferror(stdout)) {
    fprintf(stderr, "cksum: write error: %s\n", strerror(errno));
    clearerr(stdout);
    rc = EX_FAIL;
  }
  free(argv);
  return rc;
}

static char *const cksum_doc[] = {
  "Run POSIX cksum with no flags (optional --) in-process; delegate other calls and errors to PATH.",
  (char *)NULL
};

struct builtin cksum_struct = {
  "cksum", cksum_builtin, BUILTIN_ENABLED, cksum_doc, "cksum [--] [file...]", 0
};

// ---- zygote ----
//
// A Zygote (tests/zygote.sh) is a shell that has done once what every call needs (these builtins loaded, its pin, its
// subreaper mark, its state daemon started) and forks a copy of itself for each call. The copy runs the call as if
// the caller had started it: with the caller's open descriptors at the same numbers, in the caller's process group,
// with the signals the caller ignores and blocks, its own $$ and the caller's command line. What it runs is the shell
// code of a file the caller names; nothing of one call is left in the Zygote for the next one.
//   zygote_serve <sock> <owner pid> <var> <keep pid> <ready file>
//       listens on the Unix socket <sock>, then writes "0" and a newline to <ready file>. For each call it forks; in
//       the fork it returns 0 with the shell variable <var> set to the call's file, and the fork is the call's. In
//       this shell it returns only once <owner pid> has ended or this shell is told to end (TERM, INT, HUP): it then
//       ends each process it started or took in as their subreaper, <keep pid> too, removes <sock> and returns 3 (1
//       after an error). It needs a bash that exports dollar_dollar_pid and bind_variable.
//       An end call (below) ends each of those processes but <keep pid> and the processes under it: TERM, then KILL
//       for those still there 3 s later.
//   zygote_call [-s] <sock> <file> [<word>...]
//       runs <file> in a fork of the Zygote on <sock> and returns its exit, or 128 + the signal that ended it. The fork
//       gets each descriptor of this shell that is not close-on-exec, and joins this shell's process group when both
//       are in one session (else it stays in the Zygote's). Its $$ is its own pid; with -s it is this shell's, as in a
//       subshell. Its command line is <word>..., or this shell's with none. A TERM, INT, HUP or QUIT that comes while
//       it waits goes on to the fork, and comes to this shell too once the fork has ended.
//   zygote_call <sock> --end
//       the end call; returns once those processes are gone.
// The wire, on one host: the caller sends a struct zy_hdr, with its descriptors (SCM_RIGHTS), their numbers (nfd
// int32s), the file's path (paylen bytes) and the command line (titlelen bytes, a NUL after each word). The Zygote
// answers with a struct zy_ans 'P' (the fork's pid), then a struct zy_ans 'X' (the exit).

extern pid_t dollar_dollar_pid __attribute__((weak));
extern void *bind_variable(const char *, char *, int) __attribute__((weak));

#define ZY_MAXFD 250
struct zy_hdr { char kind, sub, pad[2]; int32_t pgid, pid, nfd; uint32_t ign, blk, paylen, titlelen; };
struct zy_ans { char kind; int32_t v; };

// Reads all of <n> bytes from <fd>. 0, or -1 (an error, or the end of the stream before them).
static int read_all(int fd, void *b, size_t n) {
  while (n) {
    ssize_t r = read(fd, b, n);
    if (r < 0 && errno == EINTR) continue;
    if (r <= 0) return -1;
    b = (char *)b + r; n -= (size_t)r;
  }
  return 0;
}

static volatile sig_atomic_t zy_sig;
static void zy_catch(int s) { zy_sig = s; }

// Reads the Zygote's next answer into <a>, passing a signal this shell got on to <child> (once each signal).
static int zy_answer_read(int s, struct zy_ans *a, pid_t child, int *passed) {
  size_t got = 0;
  while (got < sizeof *a) {
    if (zy_sig && child > 0 && *passed != zy_sig) { kill(child, zy_sig); *passed = zy_sig; }
    ssize_t r = recv(s, (char *)a + got, sizeof *a - got, 0);
    if (r > 0) { got += (size_t)r; continue; }
    if (r < 0 && errno == EINTR) continue;
    return -1;
  }
  return 0;
}

// The words of <list> joined, a NUL after each, or this process's own command line with none. Into *<out>, *<n>.
static int zy_title_of(WORD_LIST *list, char **out, size_t *n) {
  size_t len = 0, cap = 4096;
  char *b = malloc(cap);
  if (!b) return -1;
  if (list) {
    for (; list; list = list->next) {
      size_t k = strlen(list->word->word) + 1;
      while (len + k > cap) { char *x = realloc(b, cap *= 2); if (!x) { free(b); return -1; } b = x; }
      memcpy(b + len, list->word->word, k); len += k;
    }
  } else {
    int fd = open("/proc/self/cmdline", O_RDONLY | O_CLOEXEC);
    ssize_t r;
    while (fd >= 0 && (r = read(fd, b + len, cap - len)) > 0)
      if ((len += (size_t)r) == cap) { char *x = realloc(b, cap *= 2); if (!x) { close(fd); free(b); return -1; } b = x; }
    if (fd >= 0) close(fd);
  }
  *out = b; *n = len;
  return 0;
}

static int zygote_call_builtin(WORD_LIST *list) {
  struct zy_hdr h;
  memset(&h, 0, sizeof h);
  if (list && strcmp(list->word->word, "-s") == 0) { h.sub = 1; list = list->next; }
  if (!list || !list->next || (strcmp(list->next->word->word, "--end") == 0 && (h.sub || list->next->next))) {
    fprintf(stderr, "zygote_call: usage: zygote_call [-s] <sock> <file> [<word>...] | zygote_call <sock> --end\n");
    return EX_USAGE;
  }
  const char *sock = list->word->word, *file = list->next->word->word;
  int end = strcmp(file, "--end") == 0, fds[ZY_MAXFD], n = 0;
  int32_t nums[ZY_MAXFD];
  char *title = NULL;
  size_t tlen = 0;
  h.kind = end ? 'E' : 'C';
  if (!end) {
    DIR *d = opendir("/proc/self/fd");
    if (!d) { fprintf(stderr, "zygote_call: /proc/self/fd: %s\n", strerror(errno)); return EX_FAIL; }
    struct dirent *e;
    while ((e = readdir(d))) {
      char *x;
      long k = strtol(e->d_name, &x, 10);
      if (*x || x == e->d_name || k == dirfd(d)) continue;
      int fl = fcntl((int)k, F_GETFD);
      if (fl < 0 || (fl & FD_CLOEXEC)) continue;
      if (n == ZY_MAXFD) {
        closedir(d);
        fprintf(stderr, "zygote_call: this shell has over %d open descriptors, more than one call passes on\n", ZY_MAXFD);
        return EX_FAIL;
      }
      fds[n] = (int)k; nums[n++] = (int32_t)k;
    }
    closedir(d);
    sigset_t m;
    sigprocmask(SIG_BLOCK, NULL, &m);
    for (int s = 1; s < 32; s++) {
      struct sigaction o;
      if (sigaction(s, NULL, &o) == 0 && o.sa_handler == SIG_IGN) h.ign |= 1u << s;
      if (sigismember(&m, s) == 1) h.blk |= 1u << s;
    }
    h.pgid = getpgrp();
    h.pid = &dollar_dollar_pid ? dollar_dollar_pid : getpid();
    h.nfd = n;
    h.paylen = (uint32_t)strlen(file);
    if (zy_title_of(list->next->next, &title, &tlen) < 0) { fprintf(stderr, "zygote_call: out of memory\n"); return EX_FAIL; }
    h.titlelen = (uint32_t)tlen;
  }
  // bash's own buffered output goes first, as it would before a child started.
  fflush(stdout); fflush(stderr);
  int s = rpc_connect("zygote_call", sock, 0, 0);
  if (s < 0) { free(title); return EX_FAIL; }
  union { char buf[CMSG_SPACE(sizeof(int) * ZY_MAXFD)]; struct cmsghdr align; } cm;
  struct iovec io[2] = { { &h, sizeof h }, { nums, sizeof(int32_t) * (size_t)n } };
  struct msghdr mh;
  memset(&mh, 0, sizeof mh);
  mh.msg_iov = io; mh.msg_iovlen = n ? 2 : 1;
  if (n) {
    mh.msg_control = cm.buf; mh.msg_controllen = CMSG_SPACE(sizeof(int) * (size_t)n);
    struct cmsghdr *c = CMSG_FIRSTHDR(&mh);
    c->cmsg_level = SOL_SOCKET; c->cmsg_type = SCM_RIGHTS; c->cmsg_len = CMSG_LEN(sizeof(int) * (size_t)n);
    memcpy(CMSG_DATA(c), fds, sizeof(int) * (size_t)n);
  }
  ssize_t w;
  while ((w = sendmsg(s, &mh, MSG_NOSIGNAL)) < 0 && errno == EINTR) {}
  int rc = -1, passed = 0;
  if (w != (ssize_t)(sizeof h + sizeof(int32_t) * (size_t)n)
      || write_all(s, (const unsigned char *)file, end ? 0 : h.paylen) < 0
      || write_all(s, (const unsigned char *)title, tlen) < 0) {
    fprintf(stderr, "zygote_call: could not send the call to %s: %s\n", sock, w < 0 ? strerror(errno) : "a short send");
    close(s); free(title);
    return EX_FAIL;
  }
  free(title);
  // The signals that would end this shell are caught while it waits, passed on, and taken again once the fork ends.
  int sigs[] = { SIGTERM, SIGINT, SIGHUP, SIGQUIT };
  struct sigaction old[4], catch;
  memset(&catch, 0, sizeof catch);
  catch.sa_handler = zy_catch;
  sigemptyset(&catch.sa_mask);
  zy_sig = 0;
  for (int i = 0; i < 4; i++) sigaction(sigs[i], &catch, &old[i]);
  struct zy_ans a = { 0, 0 };
  pid_t child = 0;
  if (!end && zy_answer_read(s, &a, 0, &passed) == 0 && a.kind == 'P') child = a.v;
  if ((end || child > 0) && zy_answer_read(s, &a, child, &passed) == 0 && a.kind == 'X') rc = a.v & 0xff;
  for (int i = 0; i < 4; i++) sigaction(sigs[i], &old[i], NULL);
  close(s);
  if (rc < 0) fprintf(stderr, "zygote_call: the Zygote on %s ended the call with no exit\n", sock);
  if (zy_sig) kill(getpid(), zy_sig);
  return rc < 0 ? EX_FAIL : rc;
}

static char *const zygote_call_doc[] = {
  "Run FILE in a fork of the Zygote on the Unix socket SOCK, as if this shell had started it, and return its exit.",
  (char *)NULL
};

struct builtin zygote_call_struct = {
  "zygote_call", zygote_call_builtin, BUILTIN_ENABLED, zygote_call_doc,
  "zygote_call [-s] <sock> <file> [<word>...] | zygote_call <sock> --end", 0
};

// The calls running: each fork and the connection its exit goes to.
static struct { pid_t pid; int fd; } *zy_calls;
static size_t zy_ncalls, zy_cap;

static void zy_answer(int fd, char kind, int32_t v) {
  struct zy_ans a;
  memset(&a, 0, sizeof a);
  a.kind = kind; a.v = v;
  send(fd, &a, sizeof a, MSG_NOSIGNAL);
}

// Reaps each child that has ended; a call's exit goes to its caller.
static void zy_reap(void) {
  int st;
  pid_t p;
  while ((p = waitpid(-1, &st, WNOHANG)) > 0)
    for (size_t i = 0; i < zy_ncalls; i++)
      if (zy_calls[i].pid == p) {
        zy_answer(zy_calls[i].fd, 'X', WIFSIGNALED(st) ? 128 + WTERMSIG(st) : WEXITSTATUS(st));
        close(zy_calls[i].fd);
        zy_calls[i] = zy_calls[--zy_ncalls];
        break;
      }
}

// Adds each process under <pid> (its children, theirs...) to *<l>, but <keep> and those under it.
static void zy_under(pid_t pid, pid_t keep, pid_t **l, size_t *n, size_t *cap) {
  char path[64];
  snprintf(path, sizeof path, "/proc/%d/task", (int)pid);
  DIR *d = opendir(path);
  if (!d) return;
  struct dirent *e;
  while ((e = readdir(d))) {
    if (e->d_name[0] == '.') continue;
    char cp[320];
    snprintf(cp, sizeof cp, "/proc/%d/task/%s/children", (int)pid, e->d_name);
    FILE *f = fopen(cp, "re");
    long c;
    while (f && fscanf(f, "%ld", &c) == 1) {
      if (c == keep) continue;
      if (*n == *cap) { pid_t *x = realloc(*l, (*cap = *cap ? *cap * 2 : 64) * sizeof **l); if (!x) break; *l = x; }
      (*l)[(*n)++] = (pid_t)c;
      zy_under((pid_t)c, keep, l, n, cap);
    }
    if (f) fclose(f);
  }
  closedir(d);
}

static long zy_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000L + t.tv_nsec / 1000000; }

// Ends each process under this one but <keep> and those under it: TERM once each, then KILL from 3 s on; it gives
// up on what is still there at 5 s (a process in uninterruptible sleep).
static void zy_end(pid_t keep) {
  long t0 = zy_ms();
  pid_t *l = NULL, *termed = NULL;
  size_t nt = 0, ct = 0;
  for (;;) {
    zy_reap();
    size_t n = 0, cap = 0;
    zy_under(getpid(), keep, &l, &n, &cap);
    long t = zy_ms() - t0;
    if (!n || t >= 5000) break;
    for (size_t i = 0; i < n; i++) {
      size_t j = 0;
      while (j < nt && termed[j] != l[i]) j++;
      if (t >= 3000) kill(l[i], SIGKILL);
      else if (j == nt) {
        kill(l[i], SIGTERM);
        if (nt == ct) { pid_t *x = realloc(termed, (ct = ct ? ct * 2 : 64) * sizeof *termed); if (!x) continue; termed = x; }
        termed[nt++] = l[i];
      }
    }
    free(l); l = NULL;
    poll(NULL, 0, 50);
  }
  free(l); free(termed);
}

// Takes a call off the connection <c>: its header, descriptors and numbers, file and command line. 0, or -1.
static int zy_take(int c, struct zy_hdr *h, int *fds, int32_t *nums, int *nf, char **pay, char **title) {
  union { char buf[CMSG_SPACE(sizeof(int) * ZY_MAXFD)]; struct cmsghdr align; } cm;
  struct iovec io = { h, sizeof *h };
  struct msghdr mh;
  memset(&mh, 0, sizeof mh);
  mh.msg_iov = &io; mh.msg_iovlen = 1; mh.msg_control = cm.buf; mh.msg_controllen = sizeof cm.buf;
  ssize_t r;
  while ((r = recvmsg(c, &mh, MSG_CMSG_CLOEXEC)) < 0 && errno == EINTR) {}
  *nf = 0;
  for (struct cmsghdr *x = CMSG_FIRSTHDR(&mh); x; x = CMSG_NXTHDR(&mh, x))
    if (x->cmsg_level == SOL_SOCKET && x->cmsg_type == SCM_RIGHTS) {
      int k = (int)((x->cmsg_len - CMSG_LEN(0)) / sizeof(int));
      if (*nf + k > ZY_MAXFD) k = ZY_MAXFD - *nf;
      memcpy(fds + *nf, CMSG_DATA(x), sizeof(int) * (size_t)k);
      *nf += k;
    }
  if (r <= 0 || (r < (ssize_t)sizeof *h && read_all(c, (char *)h + r, sizeof *h - (size_t)r) < 0)) return -1;
  if ((h->kind != 'C' && h->kind != 'E') || (mh.msg_flags & MSG_CTRUNC) || h->nfd != *nf || h->paylen > 4096
      || h->titlelen > (1u << 20) || read_all(c, nums, sizeof(int32_t) * (size_t)*nf) < 0) return -1;
  for (int i = 0; i < *nf; i++) if (nums[i] < 0) return -1;
  *pay = calloc(1, h->paylen + 1); *title = calloc(1, h->titlelen + 1);
  if (!*pay || !*title || read_all(c, *pay, h->paylen) < 0 || read_all(c, *title, h->titlelen) < 0) return -1;
  return 0;
}

// Shows <t> (<n> bytes, a NUL after each word) as this process's command line, cut to the room its own had: the
// arg_start and arg_end fields of /proc/self/stat.
static void zy_title(const char *t, size_t n) {
  char b[4096];
  int fd = open("/proc/self/stat", O_RDONLY | O_CLOEXEC);
  ssize_t r = fd < 0 ? -1 : read(fd, b, sizeof b - 1);
  if (fd >= 0) close(fd);
  if (r <= 0) return;
  b[r] = 0;
  char *p = strrchr(b, ')');
  unsigned long as = 0, ae = 0;
  // After the name: field 3 (the state) on; arg_start and arg_end are fields 48 and 49.
  for (int f = 3; p && f <= 49; f++) {
    p = strchr(p + 1, ' ');
    if (p && f == 48) as = strtoul(p + 1, NULL, 10);
    if (p && f == 49) ae = strtoul(p + 1, NULL, 10);
  }
  if (!as || ae <= as || !n) return;
  size_t room = ae - as, k = n < room ? n : room - 1;
  memcpy((char *)as, t, k);
  memset((char *)as + k, 0, room - k);
}

// The fork's start as the call's: the caller's descriptors at their numbers and no other, its process group, its
// ignored and blocked signals, its $$ (with -s) and its command line.
static void zy_child(const struct zy_hdr *h, int *fds, const int32_t *nums, int n, const char *title) {
  int base = 3;
  for (int i = 0; i < n; i++) { if (nums[i] >= base) base = nums[i] + 1; if (fds[i] >= base) base = fds[i] + 1; }
  for (int i = 0; i < n; i++) { int t = fcntl(fds[i], F_DUPFD_CLOEXEC, base); close(fds[i]); fds[i] = t; }
  for (int i = 0; i < n; i++) if (fds[i] >= 0) dup2(fds[i], nums[i]);
  for (int i = 0; i < n; i++) if (fds[i] >= 0) close(fds[i]);
  DIR *d = opendir("/proc/self/fd");
  struct dirent *e;
  while (d && (e = readdir(d))) {
    char *x;
    long k = strtol(e->d_name, &x, 10);
    int mine = *x || x == e->d_name || k == dirfd(d);
    for (int i = 0; i < n && !mine; i++) mine = nums[i] == k;
    if (!mine) close((int)k);
  }
  if (d) closedir(d);
  setpgid(0, h->pgid);
  sigset_t m;
  sigemptyset(&m);
  for (int s = 1; s < 32; s++) {
    if (s == SIGKILL || s == SIGSTOP) continue;
    struct sigaction o;
    if (h->ign & (1u << s)) signal(s, SIG_IGN);
    else if (sigaction(s, NULL, &o) == 0 && o.sa_handler == SIG_IGN) signal(s, SIG_DFL);
    if (h->blk & (1u << s)) sigaddset(&m, s);
  }
  sigprocmask(SIG_SETMASK, &m, NULL);
  dollar_dollar_pid = h->sub ? h->pid : getpid();
  zy_title(title, h->titlelen);
}

static int zygote_serve_builtin(WORD_LIST *list) {
  const char *a[5];
  int k = 0;
  for (; list && k < 5; list = list->next) a[k++] = list->word->word;
  if (k != 5 || list) {
    fprintf(stderr, "zygote_serve: usage: zygote_serve <sock> <owner pid> <var> <keep pid> <ready file>\n");
    return EX_USAGE;
  }
  if (!&dollar_dollar_pid || !bind_variable) {
    fprintf(stderr, "zygote_serve: this bash does not export dollar_dollar_pid and bind_variable, which a fork needs\n");
    return EX_FAIL;
  }
  pid_t owner = (pid_t)atol(a[1]), keep = (pid_t)atol(a[3]);
  struct sockaddr_un sa;
  memset(&sa, 0, sizeof sa);
  sa.sun_family = AF_UNIX;
  if (strlen(a[0]) >= sizeof sa.sun_path) { fprintf(stderr, "zygote_serve: the socket path is too long: %s\n", a[0]); return EX_FAIL; }
  strcpy(sa.sun_path, a[0]);
  unlink(a[0]);
  int ls = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (ls < 0 || bind(ls, (struct sockaddr *)&sa, sizeof sa) != 0 || listen(ls, 64) != 0) {
    fprintf(stderr, "zygote_serve: could not listen on %s: %s\n", a[0], strerror(errno));
    if (ls >= 0) close(ls);
    return EX_FAIL;
  }
  sigset_t want, was;
  sigemptyset(&want);
  sigaddset(&want, SIGCHLD); sigaddset(&want, SIGTERM); sigaddset(&want, SIGINT); sigaddset(&want, SIGHUP);
  sigprocmask(SIG_BLOCK, &want, &was);
  int sfd = signalfd(-1, &want, SFD_CLOEXEC | SFD_NONBLOCK), rf = open(a[4], O_WRONLY | O_CLOEXEC);
  if (sfd < 0 || rf < 0 || write(rf, "0\n", 2) != 2) {
    fprintf(stderr, "zygote_serve: could not start: %s\n", strerror(errno));
    if (rf >= 0) close(rf);
    if (sfd >= 0) close(sfd);
    close(ls); unlink(a[0]); sigprocmask(SIG_SETMASK, &was, NULL);
    return EX_FAIL;
  }
  close(rf);
  int rc = 3;
  for (;;) {
    struct pollfd p[2] = { { ls, POLLIN, 0 }, { sfd, POLLIN, 0 } };
    int r = poll(p, 2, 1000);
    if (owner > 0 && kill(owner, 0) < 0 && errno == ESRCH) break;
    if (r < 0 && errno != EINTR) { fprintf(stderr, "zygote_serve: poll: %s\n", strerror(errno)); rc = EX_FAIL; break; }
    if (r <= 0) continue;
    if (p[1].revents & POLLIN) {
      struct signalfd_siginfo si;
      int stop = 0;
      while (read(sfd, &si, sizeof si) == (ssize_t)sizeof si) stop |= si.ssi_signo != SIGCHLD;
      zy_reap();
      if (stop) break;
    }
    if (!(p[0].revents & POLLIN)) continue;
    int c = accept4(ls, NULL, NULL, SOCK_CLOEXEC);
    if (c < 0) continue;
    struct timeval tv = { 5, 0 };
    setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    struct zy_hdr h;
    int fds[ZY_MAXFD], nf = 0;
    int32_t nums[ZY_MAXFD];
    char *pay = NULL, *title = NULL;
    if (zy_take(c, &h, fds, nums, &nf, &pay, &title) < 0) {
      fprintf(stderr, "zygote_serve: a call that does not hold to the wire format was dropped\n");
      for (int i = 0; i < nf; i++) close(fds[i]);
      free(pay); free(title); close(c);
      continue;
    }
    if (h.kind == 'E') { zy_end(keep); zy_answer(c, 'X', 0); close(c); free(pay); free(title); continue; }
    if (zy_ncalls == zy_cap) {
      void *x = realloc(zy_calls, (zy_cap = zy_cap ? zy_cap * 2 : 16) * sizeof *zy_calls);
      if (!x) { fprintf(stderr, "zygote_serve: out of memory\n"); rc = EX_FAIL; break; }
      zy_calls = x;
    }
    fflush(stdout); fflush(stderr);
    pid_t pid = fork();
    if (pid == 0) {
      close(ls); close(sfd); close(c);
      for (size_t i = 0; i < zy_ncalls; i++) close(zy_calls[i].fd);
      zy_ncalls = 0;
      zy_child(&h, fds, nums, nf, title);
      bind_variable(a[2], pay, 0);
      free(pay); free(title);
      return EX_OK;
    }
    for (int i = 0; i < nf; i++) close(fds[i]);
    free(pay); free(title);
    if (pid < 0) { fprintf(stderr, "zygote_serve: fork: %s\n", strerror(errno)); close(c); continue; }
    zy_answer(c, 'P', pid);
    zy_calls[zy_ncalls].pid = pid; zy_calls[zy_ncalls++].fd = c;
  }
  zy_end(0);
  for (size_t i = 0; i < zy_ncalls; i++) close(zy_calls[i].fd);
  zy_ncalls = 0;
  close(ls); close(sfd); unlink(a[0]);
  sigprocmask(SIG_SETMASK, &was, NULL);
  return rc;
}

static char *const zygote_serve_doc[] = {
  "Serve zygote_call on the Unix socket SOCK: fork for each call; in the fork, return 0 with VAR set to its file.",
  (char *)NULL
};

struct builtin zygote_serve_struct = {
  "zygote_serve", zygote_serve_builtin, BUILTIN_ENABLED, zygote_serve_doc,
  "zygote_serve <sock> <owner pid> <var> <keep pid> <ready file>", 0
};
