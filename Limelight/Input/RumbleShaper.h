//
//  RumbleShaper.h
//  Moonlight
//
//  Optional shaping of host rumble before it reaches a controller: a "rumble feel" envelope
//  followed by a controller rumble intensity gain. Same settings, values and behaviour as our
//  Android client's RumbleShaper (after DELOS-STREAM/DELOS-android@0f768dc3).
//
//  The default (feel RUMBLE_FEEL_ORIGINAL, intensity RUMBLE_INTENSITY_DEFAULT) is the identity
//  and ControllerSupport does not create a shaper at all in that case, so stock rumble is untouched.
//
//  Motor values are the host's unsigned 16-bit strengths (low, high, left trigger, right trigger).
//
//  Haptic feel: a square-root curve lifts quiet detail, and a rise of more than 40/255 of full
//  scale on a channel plays as a 40 ms 1.3x boost that then drops back at once. Channel history
//  is per controller and per motor; a zero resets it.
//
//  Not thread safe: callers serialize access (ControllerSupport locks the shaper).
//

#import <Foundation/Foundation.h>

// NSUserDefaults keys and stored values shared with our Android client (and DELOS); never rename them
#define PREF_RUMBLE_FEEL                  @"list_rumble_feel"            // NSString, RUMBLE_FEEL_*
#define PREF_CONTROLLER_RUMBLE_INTENSITY  @"controller_rumble_intensity" // percent, 0-200, step 5
#define RUMBLE_FEEL_ORIGINAL              @"ORIGINAL"
#define RUMBLE_FEEL_HAPTIC                @"haptic"

#define RUMBLE_INTENSITY_DEFAULT 100
#define RUMBLE_INTENSITY_MIN     0
#define RUMBLE_INTENSITY_MAX     200
#define RUMBLE_INTENSITY_STEP    5

typedef NS_ENUM(int, RumbleChannel) {
    RumbleChannelLow = 0,
    RumbleChannelHigh = 1,
    RumbleChannelLeftTrigger = 2,
    RumbleChannelRightTrigger = 3,
};

@interface RumbleShaper : NSObject

// nil when the settings leave rumble exactly as the host sent it
+ (RumbleShaper*) shaperWithFeel:(NSString*)feel intensity:(NSInteger)intensityPercent;
+ (int) clampIntensity:(NSInteger)percent;

// Records the host's latest raw strength for a channel
- (void) setRaw:(int)controllerNumber channel:(RumbleChannel)channel value:(unsigned short)value;

// Applies the feel to the channel's latest raw value at nowMs and advances its history.
// Returns the felt strength before the intensity gain.
- (unsigned short) feel:(int)controllerNumber channel:(RumbleChannel)channel nowMs:(uint64_t)nowMs;

// The controller rumble intensity gain on an unsigned 16-bit strength
- (unsigned short) scale:(unsigned short)felt;

// Milliseconds until the controller's next running boost ends, or -1 when none is running
- (int64_t) nextBoostEndMs:(int)controllerNumber nowMs:(uint64_t)nowMs;

// Whether a boost is running on the channel at nowMs
- (BOOL) isBoosting:(int)controllerNumber channel:(RumbleChannel)channel nowMs:(uint64_t)nowMs;

@end
