//
//  ServerInfoResponse.h
//  Moonlight
//
//  Created by Diego Waxemberg on 2/1/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "HttpResponse.h"
#import "TemporaryHost.h"

#define TAG_HOSTNAME @"hostname"
#define TAG_EXTERNAL_IP @"ExternalIP"
#define TAG_HTTPS_PORT @"HttpsPort"
#define TAG_LOCAL_IP @"LocalIP"
#define TAG_UNIQUE_ID @"uniqueid"
#define TAG_MAC_ADDRESS @"mac"
#define TAG_PAIR_STATUS @"PairStatus"
#define TAG_STATE @"state"
#define TAG_CURRENT_GAME @"currentgame"

// Sunshine extension
#define TAG_EXTERNAL_PORT @"ExternalPort"

// Vibeshine/Apollo extensions
#define TAG_VIRTUAL_DISPLAY_CAPABLE @"VirtualDisplayCapable"
#define TAG_VIRTUAL_DISPLAY_DRIVER_READY @"VirtualDisplayDriverReady"
#define TAG_VIRTUAL_DISPLAY_HDR_CAPABLE @"VirtualDisplayHDRCapable"
// Vibeshine canary: the host's OS (windows / linux / macos / freebsd)
#define TAG_HOST_PLATFORM @"HostPlatform"

@interface ServerInfoResponse : HttpResponse <Response>

- (void) populateWithData:(NSData *)data;
- (void) populateHost:(TemporaryHost*)host;

// YES if the host advertises PyroWave unambiguously before launch: SCM_PYROWAVE
// alone is SCM_MPEG2 on stock Sunshine, so it only counts together with a
// PyroWave* serverinfo key (Vibeshine, paired HTTPS serverinfo) or with the SCM
// bits stock Sunshine has not assigned (SCM_MASK_PYROWAVE_UNAMBIGUOUS).
// moonlight-common-c additionally requires the PyroWave RTSP DESCRIBE markers
// (LiIsHostPyroWaveCapable()) before negotiating it.
- (BOOL) isPyroWaveAdvertised;
// Canonical lowercase HostPlatform value ("windows", "linux", "macos", "freebsd"), or nil if
// absent, empty or unrecognised. Compared case-insensitively, whitespace trimmed (rule HP-1).
+ (NSString*) parseHostPlatform:(NSString*)value;
// Vibeshine/Apollo boolean extension tags ("true"/"1"); NO if absent (stock hosts)
- (BOOL) getFlagTag:(NSString*)tag;
// Vibeshine frame-limiter configuration (FrameLimiter* tags) as a short
// read-only description, or nil if the host doesn't report it
- (NSString*) frameLimiterDescription;
// Vibeshine host hardware metrics (/api/hardware-metrics): HardwareMetricsVersion=1, which hosts
// send only over paired HTTPS
- (BOOL) hardwareMetricsSupported;

@end

