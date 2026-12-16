//
//  StreamManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamConfiguration.h"
#import "Connection.h"

@interface StreamManager : NSOperation

- (id) initWithConfig:(StreamConfiguration*)config renderView:(UIView*)view connectionCallbacks:(id<ConnectionCallbacks>)callback;

- (void) stopStream;
// Main thread only. Completion runs on the main queue once the connection is fully
// stopped (or right away if none was created), so a new one can be started safely.
- (void) stopStreamWithCompletion:(dispatch_block_t)completion;
// Main thread only. Removes the video layer of a stopped stream from the render view.
- (void) removeRendererFromView;

- (void) updateRendererLayout;

- (NSString*) getStatsOverlayText;

// Non-fatal messages gathered while launching (e.g. Vibeshine's clientWarning),
// to be shown once the stream has started. Safe to call from any thread.
- (NSArray<NSString*>*) getLaunchWarnings;

// Asked after the control stream dropped with -1 (no termination message). YES if the host
// answers an authenticated /serverinfo (PairStatus 1) with no running game: the game exited
// on the host. Blocking network I/O (up to two requests, 1 s apart): never on the main thread.
- (BOOL) hostHasNoRunningGame;

// Host-provided text made safe to show as plain text (nil if overlong)
+ (NSString*) sanitizeClientWarningMessage:(NSString*)raw;

@end
