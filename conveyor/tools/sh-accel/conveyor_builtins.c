// SPDX-License-Identifier: Apache-2.0
// Bash loadable builtins for Linux test runs, compiled and enabled by load.sh (next to this file):
//   subreaper                         makes this shell the child subreaper of all it starts (prctl), in-process: no
//                                     python3 start for each one.
//   stdb_rpc <sock> <folder> [<arg>...]  asks the daemon on the Unix socket <sock>, with no fork: it sends <folder>, each
//                                     <arg> and this shell's stdin, writes what the daemon sends to stdout and stderr,
//                                     and returns the daemon's exit code.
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
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/un.h>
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
