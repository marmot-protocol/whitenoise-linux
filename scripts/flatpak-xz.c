/* OSTree compresses a bundle with lzma_easy_encoder, which uses one thread.
 * Preloaded into flatpak build-bundle, this hands it liblzma's threaded
 * encoder instead. The bundle is still ordinary .xz data. */
#include <lzma.h>
#include <unistd.h>

lzma_ret lzma_easy_encoder(lzma_stream *stream, uint32_t preset, lzma_check check) {
    long cpus = sysconf(_SC_NPROCESSORS_ONLN);
    /* OSTree compresses up to 32 MiB at a time. Small blocks keep every CPU busy. */
    lzma_mt options = {
        .threads = cpus > 0 ? (uint32_t)cpus : 1,
        .block_size = 4 << 20,
        .preset = preset,
        .check = check,
    };
    return lzma_stream_encoder_mt(stream, &options);
}
