//
//  RumbleShaper.m
//  Moonlight
//
//  See RumbleShaper.h. Mirrors alantian/moonlight-android's RumbleShaper.java value for value.
//

#import "RumbleShaper.h"

#include <math.h>

#define RUMBLE_CHANNELS 4
// Controller numbers are 0-15 on the wire
#define RUMBLE_CONTROLLERS 16

static const double HAPTIC_CURVE = 0.5;
static const double HAPTIC_KICK_RISE = 40.0 / 255.0;
static const uint64_t HAPTIC_KICK_MS = 40;
static const double HAPTIC_KICK_GAIN = 1.3;

@implementation RumbleShaper {
    BOOL _haptic;
    int _intensity;

    // Last raw host values and feel history, per controller and channel
    unsigned short _raw[RUMBLE_CONTROLLERS][RUMBLE_CHANNELS];
    double _previousInput[RUMBLE_CONTROLLERS][RUMBLE_CHANNELS];
    uint64_t _kickUntilMs[RUMBLE_CONTROLLERS][RUMBLE_CHANNELS];
}

+ (int) clampIntensity:(NSInteger)percent {
    return (int)MAX(RUMBLE_INTENSITY_MIN, MIN(RUMBLE_INTENSITY_MAX, percent));
}

+ (RumbleShaper*) shaperWithFeel:(NSString*)feel intensity:(NSInteger)intensityPercent {
    BOOL haptic = [RUMBLE_FEEL_HAPTIC isEqualToString:feel];
    int intensity = [RumbleShaper clampIntensity:intensityPercent];
    if (!haptic && intensity == RUMBLE_INTENSITY_DEFAULT) {
        return nil;
    }

    RumbleShaper* shaper = [[RumbleShaper alloc] init];
    shaper->_haptic = haptic;
    shaper->_intensity = intensity;
    return shaper;
}

static BOOL validController(int controllerNumber) {
    return controllerNumber >= 0 && controllerNumber < RUMBLE_CONTROLLERS;
}

- (void) setRaw:(int)controllerNumber channel:(RumbleChannel)channel value:(unsigned short)value {
    if (validController(controllerNumber)) {
        _raw[controllerNumber][channel] = value;
    }
}

- (unsigned short) feel:(int)controllerNumber channel:(RumbleChannel)channel nowMs:(uint64_t)nowMs {
    if (!validController(controllerNumber)) {
        return 0;
    }
    unsigned short value = _raw[controllerNumber][channel];
    if (!_haptic) {
        return value;
    }
    if (value == 0) {
        _previousInput[controllerNumber][channel] = 0;
        _kickUntilMs[controllerNumber][channel] = 0;
        return 0;
    }
    double input = value / 65535.0;
    if (input - _previousInput[controllerNumber][channel] > HAPTIC_KICK_RISE) {
        _kickUntilMs[controllerNumber][channel] = nowMs + HAPTIC_KICK_MS;
    }
    _previousInput[controllerNumber][channel] = input;
    double shaped = pow(input, HAPTIC_CURVE);
    if (nowMs < _kickUntilMs[controllerNumber][channel]) {
        shaped *= HAPTIC_KICK_GAIN;
    }
    long felt = lround(shaped * 0xFFFF);
    return (unsigned short)MAX(1, MIN(0xFFFF, felt));
}

- (unsigned short) scale:(unsigned short)felt {
    if (_intensity == RUMBLE_INTENSITY_DEFAULT) {
        return felt;
    }
    return (unsigned short)MIN(0xFFFF, (int)felt * _intensity / 100);
}

- (int64_t) nextBoostEndMs:(int)controllerNumber nowMs:(uint64_t)nowMs {
    if (!validController(controllerNumber)) {
        return -1;
    }
    uint64_t next = UINT64_MAX;
    for (int i = 0; i < RUMBLE_CHANNELS; i++) {
        uint64_t kick = _kickUntilMs[controllerNumber][i];
        if (kick > nowMs) {
            next = MIN(next, kick);
        }
    }
    return next == UINT64_MAX ? -1 : (int64_t)(next - nowMs);
}

- (BOOL) isBoosting:(int)controllerNumber channel:(RumbleChannel)channel nowMs:(uint64_t)nowMs {
    return validController(controllerNumber) && _kickUntilMs[controllerNumber][channel] > nowMs;
}

@end
