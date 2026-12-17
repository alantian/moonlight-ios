//
//  ControllerModelTests.m
//  MoonlightTests
//
//  Controller model in the arrival type byte (Sunshine#6251): same mapping and wire values as the
//  Qt (tests/controllermodel) and Android (ControllerModelTest) clients.
//

#import <XCTest/XCTest.h>

#import "ControllerModel.h"

@interface ControllerModelTests : XCTestCase
@end

@implementation ControllerModelTests

- (void) testWireValues {
    // Sunshine platf::gamepad_model_t; never renumber
    XCTAssertEqual(LI_CMODEL_UNSPECIFIED, 0);
    XCTAssertEqual(LI_CMODEL_XBOX_ONE, 2);
    XCTAssertEqual(LI_CMODEL_XBOX_SERIES, 3);
    XCTAssertEqual(LI_CMODEL_DUALSHOCK4, 4);
    XCTAssertEqual(LI_CMODEL_DUALSENSE, 5);
}

- (void) testXbox {
    XCTAssertEqual(ControllerModelArrivalType(LI_CTYPE_XBOX, ControllerModelKindXbox, false), 0x21);
    XCTAssertEqual(ControllerModelArrivalType(LI_CTYPE_XBOX, ControllerModelKindXbox, true), 0x31);
}

- (void) testPlayStation {
    XCTAssertEqual(ControllerModelArrivalType(LI_CTYPE_PS, ControllerModelKindDualShock4, false), 0x42);
    XCTAssertEqual(ControllerModelArrivalType(LI_CTYPE_PS, ControllerModelKindDualSense, false), 0x52);
}

- (void) testModelOnlyWhenItAgreesWithTheFamily {
    XCTAssertEqual(ControllerModelArrivalType(LI_CTYPE_UNKNOWN, ControllerModelKindXbox, true), LI_CTYPE_UNKNOWN);
    XCTAssertEqual(ControllerModelArrivalType(LI_CTYPE_XBOX, ControllerModelKindDualSense, false), LI_CTYPE_XBOX);
    XCTAssertEqual(ControllerModelArrivalType(LI_CTYPE_PS, ControllerModelKindXbox, false), LI_CTYPE_PS);
    XCTAssertEqual(ControllerModelArrivalType(LI_CTYPE_XBOX, ControllerModelKindOther, false), LI_CTYPE_XBOX);
    XCTAssertEqual(ControllerModelArrivalType(LI_CTYPE_UNKNOWN, ControllerModelKindOther, false), LI_CTYPE_UNKNOWN);
}

@end
