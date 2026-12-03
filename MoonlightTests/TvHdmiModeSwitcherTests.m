//
//  TvHdmiModeSwitcherTests.m
//  MoonlightTVTests
//
//  TvHdmiModeSwitcher (Apple TV "120 Hz HDMI Output") against fake displays, so the private
//  CADisplay API is never touched: mode matching, switching and remembering the original mode,
//  restore (also when the readback lags), and doing nothing when the HDMI output, its
//  setCurrentMode: or a suitable mode is missing.
//

#import <XCTest/XCTest.h>

#import "TvHdmiModeSwitcher.h"

@interface FakeHdmiMode : NSObject
@property (nonatomic) NSInteger width;
@property (nonatomic) NSInteger height;
@property (nonatomic) double refreshRate;
@property (nonatomic, copy) NSString* hdrMode;
@end

@implementation FakeHdmiMode
+ (instancetype)w:(NSInteger)w h:(NSInteger)h hz:(double)hz hdr:(NSString*)hdr {
    FakeHdmiMode* mode = [[FakeHdmiMode alloc] init];
    mode.width = w;
    mode.height = h;
    mode.refreshRate = hz;
    mode.hdrMode = hdr;
    return mode;
}
@end

// A switchable HDMI output; with lagging set, a new mode shows in currentMode only on the
// next set (like an asynchronous switch whose readback lags one request)
@interface FakeHdmiDisplay : NSObject
@property (nonatomic, copy) NSString* name;
@property (nonatomic, copy) NSArray* availableModes;
@property (nonatomic, strong) id currentMode;
@property (nonatomic) BOOL lagging;
@property (nonatomic) int setCount;
- (void)forceMode:(id)mode;
@end

@implementation FakeHdmiDisplay {
    id _pending;
}
// Sets the mode without counting it as a switch request
- (void)forceMode:(id)mode {
    _currentMode = mode;
}
- (void)setCurrentMode:(id)mode {
    self.setCount++;
    if (self.lagging) {
        if (_pending != nil) {
            _currentMode = _pending;
        }
        _pending = mode;
        return;
    }
    _currentMode = mode;
}
@end

// Has no setCurrentMode:
@interface FakeReadOnlyDisplay : NSObject
@property (nonatomic, copy, readonly) NSString* name;
@property (nonatomic, copy, readonly) NSArray* availableModes;
@property (nonatomic, strong, readonly) id currentMode;
@end

@implementation FakeReadOnlyDisplay
- (NSString*)name { return @"TVOut"; }
- (NSArray*)availableModes { return @[[FakeHdmiMode w:1920 h:1080 hz:120 hdr:@"SDR"]]; }
- (id)currentMode { return [FakeHdmiMode w:3840 h:2160 hz:60 hdr:@"SDR"]; }
@end

@interface TvHdmiModeSwitcherTests : XCTestCase
@end

@implementation TvHdmiModeSwitcherTests {
    FakeHdmiMode* _original;
    FakeHdmiMode* _sdr1080;
    FakeHdmiMode* _sdr1440;
    FakeHdmiMode* _hdr1440;
    FakeHdmiDisplay* _display;
}

- (void)setUp {
    [super setUp];
    _original = [FakeHdmiMode w:3840 h:2160 hz:59.94 hdr:@"SDR"];
    _sdr1080 = [FakeHdmiMode w:1920 h:1080 hz:120.04 hdr:@"SDR"];
    _sdr1440 = [FakeHdmiMode w:2560 h:1440 hz:120 hdr:@"SDR"];
    _hdr1440 = [FakeHdmiMode w:2560 h:1440 hz:120 hdr:@"HDR10"];
    _display = [[FakeHdmiDisplay alloc] init];
    _display.name = @"TVOut";
    _display.availableModes = @[_original, [FakeHdmiMode w:2560 h:1440 hz:60 hdr:@"SDR"], _sdr1080, _sdr1440, _hdr1440];
    [_display forceMode:_original];
}

- (TvHdmiModeSwitcher*)switcherWith:(NSArray*)displays {
    return [[TvHdmiModeSwitcher alloc] initWithDisplaysProvider:^NSArray* { return displays; }];
}

- (void)testSupportedSizes {
    XCTAssertTrue([TvHdmiModeSwitcher isSupportedStreamWidth:1920 height:1080]);
    XCTAssertTrue([TvHdmiModeSwitcher isSupportedStreamWidth:2560 height:1440]);
    XCTAssertFalse([TvHdmiModeSwitcher isSupportedStreamWidth:3840 height:2160]);
    XCTAssertFalse([TvHdmiModeSwitcher isSupportedStreamWidth:1280 height:720]);
}

- (void)testModeMatching {
    XCTAssertTrue([TvHdmiModeSwitcher isMode:_sdr1080 width:1920 height:1080 hdrMode:@"SDR"]); // within 0.1 Hz of 120, as in the source fork
    XCTAssertFalse([TvHdmiModeSwitcher isMode:_sdr1080 width:1920 height:1080 hdrMode:@"HDR10"]);
    XCTAssertFalse([TvHdmiModeSwitcher isMode:_sdr1440 width:1920 height:1080 hdrMode:@"SDR"]);
    XCTAssertFalse([TvHdmiModeSwitcher isMode:[FakeHdmiMode w:1920 h:1080 hz:119.88 hdr:@"SDR"] width:1920 height:1080 hdrMode:@"SDR"]);
    XCTAssertFalse([TvHdmiModeSwitcher isMode:[FakeHdmiMode w:1920 h:1080 hz:100 hdr:@"SDR"] width:1920 height:1080 hdrMode:@"SDR"]);
    XCTAssertFalse([TvHdmiModeSwitcher isMode:nil width:1920 height:1080 hdrMode:@"SDR"]);
    // Objects without the mode keys never match (and don't throw)
    XCTAssertFalse([TvHdmiModeSwitcher isMode:@"mode" width:1920 height:1080 hdrMode:@"SDR"]);
}

- (void)testSwitchAndRestore {
    TvHdmiModeSwitcher* switcher = [self switcherWith:@[_display]];
    XCTAssertFalse(switcher.switched);
    XCTAssertTrue([switcher switchTo120HzForWidth:2560 height:1440 hdr:NO]);
    XCTAssertEqual(_display.currentMode, _sdr1440);
    XCTAssertTrue(switcher.switched);

    // HDR follows the host; the original mode stays the one from before the first switch
    XCTAssertTrue([switcher switchTo120HzForWidth:2560 height:1440 hdr:YES]);
    XCTAssertEqual(_display.currentMode, _hdr1440);

    [switcher restore];
    XCTAssertEqual(_display.currentMode, _original);
    XCTAssertFalse(switcher.switched);

    // Nothing left to restore
    int sets = _display.setCount;
    [switcher restore];
    XCTAssertEqual(_display.setCount, sets);
}

- (void)testAlreadyInTargetMode {
    [_display forceMode:_sdr1080];
    TvHdmiModeSwitcher* switcher = [self switcherWith:@[_display]];
    XCTAssertTrue([switcher switchTo120HzForWidth:1920 height:1080 hdr:NO]);
    XCTAssertEqual(_display.setCount, 0);
    [switcher restore];
    XCTAssertEqual(_display.setCount, 0);
    XCTAssertFalse(switcher.switched);
}

- (void)testNoHdrModeKeepsSdr {
    TvHdmiModeSwitcher* switcher = [self switcherWith:@[_display]];
    XCTAssertTrue([switcher switchTo120HzForWidth:1920 height:1080 hdr:NO]);
    XCTAssertFalse([switcher switchTo120HzForWidth:1920 height:1080 hdr:YES]);
    XCTAssertEqual(_display.currentMode, _sdr1080);
    XCTAssertTrue(switcher.switched);
}

- (void)testLaggingRestoreIsRetried {
    TvHdmiModeSwitcher* switcher = [self switcherWith:@[_display]];
    XCTAssertTrue([switcher switchTo120HzForWidth:2560 height:1440 hdr:NO]);
    [_display forceMode:_sdr1440]; // the switch has landed
    _display.lagging = YES;
    [switcher restore];
    XCTAssertTrue(switcher.switched); // not confirmed yet
    [switcher restore];
    XCTAssertEqual(_display.currentMode, _original);
    XCTAssertFalse(switcher.switched);
}

- (void)testOffers120Hz {
    TvHdmiModeSwitcher* switcher = [self switcherWith:@[_display]];
    XCTAssertTrue([switcher offers120HzForWidth:1920 height:1080]);
    XCTAssertTrue([switcher offers120HzForWidth:2560 height:1440]);
    XCTAssertFalse([switcher offers120HzForWidth:3840 height:2160]);
    _display.availableModes = @[_original, _hdr1440];
    XCTAssertFalse([switcher offers120HzForWidth:2560 height:1440]); // HDR10 only: SDR is what starts the stream
}

- (void)testNothingHappensWithoutSwitchableHdmiOutput {
    // No displays (CADisplay missing), another display name, no setCurrentMode:, junk entries
    NSArray* cases = @[@[], @[[NSNull null], @"TVOut"], @[[[FakeReadOnlyDisplay alloc] init]]];
    for (NSArray* displays in cases) {
        TvHdmiModeSwitcher* switcher = [self switcherWith:displays];
        XCTAssertFalse([switcher offers120HzForWidth:1920 height:1080]);
        XCTAssertFalse([switcher switchTo120HzForWidth:1920 height:1080 hdr:NO]);
        XCTAssertFalse(switcher.switched);
        [switcher restore];
    }
    _display.name = @"Main";
    TvHdmiModeSwitcher* switcher = [self switcherWith:@[_display]];
    XCTAssertFalse([switcher switchTo120HzForWidth:1920 height:1080 hdr:NO]);
    XCTAssertEqual(_display.setCount, 0);
    XCTAssertNil([switcher currentModeDescription]);

    TvHdmiModeSwitcher* nilProvider = [[TvHdmiModeSwitcher alloc] initWithDisplaysProvider:^NSArray* { return nil; }];
    XCTAssertFalse([nilProvider switchTo120HzForWidth:1920 height:1080 hdr:NO]);
}

- (void)testCurrentModeDescription {
    [_display forceMode:_sdr1440];
    TvHdmiModeSwitcher* switcher = [self switcherWith:@[_display]];
    XCTAssertEqualObjects([switcher currentModeDescription], @"HDMI output: 2560x1440 @ 120.00 Hz SDR");
}

@end
