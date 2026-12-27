//
//  StreamConfiguration.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

// virtualDisplay launch parameter (Vibeshine/Apollo). Default omits it so the host
// applies its own per-client policy; Off/On are sent as 0/1.
typedef NS_ENUM(int, VirtualDisplayRequest) {
    VirtualDisplayRequestDefault = 0,
    VirtualDisplayRequestOff,
    VirtualDisplayRequestOn,
};

@interface StreamConfiguration : NSObject

// Bitrate the stream runs at once the codec is negotiated: pyroWaveFallbackBitrate
// when PyroWave was offered with a standard codec and the host chose the latter
- (int) negotiatedBitrate;

@property NSString* host;
@property unsigned short httpsPort;
@property NSString* appVersion;
@property NSString* gfeVersion;
@property NSString* appID;
@property NSString* appName;
@property NSString* rtspSessionUrl;
@property int serverCodecModeSupport;
@property int width;
@property int height;
@property int frameRate;
@property int bitRate;
// PyroWave chosen: the user's bitrate setting, used if PyroWave is negotiated (bitRate then
// holds the stock default for a standard-codec launch). 0 = PyroWave not chosen.
@property int pyroWaveBitrate;
// Standard-codec bitrate offered alongside PyroWave (moonlight-common-c
// pyrowaveFallbackBitrate); 0 when PyroWave is not offered with a fallback
@property int pyroWaveFallbackBitrate;
@property BOOL pyroWaveHoldLastFrame;
// VIDEO_FORMAT_PYROWAVE* the user allows (HDR10 / 4:4:4 per the HDR and YUV 4:4:4 settings)
@property int pyroWaveVideoFormats;
@property int pyroWavePaceMbps; // calibrated frame pace for this host; 0 = host default
@property int riKeyId;
@property NSData* riKey;
@property int gamepadMask;
@property BOOL optimizeGameSettings;
@property BOOL playAudioOnPC;
@property BOOL swapABXYButtons;
@property int audioConfiguration;
@property int supportedVideoFormats;
@property BOOL multiController;
@property BOOL useFramePacing;
@property NSData* serverCert;
@property NSString* serverId;

// Vibeshine/Apollo launch extensions. StreamManager clears the virtual display
// options unless the host advertises VirtualDisplayCapable.
@property VirtualDisplayRequest virtualDisplayRequest;
@property int virtualDisplayScale; // percent; 0 or 100 = not sent
@property NSString* clientName;    // sent as clientName when non-empty
@property BOOL clientVrrRequested;
@property int playStationGamepadMask; // psmap; 0 = not sent
// The host advertised hardware metrics v1 (CPU/GPU load during the stream)
@property BOOL hostMetricsSupported;
// GFE: none of the Vibeshine runtime endpoints are probed (set by StreamManager)
@property BOOL isNvidiaServerSoftware;
// Vibeshine frame limiter, shown read-only in the stats overlay (nil = not reported)
@property NSString* frameLimiterDescription;
// Vibeshine remote-session control being joined (TemporaryApp HostControl; 0 = a
// normal app). Controls are always started with /launch, never /resume.
@property int hostControl;
// Set for automatic reconnects: always /resume (except host controls, see above)
@property BOOL isReconnect;
// Wait Through Network Dropouts: control peer timeout for LiSetNetworkGracePeriodMs(); 0 = the 10 s default
@property int networkGracePeriodMs;

@end
