#define _POSIX_C_SOURCE 200809L
#include "../app/decoder_ipc.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <webp/encode.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#else
#include <fcntl.h>
#include <time.h>
#include <unistd.h>
#endif
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"

static unsigned char encoded[4096];
static size_t encoded_size;

static void collect(void *context, void *data, int size) {
    (void)context;
    assert(size >= 0 && (size_t)size <= sizeof(encoded) - encoded_size);
    memcpy(encoded + encoded_size, data, (size_t)size);
    encoded_size += (size_t)size;
}

static void put32(unsigned char *p, uint32_t value) {
    for (int i = 0; i < 4; ++i) {
        p[i] = (unsigned char)(value >> (i * 8));
    }
}

static void base64(const unsigned char *data, size_t size, char *out) {
    static const char digits[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    for (size_t i = 0; i < size; i += 3) {
        uint32_t n = (uint32_t)data[i] << 16;
        if (i + 1 < size) {
            n |= (uint32_t)data[i + 1] << 8;
        }
        if (i + 2 < size) {
            n |= data[i + 2];
        }
        *out++ = digits[n >> 18];
        *out++ = digits[(n >> 12) & 63];
        *out++ = i + 1 < size ? digits[(n >> 6) & 63] : '=';
        *out++ = i + 2 < size ? digits[n & 63] : '=';
    }
    *out = 0;
}

static void expect_failure(const char *helper, const unsigned char *data, int size, int dimension,
                           unsigned int bytes);

static unsigned char *svg_decode(const char *helper, const char *svg, int dimension,
                                 unsigned int bytes, unsigned int edge, int *w, int *h) {
    return wn_image_decode(helper, (const unsigned char *)svg, (int)strlen(svg), dimension, bytes,
                           edge, w, h);
}

static void expect_no_svg(const char *helper, const char *svg, unsigned int edge) {
    int w = 99, h = 99;
    unsigned char *pixels = svg_decode(helper, svg, 8, 256, edge, &w, &h);
    assert(pixels == NULL && w == 0 && h == 0);
}

static int any_ink(const unsigned char *pixels, int w, int h) {
    for (int i = 0; i < w * h; ++i) {
        if (pixels[i * 4 + 3]) {
            return 1;
        }
    }
    return 0;
}

static void svg_cases(const char *helper) {
    // Drawn at the requested edge as straight RGBA: a red square beside a
    // half-transparent blue one, after a byte order mark and an XML prolog.
    const char *squares =
        "\xef\xbb\xbf<?xml version=\"1.0\"?>\n"
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"2\" height=\"1\">"
        "<rect width=\"1\" height=\"1\" fill=\"#f00\"/>"
        "<rect x=\"1\" width=\"1\" height=\"1\" fill=\"#00f\" fill-opacity=\"0.5\"/>"
        "</svg>";
    int w = 0, h = 0;
    unsigned char *pixels = svg_decode(helper, squares, 8, 32, 4, &w, &h);
    assert(pixels && w == 4 && h == 2);
    const unsigned char red[] = {255, 0, 0, 255};
    assert(memcmp(pixels, red, 4) == 0);
    const unsigned char *blue = pixels + (1 * 4 + 3) * 4;
    assert(blue[0] == 0 && blue[1] == 0 && blue[2] == 255 && abs(blue[3] - 128) <= 1);
    free(pixels);

    // The byte cap shrinks the drawing instead of refusing it.
    pixels = svg_decode(helper, squares, 4, 8, 4, &w, &h);
    assert(pixels && w == 2 && h == 1);
    free(pixels);

    // The raster dimension bounds the edge too; whitespace may precede the
    // root element.
    const char *dot = " \r\n\t<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1\" height=\"1\"/>";
    pixels = svg_decode(helper, dot, 3, 256, 8, &w, &h);
    assert(pixels && w == 3 && h == 3);
    free(pixels);

    // Only callers naming an edge get SVG, up to the vector limit. Other XML
    // and broken markup are not images.
    expect_no_svg(helper, dot, 0);
    expect_no_svg(helper, dot, WN_IMAGE_VECTOR_MAX + 1);
    expect_no_svg(helper, "<html xmlns=\"http://www.w3.org/1999/xhtml\"/>", 8);
    expect_no_svg(helper, "<svg", 8);

    // A TGA whose 60-byte ID length reads as '<' is not SVG and still decodes.
    unsigned char tga[18 + 60 + 4] = {'<', 0, 2};
    tga[12] = 1;
    tga[14] = 1;
    tga[16] = 32;
    tga[17] = 0x28;
    const unsigned char bgra[] = {0, 0, 255, 255};
    memcpy(tga + 18 + 60, bgra, sizeof(bgra));
    pixels = wn_image_decode(helper, tga, sizeof(tga), 8, 256, 8, &w, &h);
    assert(pixels && w == 1 && h == 1 && memcmp(pixels, red, 4) == 0);
    free(pixels);

    // Text draws with the embedded faces, even naming a family no host has.
    const char *word =
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\">"
        "<text x=\"0\" y=\"16\" font-family=\"No Such Face\" font-size=\"16\">W</text>"
        "</svg>";
    pixels = svg_decode(helper, word, 40, 40 * 20 * 4, 40, &w, &h);
    assert(pixels && w == 40 && h == 20 && any_ink(pixels, w, h));
    free(pixels);

    // An embedded data: image draws; the same image named by a file path is
    // never read from disk.
    const unsigned char opaque[] = {255, 0, 0, 255};
    encoded_size = 0;
    assert(stbi_write_png_to_func(collect, NULL, 1, 1, 4, opaque, 4));
    static char data[8192];
    static char svg[8192];
    base64(encoded, encoded_size, data);
    const char *frame = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"4\">"
                        "<image href=\"%s%s\" width=\"4\" height=\"4\"/></svg>";
    snprintf(svg, sizeof(svg), frame, "data:image/png;base64,", data);
    pixels = svg_decode(helper, svg, 4, 64, 4, &w, &h);
    assert(pixels && w == 4 && h == 4 && memcmp(pixels, red, 4) == 0);
    free(pixels);
#ifdef _WIN32
    char path[MAX_PATH];
    assert(GetTempFileNameA(".", "wni", 0, path));
    FILE *file = fopen(path, "wb");
#else
    char directory[] = "/tmp/wn-image-test.XXXXXX";
    assert(mkdtemp(directory));
    char path[sizeof(directory) + sizeof("/href.png")];
    snprintf(path, sizeof(path), "%s/href.png", directory);
    FILE *file = fopen(path, "wbx");
#endif
    int written = 0;
    pixels = NULL;
    if (file) {
        written = fwrite(encoded, 1, encoded_size, file) == encoded_size;
        if (fclose(file) != 0) {
            written = 0;
        }
        if (written) {
            snprintf(svg, sizeof(svg), frame, "", path);
            pixels = svg_decode(helper, svg, 4, 64, 4, &w, &h);
        }
    }
    int removed = remove(path) == 0;
#ifndef _WIN32
    removed = rmdir(directory) == 0 && removed;
#endif
    int transparent = pixels && w == 4 && h == 4 && !any_ink(pixels, w, h);
    free(pixels);
    assert(written && removed);
    assert(transparent);
}

// A hostile peer exercises the parent's parser, not the image library's checks.
static int hostile_peer(void) {
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
#endif
    unsigned char request[WN_IMAGE_REQUEST_HEADER];
    if (fread(request, 1, sizeof(request), stdin) != sizeof(request)) {
        return 1;
    }
    int mode = getchar();
    while (getchar() != EOF) {
    }
    unsigned char response[16] = {'W', 'N', 'O', '1'};
    put32(response + 4, 1);
    put32(response + 8, 1);
    put32(response + 12, 4);
    unsigned char pixel[4] = {9, 8, 7, 255};
    switch (mode) {
    case 'd':
        put32(response + 4, UINT32_MAX);
        break;
    case 'l':
        put32(response + 12, UINT32_MAX);
        break;
    case 'm':
        response[0] = 'X';
        break;
    case 'z':
        put32(response + 8, 0);
        break;
    case 'e':
        if (getenv("WN_IMAGE_TEST_SECRET")) {
            return 1;
        }
#ifndef _WIN32
        if (fcntl(100, F_GETFD) != -1) {
            return 1;
        }
#endif
        break;
    case 't':
#ifdef _WIN32
        Sleep(30000);
#else
        sleep(30);
#endif
        return 1;
    }
    if (fwrite(response, 1, sizeof(response), stdout) != sizeof(response)) {
        return 1;
    }
    size_t size = mode == 's' ? 3 : sizeof(pixel);
    if (fwrite(pixel, 1, size, stdout) != size) {
        return 1;
    }
    if (mode == 'x') {
        putchar(0);
    }
    return mode == 'f' ? 1 : 0;
}

static void expect_failure(const char *helper, const unsigned char *data, int size, int dimension,
                           unsigned int bytes) {
    int w = 99, h = 99;
    unsigned char *pixels = wn_image_decode(helper, data, size, dimension, bytes, 0, &w, &h);
    assert(pixels == NULL && w == 0 && h == 0);
}

int main(int argc, char **argv) {
    if (argc == 1) {
        return hostile_peer();
    }
    assert(argc == 2);
    const char *helper = argv[1];
    const unsigned char rgba[] = {255, 0, 0, 255, 0, 0, 255, 128};
    assert(stbi_write_png_to_func(collect, NULL, 2, 1, 4, rgba, 8));
    int w = 0, h = 0;
    unsigned char *pixels = wn_image_decode(helper, encoded, (int)encoded_size, 2, 8, 0, &w, &h);
    assert(pixels && w == 2 && h == 1 && memcmp(pixels, rgba, sizeof(rgba)) == 0);
    free(pixels);
    expect_failure(helper, encoded, (int)encoded_size, 1, 8);
    expect_failure(helper, encoded, (int)encoded_size, 2, 7);
    expect_failure(helper, encoded, 12, 2, 8);
    expect_failure(helper, encoded, 0, 2, 8);
    expect_failure(helper, encoded, (int)encoded_size, 0, 8);
    expect_failure(helper, encoded, (int)encoded_size, 2, 0);
    expect_failure("/nonexistent/wn-image", encoded, (int)encoded_size, 2, 8);

    unsigned char *webp = NULL;
    size_t webp_size = WebPEncodeLosslessRGBA(rgba, 2, 1, 8, &webp);
    assert(webp_size > 0);
    pixels = wn_image_decode(helper, webp, (int)webp_size, 2, 8, 0, &w, &h);
    assert(pixels && w == 2 && h == 1 && memcmp(pixels, rgba, sizeof(rgba)) == 0);
    free(pixels);
    WebPFree(webp);

    const unsigned char gif[] = {'G', 'I', 'F', '8', '9', 'a', 1,   0,    1, 0, 0x80, 0,
                                 0,   0,   0,   0,   255, 255, 255, 0x2c, 0, 0, 0,    0,
                                 1,   0,   1,   0,   0,   2,   2,   0x44, 1, 0, 0x3b};
    pixels = wn_image_decode(helper, gif, sizeof(gif), 1, 4, 0, &w, &h);
    const unsigned char black[] = {0, 0, 0, 255};
    assert(pixels && w == 1 && h == 1 && memcmp(pixels, black, 4) == 0);
    free(pixels);

    // A GIF that opens on a black frame keeps its first visible frame as the still.
    const unsigned char fade[] = {'G', 'I', 'F', '8', '9', 'a',  1,    0,    1,    0, 0x80, 0, 0,
                                  0,   0,   0,   255, 255, 255,  0x2c, 0,    0,    0, 0,    1, 0,
                                  1,   0,   0,   2,   2,   0x44, 1,    0,    0x2c, 0, 0,    0, 0,
                                  1,   0,   1,   0,   0,   2,    2,    0x4c, 1,    0, 0x3b};
    pixels = wn_image_decode(helper, fade, sizeof(fade), 1, 4, 0, &w, &h);
    const unsigned char white[] = {255, 255, 255, 255};
    assert(pixels && w == 1 && h == 1 && memcmp(pixels, white, 4) == 0);
    free(pixels);

    assert(!wn_avatar_decode(helper, gif, sizeof(gif), &w, &h));
    assert(!wn_avatar_decode(helper, fade, sizeof(fade) - 1, &w, &h));
    pixels = wn_avatar_decode(helper, fade, sizeof(fade), &w, &h);
    assert(pixels && w == 1 && h == 4);
    assert(memcmp(pixels + 4, black, 4) == 0 && memcmp(pixels + 12, white, 4) == 0);
    free(pixels);

    // The limit admits a complete animation, never a prefix of a longer one.
    enum { gif_header = 19, frame_size = sizeof(gif) - gif_header - 1 };
    unsigned char many[gif_header + (WN_AVATAR_FRAMES + 1) * frame_size + 1];
    memcpy(many, gif, gif_header);
    size_t offset = gif_header;
    for (unsigned i = 0; i < WN_AVATAR_FRAMES; ++i) {
        memcpy(many + offset, gif + gif_header, frame_size);
        offset += frame_size;
    }
    many[offset] = 0x3b;
    pixels = wn_avatar_decode(helper, many, (int)offset + 1, &w, &h);
    assert(pixels && w == 1 && h == 2 * WN_AVATAR_FRAMES);
    free(pixels);
    memcpy(many + offset, gif + gif_header, frame_size + 1);
    assert(!wn_avatar_decode(helper, many, sizeof(many), &w, &h));

    unsigned char rgb[8 * 8 * 3];
    for (size_t i = 0; i < sizeof(rgb); i += 3) {
        rgb[i] = 240;
        rgb[i + 1] = 40;
        rgb[i + 2] = 20;
    }
    encoded_size = 0;
    assert(stbi_write_jpg_to_func(collect, NULL, 8, 8, 3, rgb, 95));
    pixels = wn_image_decode(helper, encoded, (int)encoded_size, 8, 256, 0, &w, &h);
    assert(pixels && w == 8 && h == 8);
    for (int i = 0; i < w * h; ++i) {
        assert(abs(pixels[i * 4] - 240) <= 3);
        assert(abs(pixels[i * 4 + 1] - 40) <= 3);
        assert(abs(pixels[i * 4 + 2] - 20) <= 3);
        assert(pixels[i * 4 + 3] == 255);
    }
    free(pixels);
    svg_cases(helper);

    const unsigned char failures[] = {'d', 'l', 'm', 'z', 's', 'x', 'f'};
    for (size_t i = 0; i < sizeof(failures); ++i) {
        expect_failure(argv[0], failures + i, 1, 2, 8);
    }
#ifdef _WIN32
    assert(SetEnvironmentVariableA("WN_IMAGE_TEST_SECRET", "not-for-child"));
#else
    assert(setenv("WN_IMAGE_TEST_SECRET", "not-for-child", 1) == 0);
    int fd = open("/dev/null", O_RDONLY);
    assert(fd >= 0 && dup2(fd, 100) == 100);
    close(fd);
#endif
    const unsigned char environment = 'e';
    pixels = wn_image_decode(argv[0], &environment, 1, 2, 8, 0, &w, &h);
    const unsigned char expected[] = {9, 8, 7, 255};
    assert(pixels && w == 1 && h == 1 && memcmp(pixels, expected, 4) == 0);
    free(pixels);
#ifndef _WIN32
    close(100);
#endif
    const unsigned char timeout = 't';
#ifdef _WIN32
    ULONGLONG start = GetTickCount64();
#else
    struct timespec start, end;
    assert(clock_gettime(CLOCK_MONOTONIC, &start) == 0);
#endif
    expect_failure(argv[0], &timeout, 1, 2, 8);
#ifdef _WIN32
    assert(GetTickCount64() - start < 20000);
#else
    assert(clock_gettime(CLOCK_MONOTONIC, &end) == 0);
    assert(end.tv_sec - start.tv_sec < 20);
#endif
    puts("image boundary: formats, budgets, hostile output, inheritance and deadline passed");
    return 0;
}
