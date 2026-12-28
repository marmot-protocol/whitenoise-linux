// One-shot Nostr fetch over a websocket: dial, send one REQ, hand back
// the first EVENT message, hang up. libcurl supplies the socket and the
// TLS (CONNECT_ONLY over https://); the upgrade handshake and the frame
// codec live here so the build does not need curl's ws API, which the
// libcurl in Ubuntu 24.04 (8.5) ships without.
//
//   nevent.odin ──wn_ws_run──▶ ws_shim.c ──libcurl──▶ wss://relay
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <windows.h>
#endif
#include <curl/curl.h>
#include <limits.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include "network_proxy.h"

static int64_t now_ms(void) {
#ifdef _WIN32
    return (int64_t)GetTickCount64();
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
#endif
}

struct ws_fetch {
    CURL *curl;
    CURLM *multi;
    atomic_int cancelled;
};

static int ws_expired(struct ws_fetch *f, int64_t deadline) {
    return atomic_load(&f->cancelled) || now_ms() >= deadline;
}

// Block on the curl socket until it is readable/writable, the deadline
// passes or wn_ws_cancel wakes the wait. 0 = try again, -1 = give up.
static int wait_sock(struct ws_fetch *f, short events, int64_t deadline) {
    curl_socket_t s;
    if (curl_easy_getinfo(f->curl, CURLINFO_ACTIVESOCKET, &s) != CURLE_OK ||
        ws_expired(f, deadline)) {
        return -1;
    }
    struct curl_waitfd fd = {.fd = s, .events = events};
    int64_t left = deadline - now_ms();
    if (left > 0 && curl_multi_poll(f->multi, &fd, 1, (int)left, NULL) != CURLM_OK) {
        return -1;
    }
    return ws_expired(f, deadline) ? -1 : 0;
}

static int ws_connect(struct ws_fetch *f, int64_t deadline) {
    if (curl_multi_add_handle(f->multi, f->curl) != CURLM_OK) {
        return -1;
    }
    while (!ws_expired(f, deadline)) {
        int running = 0, queued = 0;
        if (curl_multi_perform(f->multi, &running) != CURLM_OK) {
            return -1;
        }
        CURLMsg *message = curl_multi_info_read(f->multi, &queued);
        if (message) {
            return message->msg == CURLMSG_DONE && message->data.result == CURLE_OK ? 0 : -1;
        }
        int64_t left = deadline - now_ms();
        if (left > 0 && curl_multi_poll(f->multi, NULL, 0, (int)left, NULL) != CURLM_OK) {
            return -1;
        }
    }
    return -1;
}

static int send_all(struct ws_fetch *f, const unsigned char *b, size_t n, int64_t deadline) {
    while (n > 0) {
        if (ws_expired(f, deadline)) {
            return -1;
        }
        size_t sent = 0;
        CURLcode r = curl_easy_send(f->curl, b, n, &sent);
        if (r == CURLE_AGAIN) {
            if (wait_sock(f, CURL_WAIT_POLLOUT, deadline) < 0) {
                return -1;
            }
            continue;
        }
        if (r != CURLE_OK) {
            return -1;
        }
        b += sent;
        n -= sent;
    }
    return 0;
}

static int recv_all(struct ws_fetch *f, unsigned char *b, size_t n, int64_t deadline) {
    while (n > 0) {
        if (ws_expired(f, deadline)) {
            return -1;
        }
        size_t got = 0;
        CURLcode r = curl_easy_recv(f->curl, b, n, &got);
        if (r == CURLE_AGAIN) {
            if (wait_sock(f, CURL_WAIT_POLLIN, deadline) < 0) {
                return -1;
            }
            continue;
        }
        if (r != CURLE_OK || got == 0) {
            return -1;
        }
        b += got;
        n -= got;
    }
    return 0;
}

enum ws_opcode { WS_CONTINUATION, WS_TEXT, WS_BINARY, WS_CLOSE = 8, WS_PING, WS_PONG };

// One masked frame, the client side of RFC 6455 §5.2.
static int send_frame(struct ws_fetch *f, enum ws_opcode op, const unsigned char *msg, size_t n,
                      int64_t deadline) {
    unsigned char hdr[14];
    size_t hl = 2;
    hdr[0] = 0x80 | (unsigned char)op;
    if (n < 126) {
        hdr[1] = 0x80 | (unsigned char)n;
    } else if (n < 65536) {
        hdr[1] = 0x80 | 126;
        hdr[2] = (unsigned char)(n >> 8);
        hdr[3] = (unsigned char)n;
        hl = 4;
    } else {
        hdr[1] = 0x80 | 127;
        for (int i = 0; i < 8; i++) {
            hdr[2 + i] = (unsigned char)(n >> (56 - 8 * i));
        }
        hl = 10;
    }
    unsigned char mask[4] = {(unsigned char)rand(), (unsigned char)rand(), (unsigned char)rand(),
                             (unsigned char)rand()};
    memcpy(hdr + hl, mask, 4);
    hl += 4;
    unsigned char *body = malloc(n ? n : 1);
    if (!body) {
        return -1;
    }
    for (size_t i = 0; i < n; i++) {
        body[i] = msg[i] ^ mask[i & 3];
    }
    int ok = send_all(f, hdr, hl, deadline) == 0 && send_all(f, body, n, deadline) == 0;
    free(body);
    return ok ? 0 : -1;
}

static int recv_payload(struct ws_fetch *f, unsigned char *out, size_t n,
                        const unsigned char mask[4], int64_t deadline) {
    if (recv_all(f, out, n, deadline) < 0) {
        return -1;
    }
    for (size_t i = 0; i < n; i++) {
        out[i] ^= mask[i & 3];
    }
    return 0;
}

// Read one complete message into out (fragments concatenated, pings
// between them answered). Returns its length, 0 for a binary message or
// one the buffer cannot hold, -1 on close, bad framing or socket error.
static long recv_message(struct ws_fetch *f, unsigned char *out, size_t cap, int64_t deadline) {
    size_t len = 0;
    int started = 0, dropped = 0;
    for (;;) {
        unsigned char h[2];
        if (recv_all(f, h, 2, deadline) < 0) {
            return -1;
        }
        int fin = h[0] & 0x80, op = h[0] & 0x0F, masked = h[1] & 0x80;
        uint64_t n = h[1] & 0x7F;
        int extended = n == 126 ? 2 : n == 127 ? 8 : 0;
        if (extended) {
            unsigned char e[8];
            if (recv_all(f, e, (size_t)extended, deadline) < 0) {
                return -1;
            }
            n = 0;
            for (int i = 0; i < extended; i++) {
                n = (n << 8) | e[i];
            }
        }
        unsigned char mask[4] = {0};
        if (masked && recv_all(f, mask, 4, deadline) < 0) {
            return -1;
        }
        if (op >= WS_CLOSE) {
            unsigned char control[125];
            if (!fin || n > sizeof control || (op != WS_PING && op != WS_PONG) ||
                recv_payload(f, control, (size_t)n, mask, deadline) < 0 ||
                (op == WS_PING && send_frame(f, WS_PONG, control, (size_t)n, deadline) < 0)) {
                return -1;
            }
            continue;
        }
        if (op > WS_BINARY || started != (op == WS_CONTINUATION)) {
            return -1;
        }
        started = 1;
        // len stays within cap; subtract before comparing an untrusted 64-bit length.
        dropped |= op == WS_BINARY || n > cap - len;
        if (dropped) {
            unsigned char sink[4096];
            while (n > 0) {
                size_t chunk = n < sizeof sink ? (size_t)n : sizeof sink;
                if (recv_all(f, sink, chunk, deadline) < 0) {
                    return -1;
                }
                n -= chunk;
            }
        } else {
            if (recv_payload(f, out + len, (size_t)n, mask, deadline) < 0) {
                return -1;
            }
            len += (size_t)n;
        }
        if (fin) {
            return dropped ? 0 : (long)len;
        }
    }
}

static const char B64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

static void ws_base64(const unsigned char *raw, size_t n, char *out) {
    for (size_t i = 0; i < n; i += 3) {
        uint32_t v = (uint32_t)raw[i] << 16 | (uint32_t)(i + 1 < n ? raw[i + 1] : 0) << 8 |
                     (i + 2 < n ? raw[i + 2] : 0);
        *out++ = B64[v >> 18 & 63];
        *out++ = B64[v >> 12 & 63];
        *out++ = i + 1 < n ? B64[v >> 6 & 63] : '=';
        *out++ = i + 2 < n ? B64[v & 63] : '=';
    }
    *out = 0;
}

static void ws_key(char out[25]) {
    unsigned char raw[16];
    for (int i = 0; i < 16; i++) {
        raw[i] = (unsigned char)rand();
    }
    ws_base64(raw, sizeof raw, out);
}

static uint32_t rotl(uint32_t v, int n) {
    return v << n | v >> (32 - n);
}

static void ws_accept(const char key[25], char out[29]) {
    unsigned char block[128] = {0};
    memcpy(block, key, 24);
    memcpy(block + 24, "258EAFA5-E914-47DA-95CA-C5AB0DC85B11", 36);
    block[60] = 0x80;
    block[126] = 60 * 8 >> 8;
    block[127] = (60 * 8) & 0xFF;
    uint32_t h[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
    for (const unsigned char *p = block; p < block + sizeof block; p += 64) {
        uint32_t w[80], v[5];
        for (int i = 0; i < 80; i++) {
            w[i] = i < 16 ? (uint32_t)p[4 * i] << 24 | (uint32_t)p[4 * i + 1] << 16 |
                                (uint32_t)p[4 * i + 2] << 8 | p[4 * i + 3]
                          : rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
        }
        memcpy(v, h, sizeof v);
        for (int i = 0; i < 80; i++) {
            uint32_t mix = i < 20   ? ((v[1] & v[2]) | (~v[1] & v[3])) + 0x5A827999
                           : i < 40 ? (v[1] ^ v[2] ^ v[3]) + 0x6ED9EBA1
                           : i < 60 ? ((v[1] & v[2]) | (v[1] & v[3]) | (v[2] & v[3])) + 0x8F1BBCDC
                                    : (v[1] ^ v[2] ^ v[3]) + 0xCA62C1D6;
            uint32_t next = rotl(v[0], 5) + mix + v[4] + w[i];
            v[4] = v[3];
            v[3] = v[2];
            v[2] = rotl(v[1], 30);
            v[1] = v[0];
            v[0] = next;
        }
        for (int i = 0; i < 5; i++) {
            h[i] += v[i];
        }
    }
    unsigned char digest[20];
    for (int i = 0; i < 20; i++) {
        digest[i] = (unsigned char)(h[i / 4] >> (24 - 8 * (i % 4)));
    }
    ws_base64(digest, sizeof digest, out);
}

static int ws_upgraded(const char *response, const char key[25]) {
    static const char name[] = "Sec-WebSocket-Accept:";
    char expected[29];
    ws_accept(key, expected);
    if (strncmp(response, "HTTP/1.1 101", 12) != 0) {
        return 0;
    }
    int matched = 0;
    for (const char *line = strstr(response, "\r\n"); line; line = strstr(line, "\r\n")) {
        line += 2;
        if (strncasecmp(line, name, sizeof name - 1) != 0) {
            continue;
        }
        const char *value = line + sizeof name - 1;
        value += strspn(value, " \t");
        size_t length = strcspn(value, " \t\r\n");
        size_t end = length + strspn(value + length, " \t");
        if (matched || length != 28 || memcmp(value, expected, 28) != 0 || value[end] != '\r') {
            return 0;
        }
        matched = 1;
    }
    return matched;
}

// Single-event callers receive one frame; collection callers receive
// newline-delimited EVENT frames until EOSE or the bounded event limit.
enum ws_result_format { WS_SINGLE_EVENT, WS_EVENT_LINES };

// Relays may pretty-print JSON. Remove whitespace outside strings so each
// collected frame occupies one line without changing string contents.
static size_t ws_compact_json(char *message, size_t length) {
    size_t written = 0;
    int quoted = 0, escaped = 0;
    for (size_t i = 0; i < length; ++i) {
        char byte = message[i];
        if (!quoted && (byte == ' ' || byte == '\t' || byte == '\r' || byte == '\n')) {
            continue;
        }
        message[written++] = byte;
        if (escaped) {
            escaped = 0;
        } else if (quoted && byte == '\\') {
            escaped = 1;
        } else if (byte == '"') {
            quoted = !quoted;
        }
    }
    return written;
}

static int ws_query(struct ws_fetch *f, const char *url, const char *req, char *out, size_t cap,
                    long timeout_ms, size_t max_events, enum ws_result_format format) {
    if (cap == 0 || cap > INT_MAX || max_events == 0) {
        return -1;
    }
    int64_t deadline = now_ms() + timeout_ms;
    const char *rest = strstr(url, "://");
    if (!rest) {
        return -1;
    }
    int tls = strncmp(url, "wss://", 6) == 0;
    rest += 3;
    const char *slash = strchr(rest, '/');
    size_t host_len = slash ? (size_t)(slash - rest) : strlen(rest);
    const char *path = slash ? slash : "/";
    if (host_len == 0 || host_len > 250) {
        return -1;
    }
    char host[256];
    memcpy(host, rest, host_len);
    host[host_len] = 0;

    char http_url[1024];
    snprintf(http_url, sizeof http_url, "%s://%s%s", tls ? "https" : "http", host, path);

    CURL *c = f->curl;
    curl_easy_reset(c);
    curl_easy_setopt(c, CURLOPT_URL, http_url);
    const char *ca_file = getenv("SSL_CERT_FILE");
    if (ca_file && *ca_file)
        curl_easy_setopt(c, CURLOPT_CAINFO, ca_file);
    curl_easy_setopt(c, CURLOPT_CONNECT_ONLY, 1L);
    curl_easy_setopt(c, CURLOPT_NOSIGNAL, 1L);
    // Raw HTTP/1.1 only: an ALPN-negotiated h2 socket would frame the
    // handshake bytes as a stream instead of passing them through.
    curl_easy_setopt(c, CURLOPT_HTTP_VERSION, (long)CURL_HTTP_VERSION_1_1);
    curl_easy_setopt(c, CURLOPT_SSL_ENABLE_ALPN, 0L);
    int debug = getenv("WN_WS_DEBUG") != NULL;
    curl_easy_setopt(c, CURLOPT_VERBOSE, (long)debug);
    int result = -1;
    if (wn_curl_proxy(c) != CURLE_OK || ws_connect(f, deadline) < 0) {
        goto done;
    }

    char key[25];
    ws_key(key);
    char hs[1536];
    int hl = snprintf(hs, sizeof hs,
                      "GET %s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                      "Sec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n\r\n",
                      path, host, key);
    if (hl <= 0 || (size_t)hl >= sizeof hs ||
        send_all(f, (unsigned char *)hs, (size_t)hl, deadline) < 0) {
        goto done;
    }

    // Byte-at-a-time so nothing past the blank line is swallowed: the
    // bytes after it are already frames.
    char resp[4096];
    size_t rl = 0;
    for (;;) {
        if (rl + 1 >= sizeof resp || recv_all(f, (unsigned char *)resp + rl, 1, deadline) < 0) {
            goto done;
        }
        rl++;
        if (rl >= 4 && memcmp(resp + rl - 4, "\r\n\r\n", 4) == 0) {
            break;
        }
    }
    resp[rl] = 0;
    if (debug) {
        fprintf(stderr, "[ws] %s -> %.*s\n", url, (int)strcspn(resp, "\r"), resp);
    }
    if (!ws_upgraded(resp, key)) {
        goto done;
    }

    if (send_frame(f, WS_TEXT, (const unsigned char *)req, strlen(req), deadline) < 0) {
        goto done;
    }
    size_t used = 0, events = 0;
    for (;;) {
        size_t available = cap - used;
        if (format == WS_EVENT_LINES) {
            if (available <= 1) {
                break;
            }
            available -= 1;
        }
        char *message = out + used;
        long n = recv_message(f, (unsigned char *)message, available, deadline);
        if (n < 0) {
            break;
        }
        if (format == WS_EVENT_LINES) {
            n = (long)ws_compact_json(message, (size_t)n);
        }
        if (n >= 8 && strncmp(message, "[\"EVENT\"", 8) == 0) {
            if (format == WS_SINGLE_EVENT) {
                result = (int)n;
                break;
            }
            used += (size_t)n;
            out[used++] = '\n';
            result = (int)used;
            if (++events == max_events) {
                break;
            }
        }
        if (n >= 7 && strncmp(message, "[\"EOSE\"", 7) == 0) {
            result = (int)used;
            break;
        }
        if (n >= 9 && strncmp(message, "[\"CLOSED\"", 9) == 0) {
            if (format == WS_SINGLE_EVENT) {
                result = 0;
            }
            break;
        }
    }

done:
    curl_multi_remove_handle(f->multi, c);
    return result;
}

void wn_ws_close(struct ws_fetch *f) {
    curl_easy_cleanup(f->curl);
    curl_multi_cleanup(f->multi);
    free(f);
}

struct ws_fetch *wn_ws_open(void) {
    struct ws_fetch *f = calloc(1, sizeof *f);
    if (!f) {
        return NULL;
    }
    f->curl = curl_easy_init();
    f->multi = curl_multi_init();
    if (!f->curl || !f->multi) {
        wn_ws_close(f);
        return NULL;
    }
    return f;
}

void wn_ws_cancel(struct ws_fetch *f) {
    atomic_store(&f->cancelled, 1);
    curl_multi_wakeup(f->multi);
}

// Returns the first EVENT frame, zero on EOSE, or -1 on connection failure.
int wn_ws_run(struct ws_fetch *f, const char *url, const char *req, char *out, size_t cap,
              long timeout_ms) {
    return ws_query(f, url, req, out, cap, timeout_ms, 1, WS_SINGLE_EVENT);
}

int wn_ws_fetch(const char *url, const char *req, char *out, size_t cap, long timeout_ms) {
    struct ws_fetch *f = wn_ws_open();
    if (!f) {
        return -1;
    }
    int result = wn_ws_run(f, url, req, out, cap, timeout_ms);
    wn_ws_close(f);
    return result;
}

// Returns bounded NDJSON EVENT frames, zero on empty EOSE, or -1 on failure.
int wn_ws_fetch_many(const char *url, const char *req, char *out, size_t cap, long timeout_ms,
                     size_t max_events) {
    struct ws_fetch *f = wn_ws_open();
    if (!f) {
        return -1;
    }
    int result = ws_query(f, url, req, out, cap, timeout_ms, max_events, WS_EVENT_LINES);
    wn_ws_close(f);
    return result;
}

struct http_buffer {
    unsigned char *bytes;
    size_t len, cap;
};

static size_t http_write(void *data, size_t size, size_t count, void *opaque) {
    struct http_buffer *buffer = opaque;
    if (size && count > (buffer->cap - buffer->len) / size) {
        return 0;
    }
    size_t bytes = size * count;
    memcpy(buffer->bytes + buffer->len, data, bytes);
    buffer->len += bytes;
    return bytes;
}

struct http_reply {
    long long status, limit_remaining, limit_reset, retry_after;
};

static long long http_header_number(CURL *curl, const char *name) {
    struct curl_header *header;
    if (curl_easy_header(curl, name, 0, CURLH_HEADER, -1, &header) != CURLHE_OK) {
        return -1;
    }
    return strtoll(header->value, NULL, 10);
}

// Responses are bounded even when a server omits Content-Length.
int wn_http_get(const char *url, unsigned char *out, size_t cap, long timeout_ms, long redirects,
                int allow_http, const char *agent, const char *header, struct http_reply *reply) {
    CURL *curl = curl_easy_init();
    if (!curl) {
        return -1;
    }
    struct http_buffer buffer = {out, 0, cap};
    curl_easy_setopt(curl, CURLOPT_URL, url);
    const char *ca_file = getenv("SSL_CERT_FILE");
    if (ca_file && *ca_file)
        curl_easy_setopt(curl, CURLOPT_CAINFO, ca_file);
    const char *protocols = allow_http ? "http,https" : "https";
    struct curl_slist *headers = header ? curl_slist_append(NULL, header) : NULL;
    if ((header && !headers) ||
        curl_easy_setopt(curl, CURLOPT_PROTOCOLS_STR, protocols) != CURLE_OK ||
        curl_easy_setopt(curl, CURLOPT_REDIR_PROTOCOLS_STR, protocols) != CURLE_OK) {
        curl_slist_free_all(headers);
        curl_easy_cleanup(curl);
        return -1;
    }
    curl_easy_setopt(curl, CURLOPT_USERAGENT, agent);
    curl_easy_setopt(curl, CURLOPT_HTTPHEADER, headers);
    curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, redirects > 0 ? 1L : 0L);
    curl_easy_setopt(curl, CURLOPT_MAXREDIRS, redirects);
    curl_easy_setopt(curl, CURLOPT_TIMEOUT_MS, timeout_ms);
    curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(curl, CURLOPT_FAILONERROR, 1L);
    curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, http_write);
    curl_easy_setopt(curl, CURLOPT_WRITEDATA, &buffer);
    CURLcode status = wn_curl_proxy(curl);
    if (status == CURLE_OK) {
        status = curl_easy_perform(curl);
    }
    long code = 0;
    curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &code);
    if (reply) {
        reply->status = code;
        reply->limit_remaining = http_header_number(curl, "x-ratelimit-remaining");
        reply->limit_reset = http_header_number(curl, "x-ratelimit-reset");
        reply->retry_after = http_header_number(curl, "retry-after");
    }
    curl_easy_cleanup(curl);
    curl_slist_free_all(headers);
    return status == CURLE_OK && code == 200 ? (int)buffer.len : -1;
}

int wn_https_get(const char *url, unsigned char *out, size_t cap, long timeout_ms) {
    return wn_http_get(url, out, cap, timeout_ms, 3, 0, NULL, NULL, NULL);
}
