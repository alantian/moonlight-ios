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

@end

