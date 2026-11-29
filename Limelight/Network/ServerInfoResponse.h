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

@interface ServerInfoResponse : HttpResponse <Response>

- (void) populateWithData:(NSData *)data;
- (void) populateHost:(TemporaryHost*)host;

// Vibeshine/Apollo boolean extension tags ("true"/"1"); NO if absent (stock hosts)
- (BOOL) getFlagTag:(NSString*)tag;

@end

