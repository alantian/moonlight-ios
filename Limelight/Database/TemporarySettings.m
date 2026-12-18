//
//  TemporarySettings.m
//  Moonlight
//
//  Created by Cameron Gutman on 12/1/15.
//  Copyright © 2015 Moonlight Stream. All rights reserved.
//

#import "TemporarySettings.h"
#import "OnScreenControls.h"
#import "RumbleShaper.h"
#import "GamepadDeadzone.h"
#import "PyroWaveLinkCalibrator.h"

#import <sys/utsname.h>

// The Bitrate slider's notches (SettingsViewController): fine steps at low bitrates, coarser above. Moonlight Qt and Android use
// the same notches (bitrate-slider-fine-control), so every client offers the same values.
static const int bitrateTable[] = {
    500,
    1000,
    1500,
    2000,
    2500,
    3000,
    4000,
    5000,
    6000,
    7000,
    8000,
    9000,
    10000,
    12000,
    15000,
    18000,
    20000,
    25000,
    30000,
    40000,
    50000,
    60000,
    70000,
    80000,
    100000,
    120000,
    150000,
    200000,
    250000,
    300000,
    350000,
    400000,
    450000,
    500000,
    // No client-side cap (owner decision 10): up to 2000 Mbps, the most a Sunshine/Vibeshine
    // host can encode (STOCK_BITRATE_MAX_KBPS). Same entries as the tvOS Bitrate list.
    600000,
    700000,
    800000,
    900000,
    1000000,
    1250000,
    1500000,
    1750000,
    2000000,
};

// PyroWave (Vibeshine extension) is an intra-only codec that needs far more bandwidth
// than H.264/HEVC/AV1. It uses the same bitrate setting; while it is chosen the slider
// goes from 5 to 3000 Mbps (as Moonlight Qt's). The tvOS Settings.bundle list has the
// same values above 500 Mbps.
static const int pyroWaveBitrateTable[] = {
    5000,
    6000,
    7000,
    8000,
    9000,
    10000,
    12000,
    15000,
    18000,
    20000,
    25000,
    30000,
    40000,
    50000,
    60000,
    70000,
    80000,
    100000,
    120000,
    150000,
    200000,
    250000,
    300000,
    350000,
    400000,
    450000,
    500000,
    600000,
    700000,
    800000,
    900000,
    1000000,
    1250000,
    1500000,
    1750000,
    2000000,
    2500000,
    3000000,
};

@implementation TemporarySettings

+ (const int*) bitrateTableForPyroWave:(BOOL)pyroWave count:(int*)count {
    if (pyroWave) {
        *count = sizeof(pyroWaveBitrateTable) / sizeof(*pyroWaveBitrateTable);
        return pyroWaveBitrateTable;
    }
    *count = sizeof(bitrateTable) / sizeof(*bitrateTable);
    return bitrateTable;
}

+ (int) nearestBitrateIndex:(NSInteger)bitrate inTable:(const int*)table count:(int)count {
    int best = 0;
    
    for (int i = 1; i < count; i++) {
        if (labs(table[i] - bitrate) < labs(table[best] - bitrate)) {
            best = i;
        }
    }
    
    return best;
}

- (id) initFromSettings:(Settings*)settings {
    self = [self init];
    
    self.parent = settings;
    
#if TARGET_OS_TV
    // Apply default values from our Root.plist
    NSString* settingsBundle = [[NSBundle mainBundle] pathForResource:@"Settings" ofType:@"bundle"];
    NSDictionary* settingsData = [NSDictionary dictionaryWithContentsOfFile:[settingsBundle stringByAppendingPathComponent:@"Root.plist"]];
    NSArray* preferences = [settingsData objectForKey:@"PreferenceSpecifiers"];
    NSMutableDictionary* defaultsToRegister = [[NSMutableDictionary alloc] initWithCapacity:[preferences count]];
    for (NSDictionary* prefSpecification in preferences) {
        NSString* key = [prefSpecification objectForKey:@"Key"];
        if (key != nil) {
            [defaultsToRegister setObject:[prefSpecification objectForKey:@"DefaultValue"] forKey:key];
        }
    }
    [[NSUserDefaults standardUserDefaults] registerDefaults:defaultsToRegister];
    
    // The separate PyroWave bitrate became part of the one bitrate list
    [TemporarySettings migrateLegacyPyroWaveBitrateWithCurrentBitrate:[[NSUserDefaults standardUserDefaults] integerForKey:@"bitrate"]
                                                                store:^(NSInteger bitrateKbps) {
        [TemporarySettings storeTvBitrate:bitrateKbps];
    }];
    
    self.bitrate = [NSNumber numberWithInteger:[[NSUserDefaults standardUserDefaults] integerForKey:@"bitrate"]];
    assert([self.bitrate intValue] != 0);
    self.framerate = [NSNumber numberWithInteger:[[NSUserDefaults standardUserDefaults] integerForKey:@"framerate"]];
    assert([self.framerate intValue] != 0);
    self.audioConfig = [NSNumber numberWithInteger:[[NSUserDefaults standardUserDefaults] integerForKey:@"audioConfig"]];
    assert([self.audioConfig intValue] != 0);
    self.preferredCodec = (typeof(self.preferredCodec))[[NSUserDefaults standardUserDefaults] integerForKey:@"preferredCodec"];
    self.pyroWaveHoldLastFrame = [[NSUserDefaults standardUserDefaults] boolForKey:@"pyroWaveHoldLastFrame"];
    self.enableYUV444 = [[NSUserDefaults standardUserDefaults] boolForKey:@"enableYUV444"];
    self.useFramePacing = [[NSUserDefaults standardUserDefaults] integerForKey:@"useFramePacing"] != 0;
    self.playAudioOnPC = [[NSUserDefaults standardUserDefaults] boolForKey:@"audioOnPC"];
    self.enableHdr = [[NSUserDefaults standardUserDefaults] boolForKey:@"enableHdr"];
    self.optimizeGames = [[NSUserDefaults standardUserDefaults] boolForKey:@"optimizeGames"];
    self.multiController = [[NSUserDefaults standardUserDefaults] boolForKey:@"multipleControllers"];
    self.swapABXYButtons = [[NSUserDefaults standardUserDefaults] boolForKey:@"swapABXYButtons"];
    self.statsOverlay = [[NSUserDefaults standardUserDefaults] boolForKey:@"statsOverlay"];
    self.tv120HzOutput = [[NSUserDefaults standardUserDefaults] boolForKey:PREF_TV_120HZ_OUTPUT];
    self.pencilAsPen = YES;
    
    NSInteger _screenSize = [[NSUserDefaults standardUserDefaults] integerForKey:@"streamResolution"];
    switch (_screenSize) {
        case 0:
            self.height = [NSNumber numberWithInteger:720];
            self.width = [NSNumber numberWithInteger:1280];
            break;
        case 1:
            self.height = [NSNumber numberWithInteger:1080];
            self.width = [NSNumber numberWithInteger:1920];
            break;
        case 2:
            self.height = [NSNumber numberWithInteger:2160];
            self.width = [NSNumber numberWithInteger:3840];
            break;
        case 3:
            self.height = [NSNumber numberWithInteger:1440];
            self.width = [NSNumber numberWithInteger:2560];
            break;
        default:
            abort();
    }
    self.onscreenControls = [NSNumber numberWithInteger:OnScreenControlsLevelOff];
    self.resolutionMode = RESOLUTION_MODE_FIXED;
    
    // The Settings app can't react to a codec change, so the rule of our other clients is
    // applied here, the next time the settings are read. The stock default is for the mode
    // actually streamed (the Apple TV HD streams a 4K setting at 1080p, see prepareToStreamApp).
    BOOL streams1080p = [self.height integerValue] >= 2160 && [TemporarySettings tvStreamsAtMost1080p];
    NSInteger adjustedBitrate = [TemporarySettings tvBitrateAfterCodecChange:[self.bitrate integerValue]
                                                              pyroWaveChosen:self.preferredCodec == CODEC_PREF_PYROWAVE
                                                                       width:streams1080p ? 1920 : [self.width integerValue]
                                                                      height:streams1080p ? 1080 : [self.height integerValue]
                                                                         fps:[self.framerate integerValue]
                                                                 bitrateList:[TemporarySettings tvBitrateListFromPreferences:preferences]];
    self.bitrate = [NSNumber numberWithInteger:adjustedBitrate];
#else
    self.bitrate = settings.bitrate;
    self.framerate = settings.framerate;
    self.height = settings.height;
    self.width = settings.width;
    self.resolutionMode = (ResolutionMode)settings.resolutionMode;
    if (self.resolutionMode == RESOLUTION_MODE_FIXED) {
        if ([self.width intValue] == -1) {
            self.resolutionMode = RESOLUTION_MODE_FULL;
        }
        else if ([self.width intValue] == -2) {
            self.resolutionMode = RESOLUTION_MODE_SAFE_AREA;
        }
    }
    self.audioConfig = settings.audioConfig;
    self.preferredCodec = settings.preferredCodec;
    self.useFramePacing = settings.useFramePacing;
    self.playAudioOnPC = settings.playAudioOnPC;
    self.enableHdr = settings.enableHdr;
    self.optimizeGames = settings.optimizeGames;
    self.multiController = settings.multiController;
    self.swapABXYButtons = settings.swapABXYButtons;
    self.onscreenControls = settings.onscreenControls;
    self.absoluteTouchMode = settings.absoluteTouchMode;
    self.statsOverlay = settings.statsOverlay;
    
    // PyroWave settings live in NSUserDefaults (same keys as the tvOS Settings.bundle)
    // rather than in the Core Data model, so no model migration is needed. Choosing
    // PyroWave keeps CODEC_PREF_AUTO in Core Data as the stock-codec fallback.
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:@"preferPyroWave"]) {
        self.preferredCodec = CODEC_PREF_PYROWAVE;
    }
    self.pyroWaveHoldLastFrame = [defaults boolForKey:@"pyroWaveHoldLastFrame"];
    self.enableYUV444 = [defaults boolForKey:@"enableYUV444"];
    // NSUserDefaults rather than a new Core Data model version (see PyroWave above)
    [defaults registerDefaults:@{ PREF_PENCIL_AS_PEN: @YES }];
    self.pencilAsPen = [defaults boolForKey:PREF_PENCIL_AS_PEN];
    self.videoScalingMode = (typeof(self.videoScalingMode))settings.videoScalingMode;
#endif
    [self readVibeshineSettings];
    
    return self;
}

- (void) readVibeshineSettings {
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    
    [defaults registerDefaults:@{ PREF_AUTO_RECONNECT: @YES }];
    self.autoReconnect = [defaults boolForKey:PREF_AUTO_RECONNECT];
    self.networkDropGrace = [TemporarySettings normalizedNetworkDropGrace:[defaults integerForKey:PREF_NETWORK_DROP_GRACE]];
    
    [defaults registerDefaults:@{ PREF_RUMBLE_FEEL: RUMBLE_FEEL_ORIGINAL,
                                  PREF_CONTROLLER_RUMBLE_INTENSITY: @(RUMBLE_INTENSITY_DEFAULT) }];
    self.rumbleFeel = [RUMBLE_FEEL_HAPTIC isEqualToString:[defaults stringForKey:PREF_RUMBLE_FEEL]] ? RUMBLE_FEEL_HAPTIC : RUMBLE_FEEL_ORIGINAL;
    self.controllerRumbleIntensity = [RumbleShaper clampIntensity:[defaults integerForKey:PREF_CONTROLLER_RUMBLE_INTENSITY]];
    // Unset reads as 0: both off
    self.stickOuterDeadzone = GamepadDeadzoneClamp([defaults integerForKey:PREF_STICK_OUTER_DEADZONE], STICK_OUTER_DEADZONE_MAX);
    self.triggerDeadzone = GamepadDeadzoneClamp([defaults integerForKey:PREF_TRIGGER_DEADZONE], TRIGGER_DEADZONE_MAX);
    
    NSInteger vdMode = [defaults integerForKey:VIBE_PREF_VIRTUAL_DISPLAY_MODE];
    self.virtualDisplayMode = (vdMode == VirtualDisplayModeAlways || vdMode == VirtualDisplayModeNever) ? (VirtualDisplayMode)vdMode : VirtualDisplayModeAuto;
    
    // Migrates values from older builds (iOS 5% steps, 50-200%) onto the 25% grid in place,
    // so the tvOS Settings list shows a valid entry
    NSInteger scale = [defaults integerForKey:VIBE_PREF_VIRTUAL_DISPLAY_SCALE];
    self.virtualDisplayScale = [TemporarySettings normalizedVirtualDisplayScale:scale];
    if ([defaults objectForKey:VIBE_PREF_VIRTUAL_DISPLAY_SCALE] != nil && scale != self.virtualDisplayScale) {
#if TARGET_OS_TV
        // A string, as the Settings app stores the list's values
        [defaults setObject:[NSString stringWithFormat:@"%d", self.virtualDisplayScale] forKey:VIBE_PREF_VIRTUAL_DISPLAY_SCALE];
#else
        [defaults setInteger:self.virtualDisplayScale forKey:VIBE_PREF_VIRTUAL_DISPLAY_SCALE];
#endif
    }
    
    NSString* clientName = [[defaults stringForKey:VIBE_PREF_CLIENT_NAME] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.clientName = clientName.length > 0 ? clientName : [TemporarySettings defaultClientName];
    
#if TARGET_OS_TV
    // Apple TV output has no variable refresh, so the option isn't offered there
    self.clientVrrRequested = NO;
#else
    self.clientVrrRequested = [defaults boolForKey:VIBE_PREF_CLIENT_VRR];
#endif
}

+ (int) normalizedNetworkDropGrace:(NSInteger)seconds {
    static const NSInteger choices[] = { 0, 15, 20, 30, 60 };
    for (size_t i = 0; i < sizeof(choices) / sizeof(choices[0]); i++) {
        if (choices[i] == seconds) {
            return (int)seconds;
        }
    }
    return 0;
}

+ (int) networkGracePeriodMsForSeconds:(int)seconds {
    // moonlight-common-c's control peer timeout is 10 s; shorter waits change nothing
    return seconds > 10 ? seconds * 1000 : 0;
}

+ (BOOL) networkGraceMayHaveGivenUp:(int)seconds errorCode:(int)errorCode {
    return seconds > 10 && errorCode == -1;
}

+ (int) normalizedVirtualDisplayScale:(NSInteger)scale {
    if (scale <= 0) {
        return 100;
    }
    NSInteger rounded = ((scale + VIBE_DISPLAY_SCALE_STEP / 2) / VIBE_DISPLAY_SCALE_STEP) * VIBE_DISPLAY_SCALE_STEP;
    return (int)MAX(VIBE_DISPLAY_SCALE_MIN, MIN(VIBE_DISPLAY_SCALE_MAX, rounded));
}

+ (void) migrateLegacyPyroWaveBitrateWithCurrentBitrate:(NSInteger)currentBitrateKbps
                                                  store:(void (NS_NOESCAPE ^)(NSInteger bitrateKbps))store {
    [TemporarySettings migrateLegacyPyroWaveBitrateInDefaults:[NSUserDefaults standardUserDefaults]
                                               currentBitrate:currentBitrateKbps
                                                        store:store];
}

+ (void) migrateLegacyPyroWaveBitrateInDefaults:(NSUserDefaults*)defaults
                                 currentBitrate:(NSInteger)currentBitrateKbps
                                          store:(void (NS_NOESCAPE ^)(NSInteger bitrateKbps))store {
    static NSString* const legacyKey = @"pyroWaveBitrate";
    static NSString* const doneKey = @"pyroWaveBitrateMerged";
    // Settings are read from several threads; only one of them migrates
    @synchronized ([TemporarySettings class]) {
        if ([defaults boolForKey:doneKey]) {
            return;
        }
        
        // Unset or 150 Mbps was the old default, not a choice: the bitrate becomes at least the
        // 200 Mbps PyroWave needs (the rule for choosing PyroWave), so those users don't get the
        // low-bitrate warning on every launch and a higher main bitrate is kept. An unreadable
        // value (0) counts as the old default too, as on our Android client. Any other value
        // was chosen and replaces the main bitrate.
        id stored = [defaults objectForKey:legacyKey];
        NSInteger legacy = stored != nil ? [stored integerValue] : 150000;
        if (legacy == 150000 || legacy <= 0) {
            legacy = MAX(currentBitrateKbps, (NSInteger)PYROWAVE_BITRATE_WARN_KBPS);
        }
#if TARGET_OS_TV
        BOOL pyroWaveChosen = [defaults integerForKey:@"preferredCodec"] == CODEC_PREF_PYROWAVE;
#else
        BOOL pyroWaveChosen = [defaults boolForKey:@"preferPyroWave"];
#endif
        if (pyroWaveChosen) {
            store(MAX(PYROWAVE_BITRATE_MIN_KBPS, MIN(PYROWAVE_BITRATE_MAX_KBPS, legacy)));
        }
        
        // Done only now that the value is written
        [defaults removeObjectForKey:legacyKey];
        [defaults setBool:YES forKey:doneKey];
    }
}

- (int) pyroWaveCalibrationBitrateKbps {
    if (self.preferredCodec != CODEC_PREF_PYROWAVE) {
        return PYROWAVE_BITRATE_WARN_KBPS;
    }
    return MAX(PYROWAVE_BITRATE_MIN_KBPS, MIN(PYROWAVE_BITRATE_MAX_KBPS, [self.bitrate intValue]));
}

#if TARGET_OS_TV
+ (BOOL) tvStreamsAtMost1080p {
    struct utsname systemInfo;
    uname(&systemInfo);
    return strcmp(systemInfo.machine, "AppleTV5,3") == 0;
}

// A string, as the Settings app stores the Bitrate list's values
+ (void) storeTvBitrate:(NSInteger)bitrateKbps {
    [TemporarySettings storeTvBitrate:bitrateKbps inDefaults:[NSUserDefaults standardUserDefaults]];
}

+ (void) storeTvBitrate:(NSInteger)bitrateKbps inDefaults:(NSUserDefaults*)defaults {
    [defaults setObject:[NSString stringWithFormat:@"%ld", (long)bitrateKbps] forKey:@"bitrate"];
}

// The Bitrate list's values (Kbps) from the Settings.bundle specifiers
+ (NSArray<NSNumber*>*) tvBitrateListFromPreferences:(NSArray*)preferences {
    NSMutableArray<NSNumber*>* list = [[NSMutableArray alloc] init];
    for (NSDictionary* prefSpecification in preferences) {
        if ([@"bitrate" isEqual:[prefSpecification objectForKey:@"Key"]]) {
            for (id value in [prefSpecification objectForKey:@"Values"]) {
                [list addObject:[NSNumber numberWithInteger:[value integerValue]]];
            }
        }
    }
    return list;
}

// One rule on all our clients: choosing PyroWave raises the bitrate to at least the PyroWave
// default for the stream mode (never below the 200 Mbps it needs); leaving PyroWave sets the stock
// default for the stream mode (the PyroWave value would be far too high). The rule applies only if the bitrate is the one seen last time (the user didn't
// also pick a bitrate in the same Settings visit; that bitrate is kept). While PyroWave stays
// chosen, a value below its 5 Mbps minimum becomes 5 Mbps.
// Returns the bitrate to use and stores it when it changed.
+ (NSInteger) tvBitrateAfterCodecChange:(NSInteger)bitrate
                         pyroWaveChosen:(BOOL)pyroWaveChosen
                                  width:(NSInteger)width
                                 height:(NSInteger)height
                                    fps:(NSInteger)fps
                            bitrateList:(NSArray<NSNumber*>*)bitrateList {
    return [TemporarySettings tvBitrateAfterCodecChange:bitrate
                                         pyroWaveChosen:pyroWaveChosen
                                                  width:width
                                                 height:height
                                                    fps:fps
                                            bitrateList:bitrateList
                                               defaults:[NSUserDefaults standardUserDefaults]];
}

+ (NSInteger) tvBitrateAfterCodecChange:(NSInteger)bitrate
                         pyroWaveChosen:(BOOL)pyroWaveChosen
                                  width:(NSInteger)width
                                 height:(NSInteger)height
                                    fps:(NSInteger)fps
                            bitrateList:(NSArray<NSNumber*>*)bitrateList
                               defaults:(NSUserDefaults*)defaults {
    static NSString* const lastChosenKey = @"pyroWaveLastChosen";
    static NSString* const lastBitrateKey = @"pyroWaveLastBitrate";
    @synchronized ([TemporarySettings class]) {
        NSInteger adjusted = bitrate;
        id lastChosen = [defaults objectForKey:lastChosenKey];
        id lastBitrate = [defaults objectForKey:lastBitrateKey];
        // Not recorded yet (a build without it): treat the bitrate as unchanged
        BOOL bitrateUnchanged = lastBitrate == nil || [lastBitrate integerValue] == bitrate;
        if (lastChosen != nil && [lastChosen boolValue] != pyroWaveChosen && bitrateUnchanged) {
            if (pyroWaveChosen) {
                // At least the PyroWave default for the stream mode: the list entry at or above it
                // (the highest entry if there is none)
                NSInteger pyroWaveDefault = [TemporarySettings defaultPyroWaveBitrateForWidth:width height:height fps:fps
                                                                                       yuv444:[defaults boolForKey:@"enableYUV444"]
                                                                                          hdr:[defaults boolForKey:@"enableHdr"]];
                NSInteger entry = 0;
                NSInteger highest = 0;
                for (NSNumber* listEntry in bitrateList) {
                    NSInteger value = [listEntry integerValue];
                    if (value >= pyroWaveDefault && (entry == 0 || value < entry)) {
                        entry = value;
                    }
                    highest = MAX(highest, value);
                }
                if (entry == 0) {
                    entry = highest > 0 ? highest : pyroWaveDefault;
                }
                adjusted = MAX(bitrate, entry);
            }
            else {
                // The list entry at or below the stock default (the lowest entry if there is none)
                NSInteger stockDefault = [TemporarySettings defaultBitrateForWidth:width height:height fps:fps];
                NSInteger lowest = 0;
                adjusted = 0;
                for (NSNumber* entry in bitrateList) {
                    NSInteger value = [entry integerValue];
                    if (value <= stockDefault && value > adjusted) {
                        adjusted = value;
                    }
                    if (lowest == 0 || value < lowest) {
                        lowest = value;
                    }
                }
                if (adjusted == 0) {
                    adjusted = lowest > 0 ? lowest : stockDefault;
                }
            }
        }
        // Not set yet (first run, or the first run of a build with this rule): keep the bitrate
        if (lastChosen == nil || [lastChosen boolValue] != pyroWaveChosen) {
            [defaults setBool:pyroWaveChosen forKey:lastChosenKey];
        }
        if (pyroWaveChosen) {
            adjusted = MAX(adjusted, (NSInteger)PYROWAVE_BITRATE_MIN_KBPS);
        }
        if (adjusted != bitrate) {
            [TemporarySettings storeTvBitrate:adjusted inDefaults:defaults];
        }
        if (lastBitrate == nil || [lastBitrate integerValue] != adjusted) {
            [defaults setInteger:adjusted forKey:lastBitrateKey];
        }
        return adjusted;
    }
}
#endif

+ (NSInteger) defaultPyroWaveBitrateForWidth:(NSInteger)width height:(NSInteger)height fps:(NSInteger)fps
                                      yuv444:(BOOL)yuv444 hdr:(BOOL)hdr {
    return MAX((NSInteger)PyroWaveDefaultWireKbps((int)width, (int)height, (int)fps, yuv444, hdr),
               (NSInteger)PYROWAVE_BITRATE_WARN_KBPS);
}

+ (int) defaultBitrateForWidth:(NSInteger)width height:(NSInteger)height fps:(NSInteger)fps {
    // This logic is shamelessly stolen from Moonlight Qt:
    // https://github.com/moonlight-stream/moonlight-qt/blob/master/app/settings/streamingpreferences.cpp
    
    // Don't scale bitrate linearly beyond 60 FPS. It's definitely not a linear
    // bitrate increase for frame rate once we get to values that high.
    float frameRateFactor = (fps <= 60 ? fps : (sqrtf(fps / 60.f) * 60.f)) / 30.f;
    
    // TODO: Collect some empirical data to see if these defaults make sense.
    // We're just using the values that the Shield used, as we have for years.
    struct {
        NSInteger pixels;
        int factor;
    } resTable[] = {
        { 640 * 360, 1 },
        { 854 * 480, 2 },
        { 1280 * 720, 5 },
        { 1920 * 1080, 10 },
        { 2560 * 1440, 20 },
        { 3840 * 2160, 40 },
        { -1, -1 }
    };
    
    // Calculate the resolution factor by linear interpolation of the resolution table
    float resolutionFactor;
    NSInteger pixels = width * height;
    for (int i = 0;; i++) {
        if (pixels == resTable[i].pixels) {
            // We can bail immediately for exact matches
            resolutionFactor = resTable[i].factor;
            break;
        }
        else if (pixels < resTable[i].pixels) {
            if (i == 0) {
                // Never go below the lowest resolution entry
                resolutionFactor = resTable[i].factor;
            }
            else {
                // Interpolate between the entry greater than the chosen resolution (i) and the entry less than the chosen resolution (i-1)
                resolutionFactor = ((float)(pixels - resTable[i-1].pixels) / (resTable[i].pixels - resTable[i-1].pixels)) * (resTable[i].factor - resTable[i-1].factor) + resTable[i-1].factor;
            }
            break;
        }
        else if (resTable[i].pixels == -1) {
            // Never go above the highest resolution entry
            resolutionFactor = resTable[i-1].factor;
            break;
        }
    }
    
    return (int)MIN(round(resolutionFactor * frameRateFactor) * 1000, 100000);
}

+ (NSString*) defaultClientName {
    UIDevice* device = [UIDevice currentDevice];
    NSString* name = [device.name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    
    // Since iOS 16, apps without the user-assigned-device-name entitlement (which
    // sideloaded builds can't have) only get the generic model ("iPhone", "iPad").
    // Add the hardware identifier so several devices are still distinguishable.
    if (name.length == 0 || [name isEqualToString:device.model]) {
        NSString* machine = [[NSProcessInfo processInfo] environment][@"SIMULATOR_MODEL_IDENTIFIER"];
        if (machine.length == 0) {
            struct utsname systemInfo;
            uname(&systemInfo);
            machine = [NSString stringWithUTF8String:systemInfo.machine];
        }
        name = machine.length > 0 ? [NSString stringWithFormat:@"%@ (%@)", device.model, machine] : device.model;
    }
    
    return name;
}

@end
