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

- (void) updateRendererLayout;

- (NSString*) getStatsOverlayText;

// Non-fatal messages gathered while launching (e.g. Vibeshine's clientWarning),
// to be shown once the stream has started. Safe to call from any thread.
- (NSArray<NSString*>*) getLaunchWarnings;

// Host-provided text made safe to show as plain text (nil if overlong)
+ (NSString*) sanitizeClientWarningMessage:(NSString*)raw;

@end
