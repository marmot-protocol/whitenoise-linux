#include "helper_ipc.h"
#include <SDL3/SDL.h>
#include <math.h>
#include <stdlib.h>

enum { RATE = 24000, CHUNK = 2048, MAX_NOTES = 16, SCORE_BYTES = 3 + 2 * MAX_NOTES };

static bool output_ok(void) {
    SDL_Event event;
    while (SDL_PollEvent(&event)) {
        // A default stream can keep draining on a removed device. SDL
        // does not expose the physical ID bound to that stream.
        if (event.type == SDL_EVENT_AUDIO_DEVICE_REMOVED && !event.adevice.recording) {
            return false;
        }
    }
    return true;
}

typedef struct {
    WnIpc *ipc;
    SDL_AudioStream *stream;
    int ends[MAX_NOTES];
    int count, submitted, played;
    uint64_t clock;
    unsigned char note;
} Playback;

static bool publish_note(Playback *playback, int queued) {
    if (!playback->note) {
        return true;
    }
    int mixed = playback->submitted - queued / (int)sizeof(float);
    if (mixed <= 0) {
        return true;
    }
    // SDL may mix several buffers at once. Advance by time, never past
    // the last mixed sample. Rebase when the cursor reaches that limit.
    uint64_t now = SDL_GetTicksNS();
    if (!playback->clock) {
        playback->clock = now;
    }
    uint64_t frames = (now - playback->clock) * RATE / SDL_NS_PER_SECOND;
    if (frames > (uint64_t)mixed) {
        frames = (uint64_t)mixed;
        playback->clock = now - frames * SDL_NS_PER_SECOND / RATE;
    }
    playback->played = (int)frames;
    unsigned char note = playback->note;
    while (note < playback->count && playback->played >= playback->ends[note - 1]) {
        ++note;
    }
    if (note == playback->note) {
        return true;
    }
    playback->note = note;
    return wn_ipc_write(playback->ipc, &note, 1, 0) == 1;
}

static int wait_queue(Playback *playback, int64_t limit) {
    while (output_ok()) {
        int queued = SDL_GetAudioStreamQueued(playback->stream);
        if (queued < 0 || !publish_note(playback, queued)) {
            return -1;
        }
        if (queued <= limit) {
            return queued;
        }
        SDL_Delay(5);
    }
    return -1;
}

static bool play(WnIpc *ipc, SDL_AudioStream *stream, const unsigned char *score) {
    SDL_AudioDeviceID output = SDL_GetAudioStreamDevice(stream);
    SDL_AudioSpec device;
    int period;
    if (!SDL_GetAudioDeviceFormat(output, &device, &period) || device.freq <= 0 || period <= 0) {
        return false;
    }
    int64_t source_period = ((int64_t)period * RATE + device.freq - 1) / device.freq;
    const int64_t target = (2 * source_period + CHUNK) * (int64_t)sizeof(float);
    int bpm = score[1], notes = score[2];
    Playback playback = {.ipc = ipc, .stream = stream, .count = notes};
    int half_beats = 0;
    for (int i = 0; i < notes; ++i) {
        half_beats += score[4 + i * 2];
        playback.ends[i] = (half_beats * 30 * RATE + bpm / 2) / bpm;
    }
    float buffer[CHUNK];
    for (int i = 0; i < notes; ++i) {
        int midi = score[3 + i * 2];
        int length = playback.ends[i] - playback.submitted;
        double step = 2 * SDL_PI_D * 440 * pow(2, (midi - 69) / 12.0) / RATE;
        double phase = 0;
        for (int offset = 0; offset < length;) {
            int queued = wait_queue(&playback, target);
            if (queued < 0) {
                return false;
            }
            int count = SDL_min(CHUNK, length - offset);
            for (int k = 0; k < count; ++k) {
                int pos = offset + k;
                // Round the attack and release so repeated pitches stay distinct.
                double env = SDL_min(
                    1.0, SDL_min(pos / (0.025 * RATE), (length - 1 - pos) / (0.045 * RATE)));
                double wave = cos(phase);
                buffer[k] = (float)(0.15 * env * (wave + 0.10 * (2 * wave * wave - 1)));
                phase += step;
            }
            int bytes = count * (int)sizeof(float);
            if (!SDL_PutAudioStreamData(stream, buffer, bytes)) {
                return false;
            }
            playback.submitted += count;
            if (!playback.note && ((int64_t)queued + bytes >= target ||
                                   playback.submitted == playback.ends[notes - 1])) {
                playback.note = 1;
                if (!SDL_ResumeAudioStreamDevice(stream) ||
                    wn_ipc_write(ipc, &playback.note, 1, 0) != 1) {
                    return false;
                }
            }
            offset += count;
        }
    }
    if (!SDL_FlushAudioStream(stream) || wait_queue(&playback, 0) < 0) {
        return false;
    }
    // The last mixed buffer can still be in the device queue.
    uint64_t drain_until =
        SDL_GetTicksNS() + 2 * SDL_NS_PER_SECOND * (uint64_t)period / (uint64_t)device.freq;
    while (SDL_GetTicksNS() < drain_until || playback.played < playback.submitted) {
        if (!output_ok() || !publish_note(&playback, 0)) {
            return false;
        }
        SDL_Delay(5);
    }
    return output_ok();
}

int main(int argc, char **argv) {
    if (argc != 3 || !wn_helper_guard(strtoul(argv[1], NULL, 10))) {
        return 1;
    }
    WnIpc *ipc = wn_ipc_open(argv[2], SCORE_BYTES);
    if (!ipc) {
        return 1;
    }
    unsigned char score[SCORE_BYTES];
    bool valid = wn_ipc_read(ipc, score, sizeof(score), 0) == sizeof(score) && score[1] >= 40 &&
                 score[1] <= 220 && score[2] >= 3 && score[2] <= MAX_NOTES;
    for (int i = 0; valid && i < score[2]; ++i) {
        int midi = score[3 + i * 2], beats = score[4 + i * 2];
        valid = midi >= 71 && midi <= 89 &&
                (beats == 1 || beats == 2 || beats == 3 || beats == 4 || beats == 6 || beats == 8);
    }
    bool ok = false;
    if (valid && SDL_Init(SDL_INIT_AUDIO | SDL_INIT_EVENTS)) {
        const SDL_AudioSpec spec = {.format = SDL_AUDIO_F32, .channels = 1, .freq = RATE};
        SDL_AudioStream *stream =
            SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, NULL, NULL);
        if (stream) {
            ok = play(ipc, stream, score);
            SDL_DestroyAudioStream(stream);
        }
        SDL_Quit();
    }
    wn_ipc_close(ipc);
    return ok ? 0 : 1;
}
