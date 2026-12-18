//
//  WakeAddressesTests.m
//  MoonlightTests
//
//  "Other Wake Addresses" parsing and magic packets (WakeOnLanManager). Same vectors as
//  Android (app/src/test/.../nvstream/wol/WakeAddressesTest.java) and Qt
//  (tests/wakeaddresses/tst_wakeaddresses.cpp).
//

#import <XCTest/XCTest.h>

#import "WakeOnLanManager.h"

@interface WakeAddressesTests : XCTestCase
@end

@implementation WakeAddressesTests

- (void)testTypedMacsAreReadInEveryUsualFormOnce {
    NSArray* expected = @[@"00:11:22:33:44:55", @"0a:1b:2c:3d:4e:5f", @"aa:bb:cc:dd:ee:ff"];
    XCTAssertEqualObjects([WakeOnLanManager parseWakeAddresses:@" 00:11:22:33:44:55\n0A-1B-2C-3D-4E-5F, AABBCCDDEEFF;00-11-22-33-44-55 "], expected);
    XCTAssertEqualObjects([WakeOnLanManager parseWakeAddresses:@"  \n "], @[]);
    XCTAssertEqualObjects([WakeOnLanManager parseWakeAddresses:@""], @[]);
}

- (void)testWhatIsNotAMacIsRefused {
    for (NSString* text in @[@"00:11:22:33:44", @"00:11-22:33:44:55", @"00:00:00:00:00:00", @"000000000000",
                             @"the PC", @"00:11:22:33:44:5g", @"00:11:22:33:44:55 01:02", @"0011.2233.4455"]) {
        XCTAssertNil([WakeOnLanManager parseWakeAddresses:text], @"%@", text);
    }
}

- (void)testAtMostEight {
    NSMutableString* eight = [NSMutableString string];
    for (int i = 0; i < WAKE_ADDRESSES_MAX; i++) {
        [eight appendFormat:@"02:00:00:00:00:0%d\n", i];
    }
    XCTAssertEqual([WakeOnLanManager parseWakeAddresses:eight].count, (NSUInteger)WAKE_ADDRESSES_MAX);
    XCTAssertNil([WakeOnLanManager parseWakeAddresses:[eight stringByAppendingString:@"02:00:00:00:00:08"]]);
    // A repeat does not count towards the limit
    XCTAssertEqual([WakeOnLanManager parseWakeAddresses:[eight stringByAppendingString:@"02:00:00:00:00:00"]].count,
                   (NSUInteger)WAKE_ADDRESSES_MAX);
}

- (void)testTheHostMacWakesFirstThenTheUsersOnce {
    XCTAssertEqualObjects([WakeOnLanManager allMacsForHostMac:@"02:E0:4C:68:00:01" extra:@[]], @[@"02:e0:4c:68:00:01"]);
    XCTAssertEqualObjects([WakeOnLanManager allMacsForHostMac:nil extra:@[@"0a:00:27:00:00:05"]], @[@"0a:00:27:00:00:05"]);
    NSArray* both = @[@"02:e0:4c:68:00:01", @"0a:00:27:00:00:05"];
    // Array literals with commas must not be macro arguments: the preprocessor splits on them
    NSArray* extra = @[@"0a:00:27:00:00:05", @"02:e0:4c:68:00:01"];
    XCTAssertEqualObjects([WakeOnLanManager allMacsForHostMac:@"02:e0:4c:68:00:01" extra:extra], both);
    // A host that could not tell its MAC reports zeros: that wakes nothing
    XCTAssertEqualObjects([WakeOnLanManager allMacsForHostMac:@"00:00:00:00:00:00" extra:@[]], @[]);
    XCTAssertEqualObjects([WakeOnLanManager allMacsForHostMac:nil extra:@[]], @[]);
}

- (void)testStoredPerHostAndForgotten {
    NSString* uuid = [NSString stringWithFormat:@"test-%@", [NSUUID UUID].UUIDString];
    XCTAssertEqualObjects([WakeOnLanManager wakeAddressesForHost:uuid], @[]);
    NSArray* macs = @[@"0a:00:27:00:00:05", @"02:7c:16:b4:13:4f"];
    [WakeOnLanManager setWakeAddresses:macs forHost:uuid];
    XCTAssertEqualObjects([WakeOnLanManager wakeAddressesForHost:uuid], macs);
    [WakeOnLanManager setWakeAddresses:@[] forHost:uuid];
    XCTAssertEqualObjects([WakeOnLanManager wakeAddressesForHost:uuid], @[]);
    [WakeOnLanManager setWakeAddresses:macs forHost:uuid];
    [WakeOnLanManager forgetWakeAddressesForHost:uuid];
    XCTAssertEqualObjects([WakeOnLanManager wakeAddressesForHost:uuid], @[]);
}

- (void)testMagicPacket {
    NSData* packet = [WakeOnLanManager createPayloadForMac:@"00:11:22:33:44:55"];
    XCTAssertEqual(packet.length, (NSUInteger)102);
    const uint8_t* bytes = packet.bytes;
    for (int i = 0; i < 6; i++) {
        XCTAssertEqual(bytes[i], 0xFF);
    }
    const uint8_t mac[6] = {0x00, 0x11, 0x22, 0x33, 0x44, 0x55};
    for (int i = 0; i < 16; i++) {
        XCTAssertEqual(memcmp(bytes + 6 + i * 6, mac, 6), 0);
    }
}

@end
