//
//  TemporaryApp.h
//  Moonlight
//
//  Created by Cameron Gutman on 9/30/15.
//  Copyright © 2015 Moonlight Stream. All rights reserved.
//

#import "TemporaryHost.h"
#import "App+CoreDataClass.h"

// Vibeshine remote-session host controls (Remote Monitor / Remote Input). The host
// lists them per caller as apps whose UUID is 9a1c5a25-58fe-40e0-b9aa-7d3f0000000N,
// N = the value below. Recognised by that UUID only: stock Sunshine/GFE never send
// it, so their app lists are unaffected.
typedef NS_ENUM(int, HostControl) {
    HostControlNone = 0,
    HostControlResume = 1,
    HostControlDisconnectMonitor = 2,
    HostControlDisconnectInput = 3,
    HostControlTerminate = 4,
    HostControlRemoteMonitor = 5,
    HostControlRemoteInput = 6,
    HostControlRunningGame = 7,
};

@interface TemporaryApp : NSObject

@property (nullable, nonatomic, retain) NSString *id;
@property (nullable, nonatomic, retain) NSString *name;
@property (nullable, nonatomic, retain) NSString *installPath;
@property (nonatomic)                   BOOL hdrSupported;
@property (nonatomic)                   BOOL hidden;
@property (nullable, nonatomic, retain) TemporaryHost *host;

// Vibeshine applist extensions (in memory only; nil on other hosts).
// artVersion changes whenever the host's cover art changes.
// atomic: written on the main thread (app list refresh), read by AppAssetRetriever operations
@property (nullable, atomic, copy) NSString *uuid;
@property (nullable, atomic, copy) NSString *artVersion;

NS_ASSUME_NONNULL_BEGIN

- (id) initFromApp:(App*)app withTempHost:(TemporaryHost*)tempHost;

- (NSComparisonResult)compareName:(TemporaryApp *)other;

- (HostControl) hostControl;
// Disconnect Monitor/Input and Terminate: the host performs them and answers the
// /launch with a 410 message instead of starting a stream
- (BOOL) isHostAction;
// Friendly label for host controls, otherwise the app name
- (NSString*) displayName;
// Regular apps by name, then host controls in a fixed order (ignores the
// leading spaces the host pads control names with)
- (NSComparisonResult)compareForDisplay:(TemporaryApp *)other;

- (void) propagateChangesToParent:(App*)parent withHost:(Host*)host;

NS_ASSUME_NONNULL_END

@end
