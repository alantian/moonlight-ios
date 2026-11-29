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

#import <sys/utsname.h>

@implementation TemporarySettings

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
    
    self.bitrate = [NSNumber numberWithInteger:[[NSUserDefaults standardUserDefaults] integerForKey:@"bitrate"]];
    assert([self.bitrate intValue] != 0);
    self.framerate = [NSNumber numberWithInteger:[[NSUserDefaults standardUserDefaults] integerForKey:@"framerate"]];
    assert([self.framerate intValue] != 0);
    self.audioConfig = [NSNumber numberWithInteger:[[NSUserDefaults standardUserDefaults] integerForKey:@"audioConfig"]];
    assert([self.audioConfig intValue] != 0);
    self.preferredCodec = (typeof(self.preferredCodec))[[NSUserDefaults standardUserDefaults] integerForKey:@"preferredCodec"];
    self.pyroWaveBitrate = [[NSUserDefaults standardUserDefaults] integerForKey:@"pyroWaveBitrate"];
    self.pyroWaveHoldLastFrame = [[NSUserDefaults standardUserDefaults] boolForKey:@"pyroWaveHoldLastFrame"];
    self.enableYUV444 = [[NSUserDefaults standardUserDefaults] boolForKey:@"enableYUV444"];
    self.useFramePacing = [[NSUserDefaults standardUserDefaults] integerForKey:@"useFramePacing"] != 0;
    self.playAudioOnPC = [[NSUserDefaults standardUserDefaults] boolForKey:@"audioOnPC"];
    self.enableHdr = [[NSUserDefaults standardUserDefaults] boolForKey:@"enableHdr"];
    self.optimizeGames = [[NSUserDefaults standardUserDefaults] boolForKey:@"optimizeGames"];
    self.multiController = [[NSUserDefaults standardUserDefaults] boolForKey:@"multipleControllers"];
    self.swapABXYButtons = [[NSUserDefaults standardUserDefaults] boolForKey:@"swapABXYButtons"];
    self.btMouseSupport = [[NSUserDefaults standardUserDefaults] boolForKey:@"btMouseSupport"];
    self.statsOverlay = [[NSUserDefaults standardUserDefaults] boolForKey:@"statsOverlay"];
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
#else
    self.bitrate = settings.bitrate;
    self.framerate = settings.framerate;
    self.height = settings.height;
    self.width = settings.width;
    self.audioConfig = settings.audioConfig;
    self.preferredCodec = settings.preferredCodec;
    self.useFramePacing = settings.useFramePacing;
    self.playAudioOnPC = settings.playAudioOnPC;
    self.enableHdr = settings.enableHdr;
    self.optimizeGames = settings.optimizeGames;
    self.multiController = settings.multiController;
    self.swapABXYButtons = settings.swapABXYButtons;
    self.onscreenControls = settings.onscreenControls;
    self.btMouseSupport = settings.btMouseSupport;
    self.absoluteTouchMode = settings.absoluteTouchMode;
    self.statsOverlay = settings.statsOverlay;
    
    // PyroWave settings live in NSUserDefaults (same keys as the tvOS Settings.bundle)
    // rather than in the Core Data model, so no model migration is needed. Choosing
    // PyroWave keeps CODEC_PREF_AUTO in Core Data as the stock-codec fallback.
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    [defaults registerDefaults:@{ @"pyroWaveBitrate": @150000 }];
    if ([defaults boolForKey:@"preferPyroWave"]) {
        self.preferredCodec = CODEC_PREF_PYROWAVE;
    }
    self.pyroWaveBitrate = [defaults integerForKey:@"pyroWaveBitrate"];
    self.pyroWaveHoldLastFrame = [defaults boolForKey:@"pyroWaveHoldLastFrame"];
    self.enableYUV444 = [defaults boolForKey:@"enableYUV444"];
    // NSUserDefaults rather than a new Core Data model version (see PyroWave above)
    [defaults registerDefaults:@{ PREF_PENCIL_AS_PEN: @YES }];
    self.pencilAsPen = [defaults boolForKey:PREF_PENCIL_AS_PEN];
#endif
    [self readVibeshineSettings];
    self.uniqueId = settings.uniqueId;
    
    return self;
}

- (void) readVibeshineSettings {
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    
    [defaults registerDefaults:@{ PREF_AUTO_RECONNECT: @YES }];
    self.autoReconnect = [defaults boolForKey:PREF_AUTO_RECONNECT];
    
    [defaults registerDefaults:@{ PREF_RUMBLE_FEEL: RUMBLE_FEEL_ORIGINAL,
                                  PREF_CONTROLLER_RUMBLE_INTENSITY: @(RUMBLE_INTENSITY_DEFAULT) }];
    self.rumbleFeel = [RUMBLE_FEEL_HAPTIC isEqualToString:[defaults stringForKey:PREF_RUMBLE_FEEL]] ? RUMBLE_FEEL_HAPTIC : RUMBLE_FEEL_ORIGINAL;
    self.controllerRumbleIntensity = [RumbleShaper clampIntensity:[defaults integerForKey:PREF_CONTROLLER_RUMBLE_INTENSITY]];
    
    NSInteger vdMode = [defaults integerForKey:VIBE_PREF_VIRTUAL_DISPLAY_MODE];
    self.virtualDisplayMode = (vdMode == VirtualDisplayModeAlways || vdMode == VirtualDisplayModeNever) ? (VirtualDisplayMode)vdMode : VirtualDisplayModeAuto;
    
    NSInteger scale = [defaults integerForKey:VIBE_PREF_VIRTUAL_DISPLAY_SCALE];
    self.virtualDisplayScale = (scale >= 20 && scale <= 400) ? (int)scale : 100;
    
    NSString* clientName = [[defaults stringForKey:VIBE_PREF_CLIENT_NAME] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.clientName = clientName.length > 0 ? clientName : [TemporarySettings defaultClientName];
    
#if TARGET_OS_TV
    // Apple TV output has no variable refresh, so the option isn't offered there
    self.clientVrrRequested = NO;
#else
    self.clientVrrRequested = [defaults boolForKey:VIBE_PREF_CLIENT_VRR];
#endif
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
