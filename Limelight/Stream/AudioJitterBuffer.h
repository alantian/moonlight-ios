//
//  AudioJitterBuffer.h
//  Moonlight
//
//  Decision logic of the iPad audio jitter buffer (PR alantian/moonlight-ios#1 by Aixile),
//  kept free of SDL so it can be unit tested. Connection.m owns the SDL device and calls
//  these per decoded audio packet on common-c's audio decoder thread.
//
//  Playback starts paused and resumes once AJB_INITIAL_PRIME_MS of audio is queued. When
//  the playback queue is empty and a packet arrives at least AJB_REFILL_MIN_GAP_MS after the
//  previous one, playback pauses and refills to min(gap, AJB_MAX_COUNTED_GAP_MS) +
//  AJB_GAP_HEADROOM_MS (so at most 180 ms). The refill target only grows within a stream.
//  Packets that would take the queue above AJB_MAX_QUEUED_MS are dropped.
//  After the output was stopped while packets kept arriving (audio session interruption),
//  a backlog above target + AJB_STALE_MARGIN_MS is stale: the caller clears it and refills.
//

#pragma once

#include <stdbool.h>
#include <stdint.h>

#define AJB_INITIAL_PRIME_MS   20u
#define AJB_REFILL_MIN_GAP_MS  30u
#define AJB_MAX_COUNTED_GAP_MS 120u
#define AJB_GAP_HEADROOM_MS    60u
#define AJB_MAX_QUEUED_MS      220u
#define AJB_STALE_MARGIN_MS    20u

typedef struct {
    uint32_t bytesPerSecond;
    uint32_t primeMs;
    uint32_t lastTickMs;
    bool priming;
} AJB_STATE;

// Reset for a new stream. The audio device must start paused (priming).
static inline void AjbInit(AJB_STATE* s, uint32_t bytesPerSecond)
{
    s->bytesPerSecond = bytesPerSecond;
    s->primeMs = AJB_INITIAL_PRIME_MS;
    s->lastTickMs = 0;
    s->priming = true;
}

// Called first for every decoded packet. Returns true if playback must be paused to refill;
// *gapMs receives the time since the previous packet. Tick arithmetic is modulo 2^32.
static inline bool AjbShouldStartRefill(AJB_STATE* s, uint32_t queuedBytes, uint32_t nowMs, uint32_t* gapMs)
{
    uint32_t gap = nowMs - s->lastTickMs;
    s->lastTickMs = nowMs;
    *gapMs = gap;

    if (!s->priming && queuedBytes == 0 && gap >= AJB_REFILL_MIN_GAP_MS) {
        // Reserve headroom beyond the observed gap for variation between Wi-Fi bursts
        uint32_t target = (gap < AJB_MAX_COUNTED_GAP_MS ? gap : AJB_MAX_COUNTED_GAP_MS) + AJB_GAP_HEADROOM_MS;
        if (target > s->primeMs) {
            s->primeMs = target;
        }
        s->priming = true;
        return true;
    }
    return false;
}

// Returns false if the packet must be dropped because the queue would exceed the cap.
static inline bool AjbShouldQueue(const AJB_STATE* s, uint32_t queuedBytes, uint32_t packetBytes)
{
    return queuedBytes + packetBytes <= s->bytesPerSecond * AJB_MAX_QUEUED_MS / 1000u;
}

// Called after the packet was queued successfully, with the queue size including it.
// Returns true if playback must be resumed because the refill target is reached.
static inline bool AjbShouldResume(AJB_STATE* s, uint32_t queuedBytes)
{
    if (s->priming && queuedBytes >= s->bytesPerSecond * s->primeMs / 1000u) {
        s->priming = false;
        return true;
    }
    return false;
}

// True if the queue holds clearly more than the refill target while playing, i.e. audio
// piled up while the output was not consuming it (e.g. during an audio session interruption).
static inline bool AjbIsBacklogStale(const AJB_STATE* s, uint32_t queuedBytes)
{
    return !s->priming && queuedBytes > s->bytesPerSecond * (s->primeMs + AJB_STALE_MARGIN_MS) / 1000u;
}

// The caller cleared the queue and paused playback: refill to the current target.
static inline void AjbRestartPriming(AJB_STATE* s)
{
    s->priming = true;
}

// Optional PCM catch-up, ported from DELOS-android ab7458ffe via our Android
// PcmCatchUp. State is private to the audio decoder thread. Times wrap at 32 bits.
#include <math.h>

typedef struct {
    uint32_t windowMs, highSinceMs, lastCutMs;
    uint32_t lowest, budget;
    bool tracking, cutSinceDry;
} AJB_CATCH_UP;

static inline void AjbCatchUpInit(AJB_CATCH_UP* c)
{
    *c = (AJB_CATCH_UP){ .windowMs = 2000 };
}

// A known interruption is not a network stall. Retain the current refill
// target and start a fresh timing window before examining the resumed packet.
static inline void AjbCatchUpPause(AJB_CATCH_UP* c, AJB_STATE* s, uint32_t nowMs)
{
    AjbCatchUpInit(c);
    s->lastTickMs = nowMs;
}

// Return the number of interleaved frames to skip. Crossfade into the retained
// prefix in place. No allocation, queue resizing or change to the refill target.
static inline uint32_t AjbCatchUp(AJB_CATCH_UP* c, const AJB_STATE* s, int16_t* pcm,
                                  uint32_t frames, uint32_t channels, uint32_t queuedBytes,
                                  uint32_t nowMs)
{
    if (c->windowMs > 130000 || !channels) return 0;
    const uint32_t frameBytes = sizeof(int16_t) * channels;
    const uint32_t rate = s->bytesPerSecond / frameBytes;
    const uint32_t fade = rate * 2 / 1000;
    const uint32_t queued = queuedBytes / frameBytes;
    const uint32_t target = rate * s->primeMs / 1000;
    const uint32_t excess = queued > target ? queued - target : 0;
    if (s->priming || !queued || excess < (c->budget ? fade : rate / 100) || !fade) {
        // A cut followed by an empty queue calls for a longer observation window.
        if (!queued && c->cutSinceDry) {
            c->windowMs *= 8;
            c->cutSinceDry = false;
        }
        c->tracking = false;
        c->budget = 0;
        return 0;
    }
    if (!c->tracking) {
        c->tracking = true;
        c->highSinceMs = nowMs;
        c->lowest = excess;
    }
    if (excess < c->lowest) c->lowest = excess;
    if (!c->budget) {
        if (nowMs - c->highSinceMs < c->windowMs) return 0;
        c->budget = c->lowest;
        c->lastCutMs = nowMs - 80;
    }
    if (nowMs - c->lastCutMs < 80 || frames < 2 * fade) return 0;

    uint32_t longest = rate * 5 / 1000;
    if (longest > frames - fade) longest = frames - fade;
    if (longest > c->budget) longest = c->budget;
    if (longest > excess) longest = excess;
    if (longest < fade) return 0;

    // Pick a single lag for all channels, preferring similar waveforms.
    const uint32_t span = fade * channels;
    double start = 0;
    for (uint32_t i = 0; i < span; ++i) start += pcm[i] * pcm[i];
    uint32_t best = fade;
    double similarity = -2;
    for (uint32_t lag = fade; lag <= longest; lag += 2) {
        double both = 0, later = 0;
        for (uint32_t i = 0; i < span; ++i) {
            int b = pcm[lag * channels + i];
            both += pcm[i] * b;
            later += b * b;
        }
        double score = fmax(start, later) < 10000.0 * span ? 1 :
                       both / sqrt(fmax(1, start) * fmax(1, later));
        if (score > similarity) {
            best = lag;
            similarity = score;
        }
    }
    if (similarity < 0.7 && nowMs - c->lastCutMs < 160) return 0;

    int16_t* out = pcm + best * channels;
    for (uint32_t frame = 0; frame < fade; ++frame) {
        double mix = (frame + 0.5) / fade;
        for (uint32_t ch = 0; ch < channels; ++ch) {
            uint32_t i = frame * channels + ch;
            out[i] = (int16_t)(pcm[i] * (1 - mix) + out[i] * mix);
        }
    }
    c->budget -= best;
    if (c->budget < fade) {
        c->budget = 0;
        c->tracking = false;
    }
    c->lastCutMs = nowMs;
    c->cutSinceDry = true;
    return best;
}
