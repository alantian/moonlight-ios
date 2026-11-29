//
//  TemporarySettings.h
//  Moonlight
//
//  Created by Cameron Gutman on 12/1/15.
//  Copyright © 2015 Moonlight Stream. All rights reserved.
//

#import "Settings+CoreDataClass.h"

// Vibeshine host options live in NSUserDefaults on both iOS and tvOS (tvOS edits them
// through Settings.bundle), so the Core Data model is unchanged.
#define VIBE_PREF_VIRTUAL_DISPLAY_MODE  @"virtualDisplayMode"   // VirtualDisplayMode
#define VIBE_PREF_VIRTUAL_DISPLAY_SCALE @"virtualDisplayScale"  // percent, 0 = 100
#define VIBE_PREF_CLIENT_NAME           @"clientName"           // empty = device name
#define VIBE_PREF_CLIENT_VRR            @"clientVrrRequested"   // BOOL, iOS only
#define PREF_PENCIL_AS_PEN              @"pencilAsPen"          // BOOL, iOS only, default YES
// Not host specific; same name and default (on) as our Qt client's autoReconnect
#define PREF_AUTO_RECONNECT             @"autoReconnect"        // BOOL, default YES

typedef NS_ENUM(NSInteger, VirtualDisplayMode) {
    VirtualDisplayModeAuto = 0,   // don't send virtualDisplay; the host decides
    VirtualDisplayModeAlways = 1, // virtualDisplay=1
    VirtualDisplayModeNever = 2,  // virtualDisplay=0
};

@interface TemporarySettings : NSObject

@property (nonatomic, retain) Settings * parent;

@property (nonatomic, retain) NSNumber * bitrate;
@property (nonatomic, retain) NSNumber * framerate;
@property (nonatomic, retain) NSNumber * height;
@property (nonatomic, retain) NSNumber * width;
@property (nonatomic, retain) NSNumber * audioConfig;
@property (nonatomic, retain) NSNumber * onscreenControls;
@property (nonatomic, retain) NSString * uniqueId;
@property (nonatomic) enum {
    CODEC_PREF_AUTO,
    CODEC_PREF_H264,
    CODEC_PREF_HEVC,
    CODEC_PREF_AV1,
    CODEC_PREF_PYROWAVE,
} preferredCodec;
@property (nonatomic) NSInteger pyroWaveBitrate;
@property (nonatomic) BOOL pyroWaveHoldLastFrame;
// YUV 4:4:4 (NSUserDefaults "enableYUV444", default off; same name as Moonlight Qt's setting).
// Only PyroWave streams use it on this client.
@property (nonatomic) BOOL enableYUV444;
@property (nonatomic) BOOL useFramePacing;
@property (nonatomic) BOOL multiController;
@property (nonatomic) BOOL swapABXYButtons;
@property (nonatomic) BOOL playAudioOnPC;
@property (nonatomic) BOOL optimizeGames;
@property (nonatomic) BOOL enableHdr;
@property (nonatomic) BOOL btMouseSupport;
@property (nonatomic) BOOL absoluteTouchMode;
@property (nonatomic) BOOL statsOverlay;
@property (nonatomic) VirtualDisplayMode virtualDisplayMode;
@property (nonatomic) int virtualDisplayScale;
@property (nonatomic, retain) NSString * clientName; // override or device name
@property (nonatomic) BOOL clientVrrRequested;
// Reconnect (/resume) after a dropped connection or after returning from the background
@property (nonatomic) BOOL autoReconnect;
// Rumble feel (RUMBLE_FEEL_ORIGINAL = stock, or RUMBLE_FEEL_HAPTIC) and controller rumble
// intensity (percent, 0-200; 100 = stock), NSUserDefaults keys shared with our Android client
@property (nonatomic, retain) NSString * rumbleFeel;
@property (nonatomic) int controllerRumbleIntensity;

// Name reported to the host as clientName when the user hasn't set one
+ (NSString*) defaultClientName;
@property (nonatomic) BOOL pencilAsPen;

- (id) initFromSettings:(Settings*)settings;

@end
