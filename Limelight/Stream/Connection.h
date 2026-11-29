//
//  Connection.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "VideoDecoderRenderer.h"
#import "StreamConfiguration.h"

#define CONN_TEST_SERVER "ios.conntest.moonlight-stream.org"
#define CAPTURE_LATENCY_MAX_SAMPLES 512

typedef struct {
    CFTimeInterval startTime;
    CFTimeInterval endTime;
    int totalFrames;
    int receivedFrames;
    int networkDroppedFrames;
    BOOL isPyroWave;
    int pyroWavePartialFrames;
    int totalHostProcessingLatency;
    int framesWithHostProcessingLatency;
    int maxHostProcessingLatency;
    int minHostProcessingLatency;
    // Host capture start to display submission (Vibeshine capture timing only)
    int captureLatencySamples;
    uint32_t captureLatencyUs[CAPTURE_LATENCY_MAX_SAMPLES];
    uint32_t captureClockUncertaintyUs;
    // Clock bound behind the samples above (LiGetCaptureClockEstimate); 0 = none
    uint64_t captureClockGeneration;
    int64_t captureClockOffsetUs;
    uint64_t captureClockLastUncertaintyUs;
    uint64_t captureClockLastCaptureUs;
} video_stats_t;

@interface Connection : NSOperation <NSStreamDelegate>

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks;
-(void) terminate;
-(void) main;
-(BOOL) getVideoStats:(video_stats_t*)stats;
-(NSString*) getActiveCodecName;

@end
