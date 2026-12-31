//
//  AudioJitterBufferTests.m
//  MoonlightTests
//
//  iPad audio jitter buffer (PR alantian/moonlight-ios#1): initial priming, refill target
//  after a delivery gap (grow-only, capped), queue cap, tick wraparound.
//

#import <XCTest/XCTest.h>

#import "AudioJitterBuffer.h"

// 48 kHz, 16-bit
static const uint32_t kStereoBps = 48000 * 2 * 2;   // 192000 B/s, 5 ms packet = 960 B
static const uint32_t kSurround71Bps = 48000 * 2 * 8; // 768000 B/s

static uint32_t msBytes(uint32_t bps, uint32_t ms) { return bps * ms / 1000u; }

@interface AudioJitterBufferTests : XCTestCase
@end

@implementation AudioJitterBufferTests

- (void)testCatchUpRequiresSustainedExcess {
    AJB_STATE s;
    AJB_CATCH_UP c;
    AjbInit(&s, 192000);
    AjbCatchUpInit(&c);
    int16_t pcm[240 * 2] = {0};
    uint32_t queued = 192 * 32; // 12 ms beyond the initial 20 ms target
    XCTAssertEqual(AjbCatchUp(&c, &s, pcm, 240, 2, queued, 0), 0u);
    XCTAssertFalse(c.tracking); // still priming
    s.priming = false;
    uint32_t start = UINT32_MAX - 500;
    XCTAssertEqual(AjbCatchUp(&c, &s, pcm, 240, 2, queued, start), 0u);
    XCTAssertEqual(AjbCatchUp(&c, &s, pcm, 240, 2, queued, start + 1999), 0u);
    XCTAssertEqual(AjbCatchUp(&c, &s, pcm, 240, 2, queued, start + 2000), 96u);
    XCTAssertEqual(AjbCatchUp(&c, &s, pcm, 240, 2, queued, start + 2079), 0u);
    XCTAssertEqual(AjbCatchUp(&c, &s, pcm, 240, 2, queued, start + 2080), 96u);
    XCTAssertEqual(AjbCatchUp(&c, &s, pcm, 240, 2, 192 * 21, start + 2160), 0u);
    XCTAssertEqual(AjbCatchUp(&c, &s, pcm, 240, 2, 0, start + 2165), 0u);
    XCTAssertEqual(c.windowMs, 16000u);
    XCTAssertEqual(s.primeMs, 20u);
}

- (void)testCatchUpKeepsSurroundChannelsAligned {
    AJB_STATE s;
    AJB_CATCH_UP c;
    AjbInit(&s, 768000);
    AjbCatchUpInit(&c);
    s.priming = false;
    s.primeMs = 160;
    int16_t pcm[240 * 8];
    for (int i = 0; i < 240 * 8; ++i) pcm[i] = (i % 8 + 1) * 1000;
    uint32_t queued = 768 * 180;
    XCTAssertEqual(AjbCatchUp(&c, &s, pcm, 240, 8, 768 * 168, 0), 0u);
    XCTAssertFalse(c.tracking);
    XCTAssertEqual(AjbCatchUp(&c, &s, pcm, 240, 8, queued, 1), 0u);
    XCTAssertEqual(AjbCatchUp(&c, &s, pcm, 120, 8, queued, 2001), 0u);
    XCTAssertEqual(AjbCatchUp(&c, &s, pcm, 240, 8, queued, 2006), 96u);
    for (int i = 96 * 8; i < 192 * 8; ++i) {
        XCTAssertEqualWithAccuracy(pcm[i], (i % 8 + 1) * 1000, 1);
    }
    AjbCatchUpPause(&c, &s, 10000);
    XCTAssertFalse(c.tracking);
    XCTAssertEqual(c.budget, 0u);
    uint32_t gap;
    XCTAssertFalse(AjbShouldStartRefill(&s, 0, 10000, &gap));
    XCTAssertEqual(gap, 0u);
    XCTAssertEqual(s.primeMs, 160u);
}

- (void) testConstants {
    XCTAssertEqual(AJB_INITIAL_PRIME_MS, 20u);
    XCTAssertEqual(AJB_REFILL_MIN_GAP_MS, 30u);
    XCTAssertEqual(AJB_MAX_COUNTED_GAP_MS + AJB_GAP_HEADROOM_MS, 180u);
    XCTAssertEqual(AJB_MAX_QUEUED_MS, 220u);
}

// Playback starts after 20 ms is queued; a huge first "gap" while priming changes nothing
- (void) testInitialPriming {
    AJB_STATE s;
    AjbInit(&s, kStereoBps);
    uint32_t gap, queued = 0, now = 123456789;
    for (int i = 0; i < 3; i++, now += 5) {
        XCTAssertFalse(AjbShouldStartRefill(&s, queued, now, &gap));
        XCTAssertTrue(AjbShouldQueue(&s, queued, 960));
        queued += 960;
        XCTAssertFalse(AjbShouldResume(&s, queued));
    }
    XCTAssertFalse(AjbShouldStartRefill(&s, queued, now, &gap));
    queued += 960;
    XCTAssertTrue(AjbShouldResume(&s, queued)); // 20 ms
    XCTAssertFalse(s.priming);
    XCTAssertEqual(s.primeMs, 20u);
}

static void startPlaying(AJB_STATE* s, uint32_t bps, uint32_t now) {
    uint32_t gap;
    AjbInit(s, bps);
    AjbShouldStartRefill(s, 0, now, &gap);
    AjbShouldResume(s, msBytes(bps, 20));
}

// The author's measurements: 91 ms gap -> 151 ms target, 165 ms gap -> 180 ms
- (void) testRefillTargetFromGap {
    AJB_STATE s;
    uint32_t gap;
    startPlaying(&s, kStereoBps, 1000);
    XCTAssertTrue(AjbShouldStartRefill(&s, 0, 1091, &gap));
    XCTAssertEqual(gap, 91u);
    XCTAssertEqual(s.primeMs, 151u);
    XCTAssertTrue(s.priming);
    XCTAssertFalse(AjbShouldResume(&s, msBytes(kStereoBps, 150)));
    XCTAssertTrue(AjbShouldResume(&s, msBytes(kStereoBps, 151)));

    XCTAssertTrue(AjbShouldStartRefill(&s, 0, 1091 + 165, &gap));
    XCTAssertEqual(s.primeMs, 180u);
    AjbShouldResume(&s, msBytes(kStereoBps, 180));

    // Never shrinks within a stream; a later, longer gap stays capped at 180
    XCTAssertTrue(AjbShouldStartRefill(&s, 0, 2000, &gap));
    XCTAssertEqual(s.primeMs, 180u);
    AjbShouldResume(&s, msBytes(kStereoBps, 180));
    XCTAssertTrue(AjbShouldStartRefill(&s, 0, 2040, &gap));
    XCTAssertEqual(s.primeMs, 180u);

    // A new stream starts again at 20 ms
    AjbInit(&s, kStereoBps);
    XCTAssertEqual(s.primeMs, 20u);
}

- (void) testNoRefillUnlessEmptyAndLate {
    AJB_STATE s;
    uint32_t gap;
    startPlaying(&s, kStereoBps, 1000);
    XCTAssertFalse(AjbShouldStartRefill(&s, 0, 1029, &gap));   // empty but on time
    XCTAssertFalse(AjbShouldStartRefill(&s, 960, 1129, &gap)); // late but audio left
    XCTAssertTrue(AjbShouldStartRefill(&s, 0, 1159, &gap));    // empty and 30 ms late
    XCTAssertEqual(s.primeMs, 90u);
    // Already refilling: another late packet does not raise the target
    XCTAssertFalse(AjbShouldStartRefill(&s, 0, 1259, &gap));
    XCTAssertEqual(s.primeMs, 90u);
}

- (void) testTickWraparound {
    AJB_STATE s;
    uint32_t gap;
    startPlaying(&s, kStereoBps, 0xFFFFFFF0u);
    XCTAssertTrue(AjbShouldStartRefill(&s, 0, 0x20u, &gap));
    XCTAssertEqual(gap, 0x30u);
    XCTAssertEqual(s.primeMs, 0x30u + 60u);
}

- (void) testQueueCap {
    AJB_STATE s;
    AjbInit(&s, kStereoBps);
    XCTAssertTrue(AjbShouldQueue(&s, msBytes(kStereoBps, 215), 960));
    XCTAssertFalse(AjbShouldQueue(&s, msBytes(kStereoBps, 215) + 1, 960));

    // 7.1: no overflow in the byte maths (768000 B/s * 220)
    AjbInit(&s, kSurround71Bps);
    XCTAssertEqual(msBytes(kSurround71Bps, 220), 168960u);
    XCTAssertTrue(AjbShouldQueue(&s, 168960u - 3840u, 3840u));
    XCTAssertFalse(AjbShouldQueue(&s, 168960u - 3839u, 3840u));
    // The largest refill target (180 ms) stays below the cap, so a refill always completes
    XCTAssertLessThan(msBytes(kSurround71Bps, 180) + 2 * 3840u, msBytes(kSurround71Bps, 220));
}

// Audio queued while the output was stopped (interruption) is dropped once playback can resume
- (void) testStaleBacklogAfterInterruption {
    AJB_STATE s;
    uint32_t gap;
    startPlaying(&s, kStereoBps, 1000);
    XCTAssertFalse(AjbIsBacklogStale(&s, msBytes(kStereoBps, 40)));  // target 20 + 20 margin
    XCTAssertTrue(AjbIsBacklogStale(&s, msBytes(kStereoBps, 40) + 1));
    XCTAssertTrue(AjbIsBacklogStale(&s, msBytes(kStereoBps, 220)));  // queue full at the cap

    // At the largest target a full queue is still stale
    XCTAssertTrue(AjbShouldStartRefill(&s, 0, 2000, &gap));
    XCTAssertEqual(s.primeMs, 180u);
    XCTAssertFalse(AjbIsBacklogStale(&s, msBytes(kStereoBps, 220)));  // still refilling
    AjbShouldResume(&s, msBytes(kStereoBps, 180));
    XCTAssertFalse(AjbIsBacklogStale(&s, msBytes(kStereoBps, 200)));
    XCTAssertTrue(AjbIsBacklogStale(&s, msBytes(kStereoBps, 215)));

    // After clearing, refill to the same target; the target does not change
    AjbRestartPriming(&s);
    XCTAssertTrue(s.priming);
    XCTAssertFalse(AjbShouldStartRefill(&s, 0, 2005, &gap));
    XCTAssertFalse(AjbShouldResume(&s, msBytes(kStereoBps, 175)));
    XCTAssertTrue(AjbShouldResume(&s, msBytes(kStereoBps, 180)));
    XCTAssertEqual(s.primeMs, 180u);
}

@end
