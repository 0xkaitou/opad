/*
 * opad-pty-mux: Zero-dependency static C11 binary PTY & exec-pipe multiplexer for OPad On-Device Linux.
 * SPDX-License-Identifier: MIT
 * Copyright (c) 2026 OPad Contributors
 *
 * Wire protocol: 9-byte big-endian header `>BII` (type: u8, sid: u32, len: u32) + payload[len].
 *   1 = AUTH, 2 = OPEN, 3 = DATA, 4 = RESIZE, 5 = CLOSE, 6 = EXIT,
 *   7 = SYNC_FILE, 8 = SYNC_SSH, 9 = SYNC_MANAGED, 10 = EXEC_PIPE, 11 = STDERR.
 */

#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#else
#define _GNU_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

enum {
    T_AUTH         = 1,
    T_OPEN         = 2,
    T_DATA         = 3,
    T_RESIZE       = 4,
    T_CLOSE        = 5,
    T_EXIT         = 6,
    T_SYNC_FILE    = 7,
    T_SYNC_SSH     = 8,
    T_SYNC_MANAGED = 9,
    T_EXEC_PIPE    = 10,
    T_STDERR       = 11,
};

#define MAX_SESSIONS       64
#define MAX_REAPED         256
#define STREAM_CHUNK_SIZE  16384
#define MAX_FRAME_PAYLOAD  (16U * 1024U * 1024U)
#define SSH_BEGIN_MARKER   "# BEGIN OPAD MANAGED HOSTS"
#define SSH_END_MARKER     "# END OPAD MANAGED HOSTS"

typedef struct {
    bool     active;
    bool     is_pipe;
    uint32_t sid;
    pid_t    pid;
    int      master_fd;  /* PTY master fd if !is_pipe */
    int      out_fd;     /* pipe stdout fd if is_pipe */
    int      err_fd;     /* pipe stderr fd if is_pipe */
} Session;

typedef struct {
    pid_t pid;
    int   code;
} ReapedEntry;

static Session     g_sessions[MAX_SESSIONS];
static ReapedEntry g_reaped[MAX_REAPED];
static size_t      g_reaped_count = 0;

/* ---------- Big-Endian Helpers ---------- */

static inline uint16_t read_be16(const uint8_t *p) {
    return (uint16_t)(((uint16_t)p[0] << 8) | (uint16_t)p[1]);
}

static inline uint32_t read_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8)  | (uint32_t)p[3];
}

static inline void write_be32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)((v >> 24) & 0xFFU);
    p[1] = (uint8_t)((v >> 16) & 0xFFU);
    p[2] = (uint8_t)((v >> 8)  & 0xFFU);
    p[3] = (uint8_t)(v & 0xFFU);
}

static int status_to_exitcode(int wstatus) {
    if (WIFEXITED(wstatus)) return WEXITSTATUS(wstatus);
    if (WIFSIGNALED(wstatus)) return -WTERMSIG(wstatus);
    return 0;
}

static void record_reaped(pid_t pid, int code) {
    if (pid <= 0) return;
    if (g_reaped_count >= MAX_REAPED) {
        memmove(&g_reaped[0], &g_reaped[MAX_REAPED / 2],
                (MAX_REAPED - MAX_REAPED / 2) * sizeof(ReapedEntry));
        g_reaped_count -= MAX_REAPED / 2;
    }
    g_reaped[g_reaped_count].pid = pid;
    g_reaped[g_reaped_count].code = code;
    g_reaped_count++;
}

static bool pop_reaped(pid_t pid, int *out_code) {
    for (size_t i = 0; i < g_reaped_count; i++) {
        if (g_reaped[i].pid == pid) {
            if (out_code) *out_code = g_reaped[i].code;
            g_reaped[i] = g_reaped[g_reaped_count - 1];
            g_reaped_count--;
            return true;
        }
    }
    return false;
}

static void reap_children(void) {
    for (;;) {
        int st = 0;
        pid_t p = waitpid(-1, &st, WNOHANG);
        if (p <= 0) break;
        record_reaped(p, status_to_exitcode(st));
    }
}

/* ---------- Socket & FD Helpers ---------- */

static void set_cloexec(int fd) {
    int flags = fcntl(fd, F_GETFD);
    if (flags >= 0) fcntl(fd, F_SETFD, flags | FD_CLOEXEC);
}

static void set_nonblock(int fd) {
    int flags = fcntl(fd, F_GETFL);
    if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

static void set_winsz(int fd, uint16_t cols, uint16_t rows) {
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = cols > 0 ? cols : 80;
    ws.ws_row = rows > 0 ? rows : 24;
    (void)ioctl(fd, TIOCSWINSZ, &ws);
}

static int send_all(int fd, const uint8_t *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = send(fd, buf + off, len - off, 0);
        if (n > 0) {
            off += (size_t)n;
        } else if (n == 0) {
            return -1;
        } else if (errno == EINTR) {
            continue;
        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
            struct pollfd pfd = { .fd = fd, .events = POLLOUT };
            int rc = poll(&pfd, 1, 1000);
            if (rc < 0 && errno != EINTR) return -1;
        } else {
            return -1;
        }
    }
    return 0;
}

static int write_fd_all(int fd, const uint8_t *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, buf + off, len - off);
        if (n > 0) {
            off += (size_t)n;
        } else if (n == 0) {
            return -1;
        } else if (errno == EINTR) {
            continue;
        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
            struct pollfd pfd = { .fd = fd, .events = POLLOUT };
            int rc = poll(&pfd, 1, 100);
            if (rc < 0 && errno != EINTR) return -1;
        } else {
            return -1;
        }
    }
    return 0;
}

static int send_frame(int sock, uint8_t typ, uint32_t sid, const uint8_t *payload, uint32_t plen) {
    uint8_t hdr[9];
    hdr[0] = typ;
    write_be32(&hdr[1], sid);
    write_be32(&hdr[5], plen);
    if (send_all(sock, hdr, sizeof(hdr)) < 0) return -1;
    if (plen > 0 && payload) {
        if (send_all(sock, payload, plen) < 0) return -1;
    }
    return 0;
}

static void send_exit_frame(int sock, uint32_t sid, int code) {
    uint8_t buf[4];
    write_be32(buf, (uint32_t)(int32_t)code);
    (void)send_frame(sock, T_EXIT, sid, buf, 4);
}

/* ---------- Filesystem & Managed Block Sync ---------- */

static const char *default_home(void) {
    const char *env = getenv("OPAD_MUX_HOME");
    return (env && env[0] == '/') ? env : "/root";
}

static const char *default_shell(void) {
    const char *env = getenv("OPAD_MUX_SHELL");
    if (env && env[0] == '/' && access(env, X_OK) == 0) return env;
    if (access("/bin/bash", X_OK) == 0) return "/bin/bash";
    return "/bin/sh";
}

static int mkdir_p(const char *dir, mode_t mode) {
    if (!dir || !dir[0]) return 0;
    char tmp[PATH_MAX];
    size_t len = strlen(dir);
    if (len >= sizeof(tmp)) return -1;
    memcpy(tmp, dir, len + 1);
    while (len > 1 && tmp[len - 1] == '/') tmp[--len] = '\0';
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            if (mkdir(tmp, mode) < 0 && errno != EEXIST) return -1;
            *p = '/';
        }
    }
    if (mkdir(tmp, mode) < 0 && errno != EEXIST) return -1;
    return 0;
}

static int ensure_parent_dir(const char *path, mode_t dir_mode) {
    const char *slash = strrchr(path, '/');
    if (!slash || slash == path) return 0;
    size_t plen = (size_t)(slash - path);
    if (plen >= PATH_MAX) return -1;
    char parent[PATH_MAX];
    memcpy(parent, path, plen);
    parent[plen] = '\0';
    if (mkdir_p(parent, dir_mode) < 0) return -1;
    if (strcmp(parent, "/root/.ssh") == 0 ||
        (plen >= 5 && strcmp(parent + plen - 5, "/.ssh") == 0)) {
        (void)chmod(parent, 0700);
    }
    return 0;
}

static int atomic_write_file(const char *path, const uint8_t *data, size_t len, mode_t mode) {
    if (!path || path[0] != '/') return -1;
    if (ensure_parent_dir(path, 0755) < 0) return -1;
    char tmp[PATH_MAX];
    int n = snprintf(tmp, sizeof(tmp), "%s.opad.tmp", path);
    if (n < 0 || (size_t)n >= sizeof(tmp)) return -1;
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, mode);
    if (fd < 0) return -1;
    int wrc = write_fd_all(fd, data, len);
    int crc = close(fd);
    if (wrc < 0 || crc < 0) {
        unlink(tmp);
        return -1;
    }
    (void)chmod(tmp, mode);
    if (rename(tmp, path) < 0) {
        unlink(tmp);
        return -1;
    }
    return 0;
}

static char *read_entire_file(const char *path, size_t *out_len) {
    if (out_len) *out_len = 0;
    int fd = open(path, O_RDONLY);
    if (fd < 0) return NULL;
    struct stat st;
    if (fstat(fd, &st) < 0 || st.st_size < 0 || st.st_size > (off_t)MAX_FRAME_PAYLOAD) {
        close(fd);
        return NULL;
    }
    size_t sz = (size_t)st.st_size;
    char *buf = (char *)malloc(sz + 1);
    if (!buf) {
        close(fd);
        return NULL;
    }
    size_t off = 0;
    while (off < sz) {
        ssize_t n = read(fd, buf + off, sz - off);
        if (n > 0) off += (size_t)n;
        else if (n < 0 && errno == EINTR) continue;
        else break;
    }
    close(fd);
    buf[off] = '\0';
    if (out_len) *out_len = off;
    return buf;
}

static void ensure_profile_sources(const char *script_path) {
    const char *home = default_home();
    char p1[PATH_MAX], p2[PATH_MAX];
    snprintf(p1, sizeof(p1), "%s/.profile", home);
    snprintf(p2, sizeof(p2), "%s/.bashrc", home);
    const char *targets[2] = { p1, p2 };
    char rp_seen[PATH_MAX] = {0};

    char line[PATH_MAX + 32];
    int llen = snprintf(line, sizeof(line), "[ -r %s ] && . %s\n", script_path, script_path);
    if (llen <= 0 || (size_t)llen >= sizeof(line)) return;

    for (int i = 0; i < 2; i++) {
        char rp[PATH_MAX];
        const char *canon = realpath(targets[i], rp) ? rp : targets[i];
        if (i == 1 && rp_seen[0] && strcmp(rp_seen, canon) == 0) continue;
        if (i == 0) {
            snprintf(rp_seen, sizeof(rp_seen), "%s", canon);
        }
        size_t cur_len = 0;
        char *cur = read_entire_file(targets[i], &cur_len);
        if (cur && strstr(cur, script_path) != NULL) {
            free(cur);
            continue;
        }
        int fd = open(targets[i], O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd >= 0) {
            if (cur && cur_len > 0 && cur[cur_len - 1] != '\n') {
                (void)write_fd_all(fd, (const uint8_t *)"\n", 1);
            }
            (void)write_fd_all(fd, (const uint8_t *)line, (size_t)llen);
            close(fd);
        }
        free(cur);
    }
}

static void sync_file(const uint8_t *payload, uint32_t plen) {
    if (plen < 4) return;
    uint16_t path_len = read_be16(&payload[0]);
    uint16_t mode = read_be16(&payload[2]);
    if (plen < 4U + path_len || path_len == 0 || path_len >= PATH_MAX) return;
    char path[PATH_MAX];
    memcpy(path, payload + 4, path_len);
    path[path_len] = '\0';
    if (path[0] != '/') return;
    const uint8_t *content = payload + 4 + path_len;
    size_t clen = plen - 4 - path_len;
    if (atomic_write_file(path, content, clen, (mode_t)mode) == 0) {
        const char *pfx = "/etc/profile.d/";
        size_t pfx_len = strlen(pfx);
        if (path_len > pfx_len + 3 &&
            strncmp(path, pfx, pfx_len) == 0 &&
            strcmp(path + path_len - 3, ".sh") == 0) {
            ensure_profile_sources(path);
        }
    }
}

static void write_managed_block(const char *path, mode_t mode,
                                const char *begin_m, const char *end_m,
                                const char *block, size_t block_len) {
    if (!path || path[0] != '/' || !begin_m || !begin_m[0] || !end_m || !end_m[0]) return;
    /* Strip leading/trailing '\n' from block */
    while (block_len > 0 && *block == '\n') { block++; block_len--; }
    while (block_len > 0 && block[block_len - 1] == '\n') { block_len--; }

    size_t ex_len = 0;
    char *existing = read_entire_file(path, &ex_len);
    size_t bmlen = strlen(begin_m);
    size_t emlen = strlen(end_m);

    char *p0 = existing ? strstr(existing, begin_m) : NULL;
    char *p1 = p0 ? strstr(p0 + bmlen, end_m) : NULL;

    size_t cap = ex_len + block_len + 16;
    char *out = (char *)malloc(cap);
    if (!out) {
        free(existing);
        return;
    }
    size_t out_len = 0;

    if (p0 && p1) {
        size_t head_len = (size_t)(p0 - existing);
        const char *tail = p1 + emlen;
        size_t tail_len = ex_len - (size_t)(tail - existing);
        memcpy(out + out_len, existing, head_len); out_len += head_len;
        memcpy(out + out_len, block, block_len);   out_len += block_len;
        memcpy(out + out_len, tail, tail_len);     out_len += tail_len;
        if (out_len == 0 || out[out_len - 1] != '\n') out[out_len++] = '\n';
    } else {
        /* Trim trailing whitespace from existing to match Python existing.strip() / rstrip() */
        size_t trimmed = ex_len;
        while (trimmed > 0 && (existing[trimmed - 1] == ' ' || existing[trimmed - 1] == '\t' ||
                               existing[trimmed - 1] == '\r' || existing[trimmed - 1] == '\n')) {
            trimmed--;
        }
        bool has_non_ws = false;
        for (size_t i = 0; i < trimmed; i++) {
            char c = existing[i];
            if (c != ' ' && c != '\t' && c != '\r' && c != '\n') { has_non_ws = true; break; }
        }
        if (has_non_ws) {
            memcpy(out + out_len, existing, trimmed); out_len += trimmed;
            out[out_len++] = '\n';
            out[out_len++] = '\n';
            memcpy(out + out_len, block, block_len);  out_len += block_len;
            out[out_len++] = '\n';
        } else {
            memcpy(out + out_len, block, block_len);  out_len += block_len;
            out[out_len++] = '\n';
        }
    }

    (void)atomic_write_file(path, (const uint8_t *)out, out_len, mode);
    free(out);
    free(existing);
}

static void sync_managed_ssh(const uint8_t *payload, uint32_t plen) {
    const char *override = getenv("OPAD_MUX_SSH_CONFIG");
    char path[PATH_MAX];
    if (override && override[0] == '/') {
        snprintf(path, sizeof(path), "%s", override);
    } else {
        snprintf(path, sizeof(path), "%s/.ssh/config", default_home());
    }
    write_managed_block(path, 0600, SSH_BEGIN_MARKER, SSH_END_MARKER,
                        (const char *)payload, plen);
}

static void sync_managed_file(const uint8_t *payload, uint32_t plen) {
    if (plen < 8) return;
    uint16_t path_len = read_be16(&payload[0]);
    uint16_t mode     = read_be16(&payload[2]);
    uint16_t blen     = read_be16(&payload[4]);
    uint16_t elen     = read_be16(&payload[6]);
    uint32_t off = 8;
    if (plen < off + (uint32_t)path_len + (uint32_t)blen + (uint32_t)elen) return;
    if (path_len == 0 || path_len >= PATH_MAX || blen == 0 || blen >= 512 || elen == 0 || elen >= 512) return;

    char path[PATH_MAX], begin_m[512], end_m[512];
    memcpy(path, payload + off, path_len); path[path_len] = '\0'; off += path_len;
    memcpy(begin_m, payload + off, blen);  begin_m[blen] = '\0';  off += blen;
    memcpy(end_m, payload + off, elen);    end_m[elen] = '\0';    off += elen;
    const char *block = (const char *)(payload + off);
    size_t block_len = plen - off;
    write_managed_block(path, (mode_t)mode, begin_m, end_m, block, block_len);
}

/* ---------- Async Codex Direct-Tools Catalog Pre-Warm ---------- */

/* Strips `"tool_mode": "..."` JSON key-value pairs cleanly without Python or jq. */
static char *strip_tool_mode_json(const char *src, size_t len, size_t *out_len) {
    char *dst = (char *)malloc(len + 1);
    if (!dst) return NULL;
    size_t i = 0, o = 0;
    const char *needle = "\"tool_mode\"";
    size_t nlen = strlen(needle);
    while (i < len) {
        if (i + nlen <= len && memcmp(src + i, needle, nlen) == 0) {
            size_t j = i + nlen;
            while (j < len && (src[j] == ' ' || src[j] == '\t' || src[j] == '\r' || src[j] == '\n')) j++;
            if (j < len && src[j] == ':') {
                j++;
                while (j < len && (src[j] == ' ' || src[j] == '\t' || src[j] == '\r' || src[j] == '\n')) j++;
                if (j < len && src[j] == '"') {
                    j++;
                    while (j < len) {
                        if (src[j] == '\\' && j + 1 < len) { j += 2; continue; }
                        if (src[j] == '"') { j++; break; }
                        j++;
                    }
                } else {
                    while (j < len && src[j] != ',' && src[j] != '}' && src[j] != ']') j++;
                }
                while (j < len && (src[j] == ' ' || src[j] == '\t' || src[j] == '\r' || src[j] == '\n')) j++;
                if (j < len && src[j] == ',') {
                    j++;
                } else {
                    /* Trim preceding comma if this was the last key in an object */
                    size_t back = o;
                    while (back > 0 && (dst[back - 1] == ' ' || dst[back - 1] == '\t' ||
                                        dst[back - 1] == '\r' || dst[back - 1] == '\n')) back--;
                    if (back > 0 && dst[back - 1] == ',') o = back - 1;
                }
                i = j;
                continue;
            }
        }
        dst[o++] = src[i++];
    }
    dst[o] = '\0';
    if (out_len) *out_len = o;
    return dst;
}

static void maybe_prewarm_codex_catalog(void) {
    const char *bin_path = "/usr/local/bin/codex";
    const char *host_bin = "/usr/local/bin/codex-code-mode-host";
    const char *out_path = "/root/.codex/models-direct.json";

    struct stat st_bin, st_out;
    if (access(host_bin, X_OK) == 0) return;
    if (stat(bin_path, &st_bin) != 0) return;
    if (stat(out_path, &st_out) == 0 && st_out.st_size > 0 && st_out.st_mtime >= st_bin.st_mtime) {
        return;
    }

    pid_t pid = fork();
    if (pid != 0) return;

    /* Background child: run `codex debug models`, strip `tool_mode`, write atomically */
    int pfd[2];
    if (pipe(pfd) < 0) _exit(0);
    pid_t cpid = fork();
    if (cpid < 0) _exit(0);
    if (cpid == 0) {
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDERR_FILENO);
            close(devnull);
        }
        dup2(pfd[1], STDOUT_FILENO);
        close(pfd[0]);
        close(pfd[1]);
        setenv("CODEX_HOME", "/root/.codex", 1);
        execl(bin_path, bin_path, "debug", "models", (char *)NULL);
        _exit(127);
    }
    close(pfd[1]);
    size_t cap = 65536, len = 0;
    char *buf = (char *)malloc(cap);
    if (buf) {
        for (;;) {
            if (len + 4096 > cap) {
                if (cap >= 4U * 1024U * 1024U) break;
                cap *= 2;
                char *nb = (char *)realloc(buf, cap);
                if (!nb) break;
                buf = nb;
            }
            ssize_t n = read(pfd[0], buf + len, cap - len - 1);
            if (n > 0) len += (size_t)n;
            else if (n < 0 && errno == EINTR) continue;
            else break;
        }
        buf[len] = '\0';
    }
    close(pfd[0]);
    int st = 0;
    (void)waitpid(cpid, &st, 0);
    if (buf && WIFEXITED(st) && WEXITSTATUS(st) == 0) {
        char *brace = strchr(buf, '{');
        if (brace) {
            size_t jlen = 0;
            char *clean = strip_tool_mode_json(brace, len - (size_t)(brace - buf), &jlen);
            if (clean && jlen > 2) {
                (void)atomic_write_file(out_path, (const uint8_t *)clean, jlen, 0644);
            }
            free(clean);
        }
    }
    free(buf);
    _exit(0);
}

/* ---------- Session & Pipe Lifecycle ---------- */

static Session *find_session(uint32_t sid) {
    for (int i = 0; i < MAX_SESSIONS; i++) {
        if (g_sessions[i].active && g_sessions[i].sid == sid) return &g_sessions[i];
    }
    return NULL;
}

static Session *alloc_session(void) {
    for (int i = 0; i < MAX_SESSIONS; i++) {
        if (!g_sessions[i].active) {
            memset(&g_sessions[i], 0, sizeof(Session));
            g_sessions[i].master_fd = -1;
            g_sessions[i].out_fd = -1;
            g_sessions[i].err_fd = -1;
            return &g_sessions[i];
        }
    }
    return NULL;
}

static void setup_child_env(void) {
    const char *home = default_home();
    const char *shell = default_shell();
    setenv("HOME", home, 1);
    setenv("USER", "root", 1);
    setenv("SHELL", shell, 1);
    setenv("TERM", "xterm-256color", 1);
    setenv("COLORTERM", "truecolor", 1);
    setenv("CODEX_HOME", "/root/.codex", 1);
    setenv("SSL_CERT_FILE", "/etc/ssl/certs/ca-certificates.crt", 1);
    setenv("OPAD_URL", "http://10.0.2.2:8491", 1);
    setenv("OPAD_BANNER_SHOWN", "1", 1);
    if (!getenv("OPAD_MUX_KEEP_PATH")) {
        setenv("PATH", "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", 1);
    }
}

static void close_session(int sock, Session *s, bool notify_exit) {
    if (!s || !s->active) return;
    uint32_t sid = s->sid;
    pid_t pid = s->pid;
    bool is_pipe = s->is_pipe;

    if (s->master_fd >= 0) { close(s->master_fd); s->master_fd = -1; }
    if (s->out_fd >= 0)    { close(s->out_fd);    s->out_fd = -1; }
    if (s->err_fd >= 0)    { close(s->err_fd);    s->err_fd = -1; }
    s->active = false;

    int code = 0;
    bool have_code = pop_reaped(pid, &code);

    if (is_pipe) {
        bool terminate = !notify_exit;
        if (terminate && !have_code && pid > 0) {
            (void)kill(-pid, SIGTERM);
        }
        if (!have_code && pid > 0) {
            /* Brief bounded wait up to 300ms for child exit status */
            for (int tries = 0; tries < 30; tries++) {
                int st = 0;
                pid_t w = waitpid(pid, &st, WNOHANG);
                if (w == pid) {
                    code = status_to_exitcode(st);
                    have_code = true;
                    break;
                }
                if (w < 0 && errno == ECHILD) {
                    have_code = pop_reaped(pid, &code);
                    break;
                }
                struct timespec ts = { .tv_sec = 0, .tv_nsec = 10 * 1000 * 1000 };
                nanosleep(&ts, NULL);
            }
            if (!have_code && terminate) {
                (void)kill(-pid, SIGKILL);
                int st = 0;
                if (waitpid(pid, &st, 0) == pid) {
                    code = status_to_exitcode(st);
                } else {
                    code = -15;
                }
                have_code = true;
            }
        }
        if (notify_exit) {
            send_exit_frame(sock, sid, code);
        }
    } else {
        if (!notify_exit && pid > 0) {
            (void)kill(-pid, SIGHUP);
        }
        if (!have_code && pid > 0) {
            int max_tries = notify_exit ? 20 : 1;
            for (int tries = 0; tries < max_tries; tries++) {
                int st = 0;
                pid_t w = waitpid(pid, &st, WNOHANG);
                if (w == pid) {
                    code = status_to_exitcode(st);
                    have_code = true;
                    break;
                }
                if (w < 0 && errno == ECHILD) {
                    have_code = pop_reaped(pid, &code);
                    break;
                }
                if (tries + 1 < max_tries) {
                    struct timespec ts = { .tv_sec = 0, .tv_nsec = 5 * 1000 * 1000 };
                    nanosleep(&ts, NULL);
                }
            }
        }
        if (notify_exit) {
            send_exit_frame(sock, sid, code);
        }
    }
}

static void open_pty_session(int sock, uint32_t sid, uint16_t cols, uint16_t rows) {
    Session *existing = find_session(sid);
    if (existing) close_session(sock, existing, false);

    int mfd = posix_openpt(O_RDWR | O_NOCTTY);
    if (mfd < 0) return;
    if (grantpt(mfd) < 0 || unlockpt(mfd) < 0) {
        close(mfd);
        return;
    }
    char slave_name[128];
    if (ptsname_r(mfd, slave_name, sizeof(slave_name)) != 0) {
        close(mfd);
        return;
    }
    set_cloexec(mfd);
    set_winsz(mfd, cols, rows);

    Session *slot = alloc_session();
    if (!slot) {
        close(mfd);
        return;
    }

    pid_t pid = fork();
    if (pid < 0) {
        close(mfd);
        return;
    }
    if (pid == 0) {
        signal(SIGPIPE, SIG_DFL);
        setsid();
        int sfd = open(slave_name, O_RDWR);
        if (sfd < 0) _exit(127);
        (void)ioctl(sfd, TIOCSCTTY, 0);
        struct winsize cur_ws;
        memset(&cur_ws, 0, sizeof(cur_ws));
        if (ioctl(sfd, TIOCGWINSZ, &cur_ws) != 0 || (cur_ws.ws_col == 0 && cur_ws.ws_row == 0)) {
            set_winsz(sfd, cols, rows);
        }
        dup2(sfd, STDIN_FILENO);
        dup2(sfd, STDOUT_FILENO);
        dup2(sfd, STDERR_FILENO);
        if (sfd > 2) close(sfd);
        close(mfd);
        setup_child_env();
        (void)chdir(default_home());
        const char *shell = default_shell();
        execl(shell, shell, "-l", (char *)NULL);
        _exit(127);
    }

    set_nonblock(mfd);
    slot->active = true;
    slot->is_pipe = false;
    slot->sid = sid;
    slot->pid = pid;
    slot->master_fd = mfd;
}

static void exec_pipe_session(int sock, uint32_t sid, const uint8_t *payload, uint32_t plen) {
    Session *existing = find_session(sid);
    if (existing) close_session(sock, existing, false);

    if (plen < 2) {
        send_exit_frame(sock, sid, 2);
        return;
    }
    uint16_t clen = read_be16(&payload[0]);
    if (plen < 2U + clen) {
        send_exit_frame(sock, sid, 2);
        return;
    }

    char cwd[PATH_MAX];
    size_t copy_cwd = clen < PATH_MAX - 1 ? clen : PATH_MAX - 1;
    memcpy(cwd, payload + 2, copy_cwd);
    cwd[copy_cwd] = '\0';
    /* Trim whitespace from cwd */
    char *cwd_p = cwd;
    while (*cwd_p == ' ' || *cwd_p == '\t' || *cwd_p == '\r' || *cwd_p == '\n') cwd_p++;
    size_t cwd_l = strlen(cwd_p);
    while (cwd_l > 0 && (cwd_p[cwd_l - 1] == ' ' || cwd_p[cwd_l - 1] == '\t' ||
                         cwd_p[cwd_l - 1] == '\r' || cwd_p[cwd_l - 1] == '\n')) {
        cwd_p[--cwd_l] = '\0';
    }
    struct stat st_dir;
    if (cwd_l == 0 || stat(cwd_p, &st_dir) != 0 || !S_ISDIR(st_dir.st_mode)) {
        snprintf(cwd, sizeof(cwd), "%s", default_home());
        cwd_p = cwd;
    }

    size_t cmd_len = plen - 2 - clen;
    char *cmd = (char *)malloc(cmd_len + 1);
    if (!cmd) {
        send_exit_frame(sock, sid, 127);
        return;
    }
    memcpy(cmd, payload + 2 + clen, cmd_len);
    cmd[cmd_len] = '\0';

    Session *slot = alloc_session();
    int out_p[2] = { -1, -1 };
    int err_p[2] = { -1, -1 };
    if (!slot || pipe(out_p) < 0 || pipe(err_p) < 0) {
        if (out_p[0] >= 0) close(out_p[0]);
        if (out_p[1] >= 0) close(out_p[1]);
        if (err_p[0] >= 0) close(err_p[0]);
        if (err_p[1] >= 0) close(err_p[1]);
        free(cmd);
        send_exit_frame(sock, sid, 127);
        return;
    }
    set_cloexec(out_p[0]); set_cloexec(out_p[1]);
    set_cloexec(err_p[0]); set_cloexec(err_p[1]);

    pid_t pid = fork();
    if (pid < 0) {
        close(out_p[0]); close(out_p[1]);
        close(err_p[0]); close(err_p[1]);
        free(cmd);
        send_exit_frame(sock, sid, 127);
        return;
    }
    if (pid == 0) {
        signal(SIGPIPE, SIG_DFL);
        setsid();
        int devnull = open("/dev/null", O_RDONLY);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            if (devnull > 2) close(devnull);
        }
        dup2(out_p[1], STDOUT_FILENO);
        dup2(err_p[1], STDERR_FILENO);
        close(out_p[0]); close(out_p[1]);
        close(err_p[0]); close(err_p[1]);
        setup_child_env();
        (void)chdir(cwd_p);
        const char *shell = default_shell();
        execl(shell, shell, "-c", cmd, (char *)NULL);
        _exit(127);
    }

    free(cmd);
    close(out_p[1]);
    close(err_p[1]);
    set_nonblock(out_p[0]);
    set_nonblock(err_p[0]);

    slot->active = true;
    slot->is_pipe = true;
    slot->sid = sid;
    slot->pid = pid;
    slot->out_fd = out_p[0];
    slot->err_fd = err_p[0];
}

/* ---------- TCP Connection ---------- */

static int connect_host(const char *host, const char *port_str) {
    int port_i = atoi(port_str);
    if (port_i <= 0 || port_i > 65535) return -1;
    uint16_t port_be = htons((uint16_t)port_i);

    struct sockaddr_storage ss;
    socklen_t slen = 0;
    int family = AF_INET;
    memset(&ss, 0, sizeof(ss));

    struct sockaddr_in *sin4 = (struct sockaddr_in *)&ss;
    if (inet_pton(AF_INET, host, &sin4->sin_addr) == 1) {
        sin4->sin_family = AF_INET;
        sin4->sin_port = port_be;
        slen = (socklen_t)sizeof(*sin4);
        family = AF_INET;
    } else {
        struct sockaddr_in6 *sin6 = (struct sockaddr_in6 *)&ss;
        if (inet_pton(AF_INET6, host, &sin6->sin6_addr) == 1) {
            sin6->sin6_family = AF_INET6;
            sin6->sin6_port = port_be;
            slen = (socklen_t)sizeof(*sin6);
            family = AF_INET6;
        } else {
            return -1;
        }
    }

    for (int attempt = 0; attempt < 100; attempt++) {
        int s = socket(family, SOCK_STREAM, 0);
        if (s >= 0) {
            int one = 1;
            (void)setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
            if (connect(s, (struct sockaddr *)&ss, slen) == 0) {
                set_cloexec(s);
                return s;
            }
            close(s);
        }
        struct timespec ts = { .tv_sec = 0, .tv_nsec = 50 * 1000 * 1000 };
        nanosleep(&ts, NULL);
    }
    return -1;
}

/* ---------- Main Event Loop ---------- */

int main(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: %s <host> <port> <token>\n", argv[0]);
        return 2;
    }
    signal(SIGPIPE, SIG_IGN);

    int sock = connect_host(argv[1], argv[2]);
    if (sock < 0) return 1;

    const char *token = argv[3];
    if (send_frame(sock, T_AUTH, 0, (const uint8_t *)token, (uint32_t)strlen(token)) < 0) {
        close(sock);
        return 1;
    }
    set_nonblock(sock);
    maybe_prewarm_codex_catalog();

    size_t rx_cap = 65536;
    size_t rx_len = 0;
    uint8_t *rx = (uint8_t *)malloc(rx_cap);
    if (!rx) {
        close(sock);
        return 1;
    }

    uint8_t io_buf[STREAM_CHUNK_SIZE];
    struct pollfd pfds[1 + MAX_SESSIONS * 2];
    int pfd_sess[1 + MAX_SESSIONS * 2];
    int pfd_kind[1 + MAX_SESSIONS * 2]; /* 0 = sock, 1 = pty, 2 = pipe_out, 3 = pipe_err */

    bool running = true;
    while (running) {
        reap_children();

        nfds_t nfds = 0;
        pfds[nfds].fd = sock;
        pfds[nfds].events = POLLIN;
        pfds[nfds].revents = 0;
        pfd_sess[nfds] = -1;
        pfd_kind[nfds] = 0;
        nfds++;

        for (int i = 0; i < MAX_SESSIONS; i++) {
            if (!g_sessions[i].active) continue;
            if (!g_sessions[i].is_pipe && g_sessions[i].master_fd >= 0) {
                pfds[nfds].fd = g_sessions[i].master_fd;
                pfds[nfds].events = POLLIN;
                pfds[nfds].revents = 0;
                pfd_sess[nfds] = i;
                pfd_kind[nfds] = 1;
                nfds++;
            } else if (g_sessions[i].is_pipe) {
                if (g_sessions[i].out_fd >= 0) {
                    pfds[nfds].fd = g_sessions[i].out_fd;
                    pfds[nfds].events = POLLIN;
                    pfds[nfds].revents = 0;
                    pfd_sess[nfds] = i;
                    pfd_kind[nfds] = 2;
                    nfds++;
                }
                if (g_sessions[i].err_fd >= 0) {
                    pfds[nfds].fd = g_sessions[i].err_fd;
                    pfds[nfds].events = POLLIN;
                    pfds[nfds].revents = 0;
                    pfd_sess[nfds] = i;
                    pfd_kind[nfds] = 3;
                    nfds++;
                }
            }
        }

        int ready = poll(pfds, nfds, 250);
        if (ready < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (ready == 0) continue;

        /* 1. Host -> Guest socket traffic */
        if (pfds[0].revents & (POLLIN | POLLERR | POLLHUP)) {
            for (;;) {
                if (rx_len + 65536 > rx_cap) {
                    size_t next_cap = rx_cap * 2;
                    if (next_cap > MAX_FRAME_PAYLOAD + 65536) {
                        running = false;
                        break;
                    }
                    uint8_t *nrx = (uint8_t *)realloc(rx, next_cap);
                    if (!nrx) { running = false; break; }
                    rx = nrx;
                    rx_cap = next_cap;
                }
                ssize_t n = recv(sock, rx + rx_len, 65536, 0);
                if (n > 0) {
                    rx_len += (size_t)n;
                } else if (n == 0) {
                    running = false;
                    break;
                } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
                    break;
                } else if (errno == EINTR) {
                    continue;
                } else {
                    running = false;
                    break;
                }
            }

            size_t consumed = 0;
            while (rx_len - consumed >= 9) {
                const uint8_t *hdr = rx + consumed;
                uint8_t  typ  = hdr[0];
                uint32_t sid  = read_be32(&hdr[1]);
                uint32_t plen = read_be32(&hdr[5]);
                if (plen > MAX_FRAME_PAYLOAD) {
                    running = false;
                    break;
                }
                if (rx_len - consumed < 9U + plen) break;
                const uint8_t *payload = hdr + 9;
                consumed += 9U + plen;

                switch (typ) {
                case T_OPEN: {
                    uint16_t cols = plen >= 4 ? read_be16(&payload[0]) : 80;
                    uint16_t rows = plen >= 4 ? read_be16(&payload[2]) : 24;
                    open_pty_session(sock, sid, cols, rows);
                    break;
                }
                case T_DATA: {
                    Session *s = find_session(sid);
                    if (s && !s->is_pipe && s->master_fd >= 0 && plen > 0) {
                        if (write_fd_all(s->master_fd, payload, plen) < 0) {
                            close_session(sock, s, true);
                        }
                    }
                    break;
                }
                case T_RESIZE: {
                    Session *s = find_session(sid);
                    if (s && !s->is_pipe && s->master_fd >= 0 && plen >= 4) {
                        uint16_t cols = read_be16(&payload[0]);
                        uint16_t rows = read_be16(&payload[2]);
                        set_winsz(s->master_fd, cols, rows);
                        if (s->pid > 0) (void)kill(-s->pid, SIGWINCH);
                    }
                    break;
                }
                case T_CLOSE: {
                    Session *s = find_session(sid);
                    if (s) close_session(sock, s, false);
                    break;
                }
                case T_SYNC_FILE:
                    sync_file(payload, plen);
                    break;
                case T_SYNC_SSH:
                    sync_managed_ssh(payload, plen);
                    break;
                case T_SYNC_MANAGED:
                    sync_managed_file(payload, plen);
                    break;
                case T_EXEC_PIPE:
                    exec_pipe_session(sock, sid, payload, plen);
                    break;
                default:
                    break;
                }
            }
            if (consumed > 0) {
                if (consumed < rx_len) {
                    memmove(rx, rx + consumed, rx_len - consumed);
                }
                rx_len -= consumed;
            }
        }

        /* 2. Guest PTY / exec-pipe -> Host socket traffic */
        for (nfds_t k = 1; k < nfds && running; k++) {
            if (!(pfds[k].revents & (POLLIN | POLLHUP | POLLERR))) continue;
            int idx = pfd_sess[k];
            int kind = pfd_kind[k];
            Session *s = &g_sessions[idx];
            if (!s->active) continue;
            int fd = pfds[k].fd;

            for (;;) {
                ssize_t n = read(fd, io_buf, sizeof(io_buf));
                if (n > 0) {
                    uint8_t ftype = (kind == 3) ? T_STDERR : T_DATA;
                    if (send_frame(sock, ftype, s->sid, io_buf, (uint32_t)n) < 0) {
                        running = false;
                        break;
                    }
                } else if (n == 0 || (n < 0 && (errno == EIO || errno == EBADF))) {
                    if (kind == 1) {
                        close_session(sock, s, true);
                    } else {
                        close(fd);
                        if (kind == 2) s->out_fd = -1;
                        else if (kind == 3) s->err_fd = -1;
                        if (s->out_fd < 0 && s->err_fd < 0) {
                            close_session(sock, s, true);
                        }
                    }
                    break;
                } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
                    break;
                } else if (errno == EINTR) {
                    continue;
                } else {
                    break;
                }
            }
        }
    }

    for (int i = 0; i < MAX_SESSIONS; i++) {
        if (g_sessions[i].active) close_session(sock, &g_sessions[i], false);
    }
    free(rx);
    close(sock);
    return 0;
}
