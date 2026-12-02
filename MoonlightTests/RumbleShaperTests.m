//
//  RumbleShaperTests.m
//  MoonlightTests
//
//  Rumble feel / controller rumble intensity (same settings and values as the Android client's
//  RumbleShaper): stock settings leave rumble untouched, the gain scales and saturates, and the
//  haptic feel lifts quiet detail with a short boost on a sharp rise.
//

#import <XCTest/XCTest.h>

#import "RumbleShaper.h"

@interface RumbleShaperTests : XCTestCase
@end

@implementation RumbleShaperTests

- (void) testSharedKeysAndValues {
    // Shared with the Android client; never rename
    XCTAssertEqualObjects(PREF_RUMBLE_FEEL, @"list_rumble_feel");
    XCTAssertEqualObjects(PREF_CONTROLLER_RUMBLE_INTENSITY, @"controller_rumble_intensity");
    XCTAssertEqualObjects(RUMBLE_FEEL_ORIGINAL, @"ORIGINAL");
    XCTAssertEqualObjects(RUMBLE_FEEL_HAPTIC, @"haptic");
}

- (void) testStockSettingsCreateNoShaper {
    XCTAssertNil([RumbleShaper shaperWithFeel:RUMBLE_FEEL_ORIGINAL intensity:100]);
    // Unknown feel values are the original feel
    XCTAssertNil([RumbleShaper shaperWithFeel:@"bogus" intensity:100]);
    XCTAssertNil([RumbleShaper shaperWithFeel:nil intensity:100]);
    XCTAssertNotNil([RumbleShaper shaperWithFeel:RUMBLE_FEEL_HAPTIC intensity:100]);
    XCTAssertNotNil([RumbleShaper shaperWithFeel:RUMBLE_FEEL_ORIGINAL intensity:50]);
}

- (void) testIntensityIsClamped {
    XCTAssertEqual([RumbleShaper clampIntensity:-5], 0);
    XCTAssertEqual([RumbleShaper clampIntensity:0], 0);
    XCTAssertEqual([RumbleShaper clampIntensity:75], 75);
    XCTAssertEqual([RumbleShaper clampIntensity:200], 200);
    XCTAssertEqual([RumbleShaper clampIntensity:250], 200);
    // 300% is stored as 200%, which still makes a shaper
    XCTAssertNotNil([RumbleShaper shaperWithFeel:RUMBLE_FEEL_ORIGINAL intensity:300]);
}

- (void) testIntensityGain {
    RumbleShaper* half = [RumbleShaper shaperWithFeel:RUMBLE_FEEL_ORIGINAL intensity:50];
    XCTAssertEqual([half scale:40000], 20000);
    XCTAssertEqual([half scale:0], 0);
    RumbleShaper* twice = [RumbleShaper shaperWithFeel:RUMBLE_FEEL_ORIGINAL intensity:200];
    XCTAssertEqual([twice scale:30000], 60000);
    XCTAssertEqual([twice scale:40000], 0xFFFF);
    RumbleShaper* off = [RumbleShaper shaperWithFeel:RUMBLE_FEEL_ORIGINAL intensity:0];
    XCTAssertEqual([off scale:0xFFFF], 0);
}

- (void) testOriginalFeelPassesRawValues {
    RumbleShaper* shaper = [RumbleShaper shaperWithFeel:RUMBLE_FEEL_ORIGINAL intensity:50];
    [shaper setRaw:0 channel:RumbleChannelLow value:12345];
    XCTAssertEqual([shaper feel:0 channel:RumbleChannelLow nowMs:1000], 12345);
    XCTAssertEqual([shaper nextBoostEndMs:0 nowMs:1000], -1);
}

- (void) testHapticFeelCurveAndBoost {
    RumbleShaper* shaper = [RumbleShaper shaperWithFeel:RUMBLE_FEEL_HAPTIC intensity:100];
    // 0.25 of full scale after silence: a rise of more than 40/255 boosts for 40 ms
    [shaper setRaw:0 channel:RumbleChannelHigh value:16384];
    unsigned short boosted = [shaper feel:0 channel:RumbleChannelHigh nowMs:1000];
    XCTAssertEqualWithAccuracy((double)boosted, 0.65 * 0xFFFF, 8.0); // sqrt(0.25) * 1.3
    XCTAssertTrue([shaper isBoosting:0 channel:RumbleChannelHigh nowMs:1000]);
    XCTAssertEqual([shaper nextBoostEndMs:0 nowMs:1000], 40);
    XCTAssertEqual([shaper nextBoostEndMs:0 nowMs:1030], 10);

    // Boost over: the square-root curve alone
    unsigned short steady = [shaper feel:0 channel:RumbleChannelHigh nowMs:1040];
    XCTAssertEqualWithAccuracy((double)steady, 0.5 * 0xFFFF, 8.0);
    XCTAssertFalse([shaper isBoosting:0 channel:RumbleChannelHigh nowMs:1040]);
    XCTAssertEqual([shaper nextBoostEndMs:0 nowMs:1040], -1);

    // A small rise doesn't boost
    [shaper setRaw:0 channel:RumbleChannelHigh value:19661];
    [shaper feel:0 channel:RumbleChannelHigh nowMs:1100];
    XCTAssertFalse([shaper isBoosting:0 channel:RumbleChannelHigh nowMs:1100]);

    // Zero stays zero and resets the history; full scale saturates while boosted
    [shaper setRaw:0 channel:RumbleChannelHigh value:0];
    XCTAssertEqual([shaper feel:0 channel:RumbleChannelHigh nowMs:1200], 0);
    [shaper setRaw:0 channel:RumbleChannelHigh value:0xFFFF];
    XCTAssertEqual([shaper feel:0 channel:RumbleChannelHigh nowMs:1300], 0xFFFF);
    XCTAssertTrue([shaper isBoosting:0 channel:RumbleChannelHigh nowMs:1300]);

    // Channels and controllers have their own history
    XCTAssertFalse([shaper isBoosting:0 channel:RumbleChannelLow nowMs:1300]);
    XCTAssertFalse([shaper isBoosting:1 channel:RumbleChannelHigh nowMs:1300]);
}

- (void) testQuietDetailIsLiftedButNeverZero {
    RumbleShaper* shaper = [RumbleShaper shaperWithFeel:RUMBLE_FEEL_HAPTIC intensity:100];
    [shaper setRaw:0 channel:RumbleChannelLow value:1];
    unsigned short felt = [shaper feel:0 channel:RumbleChannelLow nowMs:0];
    XCTAssertGreaterThanOrEqual(felt, 1);
    XCTAssertEqualWithAccuracy((double)felt, 256.0, 1.0); // sqrt(1 / 65535) * 65535
}

- (void) testInvalidControllersAreIgnored {
    RumbleShaper* shaper = [RumbleShaper shaperWithFeel:RUMBLE_FEEL_HAPTIC intensity:100];
    [shaper setRaw:16 channel:RumbleChannelLow value:40000];
    [shaper setRaw:-1 channel:RumbleChannelLow value:40000];
    XCTAssertEqual([shaper feel:16 channel:RumbleChannelLow nowMs:0], 0);
    XCTAssertEqual([shaper feel:-1 channel:RumbleChannelLow nowMs:0], 0);
    XCTAssertEqual([shaper nextBoostEndMs:16 nowMs:0], -1);
    XCTAssertFalse([shaper isBoosting:16 channel:RumbleChannelLow nowMs:0]);
}

@end
