//
//  ControllerModel.h
//  Moonlight
//
//  Controller model for the arrival event (SunshineStream/Sunshine#6251): a host that advertises
//  LI_FF_CONTROLLER_MODEL emulates the matching model in automatic mode. moonlight-common-c strips
//  the model again for every other host, so this is safe to send unconditionally. Same mapping as
//  the Qt client's controllermodel.h and the Android client's ControllerModel.pack(); pure helper,
//  unit-tested in MoonlightTests/ControllerModelTests.m (the GCController lookup lives in
//  ControllerSupport.m).
//

#pragma once

#include <stdbool.h>
#include <stdint.h>

#include "Limelight.h"

// The GameController profile kinds that matter here
typedef enum {
    ControllerModelKindOther = 0,
    ControllerModelKindXbox,      // GCXboxGamepad: Xbox One and Xbox Series pads alike
    ControllerModelKindDualShock4,
    ControllerModelKindDualSense,
} ControllerModelKind;

// LI_CMODEL_* for a pad of the given family, only when the model agrees with the family.
// hasShareButton: an Xbox pad with a Share button is an Xbox Series pad; one without it is
// reported as Xbox One, which is also what the host can then emulate faithfully.
static inline uint8_t ControllerModelFor(uint8_t family, ControllerModelKind kind, bool hasShareButton)
{
    switch (kind) {
        case ControllerModelKindXbox:
            if (family != LI_CTYPE_XBOX) {
                return LI_CMODEL_UNSPECIFIED;
            }
            return hasShareButton ? LI_CMODEL_XBOX_SERIES : LI_CMODEL_XBOX_ONE;
        case ControllerModelKindDualShock4:
            return family == LI_CTYPE_PS ? LI_CMODEL_DUALSHOCK4 : LI_CMODEL_UNSPECIFIED;
        case ControllerModelKindDualSense:
            return family == LI_CTYPE_PS ? LI_CMODEL_DUALSENSE : LI_CMODEL_UNSPECIFIED;
        case ControllerModelKindOther:
        default:
            return LI_CMODEL_UNSPECIFIED;
    }
}

// The arrival type byte: family in the low nibble, model in the high nibble
static inline uint8_t ControllerModelArrivalType(uint8_t family, ControllerModelKind kind, bool hasShareButton)
{
    return LI_CTYPE_WITH_MODEL(family, ControllerModelFor(family, kind, hasShareButton));
}
