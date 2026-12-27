//
//  StreamConfiguration.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamConfiguration.h"

#include <Limelight.h>

@implementation StreamConfiguration
@synthesize host, httpsPort, appID, width, height, frameRate, bitRate, riKeyId, riKey, gamepadMask, appName, optimizeGameSettings, playAudioOnPC, swapABXYButtons, audioConfiguration, supportedVideoFormats, multiController, serverCert, serverId, rtspSessionUrl, serverCodecModeSupport;

- (int) negotiatedBitrate {
    // Same rule moonlight-common-c applies after the RTSP DESCRIBE exchange
    const int format = LiGetNegotiatedVideoFormat();
    if (format != 0 && !(format & VIDEO_FORMAT_MASK_PYROWAVE) &&
        (self.supportedVideoFormats & VIDEO_FORMAT_MASK_PYROWAVE) && self.pyroWaveFallbackBitrate > 0) {
        return self.pyroWaveFallbackBitrate;
    }
    return self.bitRate;
}
@end
