//
//  TvHdmiModeSwitcher.h
//  Moonlight TV
//
//  Apple TV 120 Hz HDMI output (opt-in setting "120 Hz HDMI Output", key tv120HzOutput,
//  default off). Switches the Apple TV's HDMI output to a 1920x1080 or 2560x1440 120 Hz mode for
//  a 120 FPS stream and back to the previous mode afterwards.
//
//  Ported from lajoerkk/moonlight-120hz@1f45b877 (Lauri Erkkilä). tvOS has no public API for
//  this: the switch uses the PRIVATE QuartzCore class CADisplay (+displays, -name,
//  -availableModes, -currentMode, -setCurrentMode:; mode -width, -height, -refreshRate,
//  -hdrMode). That is fine for this sideloaded fork but would not pass App Store review. All of it
//  is in TvHdmiModeSwitcher.m only, looked up at runtime by name, every selector checked with
//  respondsToSelector: and every access wrapped in @try. When the class, a selector or a suitable
//  mode is missing, nothing happens and the stream keeps the stock frame rate limit and display
//  mode handling.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface TvHdmiModeSwitcher : NSObject

// The stream sizes this works for: 1920x1080 and 2560x1440 (Apple TV has no 4K 120 Hz output)
+ (BOOL)isSupportedStreamWidth:(NSInteger)width height:(NSInteger)height;

// YES if mode (a CADisplay mode, or any object answering width/height/refreshRate/hdrMode) is
// width x height at 120 Hz (+-0.1) with the given hdrMode ("SDR" or "HDR10")
+ (BOOL)isMode:(nullable id)mode width:(NSInteger)width height:(NSInteger)height hdrMode:(NSString*)hdrMode;

// YES if the HDMI output offers a width x height 120 Hz SDR mode that can be switched to.
// NO when the private API is missing, on unsupported sizes, or when no such mode exists.
+ (BOOL)hdmiOffers120HzForWidth:(NSInteger)width height:(NSInteger)height;

// Uses the system's CADisplay list
- (instancetype)init;
// Unit tests: displays come from the block (objects answering name/availableModes/currentMode
// and setCurrentMode:) instead of CADisplay
- (instancetype)initWithDisplaysProvider:(NSArray* _Nullable (^)(void))displaysProvider NS_DESIGNATED_INITIALIZER;

// Same check on this instance's displays
- (BOOL)offers120HzForWidth:(NSInteger)width height:(NSInteger)height;

// Switches the HDMI output to width x height 120 Hz, HDR10 if hdr else SDR. The mode in use
// before the first switch is remembered for -restore. Returns YES if the output is in that mode
// now (or was asked to switch to it); NO if there is no such mode or the private API is missing.
- (BOOL)switchTo120HzForWidth:(NSInteger)width height:(NSInteger)height hdr:(BOOL)hdr;

// Switches back to the remembered mode. The mode is forgotten once the readback matches it; if
// it doesn't yet (the switch can be asynchronous), the next -restore tries again.
- (void)restore;

// A mode was switched to and has not been restored yet
@property (nonatomic, readonly) BOOL switched;

// "HDMI output: 2560x1440 @ 120.00 Hz SDR" for the stats overlay; nil if it can't be read
- (nullable NSString*)currentModeDescription;

@end

NS_ASSUME_NONNULL_END
