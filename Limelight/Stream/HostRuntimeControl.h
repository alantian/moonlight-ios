//
//  HostRuntimeControl.h
//  Moonlight
//
//  Vibeshine's optional in-stream HTTPS endpoints (mirrors HostRuntimeControl in
//  alantian/moonlight-qt and alantian/moonlight-android):
//   - runtime bitrate (GET /bitrate), only after GET /api/abr/capabilities lists
//     "runtime_bitrate"
//   - host hardware metrics (GET /api/hardware-metrics), only when serverinfo has
//     HardwareMetricsVersion=1 and while the stats overlay is shown
//   - the host's frame-limiter configuration (serverinfo) as a read-only overlay line
//
//  Every feature is detected first; GFE gets no requests at all and stock
//  Sunshine sees a single capability probe. Requests run on a private serial
//  queue (one at a time); all methods, properties and callbacks are main-thread only.
//

#import "StreamConfiguration.h"

@interface HostRuntimeControl : NSObject

- (id) initWithConfig:(StreamConfiguration*)config;

// Shows a short status message (bitrate changes and errors)
@property (nonatomic, copy) void (^toastHandler)(NSString* text);
// Called once when the host confirms runtime bitrate support (not on stock hosts)
@property (nonatomic, copy) void (^runtimeBitrateSupportedHandler)(void);

// YES once the host has confirmed runtime bitrate support. Until then (and on
// stock hosts) the stream keeps the stock controls.
@property (nonatomic, readonly) BOOL runtimeBitrateSupported;
// The bitrate the host last applied (or the launch bitrate), and the step limit
@property (nonatomic, readonly) int currentBitrateKbps;
@property (nonatomic, readonly) int maxBitrateKbps;

// Probes the runtime-bitrate capability once (call when the stream has started)
- (void) start;
// Ignores every later result; in-flight requests finish in the background
- (void) stop;

// Steps by about 10% (direction +1 / -1) or sets a value, then toasts the bitrate
// the host applied (or its error message). Coalesced while a request is in
// flight. Ignored unless runtimeBitrateSupported.
- (void) requestBitrateStep:(int)direction;
- (void) requestBitrateKbps:(int)kbps;

// Call periodically while the stats overlay is shown. Polls the hardware
// metrics at most every max(2 s, interval_ms) with one request in flight.
- (void) pollHardwareMetricsIfDue;

// Lines to append to the stats overlay, or nil
- (NSString*) hostStatsText;

@end
