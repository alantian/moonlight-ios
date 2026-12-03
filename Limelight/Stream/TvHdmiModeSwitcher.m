//
//  TvHdmiModeSwitcher.m
//  Moonlight TV
//
//  The only place that uses the private CADisplay API (see TvHdmiModeSwitcher.h). Ported from
//  lajoerkk/moonlight-120hz@1f45b877 (mlV03Has120HzMode, mlApply120HzHDR:, mlRestoreDisplayMode,
//  mlHDMIDiagnostic), rearranged into one class.
//

#import "TvHdmiModeSwitcher.h"

#import <math.h>
#import <objc/message.h>

// The value of key, or nil when object doesn't answer it or reading it throws
static id readKey(id object, NSString* key)
{
    if (object == nil || ![object respondsToSelector:NSSelectorFromString(key)]) {
        return nil;
    }
    @try {
        return [object valueForKey:key];
    }
    @catch (NSException* exception) {
        return nil;
    }
}

static NSInteger readInteger(id object, NSString* key)
{
    id value = readKey(object, key);
    return [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
}

static double readDouble(id object, NSString* key)
{
    id value = readKey(object, key);
    return [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : 0;
}

static NSString* readHdrMode(id mode)
{
    id value = readKey(mode, @"hdrMode");
    return value != nil ? [value description] : nil;
}

// +[CADisplay displays] (private), or nil
static NSArray* systemDisplays(void)
{
    @try {
        Class cls = NSClassFromString(@"CADisplay");
        SEL sel = NSSelectorFromString(@"displays");
        if (cls == nil || ![cls respondsToSelector:sel]) {
            return nil;
        }
        id displays = ((id (*)(id, SEL))objc_msgSend)(cls, sel);
        return [displays isKindOfClass:[NSArray class]] ? displays : nil;
    }
    @catch (NSException* exception) {
        NSLog(@"120 Hz output: CADisplay lookup failed: %@", exception.reason);
        return nil;
    }
}

// The HDMI output ("TVOut") if it can switch modes, or nil
static id hdmiDisplayIn(NSArray* displays)
{
    for (id display in displays) {
        if ([readKey(display, @"name") isEqual:@"TVOut"] &&
            [display respondsToSelector:NSSelectorFromString(@"setCurrentMode:")] &&
            [display respondsToSelector:NSSelectorFromString(@"availableModes")] &&
            [display respondsToSelector:NSSelectorFromString(@"currentMode")]) {
            return display;
        }
    }
    return nil;
}

static BOOL sameMode(id a, id b)
{
    if (a == nil || b == nil) {
        return NO;
    }
    NSString* hdrA = readHdrMode(a);
    NSString* hdrB = readHdrMode(b);
    return readInteger(a, @"width") == readInteger(b, @"width") &&
           readInteger(a, @"height") == readInteger(b, @"height") &&
           fabs(readDouble(a, @"refreshRate") - readDouble(b, @"refreshRate")) < 0.1 &&
           (hdrA == hdrB || [hdrA isEqualToString:hdrB]);
}

@implementation TvHdmiModeSwitcher {
    NSArray* (^_displaysProvider)(void);
    id _display;        // the HDMI output we switched
    id _originalMode;   // its mode before the first switch, until restored
}

+ (BOOL)isSupportedStreamWidth:(NSInteger)width height:(NSInteger)height
{
    return (width == 1920 && height == 1080) || (width == 2560 && height == 1440);
}

+ (BOOL)isMode:(id)mode width:(NSInteger)width height:(NSInteger)height hdrMode:(NSString*)hdrMode
{
    return mode != nil &&
           readInteger(mode, @"width") == width &&
           readInteger(mode, @"height") == height &&
           fabs(readDouble(mode, @"refreshRate") - 120.0) < 0.1 &&
           [readHdrMode(mode) isEqualToString:hdrMode];
}

+ (BOOL)hdmiOffers120HzForWidth:(NSInteger)width height:(NSInteger)height
{
    return [[[TvHdmiModeSwitcher alloc] init] offers120HzForWidth:width height:height];
}

- (instancetype)init
{
    return [self initWithDisplaysProvider:^NSArray* {
        return systemDisplays();
    }];
}

- (instancetype)initWithDisplaysProvider:(NSArray* (^)(void))displaysProvider
{
    self = [super init];
    if (self) {
        _displaysProvider = [displaysProvider copy];
    }
    return self;
}

- (BOOL)switched
{
    return _originalMode != nil;
}

- (id)hdmiDisplay
{
    @try {
        return hdmiDisplayIn(_displaysProvider());
    }
    @catch (NSException* exception) {
        return nil;
    }
}

- (id)find120HzModeOn:(id)display width:(NSInteger)width height:(NSInteger)height hdrMode:(NSString*)hdrMode
{
    id modes = readKey(display, @"availableModes");
    if (![modes isKindOfClass:[NSArray class]]) {
        return nil;
    }
    for (id mode in modes) {
        if ([TvHdmiModeSwitcher isMode:mode width:width height:height hdrMode:hdrMode]) {
            return mode;
        }
    }
    return nil;
}

- (BOOL)offers120HzForWidth:(NSInteger)width height:(NSInteger)height
{
    if (![TvHdmiModeSwitcher isSupportedStreamWidth:width height:height]) {
        return NO;
    }
    id display = [self hdmiDisplay];
    return display != nil && [self find120HzModeOn:display width:width height:height hdrMode:@"SDR"] != nil;
}

- (BOOL)switchTo120HzForWidth:(NSInteger)width height:(NSInteger)height hdr:(BOOL)hdr
{
    if (![TvHdmiModeSwitcher isSupportedStreamWidth:width height:height]) {
        return NO;
    }
    NSString* hdrMode = hdr ? @"HDR10" : @"SDR";

    @try {
        id display = _display ?: [self hdmiDisplay];
        if (display == nil) {
            NSLog(@"120 Hz output: no switchable HDMI output (CADisplay unavailable)");
            return NO;
        }
        id target = [self find120HzModeOn:display width:width height:height hdrMode:hdrMode];
        if (target == nil) {
            NSLog(@"120 Hz output: no %ldx%ld 120 Hz %@ HDMI mode", (long)width, (long)height, hdrMode);
            return NO;
        }
        id current = readKey(display, @"currentMode");
        if (current == nil) {
            return NO;
        }
        if (_originalMode == nil) {
            _display = display;
            _originalMode = current;
        }
        if ([TvHdmiModeSwitcher isMode:current width:width height:height hdrMode:hdrMode]) {
            return YES;
        }
        [display setValue:target forKey:@"currentMode"];
        NSLog(@"120 Hz output: requested %ldx%ld 120 Hz %@", (long)width, (long)height, hdrMode);
        return YES;
    }
    @catch (NSException* exception) {
        NSLog(@"120 Hz output: switch failed: %@", exception.reason);
        return NO;
    }
}

- (void)restore
{
    if (_display == nil || _originalMode == nil) {
        return;
    }
    @try {
        if (!sameMode(readKey(_display, @"currentMode"), _originalMode)) {
            [_display setValue:_originalMode forKey:@"currentMode"];
        }
        if (sameMode(readKey(_display, @"currentMode"), _originalMode)) {
            NSLog(@"120 Hz output: original HDMI mode restored");
            _originalMode = nil;
            _display = nil;
        }
        else {
            NSLog(@"120 Hz output: original HDMI mode requested, not confirmed yet");
        }
    }
    @catch (NSException* exception) {
        NSLog(@"120 Hz output: restore failed: %@", exception.reason);
    }
}

- (NSString*)currentModeDescription
{
    @try {
        id display = _display ?: [self hdmiDisplay];
        id mode = readKey(display, @"currentMode");
        if (mode == nil) {
            return nil;
        }
        return [NSString stringWithFormat:@"HDMI output: %ldx%ld @ %.2f Hz %@",
                (long)readInteger(mode, @"width"), (long)readInteger(mode, @"height"),
                readDouble(mode, @"refreshRate"), readHdrMode(mode) ?: @"(unknown)"];
    }
    @catch (NSException* exception) {
        return nil;
    }
}

@end
