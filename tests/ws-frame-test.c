#include <arpa/inet.h>
#include <assert.h>
#include <curl/curl.h>
#include <netinet/in.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

static const unsigned char *input;
static size_t remaining;

/* Feed wire bytes through the production frame parser without a network dependency. */
static CURLcode frame_recv(CURL *curl, void *buffer, size_t size, size_t *received) {
    if (curl) {
        return curl_easy_recv(curl, buffer, size, received);
    }
    *received = size < remaining ? size : remaining;
    memcpy(buffer, input, *received);
    input += *received;
    remaining -= *received;
    return CURLE_OK;
}

static unsigned char sent[256];
static size_t sent_size;

static CURLcode frame_send(CURL *curl, const void *buffer, size_t size, size_t *written) {
    if (curl) {
        return curl_easy_send(curl, buffer, size, written);
    }
    assert(size <= sizeof sent - sent_size);
    memcpy(sent + sent_size, buffer, size);
    sent_size += size;
    *written = size;
    return CURLE_OK;
}

#define curl_easy_recv frame_recv
#define curl_easy_send frame_send
#include "../app/ws_shim.c"
#undef curl_easy_recv
#undef curl_easy_send

static void check_frame(const unsigned char *wire, size_t size, size_t cap, long expected,
                        const char *text) {
    unsigned char output[256];
    memset(output, 0xa5, sizeof output);
    assert(cap <= sizeof output);
    input = wire;
    remaining = size;
    struct ws_fetch fetch = {0};
    sent_size = 0;
    long result = recv_message(&fetch, output, cap, now_ms() + 1000);
    assert(result == expected);
    if (expected > 0) {
        assert(memcmp(output, text, (size_t)expected) == 0);
    }
    for (size_t i = cap; i < sizeof output; ++i) {
        assert(output[i] == 0xa5);
    }
}

static void check_upgrade(void) {
    const char *key = "dGhlIHNhbXBsZSBub25jZQ==";
    const char *accept = "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=";
    char out[29], response[256];
    ws_accept(key, out);
    assert(strcmp(out, accept) == 0);
    snprintf(response, sizeof response,
             "HTTP/1.1 101 Upgrade\r\nsec-websocket-ACCEPT:\t%s \r\n\r\n", accept);
    assert(ws_upgraded(response, key));
    assert(!ws_upgraded(response, "AAAAAAAAAAAAAAAAAAAAAA=="));
    response[9] = '2';
    assert(!ws_upgraded(response, key));
    snprintf(response, sizeof response, "HTTP/1.1 101 Upgrade\r\nSec-WebSocket-Accept: %sx\r\n\r\n",
             accept);
    assert(!ws_upgraded(response, key));
    assert(!ws_upgraded("HTTP/1.1 101 Upgrade\r\nUpgrade: websocket\r\n\r\n", key));
}

enum relay_reply { REPLY_EVENT, REPLY_BAD_ACCEPT, REPLY_OVERSIZE };

static void socket_read(int client, void *bytes, size_t size) {
    for (size_t at = 0; at < size;) {
        ssize_t n = read(client, (char *)bytes + at, size - at);
        if (n <= 0) {
            _exit(2);
        }
        at += (size_t)n;
    }
}

static void socket_write(int client, const void *bytes, size_t size) {
    if (write(client, bytes, size) != (ssize_t)size) {
        _exit(3);
    }
}

static size_t read_client_frame(int client, unsigned char op, unsigned char *payload) {
    unsigned char head[6];
    socket_read(client, head, sizeof head);
    size_t size = head[1] & 0x7F;
    if (head[0] != (0x80 | op) || !(head[1] & 0x80) || size > 125) {
        _exit(4);
    }
    socket_read(client, payload, size);
    for (size_t i = 0; i < size; ++i) {
        payload[i] ^= head[2 + (i & 3)];
    }
    return size;
}

static void serve(int client, enum relay_reply reply) {
    char request[2048] = {0}, accept[29], response[256];
    for (size_t at = 0; !strstr(request, "\r\n\r\n"); ++at) {
        if (at + 1 == sizeof request) {
            _exit(5);
        }
        socket_read(client, request + at, 1);
    }
    char key[25] = {0};
    memcpy(key, strstr(request, "Sec-WebSocket-Key: ") + 19, 24);
    if (reply == REPLY_BAD_ACCEPT) {
        key[0] ^= 1;
    }
    ws_accept(key, accept);
    int size =
        snprintf(response, sizeof response,
                 "HTTP/1.1 101 Switching Protocols\r\nSec-WebSocket-Accept: %s\r\n\r\n", accept);
    socket_write(client, response, (size_t)size);
    unsigned char payload[125];
    if (reply == REPLY_BAD_ACCEPT) {
        if (read(client, payload, 1) != 0) {
            _exit(6);
        }
        _exit(0);
    }
    if (read_client_frame(client, 1, payload) != 3) {
        _exit(7);
    }
    if (reply == REPLY_OVERSIZE) {
        static const unsigned char head[] = {0x81, 126, 1, 0};
        char event[256] = "[\"EVENT\"";
        socket_write(client, head, sizeof head);
        socket_write(client, event, sizeof event);
        socket_write(client, "\x81\x08[\"EOSE\"]", 10);
        _exit(0);
    }
    socket_write(client, "\x01\x05[\"EVE\x89\x03hey", 12);
    if (read_client_frame(client, 10, payload) != 3 || memcmp(payload, "hey", 3) != 0) {
        _exit(8);
    }
    socket_write(client, "\x80\x04NT\"]", 6);
    _exit(0);
}

static int check_relay(enum relay_reply reply, char out[64]) {
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in address = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t size = sizeof address;
    assert(listener >= 0 && bind(listener, (struct sockaddr *)&address, sizeof address) == 0);
    assert(listen(listener, 1) == 0);
    assert(getsockname(listener, (struct sockaddr *)&address, &size) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        serve(accept(listener, NULL, NULL), reply);
    }
    close(listener);
    char url[64];
    snprintf(url, sizeof url, "ws://127.0.0.1:%d", ntohs(address.sin_port));
    int result = wn_ws_fetch(url, "REQ", out, 64, 5000);
    int status;
    assert(waitpid(child, &status, 0) == child);
    assert(WIFEXITED(status) && WEXITSTATUS(status) == 0);
    return result;
}

int main(void) {
    check_upgrade();
    char event[64];
    assert(check_relay(REPLY_EVENT, event) == 9 && memcmp(event, "[\"EVENT\"]", 9) == 0);
    assert(check_relay(REPLY_BAD_ACCEPT, event) == -1);
    assert(check_relay(REPLY_OVERSIZE, event) == 0);

    struct ws_fetch *cancelled = wn_ws_open();
    assert(cancelled);
    wn_ws_cancel(cancelled);
    assert(wn_ws_run(cancelled, "ws://127.0.0.1:1", "REQ", event, sizeof event, 5000) == -1);
    wn_ws_close(cancelled);

    // The limit also applies to chunked bodies with no declared length.
    unsigned char bytes[4] = {0};
    struct http_buffer body = {bytes, 0, sizeof bytes};
    assert(http_write("ab", 1, 2, &body) == 2);
    assert(http_write("cde", 1, 3, &body) == 0);
    assert(http_write("cd", 1, 2, &body) == 2);
    assert(http_write("e", 1, 1, &body) == 0);
    assert(body.len == 4 && !memcmp(body.bytes, "abcd", 4));
    assert(wn_http_get("file:///dev/null", bytes, sizeof bytes, 500, 0, 1, NULL, NULL, NULL) < 0);

    const unsigned char fragmented[] = {0x01, 2, 'a', 'b', 0x80, 2, 'c', 'd'};
    check_frame(fragmented, sizeof fragmented, 4, 4, "abcd");
    check_frame(fragmented, sizeof fragmented, 3, 0, NULL);
    check_frame(fragmented, sizeof fragmented, 0, 0, NULL);

    const unsigned char pinged[] = {0x01, 2,    'a', 'b',  0x89, 2,   'h',
                                    'i',  0x8A, 0,   0x80, 2,    'c', 'd'};
    check_frame(pinged, sizeof pinged, 4, 4, "abcd");
    assert(sent_size == 8 && sent[0] == 0x8A && sent[1] == (0x80 | 2));
    assert((sent[6] ^ sent[2]) == 'h' && (sent[7] ^ sent[3]) == 'i');

    const unsigned char oversize_first[] = {0x01, 3, 'a', 'b', 'c', 0x80, 1, 'd'};
    check_frame(oversize_first, sizeof oversize_first, 2, 0, NULL);
    const unsigned char long_ping[] = {0x89, 126, 0, 126};
    check_frame(long_ping, sizeof long_ping, 4, -1, NULL);
    const unsigned char split_ping[] = {0x09, 0, 0x81, 1, 'a'};
    check_frame(split_ping, sizeof split_ping, 4, -1, NULL);
    const unsigned char orphan[] = {0x80, 1, 'a'};
    check_frame(orphan, sizeof orphan, 4, -1, NULL);
    const unsigned char interleaved[] = {0x01, 1, 'a', 0x81, 1, 'b'};
    check_frame(interleaved, sizeof interleaved, 4, -1, NULL);

    const unsigned char extended[] = {0x81, 126, 0, 4, 'a', 'b', 'c', 'd'};
    check_frame(extended, sizeof extended, 4, 4, "abcd");
    check_frame(extended, sizeof extended, 3, 0, NULL);

    const unsigned char wide[] = {0x81, 127, 0, 0, 0, 0, 0, 0, 0, 4, 'a', 'b', 'c', 'd'};
    check_frame(wide, sizeof wide, 4, 4, "abcd");
    check_frame(wide, sizeof wide, 3, 0, NULL);

    /* A preceding fragment makes len + UINT64_MAX wrap below the output cap. */
    unsigned char overflow[3 + 10 + 128] = {0x01, 1, 'a', 0x80, 127};
    memset(overflow + 5, 0xff, 8);
    memset(overflow + 13, 'x', 128);
    check_frame(overflow, sizeof overflow, 32, -1, NULL);
    char pretty[] = " [\n  \"EVENT\", \"wn\", {\"content\": \"a b\\n\\\"c\\\" \\\\\"}\n ] ";
    const char *compact = "[\"EVENT\",\"wn\",{\"content\":\"a b\\n\\\"c\\\" \\\\\"}]";
    size_t compact_len = ws_compact_json(pretty, strlen(pretty));
    assert(compact_len == strlen(compact));
    assert(memcmp(pretty, compact, compact_len) == 0);
    puts("websocket frames: exact bounds, fragmentation and length overflow passed");
    return 0;
}
