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
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
#define MOCHI_TLS _Thread_local
#else
#define MOCHI_TLS
#endif

static MOCHI_TLS int g_last_errno = 0;
static MOCHI_TLS char g_addr_ip_buf[INET6_ADDRSTRLEN];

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
