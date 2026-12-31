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
// Host display scale: 50-300% in 25% steps (same range on every client of ours)
#define VIBE_DISPLAY_SCALE_MIN          50
#define VIBE_DISPLAY_SCALE_MAX          300
#define VIBE_DISPLAY_SCALE_STEP         25
#define VIBE_PREF_CLIENT_NAME           @"clientName"           // empty = device name
#define VIBE_PREF_CLIENT_VRR            @"clientVrrRequested"   // BOOL, iOS only
#define PREF_PENCIL_AS_PEN              @"pencilAsPen"          // BOOL, iOS only, default YES
#define PREF_AUDIO_CATCH_UP            @"audioCatchUp" // iPad only, default NO
#define PREF_OPEN_LAST_PC              @"openLastPcOnStartup" // BOOL, default NO
#define PREF_LAST_PC_SERVER_ID         @"lastPcServerId"
// Not host specific; same name and default (on) as our Qt client's autoReconnect
#define PREF_AUTO_RECONNECT             @"autoReconnect"        // BOOL, default YES
// "Wait Through Network Dropouts" (Qt networkdropgrace, Android list_network_grace): seconds a
// stream waits for a silent network before it ends; 0 = Off (moonlight-common-c's 10 s)
#define PREF_NETWORK_DROP_GRACE         @"networkDropGrace"     // int seconds 0/15/20/30/60, default 0
// Apple TV only (Settings.bundle "120 Hz HDMI Output"): switch the HDMI output to a 120 Hz mode
// for 1080p/1440p 120 FPS streams (TvHdmiModeSwitcher, private API)
#define PREF_TV_120HZ_OUTPUT            @"tv120HzOutput"        // BOOL, tvOS only, default NO

// One video bitrate setting for every codec, with no client-side cap beyond what hosts can
// encode (same ranges as our Qt and Android clients): H.264/HEVC/AV1 up to 2000 Mbps, because
// Sunshine/Vibeshine convert their bitrate to bps in an int, which overflows above ~2147 Mbps;
// PyroWave 5-3000 Mbps. PyroWave wants at least 200 Mbps, so lower values warn.
#define STOCK_BITRATE_MAX_KBPS          2000000
#define PYROWAVE_BITRATE_MIN_KBPS       5000
#define PYROWAVE_BITRATE_MAX_KBPS       3000000
#define PYROWAVE_BITRATE_WARN_KBPS      200000

typedef NS_ENUM(NSInteger, VirtualDisplayMode) {
    VirtualDisplayModeAuto = 0,   // don't send virtualDisplay; the host decides
    VirtualDisplayModeAlways = 1, // virtualDisplay=1
    VirtualDisplayModeNever = 2,  // virtualDisplay=0
};

typedef NS_ENUM(int32_t, ResolutionMode) {
    RESOLUTION_MODE_FIXED = 0,
    RESOLUTION_MODE_SAFE_AREA = 1,
    RESOLUTION_MODE_FULL = 2,
};

@interface TemporarySettings : NSObject

@property (nonatomic, retain) Settings * parent;

@property (nonatomic, retain) NSNumber * bitrate;
@property (nonatomic, retain) NSNumber * framerate;
@property (nonatomic, retain) NSNumber * height;
@property (nonatomic, retain) NSNumber * width;
@property (nonatomic) ResolutionMode resolutionMode;
@property (nonatomic, retain) NSNumber * audioConfig;
@property (nonatomic, retain) NSNumber * onscreenControls;
@property (nonatomic) enum {
    CODEC_PREF_AUTO,
    CODEC_PREF_H264,
    CODEC_PREF_HEVC,
    CODEC_PREF_AV1,
    CODEC_PREF_PYROWAVE,
} preferredCodec;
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
@property (nonatomic) BOOL absoluteTouchMode;
@property (nonatomic) BOOL statsOverlay;
@property (nonatomic) VirtualDisplayMode virtualDisplayMode;
@property (nonatomic) int virtualDisplayScale;
@property (nonatomic, retain) NSString * clientName; // override or device name
@property (nonatomic) BOOL clientVrrRequested;
// Reconnect (/resume) after a dropped connection or after returning from the background
@property (nonatomic) BOOL autoReconnect;
// Wait Through Network Dropouts in seconds (0 = Off), see normalizedNetworkDropGrace:
@property (nonatomic) int networkDropGrace;
// Apple TV 120 Hz HDMI output (PREF_TV_120HZ_OUTPUT); always NO on iPhone/iPad
@property (nonatomic) BOOL tv120HzOutput;
// Rumble feel (RUMBLE_FEEL_ORIGINAL = stock, or RUMBLE_FEEL_HAPTIC) and controller rumble
// intensity (percent, 0-200; 100 = stock), NSUserDefaults keys shared with our Android client
@property (nonatomic, retain) NSString * rumbleFeel;
@property (nonatomic) int controllerRumbleIntensity;
// "Stick outer dead zone" (0-50 %) and "Trigger dead zone" (0-30 %), 0 = off (GamepadDeadzone.h)
@property (nonatomic) int stickOuterDeadzone;
@property (nonatomic) int triggerDeadzone;

// Name reported to the host as clientName when the user hasn't set one
+ (NSString*) defaultClientName;
// Stock default bitrate (Kbps) for a stream mode, as Moonlight Qt computes it (capped at 100 Mbps)
+ (int) defaultBitrateForWidth:(NSInteger)width height:(NSInteger)height fps:(NSInteger)fps;
// The PyroWave default for the stream mode (Kbps): the codec author's image recommendation as a
// total wire budget (shared moonlight-pyrowave core, as Moonlight Qt; 1080p60 285 Mbps, 1440p60
// 360, 4K60 365), never below PYROWAVE_BITRATE_WARN_KBPS. Choosing PyroWave raises the bitrate to
// at least this.
+ (NSInteger) defaultPyroWaveBitrateForWidth:(NSInteger)width height:(NSInteger)height fps:(NSInteger)fps
                                      yuv444:(BOOL)yuv444 hdr:(BOOL)hdr;
// Stored host display scale -> 50-300 in 25 steps (0 / unset = 100)
+ (int) normalizedVirtualDisplayScale:(NSInteger)scale;
// Wait Through Network Dropouts, same rules as Qt (networkgrace.h) and Android (NetworkGrace):
// a stored value that is not one of 0/15/20/30/60 is Off (0)
+ (int) normalizedNetworkDropGrace:(NSInteger)seconds;
// The value for LiSetNetworkGracePeriodMs(): 0 (keep the 10 s default) unless above 10 s
+ (int) networkGracePeriodMsForSeconds:(int)seconds;
// A stream with the setting on that ended with -1 may have waited out the whole grace period
// (or the host dropped the session): the error then says so
+ (BOOL) networkGraceMayHaveGivenUp:(int)seconds errorCode:(int)errorCode;
// One-time migration of the old separate "pyroWaveBitrate" setting. store receives the bitrate
// (Kbps) the main bitrate setting takes and writes it; it is not called when the main bitrate
// stays. The migration is marked done only after store returns, and runs under a lock.
// currentBitrateKbps is the main bitrate setting now: the old default PyroWave bitrate only
// raises it (to the 200 Mbps PyroWave needs), a chosen PyroWave bitrate replaces it.
+ (void) migrateLegacyPyroWaveBitrateWithCurrentBitrate:(NSInteger)currentBitrateKbps
                                                  store:(void (NS_NOESCAPE ^)(NSInteger bitrateKbps))store;
// Same migration on the given defaults (unit tests use their own suite)
+ (void) migrateLegacyPyroWaveBitrateInDefaults:(NSUserDefaults*)defaults
                                 currentBitrate:(NSInteger)currentBitrateKbps
                                          store:(void (NS_NOESCAPE ^)(NSInteger bitrateKbps))store;
// The Bitrate slider's notches (Kbps, ascending): the stock table (0.5-2000 Mbps) or, while
// PyroWave is chosen, the PyroWave table (5-3000 Mbps). Same notches as Qt and Android.
+ (const int*) bitrateTableForPyroWave:(BOOL)pyroWave count:(int*)count;
// Index of the notch nearest to bitrate (ties go to the lower one), as on Qt and Android
+ (int) nearestBitrateIndex:(NSInteger)bitrate inTable:(const int*)table count:(int)count;
// Bitrate (Kbps) "Calibrate PyroWave Link" measures at: the bitrate setting while PyroWave is the
// chosen codec, otherwise the 200 Mbps PyroWave needs (the setting is sized for another codec then)
- (int) pyroWaveCalibrationBitrateKbps;
#if TARGET_OS_TV
// YES on the Apple TV HD, which can't stream 4K: a 4K resolution setting streams 1920x1080
+ (BOOL) tvStreamsAtMost1080p;
// The Bitrate list's values (Kbps) from the Settings.bundle specifiers
+ (NSArray<NSNumber*>*) tvBitrateListFromPreferences:(NSArray*)preferences;
// The codec-change bitrate rule of the tvOS Settings app (see TemporarySettings.m), reading and
// writing its state (pyroWaveLastChosen, pyroWaveLastBitrate, bitrate) in defaults
+ (NSInteger) tvBitrateAfterCodecChange:(NSInteger)bitrate
                         pyroWaveChosen:(BOOL)pyroWaveChosen
                                  width:(NSInteger)width
                                 height:(NSInteger)height
                                    fps:(NSInteger)fps
                            bitrateList:(NSArray<NSNumber*>*)bitrateList
                               defaults:(NSUserDefaults*)defaults;
#endif
@property (nonatomic) BOOL pencilAsPen;
@property (nonatomic) enum {
    VIDEO_SCALING_FIT,
    VIDEO_SCALING_FILL,
    VIDEO_SCALING_STRETCH,
} videoScalingMode;

- (id) initFromSettings:(Settings*)settings;

@end
