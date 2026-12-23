/*
 * Spinel POSIX C runtime bridge for Mochi's Ruby compiler (`Open3.capture3` and `TCPServer`/`TCPSocket`).
 * Compiles cleanly against libc only (zero external library dependencies).
 */
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE 1
#endif
#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1
#endif

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <sys/clonefile.h>
#endif

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
#define MOCHI_TLS _Thread_local
#else
#define MOCHI_TLS
#endif

static MOCHI_TLS int g_last_errno = 0;
static MOCHI_TLS char g_addr_ip_buf[INET6_ADDRSTRLEN];

/*
 * Tune Spinel's GC defaults for short-lived compiler runs so we do not trigger
 * 170+ full GC cycles over a 10 MB live set. Explicit caller env vars always win.
 */
__attribute__((constructor))
static void mochi_init_gc_defaults(void) {
    if (!getenv("SPINEL_GC_THRESHOLD_STR_KB")) {
        setenv("SPINEL_GC_THRESHOLD_STR_KB", "16384", 0);
    }
    if (!getenv("SPINEL_GC_THRESHOLD_OBJ_KB")) {
        setenv("SPINEL_GC_THRESHOLD_OBJ_KB", "32768", 0);
    }
    if (!getenv("SPINEL_GC_CONC")) {
        setenv("SPINEL_GC_CONC", "0", 0);
    }
}

int mochi_compat_last_errno(void) {
    return g_last_errno;
}

const char *mochi_compat_strerror(int err) {
    const char *msg = strerror(err);
    return msg ? msg : "Unknown error";
}

const char *mochi_cstr_copy(const void *ptr) {
    return ptr ? (const char *)ptr : "";
}

void mochi_free_ptr(void *ptr) {
    free(ptr);
}

static int set_cloexec(int fd) {
    int flags = fcntl(fd, F_GETFD, 0);
    if (flags < 0) return -1;
    return fcntl(fd, F_SETFD, flags | FD_CLOEXEC);
}

static void set_nosigpipe(int fd) {
#ifdef SO_NOSIGPIPE
    int one = 1;
    (void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#else
    (void)fd;
#endif
}

typedef struct mochi_cmd {
    char **argv;
    size_t argc;
    size_t cap;
    int oom;
} mochi_cmd_t;

void *mochi_cmd_new(void) {
    mochi_cmd_t *cmd = (mochi_cmd_t *)calloc(1, sizeof(mochi_cmd_t));
    if (!cmd) {
        g_last_errno = errno ? errno : ENOMEM;
        return NULL;
    }
    return cmd;
}

int mochi_cmd_push(void *cmd_ptr, const char *arg) {
    mochi_cmd_t *cmd = (mochi_cmd_t *)cmd_ptr;
    if (!cmd || !arg) {
        g_last_errno = EINVAL;
        return -1;
    }
    if (cmd->oom) {
        g_last_errno = ENOMEM;
        return -1;
    }
    if (cmd->argc == cmd->cap) {
        size_t new_cap = cmd->cap ? cmd->cap * 2 : 8;
        char **next = (char **)realloc(cmd->argv, new_cap * sizeof(char *));
        if (!next) {
            cmd->oom = 1;
            g_last_errno = ENOMEM;
            return -1;
        }
        cmd->argv = next;
        cmd->cap = new_cap;
    }
    size_t len = strlen(arg);
    char *copy = (char *)malloc(len + 1);
    if (!copy) {
        cmd->oom = 1;
        g_last_errno = ENOMEM;
        return -1;
    }
    memcpy(copy, arg, len + 1);
    cmd->argv[cmd->argc++] = copy;
    return 0;
}

void mochi_cmd_free(void *cmd_ptr) {
    mochi_cmd_t *cmd = (mochi_cmd_t *)cmd_ptr;
    if (!cmd) return;
    for (size_t i = 0; i < cmd->argc; i++) {
        free(cmd->argv[i]);
    }
    free(cmd->argv);
    free(cmd);
}

typedef struct mochi_capture3_result {
    char *stdout_buf;
    size_t stdout_len;
    char *stderr_buf;
    size_t stderr_len;
    int exitstatus;
    int raw_status;
    int err_no;
} mochi_capture3_result_t;

typedef struct mochi_dyn_buf {
    char *data;
    size_t len;
    size_t cap;
    int oom;
} mochi_dyn_buf_t;

static void dyn_buf_append(mochi_dyn_buf_t *b, const char *chunk, size_t n) {
    if (b->oom || n == 0) return;
    if (b->len + n + 1 > b->cap) {
        size_t new_cap = b->cap ? b->cap * 2 : 4096;
        while (new_cap < b->len + n + 1) {
            if (new_cap > SIZE_MAX / 2) {
                b->oom = 1;
                return;
            }
            new_cap *= 2;
        }
        char *next = (char *)realloc(b->data, new_cap);
        if (!next) {
            b->oom = 1;
            return;
        }
        b->data = next;
        b->cap = new_cap;
    }
    memcpy(b->data + b->len, chunk, n);
    b->len += n;
    b->data[b->len] = '\0';
}

static void dyn_buf_ensure_empty(mochi_dyn_buf_t *b) {
    if (!b->data && !b->oom) {
        b->data = (char *)malloc(1);
        if (b->data) {
            b->data[0] = '\0';
            b->cap = 1;
            b->len = 0;
        } else {
            b->oom = 1;
        }
    }
}

static void close_pipe_pair(int fds[2]) {
    if (fds[0] >= 0) close(fds[0]);
    if (fds[1] >= 0) close(fds[1]);
    fds[0] = -1;
    fds[1] = -1;
}

static void write_all_fd(int fd, const void *buf, size_t len) {
    const char *p = (const char *)buf;
    size_t off = 0;
    while (off < len) {
        ssize_t w = write(fd, p + off, len - off);
        if (w < 0) {
            if (errno == EINTR) continue;
            break;
        }
        off += (size_t)w;
    }
}

static int dup2_retry(int oldfd, int newfd) {
    int rc;
    do {
        rc = dup2(oldfd, newfd);
    } while (rc < 0 && errno == EINTR);
    return rc;
}

mochi_capture3_result_t *mochi_posix_capture3(
    const char *const *argv,
    size_t argc,
    const char *chdir_path
) {
    mochi_capture3_result_t *res = (mochi_capture3_result_t *)calloc(1, sizeof(mochi_capture3_result_t));
    if (!res) {
        g_last_errno = errno ? errno : ENOMEM;
        return NULL;
    }
    res->exitstatus = 1;
    res->raw_status = 1 << 8;

    if (!argv || argc == 0 || !argv[0]) {
        res->err_no = EINVAL;
        g_last_errno = EINVAL;
        return res;
    }

    char **child_argv = (char **)malloc((argc + 1) * sizeof(char *));
    if (!child_argv) {
        res->err_no = ENOMEM;
        g_last_errno = ENOMEM;
        return res;
    }
    for (size_t i = 0; i < argc; i++) {
        child_argv[i] = (char *)(uintptr_t)argv[i];
    }
    child_argv[argc] = NULL;

    int out_pipe[2] = {-1, -1};
    int err_pipe[2] = {-1, -1};
    int exec_err_pipe[2] = {-1, -1};

    if (pipe(out_pipe) != 0 || pipe(err_pipe) != 0 || pipe(exec_err_pipe) != 0) {
        int saved = errno;
        close_pipe_pair(out_pipe);
        close_pipe_pair(err_pipe);
        close_pipe_pair(exec_err_pipe);
        free(child_argv);
        res->err_no = saved;
        g_last_errno = saved;
        return res;
    }

    (void)set_cloexec(out_pipe[0]);
    (void)set_cloexec(out_pipe[1]);
    (void)set_cloexec(err_pipe[0]);
    (void)set_cloexec(err_pipe[1]);
    (void)set_cloexec(exec_err_pipe[0]);
    (void)set_cloexec(exec_err_pipe[1]);

    pid_t pid = fork();
    if (pid < 0) {
        int saved = errno;
        close_pipe_pair(out_pipe);
        close_pipe_pair(err_pipe);
        close_pipe_pair(exec_err_pipe);
        free(child_argv);
        res->err_no = saved;
        g_last_errno = saved;
        return res;
    }

    if (pid == 0) {
        close(out_pipe[0]);
        close(err_pipe[0]);
        close(exec_err_pipe[0]);

        int devnull = open("/dev/null", O_RDONLY);
        if (devnull >= 0) {
            if (devnull != STDIN_FILENO) {
                (void)dup2_retry(devnull, STDIN_FILENO);
                close(devnull);
            }
        }

        if (dup2_retry(out_pipe[1], STDOUT_FILENO) < 0 ||
            dup2_retry(err_pipe[1], STDERR_FILENO) < 0) {
            int child_err = errno;
            write_all_fd(exec_err_pipe[1], &child_err, sizeof(child_err));
            close(exec_err_pipe[1]);
            _exit(127);
        }
        close(out_pipe[1]);
        close(err_pipe[1]);

        if (chdir_path && chdir_path[0] != '\0') {
            if (chdir(chdir_path) != 0) {
                int child_err = errno;
                write_all_fd(exec_err_pipe[1], &child_err, sizeof(child_err));
                close(exec_err_pipe[1]);
                _exit(127);
            }
        }

        execvp(child_argv[0], child_argv);
        int child_err = errno;
        write_all_fd(exec_err_pipe[1], &child_err, sizeof(child_err));
        close(exec_err_pipe[1]);
        _exit(127);
    }

    free(child_argv);
    close(out_pipe[1]);
    close(err_pipe[1]);
    close(exec_err_pipe[1]);

    mochi_dyn_buf_t out_buf = {0};
    mochi_dyn_buf_t err_buf = {0};
    int child_errno = 0;
    size_t child_errno_read = 0;

    int open_fds[3] = {out_pipe[0], err_pipe[0], exec_err_pipe[0]};
    int remaining = 3;

    while (remaining > 0) {
        struct pollfd pfds[3];
        int map[3];
        nfds_t nfds = 0;

        for (int i = 0; i < 3; i++) {
            if (open_fds[i] >= 0) {
                pfds[nfds].fd = open_fds[i];
                pfds[nfds].events = POLLIN;
                pfds[nfds].revents = 0;
                map[nfds] = i;
                nfds++;
            }
        }

        int prc = poll(pfds, nfds, -1);
        if (prc < 0) {
            if (errno == EINTR) continue;
            break;
        }

        for (nfds_t idx = 0; idx < nfds; idx++) {
            if (pfds[idx].revents == 0) continue;
            int slot = map[idx];
            int fd = open_fds[slot];
            char chunk[4096];

            if (slot == 2) {
                ssize_t n = read(fd, ((char *)&child_errno) + child_errno_read,
                                 sizeof(child_errno) - child_errno_read);
                if (n > 0) {
                    child_errno_read += (size_t)n;
                } else if (n == 0 || (n < 0 && errno != EINTR)) {
                    close(fd);
                    open_fds[slot] = -1;
                    remaining--;
                }
            } else {
                ssize_t n = read(fd, chunk, sizeof(chunk));
                if (n > 0) {
                    dyn_buf_append(slot == 0 ? &out_buf : &err_buf, chunk, (size_t)n);
                } else if (n == 0 || (n < 0 && errno != EINTR)) {
                    close(fd);
                    open_fds[slot] = -1;
                    remaining--;
                }
            }
        }
    }

    for (int i = 0; i < 3; i++) {
        if (open_fds[i] >= 0) close(open_fds[i]);
    }

    int status = 0;
    pid_t wpid;
    do {
        wpid = waitpid(pid, &status, 0);
    } while (wpid < 0 && errno == EINTR);

    if (wpid < 0) {
        int saved = errno;
        free(out_buf.data);
        free(err_buf.data);
        res->err_no = saved;
        g_last_errno = saved;
        return res;
    }

    if (out_buf.oom || err_buf.oom) {
        free(out_buf.data);
        free(err_buf.data);
        res->err_no = ENOMEM;
        g_last_errno = ENOMEM;
        return res;
    }

    dyn_buf_ensure_empty(&out_buf);
    dyn_buf_ensure_empty(&err_buf);
    if (out_buf.oom || err_buf.oom) {
        free(out_buf.data);
        free(err_buf.data);
        res->err_no = ENOMEM;
        g_last_errno = ENOMEM;
        return res;
    }

    res->stdout_buf = out_buf.data;
    res->stdout_len = out_buf.len;
    res->stderr_buf = err_buf.data;
    res->stderr_len = err_buf.len;
    res->raw_status = status;

    if (child_errno_read == sizeof(child_errno) && child_errno != 0) {
        res->err_no = child_errno;
        g_last_errno = child_errno;
        res->exitstatus = 127;
    } else {
        res->err_no = 0;
        g_last_errno = 0;
        if (WIFEXITED(status)) {
            res->exitstatus = WEXITSTATUS(status);
        } else if (WIFSIGNALED(status)) {
            res->exitstatus = 128 + WTERMSIG(status);
        } else {
            res->exitstatus = 1;
        }
    }

    return res;
}

void *mochi_posix_capture3_cmd(void *cmd_ptr, const char *chdir_path) {
    mochi_cmd_t *cmd = (mochi_cmd_t *)cmd_ptr;
    if (!cmd || cmd->oom || cmd->argc == 0) {
        mochi_capture3_result_t *res = (mochi_capture3_result_t *)calloc(1, sizeof(mochi_capture3_result_t));
        if (res) {
            res->err_no = (cmd && cmd->oom) ? ENOMEM : EINVAL;
            res->exitstatus = 1;
            res->raw_status = 1 << 8;
            g_last_errno = res->err_no;
        }
        return res;
    }
    return mochi_posix_capture3((const char *const *)cmd->argv, cmd->argc, chdir_path);
}

const char *mochi_capture3_stdout(const void *res_ptr) {
    const mochi_capture3_result_t *res = (const mochi_capture3_result_t *)res_ptr;
    return (res && res->stdout_buf) ? res->stdout_buf : "";
}

size_t mochi_capture3_stdout_len(const void *res_ptr) {
    const mochi_capture3_result_t *res = (const mochi_capture3_result_t *)res_ptr;
    return res ? res->stdout_len : 0;
}

const char *mochi_capture3_stderr(const void *res_ptr) {
    const mochi_capture3_result_t *res = (const mochi_capture3_result_t *)res_ptr;
    return (res && res->stderr_buf) ? res->stderr_buf : "";
}

size_t mochi_capture3_stderr_len(const void *res_ptr) {
    const mochi_capture3_result_t *res = (const mochi_capture3_result_t *)res_ptr;
    return res ? res->stderr_len : 0;
}

int mochi_capture3_exitstatus(const void *res_ptr) {
    const mochi_capture3_result_t *res = (const mochi_capture3_result_t *)res_ptr;
    return res ? res->exitstatus : 1;
}

int mochi_capture3_raw_status(const void *res_ptr) {
    const mochi_capture3_result_t *res = (const mochi_capture3_result_t *)res_ptr;
    return res ? res->raw_status : (1 << 8);
}

int mochi_capture3_errno(const void *res_ptr) {
    const mochi_capture3_result_t *res = (const mochi_capture3_result_t *)res_ptr;
    return res ? res->err_no : g_last_errno;
}

void mochi_capture3_free(void *res_ptr) {
    mochi_capture3_result_t *res = (mochi_capture3_result_t *)res_ptr;
    if (!res) return;
    free(res->stdout_buf);
    free(res->stderr_buf);
    free(res);
}

/* =========================================================================
 * POSIX TCP server / client socket primitives
 * ========================================================================= */

int mochi_tcp_listen(const char *host, int port) {
    if (port < 0 || port > 65535) {
        g_last_errno = EINVAL;
        return -1;
    }

    char port_buf[16];
    snprintf(port_buf, sizeof(port_buf), "%d", port);

    const char *bind_host = (host && host[0] != '\0') ? host : "0.0.0.0";

    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_flags = AI_PASSIVE;

    struct addrinfo *info = NULL;
    int gai = getaddrinfo(bind_host, port_buf, &hints, &info);
    if (gai != 0) {
        g_last_errno = (gai == EAI_SYSTEM && errno != 0) ? errno : EINVAL;
        return -1;
    }

    int last_err = EADDRNOTAVAIL;
    int server_fd = -1;

    for (struct addrinfo *rp = info; rp != NULL; rp = rp->ai_next) {
        int fd = socket(rp->ai_family, rp->ai_socktype, rp->ai_protocol);
        if (fd < 0) {
            last_err = errno;
            continue;
        }

        (void)set_cloexec(fd);
        set_nosigpipe(fd);

        int reuse = 1;
        (void)setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));

        if (bind(fd, rp->ai_addr, rp->ai_addrlen) == 0 && listen(fd, 128) == 0) {
            server_fd = fd;
            break;
        }

        last_err = errno;
        close(fd);
    }

    freeaddrinfo(info);

    if (server_fd < 0) {
        g_last_errno = last_err;
        return -1;
    }

    g_last_errno = 0;
    return server_fd;
}

int mochi_tcp_connect(const char *host, int port) {
    if (!host || host[0] == '\0' || port <= 0 || port > 65535) {
        g_last_errno = EINVAL;
        return -1;
    }

    char port_buf[16];
    snprintf(port_buf, sizeof(port_buf), "%d", port);

    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;

    struct addrinfo *info = NULL;
    int gai = getaddrinfo(host, port_buf, &hints, &info);
    if (gai != 0) {
        g_last_errno = (gai == EAI_SYSTEM && errno != 0) ? errno : ECONNREFUSED;
        return -1;
    }

    int last_err = ECONNREFUSED;
    int sock_fd = -1;

    for (struct addrinfo *rp = info; rp != NULL; rp = rp->ai_next) {
        int fd = socket(rp->ai_family, rp->ai_socktype, rp->ai_protocol);
        if (fd < 0) {
            last_err = errno;
            continue;
        }

        (void)set_cloexec(fd);
        set_nosigpipe(fd);

        int rc;
        do {
            rc = connect(fd, rp->ai_addr, rp->ai_addrlen);
        } while (rc < 0 && errno == EINTR);

        if (rc == 0) {
            sock_fd = fd;
            break;
        }

        last_err = errno;
        close(fd);
    }

    freeaddrinfo(info);

    if (sock_fd < 0) {
        g_last_errno = last_err;
        return -1;
    }

    g_last_errno = 0;
    return sock_fd;
}

const char *mochi_tcp_addr_family(int fd) {
    struct sockaddr_storage ss;
    socklen_t slen = sizeof(ss);
    if (getsockname(fd, (struct sockaddr *)&ss, &slen) != 0) {
        g_last_errno = errno;
        return "";
    }
    g_last_errno = 0;
    if (ss.ss_family == AF_INET) return "AF_INET";
    if (ss.ss_family == AF_INET6) return "AF_INET6";
    return "AF_UNSPEC";
}

int mochi_tcp_addr_port(int fd) {
    struct sockaddr_storage ss;
    socklen_t slen = sizeof(ss);
    if (getsockname(fd, (struct sockaddr *)&ss, &slen) != 0) {
        g_last_errno = errno;
        return -1;
    }
    g_last_errno = 0;
    if (ss.ss_family == AF_INET) {
        const struct sockaddr_in *sin = (const struct sockaddr_in *)&ss;
        return (int)ntohs(sin->sin_port);
    }
    if (ss.ss_family == AF_INET6) {
        const struct sockaddr_in6 *sin6 = (const struct sockaddr_in6 *)&ss;
        return (int)ntohs(sin6->sin6_port);
    }
    g_last_errno = EAFNOSUPPORT;
    return -1;
}

const char *mochi_tcp_addr_ip(int fd) {
    struct sockaddr_storage ss;
    socklen_t slen = sizeof(ss);
    if (getsockname(fd, (struct sockaddr *)&ss, &slen) != 0) {
        g_last_errno = errno;
        return "";
    }
    if (ss.ss_family == AF_INET) {
        const struct sockaddr_in *sin = (const struct sockaddr_in *)&ss;
        if (!inet_ntop(AF_INET, &sin->sin_addr, g_addr_ip_buf, sizeof(g_addr_ip_buf))) {
            g_last_errno = errno;
            return "";
        }
        g_last_errno = 0;
        return g_addr_ip_buf;
    }
    if (ss.ss_family == AF_INET6) {
        const struct sockaddr_in6 *sin6 = (const struct sockaddr_in6 *)&ss;
        if (!inet_ntop(AF_INET6, &sin6->sin6_addr, g_addr_ip_buf, sizeof(g_addr_ip_buf))) {
            g_last_errno = errno;
            return "";
        }
        g_last_errno = 0;
        return g_addr_ip_buf;
    }
    g_last_errno = EAFNOSUPPORT;
    return "";
}

int mochi_tcp_accept(int server_fd) {
    int client_fd;
    do {
        client_fd = accept(server_fd, NULL, NULL);
    } while (client_fd < 0 && errno == EINTR);

    if (client_fd < 0) {
        g_last_errno = errno;
        return -1;
    }

    (void)set_cloexec(client_fd);
    set_nosigpipe(client_fd);
    g_last_errno = 0;
    return client_fd;
}

static void *tcp_read_line_fallback_bytes(int fd) {
    mochi_dyn_buf_t line = {0};
    for (;;) {
        char c = 0;
        ssize_t n;
        do {
            n = read(fd, &c, 1);
        } while (n < 0 && errno == EINTR);

        if (n < 0) {
            int saved = errno;
            free(line.data);
            g_last_errno = saved;
            return NULL;
        }
        if (n == 0) {
            g_last_errno = 0;
            if (line.len == 0) {
                free(line.data);
                return NULL;
            }
            return line.data;
        }
        dyn_buf_append(&line, &c, 1);
        if (line.oom) {
            free(line.data);
            g_last_errno = ENOMEM;
            return NULL;
        }
        if (c == '\n') {
            g_last_errno = 0;
            return line.data;
        }
    }
}

void *mochi_tcp_read_line(int fd) {
    mochi_dyn_buf_t line = {0};
    char peek[4096];

    for (;;) {
        ssize_t avail;
        do {
            avail = recv(fd, peek, sizeof(peek), MSG_PEEK);
        } while (avail < 0 && errno == EINTR);

        if (avail < 0) {
            int saved = errno;
            if ((saved == EOPNOTSUPP || saved == ENOTSOCK) && line.len == 0) {
                free(line.data);
                return tcp_read_line_fallback_bytes(fd);
            }
            free(line.data);
            g_last_errno = saved;
            return NULL;
        }

        if (avail == 0) {
            g_last_errno = 0;
            if (line.len == 0) {
                free(line.data);
                return NULL;
            }
            return line.data;
        }

        size_t to_consume = (size_t)avail;
        int found_nl = 0;
        for (size_t i = 0; i < (size_t)avail; i++) {
            if (peek[i] == '\n') {
                to_consume = i + 1;
                found_nl = 1;
                break;
            }
        }

        size_t consumed = 0;
        while (consumed < to_consume) {
            ssize_t n;
            do {
                n = recv(fd, peek + consumed, to_consume - consumed, 0);
            } while (n < 0 && errno == EINTR);

            if (n < 0) {
                int saved = errno;
                free(line.data);
                g_last_errno = saved;
                return NULL;
            }
            if (n == 0) break;
            consumed += (size_t)n;
        }

        if (consumed > 0) {
            dyn_buf_append(&line, peek, consumed);
            if (line.oom) {
                free(line.data);
                g_last_errno = ENOMEM;
                return NULL;
            }
        }

        if (found_nl || consumed < to_consume) {
            g_last_errno = 0;
            return line.data;
        }
    }
}

long mochi_tcp_write_all(int fd, const char *data, size_t len) {
    if (len == 0) {
        g_last_errno = 0;
        return 0;
    }
    if (!data) {
        g_last_errno = EINVAL;
        return -1;
    }

    size_t sent = 0;
    while (sent < len) {
        ssize_t n;
        do {
#ifdef MSG_NOSIGNAL
            n = send(fd, data + sent, len - sent, MSG_NOSIGNAL);
#else
            n = send(fd, data + sent, len - sent, 0);
#endif
        } while (n < 0 && errno == EINTR);

        if (n < 0 && errno == ENOTSOCK) {
            do {
                n = write(fd, data + sent, len - sent);
            } while (n < 0 && errno == EINTR);
        }

        if (n < 0) {
            g_last_errno = errno;
            return -1;
        }
        if (n == 0) {
            g_last_errno = EPIPE;
            return -1;
        }
        sent += (size_t)n;
    }

    g_last_errno = 0;
    return (long)sent;
}

int mochi_tcp_close(int fd) {
    if (fd < 0) {
        g_last_errno = EBADF;
        return -1;
    }
    if (close(fd) != 0) {
        g_last_errno = errno;
        return -1;
    }
    g_last_errno = 0;
    return 0;
}

/* ---- Native SHA-256 and SHA-1 (FIPS 180-4, zero external dependencies) ---- */

static uint32_t sha_rotr32(uint32_t x, uint32_t n) {
    return (x >> n) | (x << (32 - n));
}

static uint32_t sha_rotl32(uint32_t x, uint32_t n) {
    return (x << n) | (x >> (32 - n));
}

static uint32_t sha_read_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8)  | ((uint32_t)p[3]);
}

static void sha_write_be32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)((v >> 24) & 0xff);
    p[1] = (uint8_t)((v >> 16) & 0xff);
    p[2] = (uint8_t)((v >> 8) & 0xff);
    p[3] = (uint8_t)(v & 0xff);
}

static void sha_to_hex(const uint8_t *digest, size_t n, char *out) {
    static const char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < n; i++) {
        out[i * 2]     = hex[(digest[i] >> 4) & 0xf];
        out[i * 2 + 1] = hex[digest[i] & 0xf];
    }
    out[n * 2] = '\0';
}

typedef struct {
    uint32_t h[8];
    uint8_t buf[64];
    size_t buf_len;
    uint64_t total_bytes;
} mochi_sha256_ctx_t;

static const uint32_t MOCHI_SHA256_K[64] = {
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
    0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
    0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
    0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
    0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
    0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
    0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
    0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
};

static void mochi_sha256_compress(uint32_t state[8], const uint8_t block[64]) {
    uint32_t w[64];
    for (int i = 0; i < 16; i++) w[i] = sha_read_be32(block + i * 4);
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = sha_rotr32(w[i - 15], 7) ^ sha_rotr32(w[i - 15], 18) ^ (w[i - 15] >> 3);
        uint32_t s1 = sha_rotr32(w[i - 2], 17) ^ sha_rotr32(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
    uint32_t e = state[4], f = state[5], g = state[6], h = state[7];
    for (int i = 0; i < 64; i++) {
        uint32_t s1 = sha_rotr32(e, 6) ^ sha_rotr32(e, 11) ^ sha_rotr32(e, 25);
        uint32_t ch = (e & f) ^ ((~e) & g);
        uint32_t t1 = h + s1 + ch + MOCHI_SHA256_K[i] + w[i];
        uint32_t s0 = sha_rotr32(a, 2) ^ sha_rotr32(a, 13) ^ sha_rotr32(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = s0 + maj;
        h = g; g = f; f = e; e = d + t1;
        d = c; c = b; b = a; a = t1 + t2;
    }
    state[0] += a; state[1] += b; state[2] += c; state[3] += d;
    state[4] += e; state[5] += f; state[6] += g; state[7] += h;
}

static void mochi_sha256_init_ctx(mochi_sha256_ctx_t *ctx) {
    ctx->h[0] = 0x6a09e667u; ctx->h[1] = 0xbb67ae85u;
    ctx->h[2] = 0x3c6ef372u; ctx->h[3] = 0xa54ff53au;
    ctx->h[4] = 0x510e527fu; ctx->h[5] = 0x9b05688cu;
    ctx->h[6] = 0x1f83d9abu; ctx->h[7] = 0x5be0cd19u;
    ctx->buf_len = 0;
    ctx->total_bytes = 0;
}

static void mochi_sha256_update_ctx(mochi_sha256_ctx_t *ctx, const uint8_t *data, size_t len) {
    if (len == 0) return;
    ctx->total_bytes += len;
    size_t off = 0;
    if (ctx->buf_len > 0) {
        size_t need = 64 - ctx->buf_len;
        size_t take = len < need ? len : need;
        memcpy(ctx->buf + ctx->buf_len, data, take);
        ctx->buf_len += take;
        off += take;
        if (ctx->buf_len == 64) {
            mochi_sha256_compress(ctx->h, ctx->buf);
            ctx->buf_len = 0;
        }
    }
    while (off + 64 <= len) {
        mochi_sha256_compress(ctx->h, data + off);
        off += 64;
    }
    if (off < len) {
        size_t rem = len - off;
        memcpy(ctx->buf, data + off, rem);
        ctx->buf_len = rem;
    }
}

static void mochi_sha256_final_ctx(const mochi_sha256_ctx_t *src, uint8_t out[32]) {
    mochi_sha256_ctx_t ctx = *src;
    uint64_t bits = ctx.total_bytes * 8;
    uint8_t pad = 0x80;
    mochi_sha256_update_ctx(&ctx, &pad, 1);
    uint8_t zero = 0;
    while (ctx.buf_len != 56) mochi_sha256_update_ctx(&ctx, &zero, 1);
    uint8_t len_be[8];
    sha_write_be32(len_be, (uint32_t)(bits >> 32));
    sha_write_be32(len_be + 4, (uint32_t)(bits & 0xffffffffu));
    mochi_sha256_update_ctx(&ctx, len_be, 8);
    for (int i = 0; i < 8; i++) sha_write_be32(out + i * 4, ctx.h[i]);
}

static MOCHI_TLS char g_sha256_hex[65];
static MOCHI_TLS char g_sha1_hex[41];
static MOCHI_TLS char g_stat_sig_buf[4096];

const char *mochi_sha256_hex(const char *data, size_t len) {
    mochi_sha256_ctx_t ctx;
    mochi_sha256_init_ctx(&ctx);
    if (data && len > 0) mochi_sha256_update_ctx(&ctx, (const uint8_t *)data, len);
    uint8_t digest[32];
    mochi_sha256_final_ctx(&ctx, digest);
    sha_to_hex(digest, 32, g_sha256_hex);
    return g_sha256_hex;
}

const char *mochi_sha256_file_hex(const char *path) {
    if (!path) return "";
    FILE *fp = fopen(path, "rb");
    if (!fp) {
        g_last_errno = errno;
        return "";
    }
    mochi_sha256_ctx_t ctx;
    mochi_sha256_init_ctx(&ctx);
    uint8_t buf[65536];
    size_t n;
    while ((n = fread(buf, 1, sizeof(buf), fp)) > 0) {
        mochi_sha256_update_ctx(&ctx, buf, n);
    }
    int err = ferror(fp);
    fclose(fp);
    if (err) {
        g_last_errno = errno ? errno : EIO;
        return "";
    }
    uint8_t digest[32];
    mochi_sha256_final_ctx(&ctx, digest);
    sha_to_hex(digest, 32, g_sha256_hex);
    g_last_errno = 0;
    return g_sha256_hex;
}

typedef struct {
    uint32_t h[5];
    uint8_t buf[64];
    size_t buf_len;
    uint64_t total_bytes;
} mochi_sha1_ctx_t;

static void mochi_sha1_compress(uint32_t state[5], const uint8_t block[64]) {
    uint32_t w[80];
    for (int i = 0; i < 16; i++) w[i] = sha_read_be32(block + i * 4);
    for (int i = 16; i < 80; i++) w[i] = sha_rotl32(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    uint32_t a = state[0], b = state[1], c = state[2], d = state[3], e = state[4];
    for (int i = 0; i < 80; i++) {
        uint32_t f, k;
        if (i < 20)      { f = (b & c) | ((~b) & d);           k = 0x5A827999u; }
        else if (i < 40) { f = b ^ c ^ d;                      k = 0x6ED9EBA1u; }
        else if (i < 60) { f = (b & c) | (b & d) | (c & d);    k = 0x8F1BBCDCu; }
        else             { f = b ^ c ^ d;                      k = 0xCA62C1D6u; }
        uint32_t t = sha_rotl32(a, 5) + f + e + k + w[i];
        e = d; d = c; c = sha_rotl32(b, 30); b = a; a = t;
    }
    state[0] += a; state[1] += b; state[2] += c; state[3] += d; state[4] += e;
}

static void mochi_sha1_init_ctx(mochi_sha1_ctx_t *ctx) {
    ctx->h[0] = 0x67452301u; ctx->h[1] = 0xEFCDAB89u;
    ctx->h[2] = 0x98BADCFEu; ctx->h[3] = 0x10325476u;
    ctx->h[4] = 0xC3D2E1F0u;
    ctx->buf_len = 0;
    ctx->total_bytes = 0;
}

static void mochi_sha1_update_ctx(mochi_sha1_ctx_t *ctx, const uint8_t *data, size_t len) {
    if (len == 0) return;
    ctx->total_bytes += len;
    size_t off = 0;
    if (ctx->buf_len > 0) {
        size_t need = 64 - ctx->buf_len;
        size_t take = len < need ? len : need;
        memcpy(ctx->buf + ctx->buf_len, data, take);
        ctx->buf_len += take;
        off += take;
        if (ctx->buf_len == 64) {
            mochi_sha1_compress(ctx->h, ctx->buf);
            ctx->buf_len = 0;
        }
    }
    while (off + 64 <= len) {
        mochi_sha1_compress(ctx->h, data + off);
        off += 64;
    }
    if (off < len) {
        size_t rem = len - off;
        memcpy(ctx->buf, data + off, rem);
        ctx->buf_len = rem;
    }
}

static void mochi_sha1_final_ctx(const mochi_sha1_ctx_t *src, uint8_t out[20]) {
    mochi_sha1_ctx_t ctx = *src;
    uint64_t bits = ctx.total_bytes * 8;
    uint8_t pad = 0x80;
    mochi_sha1_update_ctx(&ctx, &pad, 1);
    uint8_t zero = 0;
    while (ctx.buf_len != 56) mochi_sha1_update_ctx(&ctx, &zero, 1);
    uint8_t len_be[8];
    sha_write_be32(len_be, (uint32_t)(bits >> 32));
    sha_write_be32(len_be + 4, (uint32_t)(bits & 0xffffffffu));
    mochi_sha1_update_ctx(&ctx, len_be, 8);
    for (int i = 0; i < 5; i++) sha_write_be32(out + i * 4, ctx.h[i]);
}

const char *mochi_sha1_hex(const char *data, size_t len) {
    mochi_sha1_ctx_t ctx;
    mochi_sha1_init_ctx(&ctx);
    if (data && len > 0) mochi_sha1_update_ctx(&ctx, (const uint8_t *)data, len);
    uint8_t digest[20];
    mochi_sha1_final_ctx(&ctx, digest);
    sha_to_hex(digest, 20, g_sha1_hex);
    return g_sha1_hex;
}

const char *mochi_sha1_file_hex(const char *path) {
    if (!path) return "";
    FILE *fp = fopen(path, "rb");
    if (!fp) {
        g_last_errno = errno;
        return "";
    }
    mochi_sha1_ctx_t ctx;
    mochi_sha1_init_ctx(&ctx);
    uint8_t buf[65536];
    size_t n;
    while ((n = fread(buf, 1, sizeof(buf), fp)) > 0) {
        mochi_sha1_update_ctx(&ctx, buf, n);
    }
    int err = ferror(fp);
    fclose(fp);
    if (err) {
        g_last_errno = errno ? errno : EIO;
        return "";
    }
    uint8_t digest[20];
    mochi_sha1_final_ctx(&ctx, digest);
    sha_to_hex(digest, 20, g_sha1_hex);
    g_last_errno = 0;
    return g_sha1_hex;
}

void *mochi_sha256_new(void) {
    mochi_sha256_ctx_t *ctx = (mochi_sha256_ctx_t *)malloc(sizeof(mochi_sha256_ctx_t));
    if (ctx) mochi_sha256_init_ctx(ctx);
    return ctx;
}

void mochi_sha256_update(void *ptr, const char *data, size_t len) {
    if (!ptr || !data || len == 0) return;
    mochi_sha256_update_ctx((mochi_sha256_ctx_t *)ptr, (const uint8_t *)data, len);
}

int mochi_sha256_update_file(void *ptr, const char *path) {
    if (!ptr || !path) return -1;
    FILE *fp = fopen(path, "rb");
    if (!fp) return -1;
    uint8_t buf[65536];
    size_t n;
    while ((n = fread(buf, 1, sizeof(buf), fp)) > 0) {
        mochi_sha256_update_ctx((mochi_sha256_ctx_t *)ptr, buf, n);
    }
    int err = ferror(fp);
    fclose(fp);
    return err ? -1 : 0;
}

const char *mochi_sha256_hexdigest(void *ptr) {
    if (!ptr) return "";
    uint8_t digest[32];
    mochi_sha256_final_ctx((const mochi_sha256_ctx_t *)ptr, digest);
    sha_to_hex(digest, 32, g_sha256_hex);
    return g_sha256_hex;
}

void mochi_sha256_reset(void *ptr) {
    if (ptr) mochi_sha256_init_ctx((mochi_sha256_ctx_t *)ptr);
}

void mochi_sha256_free(void *ptr) {
    free(ptr);
}

const char *mochi_file_stat_sig(const char *path) {
    if (!path || !path[0]) return "";
    char resolved[2048];
    const char *rp = realpath(path, resolved);
    if (!rp) rp = path;
    struct stat st;
    if (stat(rp, &st) != 0) return "";
#if defined(__APPLE__)
    long long mtime_sec = (long long)st.st_mtimespec.tv_sec;
    long long mtime_nsec = (long long)st.st_mtimespec.tv_nsec;
#else
    long long mtime_sec = (long long)st.st_mtim.tv_sec;
    long long mtime_nsec = (long long)st.st_mtim.tv_nsec;
#endif
    snprintf(g_stat_sig_buf, sizeof(g_stat_sig_buf), "%s|%lld|%lld|%lld",
             rp, (long long)st.st_size, mtime_sec, mtime_nsec);
    return g_stat_sig_buf;
}

int mochi_write_file_raw(const char *path, const char *data, size_t len) {
    if (!path) return -1;
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return -1;
    size_t off = 0;
    while (off < len) {
        ssize_t w = write(fd, data + off, len - off);
        if (w < 0) {
            if (errno == EINTR) continue;
            close(fd);
            return -1;
        }
        off += (size_t)w;
    }
    return close(fd) == 0 ? 0 : -1;
}

int mochi_clone_file(const char *src, const char *dst) {
    if (!src || !dst) return -1;
#if defined(__APPLE__)
    if (clonefile(src, dst, 0) == 0) return 0;
    if (errno == EEXIST) {
        if (unlink(dst) == 0 && clonefile(src, dst, 0) == 0) return 0;
    }
#endif
    int in_fd = open(src, O_RDONLY);
    if (in_fd < 0) return -1;
    struct stat st;
    if (fstat(in_fd, &st) != 0) {
        close(in_fd);
        return -1;
    }
    int out_fd = open(dst, O_WRONLY | O_CREAT | O_TRUNC, st.st_mode & 0777);
    if (out_fd < 0) {
        close(in_fd);
        return -1;
    }
    char buf[65536];
    for (;;) {
        ssize_t r = read(in_fd, buf, sizeof(buf));
        if (r < 0) {
            if (errno == EINTR) continue;
            close(in_fd);
            close(out_fd);
            return -1;
        }
        if (r == 0) break;
        size_t off = 0;
        while (off < (size_t)r) {
            ssize_t w = write(out_fd, buf + off, (size_t)r - off);
            if (w < 0) {
                if (errno == EINTR) continue;
                close(in_fd);
                close(out_fd);
                return -1;
            }
            off += (size_t)w;
        }
    }
    close(in_fd);
    return close(out_fd) == 0 ? 0 : -1;
}

int mochi_check_wasm_magic(const char *path) {
    if (!path) return -1;
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    unsigned char hdr[8];
    ssize_t n = read(fd, hdr, sizeof(hdr));
    close(fd);
    if (n < 8) return 0;
    return (hdr[0] == 0x00 && hdr[1] == 'a' && hdr[2] == 's' && hdr[3] == 'm') ? 1 : 0;
}

typedef struct mochi_write_item {
    char *path;
    char *data;
    size_t len;
} mochi_write_item_t;

static mochi_write_item_t *g_write_items = NULL;
static size_t g_write_count = 0;
static size_t g_write_cap = 0;
static size_t g_write_next = 0;
static volatile int g_write_err = 0;

void mochi_write_files_batch_reset(void) {
    for (size_t i = 0; i < g_write_count; i++) {
        free(g_write_items[i].path);
        free(g_write_items[i].data);
    }
    g_write_count = 0;
    g_write_next = 0;
    g_write_err = 0;
}

int mochi_write_files_batch_add(const char *path, const char *data, size_t len) {
    if (!path) return -1;
    if (g_write_count == g_write_cap) {
        size_t next_cap = g_write_cap ? g_write_cap * 2 : 128;
        mochi_write_item_t *next = (mochi_write_item_t *)realloc(g_write_items, next_cap * sizeof(mochi_write_item_t));
        if (!next) return -1;
        g_write_items = next;
        g_write_cap = next_cap;
    }
    size_t plen = strlen(path);
    char *pc = (char *)malloc(plen + 1);
    if (!pc) return -1;
    memcpy(pc, path, plen + 1);
    char *dc = (char *)malloc(len + 1);
    if (!dc) { free(pc); return -1; }
    if (data && len > 0) memcpy(dc, data, len);
    dc[len] = '\0';
    g_write_items[g_write_count].path = pc;
    g_write_items[g_write_count].data = dc;
    g_write_items[g_write_count].len = len;
    g_write_count++;
    return 0;
}

static void *mochi_write_worker(void *arg) {
    (void)arg;
    for (;;) {
        size_t idx = __sync_fetch_and_add(&g_write_next, 1);
        if (idx >= g_write_count) break;
        if (mochi_write_file_raw(g_write_items[idx].path, g_write_items[idx].data, g_write_items[idx].len) != 0) {
            g_write_err = -1;
        }
    }
    return NULL;
}

int mochi_write_files_batch_run(int max_threads) {
    if (g_write_count == 0) return 0;
    g_write_next = 0;
    g_write_err = 0;
    int nt = max_threads;
    if (nt < 1) nt = 1;
    if (nt > 16) nt = 16;
    if (g_write_count < 8 || nt == 1) {
        for (size_t i = 0; i < g_write_count; i++) {
            if (mochi_write_file_raw(g_write_items[i].path, g_write_items[i].data, g_write_items[i].len) != 0) {
                return -1;
            }
        }
        return 0;
    }
    if ((size_t)nt > g_write_count) nt = (int)g_write_count;
    pthread_t threads[16];
    int started = 0;
    for (int i = 0; i < nt - 1; i++) {
        if (pthread_create(&threads[i], NULL, mochi_write_worker, NULL) == 0) {
            started++;
        }
    }
    mochi_write_worker(NULL);
    for (int i = 0; i < started; i++) {
        pthread_join(threads[i], NULL);
    }
    return g_write_err;
}

/* ---- Parallel file reader (pthreads) ---- */

typedef struct mochi_read_item {
    char *path;
    char *data;
    size_t len;
    int err;
} mochi_read_item_t;

static mochi_read_item_t *g_read_items = NULL;
static size_t g_read_count = 0;
static size_t g_read_cap = 0;
static size_t g_read_next = 0;

void mochi_read_files_batch_reset(void) {
    for (size_t i = 0; i < g_read_count; i++) {
        free(g_read_items[i].path);
        free(g_read_items[i].data);
    }
    g_read_count = 0;
    g_read_next = 0;
}

int mochi_read_files_batch_add(const char *path) {
    if (!path) return -1;
    if (g_read_count == g_read_cap) {
        size_t next_cap = g_read_cap ? g_read_cap * 2 : 256;
        mochi_read_item_t *next = (mochi_read_item_t *)realloc(g_read_items, next_cap * sizeof(mochi_read_item_t));
        if (!next) return -1;
        g_read_items = next;
        g_read_cap = next_cap;
    }
    size_t plen = strlen(path);
    char *pc = (char *)malloc(plen + 1);
    if (!pc) return -1;
    memcpy(pc, path, plen + 1);
    g_read_items[g_read_count].path = pc;
    g_read_items[g_read_count].data = NULL;
    g_read_items[g_read_count].len = 0;
    g_read_items[g_read_count].err = 0;
    g_read_count++;
    return (int)(g_read_count - 1);
}

static void *mochi_read_worker(void *arg) {
    (void)arg;
    for (;;) {
        size_t idx = __sync_fetch_and_add(&g_read_next, 1);
        if (idx >= g_read_count) break;
        int fd = open(g_read_items[idx].path, O_RDONLY);
        if (fd < 0) { g_read_items[idx].err = -1; continue; }
        struct stat st;
        if (fstat(fd, &st) != 0) { close(fd); g_read_items[idx].err = -1; continue; }
        size_t sz = (size_t)st.st_size;
        char *buf = (char *)malloc(sz + 1);
        if (!buf) { close(fd); g_read_items[idx].err = -1; continue; }
        size_t off = 0;
        while (off < sz) {
            ssize_t r = read(fd, buf + off, sz - off);
            if (r < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (r == 0) break;
            off += (size_t)r;
        }
        close(fd);
        buf[off] = '\0';
        g_read_items[idx].data = buf;
        g_read_items[idx].len = off;
    }
    return NULL;
}

int mochi_read_files_batch_run(int max_threads) {
    if (g_read_count == 0) return 0;
    g_read_next = 0;
    int nt = max_threads;
    if (nt < 1) nt = 1;
    if (nt > 8) nt = 8;
    if (g_read_count < 8 || nt == 1) {
        mochi_read_worker(NULL);
        return 0;
    }
    if ((size_t)nt > g_read_count) nt = (int)g_read_count;
    pthread_t threads[8];
    int started = 0;
    for (int i = 0; i < nt - 1; i++) {
        if (pthread_create(&threads[i], NULL, mochi_read_worker, NULL) == 0) started++;
    }
    mochi_read_worker(NULL);
    for (int i = 0; i < started; i++) pthread_join(threads[i], NULL);
    return 0;
}

const char *mochi_read_files_batch_get(int idx) {
    if (idx < 0 || (size_t)idx >= g_read_count || g_read_items[idx].err || !g_read_items[idx].data) return "";
    return g_read_items[idx].data;
}

int mochi_read_files_batch_ok(int idx) {
    if (idx < 0 || (size_t)idx >= g_read_count) return 0;
    return g_read_items[idx].err == 0 && g_read_items[idx].data != NULL ? 1 : 0;
}

/* ---- Fork / shared-memory pool helpers ---- */

#include <sys/mman.h>

int mochi_fork_proc(void) {
    fflush(NULL);
    return (int)fork();
}

void mochi_child_exit(int code) {
    _exit(code);
}

int mochi_wait_proc(int pid) {
    int status = 0;
    pid_t wp;
    do { wp = waitpid((pid_t)pid, &status, 0); } while (wp < 0 && errno == EINTR);
    if (wp < 0) return -1;
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    return -1;
}

void *mochi_shm_alloc(size_t bytes) {
    void *p = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    return (p == MAP_FAILED) ? NULL : p;
}

void mochi_shm_free(void *ptr, size_t bytes) {
    if (ptr) munmap(ptr, bytes);
}

int mochi_shm_write_str(void *ptr, size_t cap, size_t offset, const char *data, size_t len) {
    if (!ptr || offset + len + 1 > cap) return -1;
    if (len > 0 && data) memcpy((char *)ptr + offset, data, len);
    ((char *)ptr)[offset + len] = '\0';
    return 0;
}

int mochi_shm_write_u32(void *ptr, size_t offset, uint32_t value) {
    if (!ptr) return -1;
    uint32_t v = value;
    memcpy((char *)ptr + offset, &v, 4);
    return 0;
}

int mochi_shm_read_u32(void *ptr, size_t offset) {
    if (!ptr) return 0;
    uint32_t v = 0;
    memcpy(&v, (const char *)ptr + offset, 4);
    return (int)v;
}

const char *mochi_shm_read_cstr(void *ptr, size_t offset) {
    if (!ptr) return "";
    return (const char *)ptr + offset;
}
