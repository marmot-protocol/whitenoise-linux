/* Untrusted image headers and compressed pixels are only inspected here. */
#include "decoder_limits.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <webp/decode.h>
#define STB_IMAGE_IMPLEMENTATION
#define STBI_NO_STDIO
#define STBI_MAX_DIMENSIONS ((int)WN_IMAGE_DIM_MAX)
#include <stb_image.h>

/* resvg, from svg-decoder/lib.rs. Parse returns NULL unless the bytes form
 * an SVG document; render writes straight RGBA. */
typedef struct WnSvg WnSvg;
WnSvg *wn_svg_parse(const unsigned char *data, size_t size, float *width, float *height);
int wn_svg_render(const WnSvg *svg, uint32_t width, uint32_t height, unsigned char *rgba);
void wn_svg_free(WnSvg *svg);

static int image_restrict(void) {
    if (!wn_decoder_limits(WN_DECODER_ONESHOT)) {
        return 0;
    }
#ifdef __OpenBSD__
    if (unveil(NULL, NULL) || pledge("stdio", NULL)) {
        return 0;
    }
#endif
    return 1;
}

static int image_bounds(int w, int h, uint32_t dimension, uint32_t bytes) {
    return w > 0 && h > 0 && (uint32_t)w <= dimension && (uint32_t)h <= dimension &&
           (uint64_t)w * (uint64_t)h * 4 <= bytes;
}

/* SVG is XML text: after an optional UTF-8 byte order mark and whitespace it
 * opens with '<'. A TGA's first byte is its ID length and can be '<' too, so
 * text that does not parse as SVG still reaches the raster decoders. */
static int svg_text(const unsigned char *input, uint32_t size) {
    uint32_t i = size >= 3 && !memcmp(input, "\xef\xbb\xbf", 3) ? 3 : 0;
    while (i < size &&
           (input[i] == ' ' || input[i] == '\t' || input[i] == '\r' || input[i] == '\n')) {
        ++i;
    }
    return i < size && input[i] == '<';
}

/* A vector document has no pixel size of its own. Draw its longest edge at
 * the caller's edge, shrunk further to fit the byte cap. */
static WnSvg *svg_open(const unsigned char *input, uint32_t size, uint32_t edge, uint32_t cap,
                       int *width, int *height) {
    float w = 0;
    float h = 0;
    WnSvg *svg = wn_svg_parse(input, size, &w, &h);
    if (!svg) {
        return NULL;
    }
    double scale = (double)edge / (w > h ? w : h);
    double area = (double)w * h * scale * scale;
    double room = (double)(cap / 4u);
    if (area > room) {
        scale *= sqrt(room / area);
    }
    uint64_t out_w = (uint64_t)fmax(1, round(w * scale));
    uint64_t out_h = (uint64_t)fmax(1, round(h * scale));
    while (out_w * out_h * 4 > cap && (out_w > 1 || out_h > 1)) {
        if (out_w >= out_h) {
            --out_w;
        } else {
            --out_h;
        }
    }
    *width = (int)out_w;
    *height = (int)out_h;
    return svg;
}

static unsigned char *svg_still(WnSvg *svg, int width, int height) {
    unsigned char *pixels = malloc((size_t)width * (size_t)height * 4);
    if (pixels && !wn_svg_render(svg, (uint32_t)width, (uint32_t)height, pixels)) {
        free(pixels);
        pixels = NULL;
    }
    wn_svg_free(svg);
    return pixels;
}

/* Frames a blank-opening GIF may decode while looking for its still:
 * 128 frames at 512x512, or two at 4096x4096. */
#define GIF_SCAN_PIXELS (32u * 1024u * 1024u)

/* Sum of the brightest channel over opaque pixels. *visible reports whether
 * at least 1% of pixels are opaque and not near black. */
static uint64_t frame_light(const unsigned char *rgba, uint64_t count, int *visible) {
    uint64_t lit = 0;
    uint64_t light = 0;
    for (uint64_t i = 0; i < count; ++i) {
        const unsigned char *p = rgba + i * 4;
        if (p[3] < 128) {
            continue;
        }
        unsigned char top = p[0] > p[1] ? p[0] : p[1];
        top = top > p[2] ? top : p[2];
        light += top;
        lit += top >= 24;
    }
    *visible = lit * 100 >= count;
    return light;
}

/* Many GIFs open on a black or empty frame (a fade-in, a sticker drawing
 * itself), which makes the first frame a blank still. Keep a visible first
 * frame; otherwise use the brightest frame within GIF_SCAN_PIXELS. "Restore
 * previous" disposal falls back to the background, as stb's single-frame
 * load does. */
static unsigned char *gif_still(const unsigned char *input, uint32_t size, int *width,
                                int *height) {
    stbi__context context;
    stbi__gif gif;
    memset(&gif, 0, sizeof(gif));
    stbi__start_mem(&context, input, (int)size);
    unsigned char *still = NULL;
    uint64_t best = 0;
    uint64_t scanned = 0;
    int channels = 0;
    for (int index = 0; scanned < GIF_SCAN_PIXELS; ++index) {
        unsigned char *frame = stbi__gif_load_next(&context, &gif, &channels, 4, NULL);
        if (!frame || frame == (unsigned char *)&context) {
            break;
        }
        uint64_t count = (uint64_t)gif.w * (uint64_t)gif.h;
        scanned += count;
        if (index == 0) {
            still = malloc(count * 4);
            if (!still) {
                break;
            }
            *width = gif.w;
            *height = gif.h;
        }
        int visible = 0;
        uint64_t light = frame_light(frame, count, &visible);
        if (index == 0 || light > best) {
            memcpy(still, frame, count * 4);
            best = light;
        }
        if (index == 0 && visible) {
            break;
        }
    }
    STBI_FREE(gif.out);
    return still;
}

/* Decode only complete loops inside the still scanner's pixel budget. Keep
 * compositing at source resolution, but send only the centered avatar crop. */
static unsigned char *gif_avatar(const unsigned char *input, uint32_t size, int *width,
                                 int *height) {
    int w = *width, h = *height;
    int side = w < h ? w : h;
    int n = side < (int)WN_AVATAR_SIDE ? side : (int)WN_AVATAR_SIDE;
    size_t stride = (size_t)n * (n + 1) * 4;
    size_t area = (size_t)w * h;
    size_t limit = GIF_SCAN_PIXELS / area;
    if (limit > WN_AVATAR_FRAMES) {
        limit = WN_AVATAR_FRAMES;
    }
    if (limit < 2) {
        return NULL;
    }
    unsigned char *strip = calloc(limit, stride);
    unsigned char *history = malloc(area * 4);
    unsigned char *saved = NULL;
    stbi__context context;
    stbi__gif gif = {0};
    stbi__start_mem(&context, input, (int)size);
    size_t count = 0;
    int complete = 0;
    int channels = 0;
    while (strip && history && count < limit) {
        unsigned char *frame = stbi__gif_load_next(&context, &gif, &channels, 4, saved);
        if (frame == (unsigned char *)&context) {
            complete = 1;
            break;
        }
        if (!frame || gif.w != w || gif.h != h) {
            break;
        }
        /* A restore-previous frame must not replace the saved canvas. */
        if ((gif.eflags & 0x1c) != 0x0c) {
            memcpy(history, frame, area * 4);
            saved = history;
        }
        unsigned char *row = strip + count * stride;
        wn_image_put(row, (uint32_t)gif.delay);
        row += n * 4;
        for (int y = 0; y < n; ++y) {
            int sy = (h - side) / 2 + y * side / n;
            for (int x = 0; x < n; ++x) {
                int sx = (w - side) / 2 + x * side / n;
                memcpy(row, frame + (sy * w + sx) * 4, 4);
                row += 4;
            }
        }
        ++count;
    }
    free(history);
    STBI_FREE(gif.out);
    if (count < 2 || (!complete && (count != limit || stbi__get8(&context) != 0x3b))) {
        free(strip);
        return NULL;
    }
    *width = n;
    *height = (int)count * (n + 1);
    return strip;
}

int main(int argc, char **argv) {
    (void)argv;
    if (argc != 1 || !image_restrict()) {
        return 1;
    }
    unsigned char request[WN_IMAGE_REQUEST_HEADER];
    if (fread(request, 1, sizeof(request), stdin) != sizeof(request)) {
        return 1;
    }
    int avatar = !memcmp(request, "WNG1", 4);
    if (!avatar && memcmp(request, "WNI2", 4)) {
        return 1;
    }
    uint32_t size = wn_image_u32(request + 4);
    uint32_t dimension = wn_image_u32(request + 8);
    uint32_t cap = wn_image_u32(request + 12);
    /* Zero refuses SVG: only callers that can show a drawing ask for one. */
    uint32_t vector = wn_image_u32(request + 16);
    if (!size || size > WN_IMAGE_INPUT_MAX || !dimension || dimension > WN_IMAGE_DIM_MAX || !cap ||
        cap > WN_IMAGE_OUTPUT_MAX || vector > WN_IMAGE_VECTOR_MAX) {
        return 1;
    }
    unsigned char *input = malloc(size);
    if (!input) {
        return 1;
    }
    if (fread(input, 1, size, stdin) != size || fgetc(stdin) != EOF || ferror(stdin)) {
        free(input);
        return 1;
    }
    int width = 0;
    int height = 0;
    int channels = 0;
    int webp = size >= 12 && !memcmp(input, "RIFF", 4) && !memcmp(input + 8, "WEBP", 4);
    int gif = size >= 6 && (!memcmp(input, "GIF87a", 6) || !memcmp(input, "GIF89a", 6));
    WnSvg *svg =
        vector && svg_text(input, size)
            ? svg_open(input, size, vector < dimension ? vector : dimension, cap, &width, &height)
            : NULL;
    int valid = svg    ? 1
                : webp ? WebPGetInfo(input, size, &width, &height)
                       : stbi_info_from_memory(input, (int)size, &width, &height, &channels);
    if (!valid || (avatar ? !gif || !image_bounds(width, height, 4096, WN_IMAGE_OUTPUT_MAX)
                          : !image_bounds(width, height, dimension, cap))) {
        if (svg) {
            wn_svg_free(svg);
        }
        free(input);
        return 1;
    }
    int expected_width = width;
    int expected_height = height;
    unsigned char *pixels =
        avatar ? gif_avatar(input, size, &width, &height)
        : svg  ? svg_still(svg, width, height)
        : webp ? WebPDecodeRGBA(input, size, &width, &height)
        : gif  ? gif_still(input, size, &width, &height)
               : stbi_load_from_memory(input, (int)size, &width, &height, &channels, 4);
    free(input);
    int result = 1;
    if (pixels && (avatar || (width == expected_width && height == expected_height)) &&
        image_bounds(width, height, dimension, cap)) {
        unsigned char header[WN_IMAGE_HEADER];
        uint32_t bytes = (uint32_t)((uint64_t)width * (uint64_t)height * 4);
        memcpy(header, "WNO1", 4);
        wn_image_put(header + 4, (uint32_t)width);
        wn_image_put(header + 8, (uint32_t)height);
        wn_image_put(header + 12, bytes);
        if (fwrite(header, 1, sizeof(header), stdout) == sizeof(header) &&
            fwrite(pixels, 1, bytes, stdout) == bytes && !fflush(stdout)) {
            result = 0;
        }
    }
    if (webp) {
        WebPFree(pixels);
    } else {
        /* gif_still and svg_still allocate with malloc, which is STBI_FREE. */
        stbi_image_free(pixels);
    }
    return result;
}

#include "helper_main.h"
