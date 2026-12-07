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
