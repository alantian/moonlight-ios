//
//  GamepadDeadzoneTests.m
//  MoonlightTests
//
//  "Stick outer dead zone" and "Trigger dead zone": the same rules and vectors as the Qt
//  (tests/deadzone) and Android (DeadzoneShapingTest) clients.
//

#import <XCTest/XCTest.h>

#import "GamepadDeadzone.h"

@interface GamepadDeadzoneTests : XCTestCase
@end

@implementation GamepadDeadzoneTests

- (void) testStickOffIsUnchanged {
    float x = 0.3f, y = -0.4f;
    GamepadDeadzoneApplyStickOuter(&x, &y, 0);
    XCTAssertEqual(x, 0.3f);
    XCTAssertEqual(y, -0.4f);
}

- (void) testStickSaturatesBeforeTheEdgeAndKeepsTheDirection {
    float x = 0.8f, y = 0;
    GamepadDeadzoneApplyStickOuter(&x, &y, 20);
    XCTAssertEqualWithAccuracy(x, 1.0f, 1e-5);
    x = 0.4f; y = 0;
    GamepadDeadzoneApplyStickOuter(&x, &y, 20);
    XCTAssertEqualWithAccuracy(x, 0.5f, 1e-5);
    x = 0.48f; y = -0.64f;
    GamepadDeadzoneApplyStickOuter(&x, &y, 20);
    XCTAssertEqualWithAccuracy(x, 0.6f, 1e-5);
    XCTAssertEqualWithAccuracy(y, -0.8f, 1e-5);
}

- (void) testStickCentreFullTravelAndClamp {
    float x = 0, y = 0;
    GamepadDeadzoneApplyStickOuter(&x, &y, 30);
    XCTAssertEqual(x, 0.0f);
    x = 1; y = 1;
    GamepadDeadzoneApplyStickOuter(&x, &y, 30);
    XCTAssertEqual(x, 1.0f);
    XCTAssertEqual(y, 1.0f);
    x = 0.5f; y = 0;
    GamepadDeadzoneApplyStickOuter(&x, &y, 80);   // clamped to 50 %
    XCTAssertEqualWithAccuracy(x, 1.0f, 1e-5);
}

- (void) testTrigger {
    XCTAssertEqual(GamepadDeadzoneApplyTrigger(0.004f, 0), 0.004f);
    XCTAssertEqual(GamepadDeadzoneApplyTrigger(0.1f, 10), 0.0f);
    XCTAssertEqualWithAccuracy(GamepadDeadzoneApplyTrigger(0.55f, 10), 0.5f, 1e-5);
    XCTAssertEqualWithAccuracy(GamepadDeadzoneApplyTrigger(1.0f, 10), 1.0f, 1e-6);
    XCTAssertEqualWithAccuracy(GamepadDeadzoneApplyTrigger(1.0f, 45), 1.0f, 1e-6);   // clamped to 30 %
    XCTAssertEqual(GamepadDeadzoneApplyTrigger(0.29f, 45), 0.0f);
}

@end
