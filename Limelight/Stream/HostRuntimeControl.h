//
//  HostRuntimeControl.h
//  Moonlight
//
//  Vibeshine's optional in-stream HTTPS endpoints (mirrors HostRuntimeControl in
//  alantian/moonlight-qt and alantian/moonlight-android):
//   - host hardware metrics (GET /api/hardware-metrics), only when serverinfo has
//     HardwareMetricsVersion=1 and while the stats overlay is shown
//
//  Every feature is detected first; GFE gets no requests at all. Requests run on
//  a private serial queue (one at a time); all methods, properties and callbacks
//  are main-thread only.
//

#import "StreamConfiguration.h"

@interface HostRuntimeControl : NSObject

- (id) initWithConfig:(StreamConfiguration*)config;

// Ignores every later result; in-flight requests finish in the background
- (void) stop;

// Call periodically while the stats overlay is shown. Polls the hardware
// metrics at most every max(2 s, interval_ms) with one request in flight.
- (void) pollHardwareMetricsIfDue;

// Lines to append to the stats overlay, or nil
- (NSString*) hostStatsText;

@end
