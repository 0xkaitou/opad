/*
 * SPDX-License-Identifier: MIT
 * Copyright (c) 2026 OPad Contributors
 *
 * opad-ctl-tiny: fast, zero-dependency static C11 CLI for OPad Control API v2/v3.
 * Uses raw POSIX TCP sockets with TCP_NODELAY and HTTP/1.1 Keep-Alive reuse
 * (including persistent `pipe` mode) for <10 ms latency inside TinyEMU riscv64.
 */

#define _POSIX_C_SOURCE 200809L

#include <arpa/inet.h>
#include <ctype.h>
#include <errno.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/types.h>
#include <unistd.h>

#define OPAD_CTL_VERSION "0.3.0"
#define DEFAULT_HOST "127.0.0.1"
#define DEFAULT_PORT 8491

static void fmt_ll(char *out, long long v) {
    char tmp[32];
    unsigned long long u;
    bool neg = v < 0;
    u = neg ? (unsigned long long)(-(v + 1)) + 1ULL : (unsigned long long)v;
    int n = 0;
    do { tmp[n++] = (char)('0' + (u % 10)); u /= 10; } while (u > 0);
    int i = 0;
    if (neg) out[i++] = '-';
    while (n > 0) out[i++] = tmp[--n];
    out[i] = '\0';
}

static void fmt_zu(char *out, size_t v) {
    char tmp[32];
    int n = 0;
    do { tmp[n++] = (char)('0' + (v % 10)); v /= 10; } while (v > 0);
    int i = 0;
    while (n > 0) out[i++] = tmp[--n];
    out[i] = '\0';
}

static void err1(const char *a) { fputs(a, stderr); }
static void err3(const char *a, const char *b, const char *c) { fputs(a, stderr); fputs(b, stderr); fputs(c, stderr); }

/* -------------------------------------------------------------------------- */
/* Growable byte buffer                                                       */
/* -------------------------------------------------------------------------- */

typedef struct {
    char *data;
    size_t len;
    size_t cap;
} buf_t;

static void buf_init(buf_t *b) {
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

static void buf_free(buf_t *b) {
    free(b->data);
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

static bool buf_reserve(buf_t *b, size_t add) {
    if (b->len + add + 1 <= b->cap) return true;
    size_t ncap = b->cap ? b->cap : 256;
    while (ncap < b->len + add + 1) {
        if (ncap > (size_t)128 * 1024 * 1024) return false;
        ncap *= 2;
    }
    char *p = realloc(b->data, ncap);
    if (!p) return false;
    b->data = p;
    b->cap = ncap;
    return true;
}

static bool buf_append(buf_t *b, const void *src, size_t n) {
    if (!buf_reserve(b, n)) return false;
    if (n > 0) memcpy(b->data + b->len, src, n);
    b->len += n;
    b->data[b->len] = '\0';
    return true;
}

static bool buf_appends(buf_t *b, const char *s) {
    return buf_append(b, s, strlen(s));
}

static bool buf_appendc(buf_t *b, char c) {
    return buf_append(b, &c, 1);
}

/* -------------------------------------------------------------------------- */
/* JSON builder                                                               */
/* -------------------------------------------------------------------------- */

typedef struct {
    buf_t b;
    int count;
} jbuf_t;

static void j_init(jbuf_t *j) {
    buf_init(&j->b);
    j->count = 0;
    buf_appendc(&j->b, '{');
}

static void j_free(jbuf_t *j) {
    buf_free(&j->b);
    j->count = 0;
}

static void j_escape_str(buf_t *b, const char *s) {
    buf_appendc(b, '"');
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        unsigned char c = *p;
        switch (c) {
            case '"':  buf_appends(b, "\\\""); break;
            case '\\': buf_appends(b, "\\\\"); break;
            case '\b': buf_appends(b, "\\b"); break;
            case '\f': buf_appends(b, "\\f"); break;
            case '\n': buf_appends(b, "\\n"); break;
            case '\r': buf_appends(b, "\\r"); break;
            case '\t': buf_appends(b, "\\t"); break;
            default:
                if (c < 0x20) {
                    static const char hx[] = "0123456789abcdef";
                    char esc[7] = { '\\', 'u', '0', '0', hx[(c >> 4) & 0xF], hx[c & 0xF], '\0' };
                    buf_append(b, esc, 6);
                } else {
                    buf_appendc(b, (char)c);
                }
        }
    }
    buf_appendc(b, '"');
}

static void j_key(jbuf_t *j, const char *k) {
    if (j->count > 0) buf_appendc(&j->b, ',');
    j_escape_str(&j->b, k);
    buf_appendc(&j->b, ':');
    j->count++;
}

static void j_str(jbuf_t *j, const char *k, const char *v) {
    if (!v) return;
    j_key(j, k);
    j_escape_str(&j->b, v);
}

static void j_bool(jbuf_t *j, const char *k, bool v) {
    j_key(j, k);
    buf_appends(&j->b, v ? "true" : "false");
}

static void j_int(jbuf_t *j, const char *k, long long v) {
    char tmp[32];
    fmt_ll(tmp, v);
    j_key(j, k);
    buf_appends(&j->b, tmp);
}

static void j_raw(jbuf_t *j, const char *k, const char *raw) {
    if (!raw) return;
    j_key(j, k);
    buf_appends(&j->b, raw);
}

static const char *j_finish(jbuf_t *j) {
    buf_appendc(&j->b, '}');
    return j->b.data ? j->b.data : "{}";
}

/* -------------------------------------------------------------------------- */
/* URL / query helpers                                                        */
/* -------------------------------------------------------------------------- */

static void url_encode(buf_t *b, const char *s) {
    static const char hex[] = "0123456789ABCDEF";
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        unsigned char c = *p;
        if (isalnum(c) || c == '-' || c == '_' || c == '.' || c == '~') {
            buf_appendc(b, (char)c);
        } else {
            char enc[3] = { '%', hex[c >> 4], hex[c & 0x0F] };
            buf_append(b, enc, 3);
        }
    }
}

static void query_add(buf_t *path, bool *has_q, const char *k, const char *v) {
    if (!v) return;
    buf_appendc(path, *has_q ? '&' : '?');
    *has_q = true;
    url_encode(path, k);
    buf_appendc(path, '=');
    url_encode(path, v);
}

static bool parse_ll(const char *s, long long *out) {
    if (!s || !*s) return false;
    char *end = NULL;
    errno = 0;
    long long v = strtoll(s, &end, 10);
    if (errno != 0 || end == s || *end != '\0') return false;
    *out = v;
    return true;
}

static bool is_json_number(const char *s) {
    if (!s || !*s) return false;
    const char *p = s;
    if (*p == '-') p++;
    if (!isdigit((unsigned char)*p)) return false;
    while (isdigit((unsigned char)*p)) p++;
    if (*p == '.') {
        p++;
        if (!isdigit((unsigned char)*p)) return false;
        while (isdigit((unsigned char)*p)) p++;
    }
    if (*p == 'e' || *p == 'E') {
        p++;
        if (*p == '+' || *p == '-') p++;
        if (!isdigit((unsigned char)*p)) return false;
        while (isdigit((unsigned char)*p)) p++;
    }
    return *p == '\0';
}

/* -------------------------------------------------------------------------- */
/* Config file reader (~/.config/opad-ctl/config.json)                        */
/* -------------------------------------------------------------------------- */

static bool read_file_all(const char *path, buf_t *out) {
    FILE *f = strcmp(path, "-") == 0 ? stdin : fopen(path, "rb");
    if (!f) return false;
    char tmp[4096];
    size_t n;
    while ((n = fread(tmp, 1, sizeof(tmp), f)) > 0) {
        if (!buf_append(out, tmp, n)) {
            if (f != stdin) fclose(f);
            return false;
        }
    }
    if (f != stdin) fclose(f);
    return true;
}

/* Minimal JSON string extractor for flat config.json ("host" / "token"). */
static bool json_extract_flat_string(const char *json, const char *key, char *out, size_t out_sz) {
    if (!json || !key || out_sz == 0) return false;
    char pat[128];
    size_t kl = strlen(key);
    if (kl + 3 > sizeof(pat)) return false;
    pat[0] = '"'; memcpy(pat + 1, key, kl); pat[kl + 1] = '"'; pat[kl + 2] = '\0';
    const char *p = strstr(json, pat);
    if (!p) return false;
    p += strlen(pat);
    while (*p && isspace((unsigned char)*p)) p++;
    if (*p != ':') return false;
    p++;
    while (*p && isspace((unsigned char)*p)) p++;
    if (*p != '"') return false;
    p++;
    size_t i = 0;
    while (*p && *p != '"' && i + 1 < out_sz) {
        if (*p == '\\' && p[1]) {
            p++;
            switch (*p) {
                case 'n': out[i++] = '\n'; break;
                case 'r': out[i++] = '\r'; break;
                case 't': out[i++] = '\t'; break;
                default:  out[i++] = *p; break;
            }
        } else {
            out[i++] = *p;
        }
        p++;
    }
    out[i] = '\0';
    return *p == '"';
}

static void load_config_defaults(char *host_out, size_t host_sz, char *tok_out, size_t tok_sz) {
    char path[512];
    const char *cdir = getenv("OPAD_CTL_CONFIG_DIR");
    if (cdir && *cdir) {
        size_t cl = strlen(cdir); if (cl + 13 >= sizeof(path)) return;
        memcpy(path, cdir, cl); memcpy(path + cl, "/config.json", 13);
    } else {
        const char *home = getenv("HOME");
        if (!home || !*home) return;
        size_t hl = strlen(home); if (hl + 30 >= sizeof(path)) return;
        memcpy(path, home, hl); memcpy(path + hl, "/.config/opad-ctl/config.json", 30);
    }
    buf_t raw;
    buf_init(&raw);
    if (read_file_all(path, &raw) && raw.data) {
        if (host_out && host_out[0] == '\0') {
            json_extract_flat_string(raw.data, "host", host_out, host_sz);
        }
        if (tok_out && tok_out[0] == '\0') {
            json_extract_flat_string(raw.data, "token", tok_out, tok_sz);
        }
    }
    buf_free(&raw);
}

/* -------------------------------------------------------------------------- */
/* Target URL parser                                                          */
/* -------------------------------------------------------------------------- */

typedef struct {
    char host[256];
    int port;
    char base_path[256];
} target_t;

static bool parse_target(const char *raw, target_t *t) {
    memset(t, 0, sizeof(*t));
    t->port = DEFAULT_PORT;
    if (!raw || !*raw) {
        memcpy(t->host, DEFAULT_HOST, sizeof(DEFAULT_HOST));
        return true;
    }
    while (*raw && isspace((unsigned char)*raw)) raw++;
    for (const char *q = raw; *q; q++) {
        if (isspace((unsigned char)*q) || (unsigned char)*q < 32) return false;
    }
    const char *p = raw;
    if (strncmp(p, "http://", 7) == 0) {
        p += 7;
    } else if (strncmp(p, "https://", 8) == 0) {
        /* Plain HTTP control API only (no TLS dependency in tiny C binary). */
        err1("opad-ctl: https:// is not supported by opad-ctl-tiny (use http://)\n");
        return false;
    } else if (strstr(p, "://") != NULL) {
        return false;
    }

    const char *slash = strchr(p, '/');
    size_t net_len = slash ? (size_t)(slash - p) : strlen(p);
    if (net_len == 0 || net_len >= sizeof(t->host)) return false;

    char netloc[256];
    memcpy(netloc, p, net_len);
    netloc[net_len] = '\0';

    if (netloc[0] == '[') {
        char *rb = strchr(netloc, ']');
        if (!rb || rb == netloc + 1) return false;
        size_t hlen = (size_t)(rb - (netloc + 1));
        memcpy(t->host, netloc + 1, hlen);
        t->host[hlen] = '\0';
        if (rb[1] == ':') {
            long long port = 0;
            if (!parse_ll(rb + 2, &port) || port <= 0 || port > 65535) return false;
            t->port = (int)port;
        } else if (rb[1] != '\0') {
            return false;
        }
    } else {
        char *colon = strrchr(netloc, ':');
        if (colon) {
            *colon = '\0';
            long long port = 0;
            if (!parse_ll(colon + 1, &port) || port <= 0 || port > 65535) return false;
            t->port = (int)port;
        }
        if (netloc[0] == '\0') return false;
        size_t nl = strlen(netloc); if (nl >= sizeof(t->host)) return false; memcpy(t->host, netloc, nl + 1);
    }

    if (slash) {
        size_t plen = strlen(slash);
        while (plen > 0 && slash[plen - 1] == '/') plen--;
        if (plen >= sizeof(t->base_path)) return false;
        memcpy(t->base_path, slash, plen);
        t->base_path[plen] = '\0';
    }
    return true;
}

/* -------------------------------------------------------------------------- */
/* Persistent HTTP/1.1 Keep-Alive TCP client (TCP_NODELAY)                    */
/* -------------------------------------------------------------------------- */

typedef struct {
    int fd;
    target_t target;
    int timeout_sec;
    buf_t rx; /* buffered unread bytes from socket */
} http_conn_t;

typedef struct {
    int status;
    buf_t body;
    char etag[128];
    char refs_header[4096];
    bool close_after;
} http_resp_t;

static void http_conn_init(http_conn_t *c, const target_t *t, int timeout_sec) {
    c->fd = -1;
    c->target = *t;
    c->timeout_sec = timeout_sec > 0 ? timeout_sec : 20;
    buf_init(&c->rx);
}

static void http_conn_close(http_conn_t *c) {
    if (c->fd >= 0) {
        close(c->fd);
        c->fd = -1;
    }
    c->rx.len = 0;
}

static void http_conn_free(http_conn_t *c) {
    http_conn_close(c);
    buf_free(&c->rx);
}

static void http_resp_init(http_resp_t *r) {
    r->status = 0;
    buf_init(&r->body);
    r->etag[0] = '\0';
    r->refs_header[0] = '\0';
    r->close_after = false;
}

static void http_resp_free(http_resp_t *r) {
    buf_free(&r->body);
}

static bool http_connect(http_conn_t *c) {
    if (c->fd >= 0) return true;
    struct addrinfo hints, *res = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;

    char port_str[16];
    fmt_ll(port_str, c->target.port);
    int rc = getaddrinfo(c->target.host, port_str, &hints, &res);
    if (rc != 0 || !res) {
        return false;
    }

    int fd = -1;
    for (struct addrinfo *ai = res; ai; ai = ai->ai_next) {
        fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd < 0) continue;
        int one = 1;
        (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
        struct timeval tv;
        tv.tv_sec = c->timeout_sec;
        tv.tv_usec = 0;
        (void)setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        (void)setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
        if (connect(fd, ai->ai_addr, ai->ai_addrlen) == 0) {
            break;
        }
        close(fd);
        fd = -1;
    }
    freeaddrinfo(res);
    if (fd < 0) return false;
    c->fd = fd;
    c->rx.len = 0;
    return true;
}

static bool send_all(int fd, const char *data, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = send(fd, data + off, len - off, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        if (n == 0) return false;
        off += (size_t)n;
    }
    return true;
}

static ssize_t rx_fill(http_conn_t *c) {
    char tmp[8192];
    ssize_t n;
    do {
        n = recv(c->fd, tmp, sizeof(tmp), 0);
    } while (n < 0 && errno == EINTR);
    if (n <= 0) return n;
    if (!buf_append(&c->rx, tmp, (size_t)n)) return -1;
    return n;
}

static void rx_consume(http_conn_t *c, size_t n) {
    if (n >= c->rx.len) {
        c->rx.len = 0;
        if (c->rx.data) c->rx.data[0] = '\0';
        return;
    }
    memmove(c->rx.data, c->rx.data + n, c->rx.len - n);
    c->rx.len -= n;
    c->rx.data[c->rx.len] = '\0';
}

static bool rx_read_exact(http_conn_t *c, size_t want, buf_t *dst) {
    while (c->rx.len < want) {
        if (rx_fill(c) <= 0) return false;
    }
    if (dst && want > 0) {
        if (!buf_append(dst, c->rx.data, want)) return false;
    }
    rx_consume(c, want);
    return true;
}

static bool rx_read_line(http_conn_t *c, char *out, size_t out_sz) {
    for (;;) {
        if (c->rx.len > 0) {
            char *nl = memchr(c->rx.data, '\n', c->rx.len);
            if (nl) {
                size_t line_len = (size_t)(nl - c->rx.data) + 1;
                size_t copy_len = line_len;
                while (copy_len > 0 && (c->rx.data[copy_len - 1] == '\n' || c->rx.data[copy_len - 1] == '\r')) {
                    copy_len--;
                }
                if (copy_len >= out_sz) copy_len = out_sz - 1;
                memcpy(out, c->rx.data, copy_len);
                out[copy_len] = '\0';
                rx_consume(c, line_len);
                return true;
            }
        }
        if (rx_fill(c) <= 0) return false;
    }
}

static void copy_trimmed_header(const char *val, char *dst, size_t dst_sz) {
    while (*val && (*val == ' ' || *val == '\t')) val++;
    size_t len = strlen(val);
    while (len > 0 && (val[len - 1] == ' ' || val[len - 1] == '\t' || val[len - 1] == '\r' || val[len - 1] == '\n')) {
        len--;
    }
    if (len >= dst_sz) len = dst_sz - 1;
    memcpy(dst, val, len);
    dst[len] = '\0';
}

static bool http_roundtrip_once(
    http_conn_t *c,
    const char *method,
    const char *path,
    const char *body,
    size_t body_len,
    const char *token,
    const char *if_none_match,
    http_resp_t *resp
) {
    if (!http_connect(c)) return false;

    buf_t req;
    buf_init(&req);
    buf_appends(&req, method);
    buf_appendc(&req, ' ');
    if (c->target.base_path[0]) buf_appends(&req, c->target.base_path);
    buf_appends(&req, path);
    buf_appends(&req, " HTTP/1.1\r\nHost: ");
    buf_appends(&req, c->target.host);
    char portbuf[16];
    portbuf[0] = ':'; fmt_ll(portbuf + 1, c->target.port);
    buf_appends(&req, portbuf);
    buf_appends(&req, "\r\nUser-Agent: opad-ctl-tiny/" OPAD_CTL_VERSION "\r\nAccept: */*\r\nConnection: keep-alive\r\n");
    if (token && *token) {
        buf_appends(&req, "Authorization: Bearer ");
        buf_appends(&req, token);
        buf_appends(&req, "\r\n");
    }
    if (if_none_match && *if_none_match) {
        buf_appends(&req, "If-None-Match: ");
        buf_appends(&req, if_none_match);
        buf_appends(&req, "\r\n");
    }
    if (body && body_len > 0) {
        char nbuf[32]; fmt_zu(nbuf, body_len);
        buf_appends(&req, "Content-Type: application/json\r\nContent-Length: ");
        buf_appends(&req, nbuf); buf_appends(&req, "\r\n");
    } else if (strcmp(method, "POST") == 0 || strcmp(method, "PUT") == 0) {
        buf_appends(&req, "Content-Length: 0\r\n");
    }
    buf_appends(&req, "\r\n");
    if (body && body_len > 0) buf_append(&req, body, body_len);

    bool sent = send_all(c->fd, req.data, req.len);
    buf_free(&req);
    if (!sent) {
        http_conn_close(c);
        return false;
    }

    /* Read status line */
    char line[4096];
    if (!rx_read_line(c, line, sizeof(line))) {
        http_conn_close(c);
        return false;
    }
    if (strncmp(line, "HTTP/", 5) != 0) {
        http_conn_close(c);
        return false;
    }
    char *sp = strchr(line, ' ');
    if (!sp) {
        http_conn_close(c);
        return false;
    }
    resp->status = atoi(sp + 1);
    bool http10 = (strncmp(line, "HTTP/1.0", 8) == 0);
    resp->close_after = http10;

    long long content_len = -1;
    bool chunked = false;

    for (;;) {
        if (!rx_read_line(c, line, sizeof(line))) {
            http_conn_close(c);
            return false;
        }
        if (line[0] == '\0') break;
        char *colon = strchr(line, ':');
        if (!colon) continue;
        *colon = '\0';
        const char *val = colon + 1;
        if (strcasecmp(line, "Content-Length") == 0) {
            while (*val == ' ' || *val == '\t') val++;
            long long cl = -1;
            if (parse_ll(val, &cl) && cl >= 0) content_len = cl;
        } else if (strcasecmp(line, "Transfer-Encoding") == 0) {
            if (strstr(val, "chunked") || strstr(val, "Chunked")) chunked = true;
        } else if (strcasecmp(line, "Connection") == 0) {
            if (strstr(val, "close") || strstr(val, "Close")) resp->close_after = true;
            else if (strstr(val, "keep-alive") || strstr(val, "Keep-Alive")) resp->close_after = false;
        } else if (strcasecmp(line, "ETag") == 0) {
            copy_trimmed_header(val, resp->etag, sizeof(resp->etag));
        } else if (strcasecmp(line, "X-OPad-Refs") == 0) {
            copy_trimmed_header(val, resp->refs_header, sizeof(resp->refs_header));
        }
    }

    /* 204 No Content and 304 Not Modified have no response body. */
    if (resp->status == 204 || resp->status == 304 || strcmp(method, "HEAD") == 0) {
        if (resp->close_after) http_conn_close(c);
        return true;
    }

    if (chunked) {
        for (;;) {
            if (!rx_read_line(c, line, sizeof(line))) {
                http_conn_close(c);
                return false;
            }
            char *semi = strchr(line, ';');
            if (semi) *semi = '\0';
            char *end = NULL;
            unsigned long chunk_sz = strtoul(line, &end, 16);
            if (end == line) {
                http_conn_close(c);
                return false;
            }
            if (chunk_sz == 0) {
                /* Drain trailing headers until empty line */
                while (rx_read_line(c, line, sizeof(line)) && line[0] != '\0') {}
                break;
            }
            if (!rx_read_exact(c, (size_t)chunk_sz, &resp->body)) {
                http_conn_close(c);
                return false;
            }
            /* Drain trailing CRLF after chunk payload */
            if (!rx_read_line(c, line, sizeof(line))) {
                http_conn_close(c);
                return false;
            }
        }
    } else if (content_len >= 0) {
        if (content_len > 0 && !rx_read_exact(c, (size_t)content_len, &resp->body)) {
            http_conn_close(c);
            return false;
        }
    } else {
        /* Read until EOF (Connection: close semantics) */
        resp->close_after = true;
        if (c->rx.len > 0) {
            buf_append(&resp->body, c->rx.data, c->rx.len);
            rx_consume(c, c->rx.len);
        }
        while (rx_fill(c) > 0) {
            buf_append(&resp->body, c->rx.data, c->rx.len);
            rx_consume(c, c->rx.len);
        }
    }

    if (resp->close_after) http_conn_close(c);
    return true;
}

static bool http_request(
    http_conn_t *c,
    const char *method,
    const char *path,
    const char *body,
    size_t body_len,
    const char *token,
    const char *if_none_match,
    http_resp_t *resp
) {
    bool was_reused = (c->fd >= 0);
    if (http_roundtrip_once(c, method, path, body, body_len, token, if_none_match, resp)) {
        return true;
    }
    if (was_reused) {
        /* Retry once on a fresh socket if the server closed an idle keep-alive connection. */
        http_resp_free(resp);
        http_resp_init(resp);
        return http_roundtrip_once(c, method, path, body, body_len, token, if_none_match, resp);
    }
    return false;
}

/* -------------------------------------------------------------------------- */
/* Settings typing & open kind aliases                                        */
/* -------------------------------------------------------------------------- */

static bool in_list(const char *val, const char *const *list) {
    for (size_t i = 0; list[i]; i++) {
        if (strcmp(val, list[i]) == 0) return true;
    }
    return false;
}

static const char *const BOOL_SETTINGS[] = {
    "stayAwake", "animations", "showTileHeaders", "hostStats", "agentsPill", "doNotDisturb",
    "graveAsEscape", "instantDictation", "focusFollowsPointer", "passOptionArrows",
    "allowRemoteClipboardWrite", "persistClipboard", "gpuTerminal", "predictiveEcho",
    "bellNotifications", "cleanupUploads", "adBlock", "lockBiometric", "lockOnScreensaverWake",
    "onDeviceLinuxKeepAlive", "defaultTerminalLocalLinux",
    NULL
};

static const char *const INT_SETTINGS[] = {
    "screensaverIdleSeconds", "wallpaperIndex", "terminalFontSize",
    "lockIdleSeconds", "gameStreamBitrateMbps", "onDeviceLinuxRamMB",
    NULL
};

static const char *const STR_SETTINGS[] = {
    "theme", "superKey", "dictationHotkey", "searchEngine", "gameStreamResolution", "mogCapStyle", "mogCapPalette",
    NULL
};

static const char *const LIST_SETTINGS[] = {
    "popupAllowlist",
    NULL
};

static const char *canonical_open_kind(const char *raw) {
    if (!raw) return NULL;
    if (strcmp(raw, "browser") == 0 || strcmp(raw, "web") == 0) return "browser";
    if (strcmp(raw, "webapp") == 0) return "webapp";
    if (strcmp(raw, "terminal") == 0) return "terminal";
    if (strcmp(raw, "files") == 0) return "files";
    if (strcmp(raw, "notes") == 0) return "notes";
    if (strcmp(raw, "calc") == 0) return "calc";
    if (strcmp(raw, "calculator") == 0) return "calculator";
    if (strcmp(raw, "viewer") == 0) return "viewer";
    if (strcmp(raw, "gameStream") == 0 || strcmp(raw, "gamestream") == 0 ||
        strcmp(raw, "game-stream") == 0 || strcmp(raw, "stream") == 0) return "gameStream";
    if (strcmp(raw, "localLinux") == 0 || strcmp(raw, "locallinux") == 0 ||
        strcmp(raw, "local-linux") == 0) return "localLinux";
    if (strcmp(raw, "sketch") == 0 || strcmp(raw, "pencil") == 0) return "sketch";
    if (strcmp(raw, "gameVibes") == 0 || strcmp(raw, "gamevibes") == 0 ||
        strcmp(raw, "game-vibes") == 0) return "gameVibes";
    if (strcmp(raw, "settings") == 0) return "settings";
    if (strcmp(raw, "codex") == 0) return "codex";
    return raw; /* forward unknown kinds cleanly so server validates */
}

static bool append_setting_pair(jbuf_t *j, const char *pair) {
    const char *eq = strchr(pair, '=');
    if (!eq || eq == pair) {
        err3("opad-ctl: expected KEY=VAL, got '", pair, "'\n");
        return false;
    }
    char key[128];
    size_t klen = (size_t)(eq - pair);
    while (klen > 0 && isspace((unsigned char)pair[klen - 1])) klen--;
    const char *ks = pair;
    while (klen > 0 && isspace((unsigned char)*ks)) { ks++; klen--; }
    if (klen == 0 || klen >= sizeof(key)) {
        err3("opad-ctl: invalid setting key in '", pair, "'\n");
        return false;
    }
    memcpy(key, ks, klen);
    key[klen] = '\0';

    const char *val = eq + 1;
    char low[64];
    const char *vs = val;
    while (*vs && isspace((unsigned char)*vs)) vs++;
    size_t vlen = strlen(vs);
    while (vlen > 0 && isspace((unsigned char)vs[vlen - 1])) vlen--;
    size_t lcopy = vlen < sizeof(low) - 1 ? vlen : sizeof(low) - 1;
    for (size_t i = 0; i < lcopy; i++) low[i] = (char)tolower((unsigned char)vs[i]);
    low[lcopy] = '\0';

    if (in_list(key, BOOL_SETTINGS)) {
        if (strcmp(low, "true") == 0 || strcmp(low, "1") == 0 || strcmp(low, "yes") == 0 || strcmp(low, "on") == 0) {
            j_bool(j, key, true);
            return true;
        }
        if (strcmp(low, "false") == 0 || strcmp(low, "0") == 0 || strcmp(low, "no") == 0 || strcmp(low, "off") == 0) {
            j_bool(j, key, false);
            return true;
        }
        err3("opad-ctl: ", key, " must be true or false\n");
        return false;
    }
    if (in_list(key, INT_SETTINGS)) {
        char trimmed[64];
        if (vlen >= sizeof(trimmed)) return false;
        memcpy(trimmed, vs, vlen);
        trimmed[vlen] = '\0';
        long long n = 0;
        if (!parse_ll(trimmed, &n)) {
            err3("opad-ctl: ", key, " must be an integer\n");
            return false;
        }
        j_int(j, key, n);
        return true;
    }
    if (in_list(key, STR_SETTINGS)) {
        j_str(j, key, val);
        return true;
    }
    if (in_list(key, LIST_SETTINGS)) {
        if (vlen == 0) {
            j_raw(j, key, "[]");
            return true;
        }
        if (vs[0] == '[') {
            j_raw(j, key, vs);
            return true;
        }
        buf_t arr;
        buf_init(&arr);
        buf_appendc(&arr, '[');
        const char *p = vs;
        int nitems = 0;
        while (*p) {
            const char *comma = strchr(p, ',');
            size_t ilen = comma ? (size_t)(comma - p) : strlen(p);
            const char *is = p;
            while (ilen > 0 && isspace((unsigned char)*is)) { is++; ilen--; }
            while (ilen > 0 && isspace((unsigned char)is[ilen - 1])) ilen--;
            if (ilen > 0) {
                char item[256];
                if (ilen >= sizeof(item)) ilen = sizeof(item) - 1;
                memcpy(item, is, ilen);
                item[ilen] = '\0';
                if (nitems++ > 0) buf_appendc(&arr, ',');
                j_escape_str(&arr, item);
            }
            if (!comma) break;
            p = comma + 1;
        }
        buf_appendc(&arr, ']');
        j_raw(j, key, arr.data);
        buf_free(&arr);
        return true;
    }

    /* Unknown key: infer JSON primitive so server validates canonically */
    if (strcmp(low, "true") == 0) { j_bool(j, key, true); return true; }
    if (strcmp(low, "false") == 0) { j_bool(j, key, false); return true; }
    char trimmed[64];
    if (vlen > 0 && vlen < sizeof(trimmed)) {
        memcpy(trimmed, vs, vlen);
        trimmed[vlen] = '\0';
        long long n = 0;
        if (parse_ll(trimmed, &n)) { j_int(j, key, n); return true; }
    }
    j_str(j, key, val);
    return true;
}

/* -------------------------------------------------------------------------- */
/* Output helpers                                                             */
/* -------------------------------------------------------------------------- */

static void print_compact_json(const char *data, size_t len) {
    bool in_str = false;
    bool esc = false;
    for (size_t i = 0; i < len; i++) {
        char c = data[i];
        if (in_str) {
            putchar(c);
            if (esc) esc = false;
            else if (c == '\\') esc = true;
            else if (c == '"') in_str = false;
        } else {
            if (c == '"') { in_str = true; putchar(c); }
            else if (!isspace((unsigned char)c)) putchar(c);
        }
    }
    putchar('\n');
}

static int emit_json_response(const http_resp_t *resp, bool compact) {
    if (resp->body.len == 0) {
        puts("{}");
    } else if (compact) {
        print_compact_json(resp->body.data, resp->body.len);
    } else {
        fwrite(resp->body.data, 1, resp->body.len, stdout);
        if (resp->body.data[resp->body.len - 1] != '\n') putchar('\n');
    }
    fflush(stdout);
    return (resp->status >= 200 && resp->status < 300) ? 0 : 1;
}

/* -------------------------------------------------------------------------- */
/* Command dispatcher                                                         */
/* -------------------------------------------------------------------------- */

typedef struct {
    http_conn_t *conn;
    const char *token;
    bool compact;
    bool force_json;
} ctx_t;

static int do_json_req(ctx_t *ctx, const char *method, const char *path, const char *body) {
    http_resp_t resp;
    http_resp_init(&resp);
    bool ok = http_request(ctx->conn, method, path, body, body ? strlen(body) : 0, ctx->token, NULL, &resp);
    if (!ok) {
        err3("opad-ctl: cannot reach http://", ctx->conn->target.host, "\n");
        http_resp_free(&resp);
        return 2;
    }
    int rc = emit_json_response(&resp, ctx->compact && !ctx->force_json);
    http_resp_free(&resp);
    return rc;
}

static int cmd_screenshot(ctx_t *ctx, int argc, char **argv, const char *route_path) {
    const char *output = "opad-screen.png";
    const char *ws = NULL;
    const char *fmt = NULL;
    const char *max_w = NULL;
    const char *grid = NULL;
    const char *etag = NULL;
    const char *session = NULL;
    bool som = false;

    for (int i = 0; i < argc; i++) {
        if ((strcmp(argv[i], "-o") == 0 || strcmp(argv[i], "--output") == 0) && i + 1 < argc) output = argv[++i];
        else if ((strcmp(argv[i], "--workspace") == 0 || strcmp(argv[i], "--ws") == 0) && i + 1 < argc) ws = argv[++i];
        else if (strcmp(argv[i], "--format") == 0 && i + 1 < argc) fmt = argv[++i];
        else if (strcmp(argv[i], "--max-width") == 0 && i + 1 < argc) max_w = argv[++i];
        else if (strcmp(argv[i], "--som") == 0) som = true;
        else if (strcmp(argv[i], "--grid") == 0) {
            if (i + 1 < argc && argv[i + 1][0] != '-') grid = argv[++i];
            else grid = "200";
        }
        else if (strcmp(argv[i], "--etag") == 0 && i + 1 < argc) etag = argv[++i];
        else if (strcmp(argv[i], "--session") == 0 && i + 1 < argc) session = argv[++i];
        else {
            err3("opad-ctl: unknown screenshot option '", argv[i], "'\n");
            return 2;
        }
    }

    buf_t path;
    buf_init(&path);
    buf_appends(&path, route_path);
    bool has_q = false;
    query_add(&path, &has_q, "workspace", ws);
    query_add(&path, &has_q, "format", fmt);
    query_add(&path, &has_q, "max_width", max_w);
    if (som) query_add(&path, &has_q, "som", "1");
    query_add(&path, &has_q, "grid", grid);
    query_add(&path, &has_q, "session", session);

    http_resp_t resp;
    http_resp_init(&resp);
    bool ok = http_request(ctx->conn, "GET", path.data, NULL, 0, ctx->token, etag, &resp);
    buf_free(&path);
    if (!ok) {
        err3("opad-ctl: cannot reach http://", ctx->conn->target.host, "\n");
        http_resp_free(&resp);
        return 2;
    }

    if (resp.status == 304) {
        jbuf_t j;
        j_init(&j);
        j_bool(&j, "ok", true);
        j_bool(&j, "notModified", true);
        if (resp.etag[0]) j_str(&j, "etag", resp.etag);
        else if (etag) j_str(&j, "etag", etag);
        puts(j_finish(&j));
        fflush(stdout);
        j_free(&j);
        http_resp_free(&resp);
        return 0;
    }

    if (resp.status != 200) {
        int rc = emit_json_response(&resp, ctx->compact && !ctx->force_json);
        http_resp_free(&resp);
        return rc;
    }

    FILE *f = fopen(output, "wb");
    if (!f) {
        err3("opad-ctl: cannot open '", output, "'\n");
        http_resp_free(&resp);
        return 2;
    }
    if (resp.body.len > 0 && fwrite(resp.body.data, 1, resp.body.len, f) != resp.body.len) {
        fclose(f);
        err3("opad-ctl: failed writing '", output, "'\n");
        http_resp_free(&resp);
        return 2;
    }
    fclose(f);

    if (ctx->force_json || resp.etag[0] || resp.refs_header[0]) {
        jbuf_t j;
        j_init(&j);
        j_bool(&j, "ok", true);
        j_str(&j, "path", output);
        j_int(&j, "bytes", (long long)resp.body.len);
        if (resp.etag[0]) j_str(&j, "etag", resp.etag);
        if (resp.refs_header[0]) {
            if (resp.refs_header[0] == '[' || resp.refs_header[0] == '{') j_raw(&j, "refs", resp.refs_header);
            else j_str(&j, "refs", resp.refs_header);
        }
        puts(j_finish(&j));
    } else {
        puts(output);
    }
    fflush(stdout);
    http_resp_free(&resp);
    return 0;
}

static int cmd_open(ctx_t *ctx, int argc, char **argv, const char *route_path, const char *session) {
    if (argc < 1) {
        err1("opad-ctl: open requires KIND\n");
        return 2;
    }
    const char *kind = canonical_open_kind(argv[0]);
    const char *url = NULL, *name = NULL, *host_name = NULL, *path = NULL, *app = NULL, *slug = NULL;
    bool priv = false, floating = false, focus = false;
    bool has_ws = false, has_wait = false;
    long long ws = 0, wait_ms = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--url") == 0 && i + 1 < argc) url = argv[++i];
        else if (strcmp(argv[i], "--private") == 0) priv = true;
        else if (strcmp(argv[i], "--floating") == 0) floating = true;
        else if (strcmp(argv[i], "--focus") == 0) focus = true;
        else if (strcmp(argv[i], "--name") == 0 && i + 1 < argc) name = argv[++i];
        else if (strcmp(argv[i], "--host-name") == 0 && i + 1 < argc) host_name = argv[++i];
        else if (strcmp(argv[i], "--path") == 0 && i + 1 < argc) path = argv[++i];
        else if (strcmp(argv[i], "--app") == 0 && i + 1 < argc) app = argv[++i];
        else if (strcmp(argv[i], "--slug") == 0 && i + 1 < argc) slug = argv[++i];
        else if ((strcmp(argv[i], "--workspace") == 0 || strcmp(argv[i], "--ws") == 0) && i + 1 < argc) {
            if (!parse_ll(argv[++i], &ws)) { err1("opad-ctl: bad workspace\n"); return 2; }
            has_ws = true;
        } else if (strcmp(argv[i], "--wait-ready") == 0 && i + 1 < argc) {
            if (!parse_ll(argv[++i], &wait_ms)) { err1("opad-ctl: bad wait-ready\n"); return 2; }
            has_wait = true;
        } else if (argv[i][0] != '-' && !url) {
            url = argv[i];
        } else {
            err3("opad-ctl: unknown open option '", argv[i], "'\n");
            return 2;
        }
    }

    jbuf_t j;
    j_init(&j);
    j_str(&j, "kind", kind);
    j_str(&j, "url", url);
    if (priv) j_bool(&j, "private", true);
    if (floating) j_bool(&j, "floating", true);
    j_str(&j, "name", name);
    j_str(&j, "host", host_name);
    j_str(&j, "path", path);
    j_str(&j, "app", app);
    j_str(&j, "slug", slug);
    if (has_ws) j_int(&j, "workspace", ws);
    if (has_wait) j_int(&j, "waitReadyMs", wait_ms);
    if (focus) j_bool(&j, "focus", true);
    j_str(&j, "session", session);
    int rc = do_json_req(ctx, "POST", route_path, j_finish(&j));
    j_free(&j);
    return rc;
}

static int cmd_term(ctx_t *ctx, int argc, char **argv, const char *route_path, const char *session) {
    if (argc < 1) {
        err1("opad-ctl: term requires send|key|reconnect\n");
        return 2;
    }
    const char *sub = argv[0];
    const char *id = NULL;
    const char *text = NULL;
    bool no_newline = false;
    bool has_wait_idle = false, has_timeout = false;
    long long wait_idle = 0, timeout_ms = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--id") == 0 && i + 1 < argc) id = argv[++i];
        else if (strcmp(argv[i], "--no-newline") == 0) no_newline = true;
        else if (strcmp(argv[i], "--wait-idle") == 0 && i + 1 < argc) {
            if (!parse_ll(argv[++i], &wait_idle)) return 2;
            has_wait_idle = true;
        } else if (strcmp(argv[i], "--timeout") == 0 && i + 1 < argc) {
            if (!parse_ll(argv[++i], &timeout_ms)) return 2;
            has_timeout = true;
        } else if (!text) {
            text = argv[i];
        } else {
            err3("opad-ctl: unexpected term arg '", argv[i], "'\n");
            return 2;
        }
    }

    jbuf_t j;
    j_init(&j);
    j_str(&j, "id", id);
    j_str(&j, "session", session);
    if (strcmp(sub, "send") == 0) {
        if (!text) { err1("opad-ctl: term send requires TEXT\n"); j_free(&j); return 2; }
        j_str(&j, "text", text);
        j_bool(&j, "newline", !no_newline);
        if (has_wait_idle) j_int(&j, "waitIdleMs", wait_idle);
        if (has_timeout) j_int(&j, "timeoutMs", timeout_ms);
    } else if (strcmp(sub, "key") == 0) {
        if (!text) { err1("opad-ctl: term key requires KEY\n"); j_free(&j); return 2; }
        j_str(&j, "key", text);
    } else if (strcmp(sub, "reconnect") == 0) {
        j_bool(&j, "reconnect", true);
    } else {
        err3("opad-ctl: unknown term subcommand '", sub, "'\n");
        j_free(&j);
        return 2;
    }
    int rc = do_json_req(ctx, "POST", route_path, j_finish(&j));
    j_free(&j);
    return rc;
}

static int cmd_web(ctx_t *ctx, int argc, char **argv, const char *route_path, const char *session) {
    if (argc < 1) {
        err1("opad-ctl: web requires ACTION\n");
        return 2;
    }
    const char *action = argv[0];
    const char *id = NULL, *url = NULL, *selector = NULL, *text = NULL, *value = NULL;
    const char *name = NULL, *role = NULL, *direction = NULL, *key = NULL;
    bool has_ref = false, has_pixels = false, has_timeout = false, has_settle = false, has_wait_ms = false;
    bool clear_f = false, enter_f = false, load_f = false, idle_f = false, ret_el = false, ret_read = false;
    long long ref_n = 0, pixels = 0, timeout_ms = 0, settle_ms = 0, wait_ms = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--id") == 0 && i + 1 < argc) id = argv[++i];
        else if (strcmp(argv[i], "--url") == 0 && i + 1 < argc) url = argv[++i];
        else if (strcmp(argv[i], "--selector") == 0 && i + 1 < argc) selector = argv[++i];
        else if (strcmp(argv[i], "--text") == 0 && i + 1 < argc) text = argv[++i];
        else if (strcmp(argv[i], "--value") == 0 && i + 1 < argc) value = argv[++i];
        else if (strcmp(argv[i], "--name") == 0 && i + 1 < argc) name = argv[++i];
        else if (strcmp(argv[i], "--role") == 0 && i + 1 < argc) role = argv[++i];
        else if (strcmp(argv[i], "--direction") == 0 && i + 1 < argc) direction = argv[++i];
        else if (strcmp(argv[i], "--key") == 0 && i + 1 < argc) key = argv[++i];
        else if (strcmp(argv[i], "--ref") == 0 && i + 1 < argc) {
            if (!parse_ll(argv[++i], &ref_n)) return 2;
            has_ref = true;
        } else if (strcmp(argv[i], "--pixels") == 0 && i + 1 < argc) {
            if (!parse_ll(argv[++i], &pixels)) return 2;
            has_pixels = true;
        } else if (strcmp(argv[i], "--timeout") == 0 && i + 1 < argc) {
            if (!parse_ll(argv[++i], &timeout_ms)) return 2;
            has_timeout = true;
        } else if (strcmp(argv[i], "--settle-ms") == 0 && i + 1 < argc) {
            if (!parse_ll(argv[++i], &settle_ms)) return 2;
            has_settle = true;
        } else if (strcmp(argv[i], "--wait-ms") == 0 && i + 1 < argc) {
            if (!parse_ll(argv[++i], &wait_ms)) return 2;
            has_wait_ms = true;
        } else if (strcmp(argv[i], "--clear") == 0) clear_f = true;
        else if (strcmp(argv[i], "--enter") == 0) enter_f = true;
        else if (strcmp(argv[i], "--load") == 0) load_f = true;
        else if (strcmp(argv[i], "--idle") == 0) idle_f = true;
        else if (strcmp(argv[i], "--return-elements") == 0) ret_el = true;
        else if (strcmp(argv[i], "--return-read") == 0) ret_read = true;
        else if (argv[i][0] != '-') {
            if (strcmp(action, "navigate") == 0 && !url) url = argv[i];
            else if (strcmp(action, "fill") == 0 && !value) value = argv[i];
            else if (strcmp(action, "press") == 0 && !key) key = argv[i];
            else if (strcmp(action, "scroll") == 0 && !direction) direction = argv[i];
            else {
                err3("opad-ctl: unexpected web arg '", argv[i], "'\n");
                return 2;
            }
        } else {
            err3("opad-ctl: unknown web option '", argv[i], "'\n");
            return 2;
        }
    }

    jbuf_t j;
    j_init(&j);
    j_str(&j, "action", action);
    j_str(&j, "id", id);
    j_str(&j, "session", session);
    j_str(&j, "url", url);
    j_str(&j, "selector", selector);
    j_str(&j, "text", text);
    j_str(&j, "value", value);
    j_str(&j, "name", name);
    j_str(&j, "role", role);
    j_str(&j, "direction", direction);
    j_str(&j, "key", key);
    if (has_ref) j_int(&j, "ref", ref_n);
    if (has_pixels) j_int(&j, "pixels", pixels);
    if (has_timeout) j_int(&j, "timeoutMs", timeout_ms);
    if (has_settle) j_int(&j, "settleMs", settle_ms);
    if (has_wait_ms) j_int(&j, "waitMs", wait_ms);
    if (clear_f) j_bool(&j, "clear", true);
    if (enter_f) j_bool(&j, "enter", true);
    if (load_f) j_bool(&j, "load", true);
    if (idle_f) j_bool(&j, "idle", true);
    if (ret_el) j_bool(&j, "returnElements", true);
    if (ret_read) j_bool(&j, "returnRead", true);
    int rc = do_json_req(ctx, "POST", route_path, j_finish(&j));
    j_free(&j);
    return rc;
}

static int cmd_batch(ctx_t *ctx, int argc, char **argv, const char *route_path, const char *session) {
    const char *spec = NULL;
    bool cont = false;
    bool no_atomic = false;
    bool restore_focus = false;
    bool has_delay = false;
    long long delay_ms = 0;

    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--continue") == 0) cont = true;
        else if (strcmp(argv[i], "--no-atomic") == 0) no_atomic = true;
        else if (strcmp(argv[i], "--restore-focus") == 0) restore_focus = true;
        else if (strcmp(argv[i], "--delay") == 0 && i + 1 < argc) {
            if (!parse_ll(argv[++i], &delay_ms)) return 2;
            has_delay = true;
        } else if (!spec) {
            spec = argv[i];
        } else {
            err3("opad-ctl: unexpected batch arg '", argv[i], "'\n");
            return 2;
        }
    }
    if (!spec) {
        err1("opad-ctl: batch requires JSON array/object, file path, or '-'\n");
        return 2;
    }

    buf_t raw;
    buf_init(&raw);
    const char *s = spec;
    while (*s && isspace((unsigned char)*s)) s++;
    if (strcmp(s, "-") == 0 || (s[0] != '[' && s[0] != '{')) {
        if (!read_file_all(spec, &raw)) {
            err3("opad-ctl: cannot read batch spec '", spec, "'\n");
            buf_free(&raw);
            return 2;
        }
    } else {
        buf_appends(&raw, s);
    }

    const char *p = raw.data ? raw.data : "";
    while (*p && isspace((unsigned char)*p)) p++;
    size_t plen = strlen(p);
    while (plen > 0 && isspace((unsigned char)p[plen - 1])) plen--;

    buf_t payload;
    buf_init(&payload);
    if (plen >= 2 && p[0] == '[' && p[plen - 1] == ']') {
        buf_appends(&payload, "{\"steps\":");
        buf_append(&payload, p, plen);
        buf_appends(&payload, cont ? ",\"stopOnError\":false" : ",\"stopOnError\":true");
        if (no_atomic) buf_appends(&payload, ",\"atomic\":false");
        if (restore_focus) buf_appends(&payload, ",\"restoreFocus\":true");
        if (has_delay) {
            char d[32]; fmt_ll(d, delay_ms); buf_appends(&payload, ",\"delayMs\":"); buf_appends(&payload, d);
        }
        if (session) {
            buf_appends(&payload, ",\"session\":");
            j_escape_str(&payload, session);
        }
        buf_appendc(&payload, '}');
    } else if (plen >= 2 && p[0] == '{' && p[plen - 1] == '}') {
        /* Splice extra flags right before the closing '}' */
        buf_append(&payload, p, plen - 1);
        bool has_inner = false;
        for (size_t i = 1; i + 1 < plen; i++) {
            if (!isspace((unsigned char)p[i])) { has_inner = true; break; }
        }
        if (cont) {
            if (has_inner) buf_appendc(&payload, ',');
            buf_appends(&payload, "\"stopOnError\":false");
            has_inner = true;
        }
        if (no_atomic) {
            if (has_inner) buf_appendc(&payload, ',');
            buf_appends(&payload, "\"atomic\":false");
            has_inner = true;
        }
        if (restore_focus) {
            if (has_inner) buf_appendc(&payload, ',');
            buf_appends(&payload, "\"restoreFocus\":true");
            has_inner = true;
        }
        if (has_delay) {
            char d[32]; fmt_ll(d, delay_ms); if (has_inner) buf_appendc(&payload, ','); buf_appends(&payload, "\"delayMs\":"); buf_appends(&payload, d);
            has_inner = true;
        }
        if (session) {
            if (has_inner) buf_appendc(&payload, ',');
            buf_appends(&payload, "\"session\":");
            j_escape_str(&payload, session);
        }
        buf_appendc(&payload, '}');
    } else {
        err1("opad-ctl: batch payload must be a JSON array or object\n");
        buf_free(&raw);
        buf_free(&payload);
        return 2;
    }

    int rc = do_json_req(ctx, "POST", route_path, payload.data);
    buf_free(&raw);
    buf_free(&payload);
    return rc;
}

static bool scan_json_number(const char *p, const char **end_out) {
    const char *q = p;
    if (*q == '-') q++;
    const char *d0 = q;
    while (*q >= '0' && *q <= '9') q++;
    if (q == d0) return false;
    if (*q == '.') {
        q++;
        const char *d1 = q;
        while (*q >= '0' && *q <= '9') q++;
        if (q == d1) return false;
    }
    if (end_out) *end_out = q;
    return true;
}

static int cmd_pencil(ctx_t *ctx, int argc, char **argv) {
    if (argc < 1 || strcmp(argv[0], "draw") != 0) {
        err1("opad-ctl: pencil requires 'draw'\n");
        return 2;
    }
    const char *tile_id = NULL, *color = NULL, *tool = NULL, *width_str = NULL;
    const char *json_arg = NULL, *file_arg = NULL, *points_arg = NULL;
    bool clear_flag = false, normalized = false;
    bool has_ws = false;
    long long ws = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--id") == 0 && i + 1 < argc) tile_id = argv[++i];
        else if ((strcmp(argv[i], "--workspace") == 0 || strcmp(argv[i], "--ws") == 0) && i + 1 < argc) {
            if (!parse_ll(argv[++i], &ws) || ws < 1 || ws > 9) { err1("opad-ctl: workspace must be 1..9\n"); return 2; }
            has_ws = true;
        } else if (strcmp(argv[i], "--clear") == 0) clear_flag = true;
        else if (strcmp(argv[i], "--normalized") == 0) normalized = true;
        else if (strcmp(argv[i], "--color") == 0 && i + 1 < argc) color = argv[++i];
        else if (strcmp(argv[i], "--tool") == 0 && i + 1 < argc) tool = argv[++i];
        else if (strcmp(argv[i], "--width") == 0 && i + 1 < argc) {
            const char *w = argv[++i], *we = NULL;
            if (!scan_json_number(w, &we) || *we != '\0' || w[0] == '-') {
                err1("opad-ctl: bad --width\n");
                return 2;
            }
            width_str = w;
        } else if (strcmp(argv[i], "--json") == 0 && i + 1 < argc) json_arg = argv[++i];
        else if (strcmp(argv[i], "--file") == 0 && i + 1 < argc) file_arg = argv[++i];
        else if (strcmp(argv[i], "--points") == 0 && i + 1 < argc) points_arg = argv[++i];
        else {
            err3("opad-ctl: unknown pencil draw option '", argv[i], "'\n");
            return 2;
        }
    }

    if (json_arg || file_arg) {
        buf_t raw = {0};
        if (file_arg) {
            if (strcmp(file_arg, "-") == 0) {
                char tmp[4096];
                ssize_t n;
                while ((n = read(STDIN_FILENO, tmp, sizeof(tmp))) > 0) buf_append(&raw, tmp, (size_t)n);
            } else if (!read_file_all(file_arg, &raw)) {
                err3("opad-ctl: cannot read file '", file_arg, "'\n");
                return 2;
            }
        } else {
            buf_appends(&raw, json_arg);
        }
        const char *p = raw.data ? raw.data : "";
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
        if (*p == '{') {
            if (!tile_id && !has_ws && !clear_flag && !normalized) {
                int rc = do_json_req(ctx, "POST", "/v1/pencil/draw", p);
                buf_free(&raw);
                return rc;
            }
            size_t len = strlen(p);
            while (len > 0 && (p[len - 1] == ' ' || p[len - 1] == '\t' || p[len - 1] == '\r' || p[len - 1] == '\n')) len--;
            if (len < 2 || p[len - 1] != '}') {
                err1("opad-ctl: invalid JSON object for pencil draw\n");
                buf_free(&raw);
                return 2;
            }
            buf_t merged = {0};
            buf_append(&merged, p, len - 1);
            size_t inner = len - 2;
            while (inner > 0 && (p[inner] == ' ' || p[inner] == '\t' || p[inner] == '\r' || p[inner] == '\n')) inner--;
            bool has_fields = (inner > 0);
            if (tile_id) {
                if (has_fields) buf_appendc(&merged, ',');
                buf_appends(&merged, "\"id\":");
                j_escape_str(&merged, tile_id);
                has_fields = true;
            }
            if (has_ws) {
                char num[32];
                snprintf(num, sizeof(num), "%lld", ws);
                if (has_fields) buf_appendc(&merged, ',');
                buf_appends(&merged, "\"workspace\":");
                buf_appends(&merged, num);
                has_fields = true;
            }
            if (clear_flag) {
                if (has_fields) buf_appendc(&merged, ',');
                buf_appends(&merged, "\"clear\":true");
                has_fields = true;
            }
            if (normalized) {
                if (has_fields) buf_appendc(&merged, ',');
                buf_appends(&merged, "\"normalized\":true");
            }
            buf_appendc(&merged, '}');
            int rc = do_json_req(ctx, "POST", "/v1/pencil/draw", merged.data);
            buf_free(&merged);
            buf_free(&raw);
            return rc;
        } else if (*p == '[') {
            jbuf_t j;
            j_init(&j);
            j_str(&j, "id", tile_id);
            if (has_ws) j_int(&j, "workspace", ws);
            if (clear_flag) j_bool(&j, "clear", true);
            if (normalized) j_bool(&j, "normalized", true);
            j_raw(&j, "strokes", p);
            int rc = do_json_req(ctx, "POST", "/v1/pencil/draw", j_finish(&j));
            j_free(&j);
            buf_free(&raw);
            return rc;
        } else {
            err1("opad-ctl: pencil JSON must start with '{' or '['\n");
            buf_free(&raw);
            return 2;
        }
    }

    if (points_arg) {
        buf_t pts = {0};
        buf_appendc(&pts, '[');
        int count = 0;
        const char *q = points_arg;
        while (*q) {
            while (*q == ' ' || *q == ';' || *q == '\t') q++;
            if (!*q) break;
            const char *xs = q, *xe = NULL, *ys = NULL, *ye = NULL;
            if (!scan_json_number(xs, &xe)) { err1("opad-ctl: bad x in --points\n"); buf_free(&pts); return 2; }
            const char *sp = xe;
            while (*sp == ' ' || *sp == '\t') sp++;
            if (*sp != ',') { err1("opad-ctl: expected ',' in --points\n"); buf_free(&pts); return 2; }
            ys = sp + 1;
            while (*ys == ' ' || *ys == '\t') ys++;
            if (!scan_json_number(ys, &ye)) { err1("opad-ctl: bad y in --points\n"); buf_free(&pts); return 2; }
            const char *tail = ye;
            while (*tail == ' ' || *tail == '\t') tail++;
            if (*tail != '\0' && *tail != ';') { err1("opad-ctl: expected ';' in --points\n"); buf_free(&pts); return 2; }
            if (count > 0) buf_appendc(&pts, ',');
            buf_appendc(&pts, '[');
            buf_append(&pts, xs, (size_t)(xe - xs));
            buf_appendc(&pts, ',');
            buf_append(&pts, ys, (size_t)(ye - ys));
            buf_appendc(&pts, ']');
            count++;
            q = (*tail == ';') ? (tail + 1) : tail;
        }
        buf_appendc(&pts, ']');
        if (count == 0) {
            err1("opad-ctl: --points requires at least one x,y pair\n");
            buf_free(&pts);
            return 2;
        }
        buf_t st = {0};
        buf_appends(&st, "[{");
        bool sf = false;
        if (color) { buf_appends(&st, "\"color\":"); j_escape_str(&st, color); sf = true; }
        if (width_str) {
            if (sf) buf_appendc(&st, ',');
            buf_appends(&st, "\"width\":");
            buf_appends(&st, width_str);
            sf = true;
        }
        if (tool) {
            if (sf) buf_appendc(&st, ',');
            buf_appends(&st, "\"tool\":");
            j_escape_str(&st, tool);
            sf = true;
        }
        if (sf) buf_appendc(&st, ',');
        buf_appends(&st, "\"points\":");
        buf_appends(&st, pts.data);
        buf_appends(&st, "}]");

        jbuf_t j;
        j_init(&j);
        j_str(&j, "id", tile_id);
        if (has_ws) j_int(&j, "workspace", ws);
        if (clear_flag) j_bool(&j, "clear", true);
        if (normalized) j_bool(&j, "normalized", true);
        j_raw(&j, "strokes", st.data);
        int rc = do_json_req(ctx, "POST", "/v1/pencil/draw", j_finish(&j));
        j_free(&j);
        buf_free(&st);
        buf_free(&pts);
        return rc;
    }

    if (clear_flag) {
        jbuf_t j;
        j_init(&j);
        j_str(&j, "id", tile_id);
        if (has_ws) j_int(&j, "workspace", ws);
        j_bool(&j, "clear", true);
        j_raw(&j, "strokes", "[]");
        int rc = do_json_req(ctx, "POST", "/v1/pencil/draw", j_finish(&j));
        j_free(&j);
        return rc;
    }

    err1("opad-ctl: pencil draw requires --json, --file, --points, or --clear\n");
    return 2;
}

static int cmd_bg(ctx_t *ctx, int argc, char **argv) {
    const char *session = NULL;
    int idx = 0;
    while (idx < argc) {
        if (strcmp(argv[idx], "--session") == 0 && idx + 1 < argc) {
            session = argv[idx + 1];
            idx += 2;
        } else {
            break;
        }
    }
    if (idx >= argc) {
        err1("opad-ctl: bg requires a subcommand (sessions|open|tiles|batch|web|term|content|screenshot|wait|clip|clean)\n");
        return 2;
    }
    const char *sub = argv[idx++];
    int rem_c = argc - idx;
    char **rem_v = argv + idx;

    if (strcmp(sub, "sessions") == 0) {
        return do_json_req(ctx, "GET", "/v1/bg/sessions", NULL);
    }
    if (strcmp(sub, "tiles") == 0) {
        buf_t path;
        buf_init(&path);
        buf_appends(&path, "/v1/bg/tiles");
        bool has_q = false;
        query_add(&path, &has_q, "session", session);
        int rc = do_json_req(ctx, "GET", path.data, NULL);
        buf_free(&path);
        return rc;
    }
    if (strcmp(sub, "open") == 0) return cmd_open(ctx, rem_c, rem_v, "/v1/bg/open", session);
    if (strcmp(sub, "web") == 0) return cmd_web(ctx, rem_c, rem_v, "/v1/bg/web", session);
    if (strcmp(sub, "term") == 0 || strcmp(sub, "terminal") == 0) return cmd_term(ctx, rem_c, rem_v, "/v1/bg/terminal", session);
    if (strcmp(sub, "batch") == 0) return cmd_batch(ctx, rem_c, rem_v, "/v1/bg/batch", session);
    if (strcmp(sub, "screenshot") == 0 || strcmp(sub, "screen") == 0) {
        /* Pass --session through if provided */
        if (session) {
            char *nargv[64];
            int nargc = 0;
            nargv[nargc++] = "--session";
            nargv[nargc++] = (char *)session;
            for (int i = 0; i < rem_c && nargc < 63; i++) nargv[nargc++] = rem_v[i];
            return cmd_screenshot(ctx, nargc, nargv, "/v1/bg/screen");
        }
        return cmd_screenshot(ctx, rem_c, rem_v, "/v1/bg/screen");
    }
    if (strcmp(sub, "content") == 0 || strcmp(sub, "read") == 0) {
        buf_t path;
        buf_init(&path);
        buf_appends(&path, "/v1/bg/content");
        bool has_q = false;
        query_add(&path, &has_q, "session", session);
        if (rem_c >= 1) query_add(&path, &has_q, "id", rem_v[0]);
        int rc = do_json_req(ctx, "GET", path.data, NULL);
        buf_free(&path);
        return rc;
    }
    if (strcmp(sub, "clean") == 0) {
        jbuf_t j;
        j_init(&j);
        j_str(&j, "session", session);
        int rc = do_json_req(ctx, "POST", "/v1/bg/clean", j_finish(&j));
        j_free(&j);
        return rc;
    }
    if (strcmp(sub, "clip") == 0) {
        if (rem_c == 0 || strcmp(rem_v[0], "get") == 0) {
            buf_t path;
            buf_init(&path);
            buf_appends(&path, "/v1/bg/clip");
            bool has_q = false;
            query_add(&path, &has_q, "session", session);
            int rc = do_json_req(ctx, "GET", path.data, NULL);
            buf_free(&path);
            return rc;
        }
        const char *val = (strcmp(rem_v[0], "set") == 0 && rem_c >= 2) ? rem_v[1] : rem_v[0];
        jbuf_t j;
        j_init(&j);
        j_str(&j, "session", session);
        j_str(&j, "text", val);
        int rc = do_json_req(ctx, "POST", "/v1/bg/clip", j_finish(&j));
        j_free(&j);
        return rc;
    }

    /* Generic pass-through to /v1/bg/<sub> with optional JSON payload */
    buf_t path;
    buf_init(&path);
    buf_appends(&path, "/v1/bg/");
    buf_appends(&path, sub);
    if (rem_c == 0) {
        bool has_q = false;
        query_add(&path, &has_q, "session", session);
        int rc = do_json_req(ctx, "GET", path.data, NULL);
        buf_free(&path);
        return rc;
    }
    int rc = do_json_req(ctx, "POST", path.data, rem_v[0]);
    buf_free(&path);
    return rc;
}

static int dispatch(ctx_t *ctx, int argc, char **argv);

static int tokenize_line(char *line, char **out, int max_toks) {
    int n = 0;
    char *p = line;
    while (*p && n < max_toks) {
        while (*p && isspace((unsigned char)*p)) p++;
        if (!*p) break;
        if (*p == '#' && n == 0) return 0;
        char *dst = p;
        out[n++] = dst;
        while (*p && !isspace((unsigned char)*p)) {
            if (*p == '"' || *p == '\'') {
                char q = *p++;
                while (*p && *p != q) {
                    if (q == '"' && *p == '\\' && p[1]) p++;
                    *dst++ = *p++;
                }
                if (*p == q) p++;
            } else if (*p == '\\' && p[1]) {
                p++;
                *dst++ = *p++;
            } else {
                *dst++ = *p++;
            }
        }
        if (*p) p++;
        *dst = '\0';
    }
    return n;
}

static int cmd_pipe(ctx_t *ctx) {
    char *line = NULL;
    size_t cap = 0;
    int last_rc = 0;
    while (getline(&line, &cap, stdin) >= 0) {
        char *argv[128];
        int argc = tokenize_line(line, argv, 128);
        if (argc == 0) continue;
        if (strcmp(argv[0], "quit") == 0 || strcmp(argv[0], "exit") == 0) break;
        int rc = dispatch(ctx, argc, argv);
        if (rc != 0) last_rc = rc;
    }
    free(line);
    return last_rc;
}

static int dispatch(ctx_t *ctx, int argc, char **argv) {
    if (argc < 1) return 2;
    const char *c = argv[0];
    int ac = argc - 1;
    char **av = argv + 1;

    if (strcmp(c, "what") == 0) {
        bool tiles = false, has_ws = false;
        long long ws = 0;
        for (int i = 0; i < ac; i++) {
            if (strcmp(av[i], "--tiles") == 0) tiles = true;
            else if ((strcmp(av[i], "--workspace") == 0 || strcmp(av[i], "--ws") == 0) && i + 1 < ac) {
                if (!parse_ll(av[++i], &ws) || ws < 1 || ws > 9) { err1("opad-ctl: workspace must be 1..9\n"); return 2; }
                has_ws = true;
                tiles = true;
            } else { err3("opad-ctl: unknown what option '", av[i], "'\n"); return 2; }
        }
        char path[64];
        if (has_ws) snprintf(path, sizeof(path), "/v1/what?tiles=1&workspace=%lld", ws);
        else snprintf(path, sizeof(path), "%s", tiles ? "/v1/what?tiles=1" : "/v1/what");
        return do_json_req(ctx, "GET", path, NULL);
    }
    if (strcmp(c, "state") == 0) return do_json_req(ctx, "GET", "/v1/state", NULL);
    if (strcmp(c, "capabilities") == 0) return do_json_req(ctx, "GET", "/v1/capabilities", NULL);
    if (strcmp(c, "themes") == 0) return do_json_req(ctx, "GET", "/v1/themes", NULL);
    if (strcmp(c, "fingerprint") == 0) return do_json_req(ctx, "GET", "/v1/fingerprint", NULL);
    if (strcmp(c, "reload-config") == 0) return do_json_req(ctx, "POST", "/v1/config/reload", "{}");

    if (strcmp(c, "settings") == 0) {
        if (ac == 0) return do_json_req(ctx, "GET", "/v1/settings", NULL);
        jbuf_t j;
        j_init(&j);
        for (int i = 0; i < ac; i++) {
            if (!append_setting_pair(&j, av[i])) { j_free(&j); return 2; }
        }
        int rc = do_json_req(ctx, "POST", "/v1/settings", j_finish(&j));
        j_free(&j);
        return rc;
    }

    if (strcmp(c, "theme") == 0) {
        if (ac < 1) { err1("opad-ctl: theme requires NAME\n"); return 2; }
        jbuf_t j;
        j_init(&j);
        j_str(&j, "theme", av[0]);
        int rc = do_json_req(ctx, "POST", "/v1/settings", j_finish(&j));
        j_free(&j);
        return rc;
    }

    if (strcmp(c, "wallpaper") == 0) {
        const char *target = ac >= 1 ? av[0] : "next";
        if (strcasecmp(target, "next") == 0) {
            return do_json_req(ctx, "POST", "/v1/action", "{\"action\":\"cycle-wallpaper\"}");
        }
        long long idx = 0;
        if (!parse_ll(target, &idx) || idx < 0) {
            err1("opad-ctl: wallpaper target must be 'next' or a non-negative integer\n");
            return 2;
        }
        jbuf_t j;
        j_init(&j);
        j_int(&j, "wallpaperIndex", idx);
        int rc = do_json_req(ctx, "POST", "/v1/settings", j_finish(&j));
        j_free(&j);
        return rc;
    }

    if (strcmp(c, "ws") == 0 || strcmp(c, "workspace") == 0) {
        long long n = 0;
        if (ac < 1 || !parse_ll(av[0], &n)) { err1("opad-ctl: ws requires integer N\n"); return 2; }
        jbuf_t j;
        j_init(&j);
        j_int(&j, "workspace", n);
        int rc = do_json_req(ctx, "POST", "/v1/workspace", j_finish(&j));
        j_free(&j);
        return rc;
    }

    if (strcmp(c, "action") == 0) {
        if (ac < 1) { err1("opad-ctl: action requires NAME\n"); return 2; }
        jbuf_t j;
        j_init(&j);
        j_str(&j, "action", av[0]);
        int rc = do_json_req(ctx, "POST", "/v1/action", j_finish(&j));
        j_free(&j);
        return rc;
    }

    if (strcmp(c, "open") == 0) return cmd_open(ctx, ac, av, "/v1/tile/open", NULL);
    if (strcmp(c, "pencil") == 0) return cmd_pencil(ctx, ac, av);

    if (strcmp(c, "close") == 0) {
        const char *id = NULL;
        bool has_ws = false;
        long long ws_num = 0;
        for (int i = 0; i < ac; i++) {
            if ((strcmp(av[i], "--workspace") == 0 || strcmp(av[i], "--ws") == 0) && i + 1 < ac) {
                if (!parse_ll(av[++i], &ws_num) || ws_num < 1 || ws_num > 9) {
                    err1("opad-ctl: --workspace must be 1..9\n");
                    return 2;
                }
                has_ws = true;
            } else if (!id) {
                id = av[i];
            }
        }
        jbuf_t j;
        j_init(&j);
        j_str(&j, "id", id);
        if (has_ws) j_int(&j, "workspace", ws_num);
        int rc = do_json_req(ctx, "POST", "/v1/tile/close", j_finish(&j));
        j_free(&j);
        return rc;
    }

    if (strcmp(c, "focus") == 0) {
        if (ac < 1) { err1("opad-ctl: focus requires ID\n"); return 2; }
        jbuf_t j;
        j_init(&j);
        j_str(&j, "id", av[0]);
        int rc = do_json_req(ctx, "POST", "/v1/tile/focus", j_finish(&j));
        j_free(&j);
        return rc;
    }

    if (strcmp(c, "float") == 0) {
        const char *id = NULL;
        bool on = false, off = false;
        for (int i = 0; i < ac; i++) {
            if (strcmp(av[i], "--on") == 0) on = true;
            else if (strcmp(av[i], "--off") == 0) off = true;
            else if (!id) id = av[i];
        }
        jbuf_t j;
        j_init(&j);
        j_str(&j, "id", id);
        if (on || off) j_bool(&j, "floating", on);
        else j_bool(&j, "toggleFloat", true);
        int rc = do_json_req(ctx, "POST", "/v1/tile/layout", j_finish(&j));
        j_free(&j);
        return rc;
    }

    if (strcmp(c, "move") == 0) {
        const char *id = NULL;
        bool has_ws = false;
        long long ws = 0;
        for (int i = 0; i < ac; i++) {
            if ((strcmp(av[i], "--workspace") == 0 || strcmp(av[i], "--ws") == 0) && i + 1 < ac) {
                if (!parse_ll(av[++i], &ws)) return 2;
                has_ws = true;
            } else if (!id && ac >= 2 && !has_ws && av[i + 1][0] != '-') {
                id = av[i];
            } else if (!has_ws && parse_ll(av[i], &ws)) {
                has_ws = true;
            } else if (!id) {
                id = av[i];
            }
        }
        if (!has_ws) { err1("opad-ctl: move requires workspace N\n"); return 2; }
        jbuf_t j;
        j_init(&j);
        j_str(&j, "id", id);
        j_int(&j, "workspace", ws);
        int rc = do_json_req(ctx, "POST", "/v1/tile/move", j_finish(&j));
        j_free(&j);
        return rc;
    }

    if (strcmp(c, "fullscreen") == 0) {
        const char *id = NULL;
        bool on = false, off = false;
        for (int i = 0; i < ac; i++) {
            if (strcmp(av[i], "--on") == 0) on = true;
            else if (strcmp(av[i], "--off") == 0) off = true;
            else if (!id) id = av[i];
        }
        jbuf_t j;
        j_init(&j);
        j_str(&j, "id", id);
        if (on || off) j_bool(&j, "fullscreen", on);
        else j_bool(&j, "toggle", true);
        int rc = do_json_req(ctx, "POST", "/v1/tile/fullscreen", j_finish(&j));
        j_free(&j);
        return rc;
    }

    if (strcmp(c, "resize") == 0) {
        const char *id = NULL;
        const char *delta = NULL;
        if (ac == 1) {
            delta = av[0];
        } else if (ac == 2) {
            id = av[0];
            delta = av[1];
        } else {
            err1("opad-ctl: resize expects [ID] DELTA\n");
            return 2;
        }
        if (!is_json_number(delta)) {
            err1("opad-ctl: resize delta must be a number\n");
            return 2;
        }
        jbuf_t j;
        j_init(&j);
        j_str(&j, "id", id);
        j_raw(&j, "delta", delta);
        int rc = do_json_req(ctx, "POST", "/v1/tile/resize", j_finish(&j));
        j_free(&j);
        return rc;
    }

    if (strcmp(c, "content") == 0 || strcmp(c, "read") == 0) {
        buf_t path;
        buf_init(&path);
        buf_appends(&path, "/v1/tile/content");
        bool has_q = false;
        if (ac >= 1) query_add(&path, &has_q, "id", av[0]);
        int rc = do_json_req(ctx, "GET", path.data, NULL);
        buf_free(&path);
        return rc;
    }

    if (strcmp(c, "term") == 0) return cmd_term(ctx, ac, av, "/v1/terminal/input", NULL);
    if (strcmp(c, "web") == 0) return cmd_web(ctx, ac, av, "/v1/web", NULL);
    if (strcmp(c, "batch") == 0) return cmd_batch(ctx, ac, av, "/v1/batch", NULL);
    if (strcmp(c, "screenshot") == 0) return cmd_screenshot(ctx, ac, av, "/v1/screenshot");
    if (strcmp(c, "bg") == 0) return cmd_bg(ctx, ac, av);
    if (strcmp(c, "pipe") == 0) return cmd_pipe(ctx);

    if (strcmp(c, "toast") == 0) {
        if (ac < 1) { err1("opad-ctl: toast requires TEXT\n"); return 2; }
        const char *text = NULL;
        const char *dur = NULL;
        for (int i = 0; i < ac; i++) {
            if (strcmp(av[i], "--duration") == 0 && i + 1 < ac) {
                dur = av[++i];
                if (!is_json_number(dur)) return 2;
            } else if (!text) text = av[i];
        }
        jbuf_t j;
        j_init(&j);
        j_str(&j, "text", text);
        if (dur) j_raw(&j, "duration", dur);
        int rc = do_json_req(ctx, "POST", "/v1/toast", j_finish(&j));
        j_free(&j);
        return rc;
    }

    if (strcmp(c, "notify") == 0) {
        const char *summary = NULL, *body = NULL, *app = NULL, *urgency = NULL;
        const char *replaces = NULL, *group = NULL, *glyph = NULL, *tile = NULL;
        bool sticky = false, transient = false, has_timeout = false, has_ws = false;
        long long timeout_ms = 0, ws_num = 0;
        for (int i = 0; i < ac; i++) {
            if (strcmp(av[i], "--app") == 0 && i + 1 < ac) app = av[++i];
            else if (strcmp(av[i], "--urgency") == 0 && i + 1 < ac) urgency = av[++i];
            else if (strcmp(av[i], "--replaces") == 0 && i + 1 < ac) replaces = av[++i];
            else if (strcmp(av[i], "--group") == 0 && i + 1 < ac) group = av[++i];
            else if (strcmp(av[i], "--glyph") == 0 && i + 1 < ac) glyph = av[++i];
            else if (strcmp(av[i], "--tile") == 0 && i + 1 < ac) tile = av[++i];
            else if (strcmp(av[i], "--workspace") == 0 && i + 1 < ac) {
                if (!parse_ll(av[++i], &ws_num) || ws_num < 1 || ws_num > 9) {
                    err1("opad-ctl: --workspace must be 1..9\n");
                    return 2;
                }
                has_ws = true;
            }
            else if (strcmp(av[i], "--sticky") == 0) sticky = true;
            else if (strcmp(av[i], "--transient") == 0) transient = true;
            else if (strcmp(av[i], "--timeout") == 0 && i + 1 < ac) {
                if (!parse_ll(av[++i], &timeout_ms)) return 2;
                has_timeout = true;
            } else if (!summary) summary = av[i];
            else if (!body) body = av[i];
        }
        if (!summary) { err1("opad-ctl: notify requires TITLE [BODY]\n"); return 2; }
        jbuf_t j;
        j_init(&j);
        j_str(&j, "summary", summary);
        j_str(&j, "body", body);
        j_str(&j, "app", app);
        j_str(&j, "urgency", urgency);
        if (sticky) j_bool(&j, "sticky", true);
        if (transient) j_bool(&j, "transient", true);
        if (has_timeout) j_int(&j, "timeout", timeout_ms);
        j_str(&j, "replacesId", replaces);
        j_str(&j, "groupKey", group);
        j_str(&j, "glyph", glyph);
        if (has_ws) j_int(&j, "workspace", ws_num);
        j_str(&j, "tile", tile);
        int rc = do_json_req(ctx, "POST", "/v1/notify", j_finish(&j));
        j_free(&j);
        return rc;
    }

    err3("opad-ctl: unknown command '", c, "' (run --help)\n");
    return 2;
}

static void print_help(void) {
    puts(
        "opad-ctl (tiny C11 v" OPAD_CTL_VERSION ") - fast CLI for OPad Control API v2/v3\n"
        "\n"
        "Usage: opad-ctl [--url URL] [--token TOK] [--timeout SEC] [--json|--compact] COMMAND [ARGS...]\n"
        "\n"
        "Commands:\n"
        "  what [--tiles]                    Compact orientation (+ active tiles)\n"
        "  state | capabilities | themes     Inspect shell state, capabilities, or themes\n"
        "  settings [KEY=VAL ...]            Read or atomically patch live settings\n"
        "  theme NAME | wallpaper [next|N]   Switch theme or wallpaper\n"
        "  ws N | action NAME                Switch workspace 1..9 or run WM action\n"
        "  open KIND [URL] [--workspace N] [--floating] [--wait-ready MS]\n"
        "  close [ID] | focus ID | float [ID] [--on|--off] | fullscreen [ID] [--on|--off]\n"
        "  move [ID] WS | resize [ID] DELTA | content [ID] | read [ID]\n"
        "  term send [--id ID] [--wait-idle MS] [--timeout MS] TEXT\n"
        "  term key [--id ID] KEY | term reconnect [--id ID]\n"
        "  web elements|click|fill|navigate|wait|read|scroll|press|back|forward|reload ...\n"
        "  batch JSON_OR_FILE [--no-atomic] [--restore-focus] [--continue] [--delay MS]\n"
        "  screenshot [-o FILE] [--som] [--grid N] [--etag TAG] [--workspace N]\n"
        "  notify TITLE [BODY] [--app A] [--workspace N] [--tile UUID] | toast TEXT | fingerprint\n"
        "  bg [--session NAME] ...           Background agent space (/v1/bg/*)\n"
        "  pipe                              Read commands from stdin over 1 Keep-Alive TCP socket\n"
    );
}

int main(int argc, char **argv) {
    const char *url_arg = NULL;
    const char *tok_arg = NULL;
    int timeout_sec = 20;
    bool compact = false;
    bool force_json = false;

    int i = 1;
    while (i < argc) {
        if ((strcmp(argv[i], "--url") == 0 || strcmp(argv[i], "--host") == 0) && i + 1 < argc) {
            url_arg = argv[i + 1];
            i += 2;
        } else if (strcmp(argv[i], "--token") == 0 && i + 1 < argc) {
            tok_arg = argv[i + 1];
            i += 2;
        } else if (strcmp(argv[i], "--timeout") == 0 && i + 1 < argc) {
            long long t = 20;
            if (!parse_ll(argv[i + 1], &t) || t <= 0) {
                err1("opad-ctl: invalid --timeout\n");
                return 2;
            }
            timeout_sec = (int)t;
            i += 2;
        } else if (strcmp(argv[i], "--compact") == 0) {
            compact = true;
            i++;
        } else if (strcmp(argv[i], "--json") == 0) {
            force_json = true;
            i++;
        } else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            print_help();
            return 0;
        } else if (strcmp(argv[i], "--version") == 0 || strcmp(argv[i], "-V") == 0) {
            puts("opad-ctl-tiny " OPAD_CTL_VERSION);
            return 0;
        } else {
            break;
        }
    }

    if (i >= argc) {
        print_help();
        return 2;
    }

    char cfg_host[256] = {0};
    char cfg_tok[256] = {0};
    const char *env_url = getenv("OPAD_URL");
    const char *env_tok = getenv("OPAD_TOKEN");
    if ((!url_arg && (!env_url || !*env_url)) || (!tok_arg && (!env_tok || !*env_tok))) {
        load_config_defaults(cfg_host, sizeof(cfg_host), cfg_tok, sizeof(cfg_tok));
    }

    const char *raw_url = url_arg ? url_arg : ((env_url && *env_url) ? env_url : (cfg_host[0] ? cfg_host : NULL));
    const char *token = tok_arg ? tok_arg : ((env_tok && *env_tok) ? env_tok : (cfg_tok[0] ? cfg_tok : NULL));

    target_t target;
    if (!parse_target(raw_url, &target)) {
        err3("opad-ctl: bad target '", raw_url ? raw_url : "", "'\n");
        return 2;
    }

    http_conn_t conn;
    http_conn_init(&conn, &target, timeout_sec);

    ctx_t ctx;
    ctx.conn = &conn;
    ctx.token = token;
    ctx.compact = compact;
    ctx.force_json = force_json;

    int rc = dispatch(&ctx, argc - i, argv + i);
    http_conn_free(&conn);
    return rc;
}
