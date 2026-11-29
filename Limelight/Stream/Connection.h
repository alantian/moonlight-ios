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
    uint64_t receivedBytes;
    uint64_t totalQueueDelayUs;
    int framesWithQueueDelay;
} video_stats_t;

// Host capture start to display submission over the last 5 seconds (Vibeshine capture timing)
typedef struct {
    int samples;
    uint32_t medianUs;
    uint32_t p95Us;
    uint64_t uncertaintyUs; // largest clock bound among the samples
} capture_latency_t;

@interface Connection : NSOperation <NSStreamDelegate>

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks;
-(void) terminate;
// Stops the connection once; completion runs on the main queue after LiStopConnection() returned
-(void) terminateWithCompletion:(dispatch_block_t)completion;
-(void) main;
-(BOOL) getVideoStats:(video_stats_t*)stats;
// NO when no sample in the window is usable with the current capture clock generation
-(BOOL) getCaptureLatency:(capture_latency_t*)latency;
-(NSString*) getActiveCodecName;

@end
