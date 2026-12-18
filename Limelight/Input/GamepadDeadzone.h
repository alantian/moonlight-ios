//
//  GamepadDeadzone.h
//  Moonlight
//
//  "Stick outer dead zone" and "Trigger dead zone" (after RamazanKara/nightjar 70fae2398 and
//  1e6fb4d27). Same names, ranges, defaults and rules as the Qt (app/streaming/input/deadzone.h)
//  and Android (ControllerHandler.applyStickOuterDeadzone / applyTriggerDeadzone) clients:
//   - Stick outer dead zone (0-50 %, 0 = off): below full travel a stick's deflection is divided
//     by (1 - outer), capped at full, so (1 - outer) of the travel already sends full deflection;
//     the direction is kept. Input at or beyond full travel is left as is.
//   - Trigger dead zone (0-30 %, 0 = off): travel up to it reads as released, the rest is stretched
//     so a full pull still sends full.
//  Both off by default, which is the stock behaviour. Pure C, unit-tested in
//  MoonlightTests/GamepadDeadzoneTests.m.
//

#pragma once

#include <math.h>

#define PREF_STICK_OUTER_DEADZONE    @"seekbar_stick_outer_deadzone"  // percent, 0-50 (Android's key)
#define PREF_TRIGGER_DEADZONE        @"trigger_deadzone_percent"      // percent, 0-30
#define STICK_OUTER_DEADZONE_MAX     50
#define TRIGGER_DEADZONE_MAX         30

static inline int GamepadDeadzoneClamp(long percent, int max) {
    return percent < 0 ? 0 : (percent > max ? max : (int)percent);
}

// x, y: a stick in -1..1 (GCControllerDirectionPad values)
static inline void GamepadDeadzoneApplyStickOuter(float* x, float* y, int outerPercent) {
    outerPercent = GamepadDeadzoneClamp(outerPercent, STICK_OUTER_DEADZONE_MAX);
    if (outerPercent == 0) {
        return;
    }
    double magnitude = sqrt((double)*x * *x + (double)*y * *y);
    if (magnitude <= 0.0 || magnitude >= 1.0) {
        return;
    }
    double target = fmin(1.0, magnitude / (1.0 - outerPercent / 100.0));
    double factor = target / magnitude;
    *x = (float)fmax(-1.0, fmin(1.0, *x * factor));
    *y = (float)fmax(-1.0, fmin(1.0, *y * factor));
}

// value: a trigger in 0..1 (GCControllerButtonInput value)
static inline float GamepadDeadzoneApplyTrigger(float value, int percent) {
    percent = GamepadDeadzoneClamp(percent, TRIGGER_DEADZONE_MAX);
    if (percent == 0) {
        return value;
    }
    float deadzone = percent / 100.0f;
    if (value <= deadzone) {
        return 0;
    }
    return fminf(1.0f, (value - deadzone) / (1.0f - deadzone));
}
