//
//  TemporaryHost.h
//  Moonlight
//
//  Created by Cameron Gutman on 12/1/15.
//  Copyright © 2015 Moonlight Stream. All rights reserved.
//

#import "Utils.h"
#import "Host+CoreDataClass.h"

@interface TemporaryHost : NSObject

@property (atomic) State state;
@property (atomic) PairState pairState;
@property (atomic, nullable, retain) NSString * activeAddress;
@property (atomic, nullable, retain) NSString * currentGame;
@property (atomic) unsigned short httpsPort;
@property (atomic) BOOL isNvidiaServerSoftware;

@property (atomic, nullable, retain) NSData *serverCert;
@property (atomic, nullable, retain) NSString *serverId;
@property (atomic, nullable, retain) NSString *legacyUniqueId;
@property (atomic, nullable, retain) NSString *address;
@property (atomic, nullable, retain) NSString *externalAddress;
@property (atomic, nullable, retain) NSString *localAddress;
@property (atomic, nullable, retain) NSString *ipv6Address;
@property (atomic, nullable, retain) NSString *mac;
@property (atomic)                   int serverCodecModeSupport;

// Vibeshine/Apollo virtual display capabilities from serverinfo (in memory only)
@property (atomic) BOOL virtualDisplayCapable;
@property (atomic) BOOL virtualDisplayDriverReady;
@property (atomic) BOOL virtualDisplayHdrCapable;
// The host advertised paired-client sleep and allows this device to use it
@property (atomic)                   BOOL canSleep;
// serverinfo advertises PyroWave unambiguously (not just SCM_PYROWAVE == SCM_MPEG2)
@property (atomic)                   BOOL pyroWaveAdvertised;
// ...plus PyroWaveUdpProbeVersion=1 and PyroWaveWireBudgetVersion=1 (as Moonlight Qt)
@property (atomic)                   BOOL pyroWaveCalibrationSupported;
// Vibeshine HostPlatform: "windows", "linux", "macos" or "freebsd"; nil means unknown (stock Sunshine,
// GFE, Vibeshine master, unrecognised values). In memory only, informational.
@property (atomic, nullable, retain) NSString *hostPlatform;

NS_ASSUME_NONNULL_BEGIN

@property (atomic, retain) NSString *name;
@property (atomic, retain) NSString *uuid;
@property (atomic, retain) NSSet *appList;

+ (BOOL) isCaTrustedServerId:(nullable NSString*)serverId;
- (BOOL) isCaTrustedIdentity;

// Only a unique, authenticated, online pairing is eligible. Discovery may still
// be resolving the saved PC, in which case the caller can try again briefly.
+ (nullable TemporaryHost*) startupHostIn:(NSArray<TemporaryHost*>*)hosts
                                serverId:(nullable NSString*)serverId
                                 pending:(BOOL*)pending;

- (id) initFromHost:(Host*)host;

// Online, paired, idle (no stream running) and advertising PyroWave plus the calibration protocol,
// as Nonary moonlight-qt NvComputer::canCalibratePyroWave()
- (BOOL) canCalibratePyroWave;

// Display name of hostPlatform ("Windows", "Linux", "macOS", "FreeBSD"), or nil if unknown
- (nullable NSString*) hostPlatformDisplayName;

- (NSComparisonResult)compareName:(TemporaryHost *)other;

- (void) propagateChangesToParent:(Host*)host;

NS_ASSUME_NONNULL_END

@end
