//
//  BitrateSettingsTests.m
//  MoonlightTests
//
//  TemporarySettings: the Bitrate slider's notch tables and nearest-notch rule, the stock default
//  bitrate, the host display scale, Wait Through Network Dropouts, the one-time migration of the old separate PyroWave bitrate
//  and (tvOS) the codec-change bitrate rule of the Settings app list. The vectors mirror the
//  Android client's BitrateTableTest, PyroWaveBitrateMigrationTest and OwnerSettingsMigrationTest
//  where the rules are shared. Stored settings are read from a private NSUserDefaults suite, so
//  the app's own settings are never touched.
//

#import <XCTest/XCTest.h>

#import "TemporarySettings.h"

@interface BitrateSettingsTests : XCTestCase
@end

@implementation BitrateSettingsTests {
    NSString* _suiteName;
    NSUserDefaults* _defaults;
}

- (void) setUp {
    [super setUp];
    _suiteName = [NSString stringWithFormat:@"MoonlightTests.%@", [NSUUID UUID].UUIDString];
    _defaults = [[NSUserDefaults alloc] initWithSuiteName:_suiteName];
}

- (void) tearDown {
    [_defaults removePersistentDomainForName:_suiteName];
    _defaults = nil;
    [super tearDown];
}

static NSArray<NSNumber*>* table(BOOL pyroWave)
{
    int count = 0;
    const int* values = [TemporarySettings bitrateTableForPyroWave:pyroWave count:&count];
    NSMutableArray<NSNumber*>* list = [NSMutableArray arrayWithCapacity:count];
    for (int i = 0; i < count; i++) {
        [list addObject:@(values[i])];
    }
    return list;
}

static int nearest(BOOL pyroWave, NSInteger bitrate)
{
    int count = 0;
    const int* values = [TemporarySettings bitrateTableForPyroWave:pyroWave count:&count];
    return [TemporarySettings nearestBitrateIndex:bitrate inTable:values count:count];
}

static int indexOf(NSArray<NSNumber*>* list, int value)
{
    NSUInteger index = [list indexOfObject:@(value)];
    return index == NSNotFound ? -1 : (int)index;
}

#pragma mark - Notch tables (same as Android BitrateTableTest and Qt)

- (void) testRangesMatchTheCodecLimits {
    NSArray<NSNumber*>* stock = table(NO);
    NSArray<NSNumber*>* pyroWave = table(YES);
    XCTAssertEqualObjects(stock.firstObject, @500);
    XCTAssertEqualObjects(stock.lastObject, @(STOCK_BITRATE_MAX_KBPS));
    XCTAssertEqualObjects(pyroWave.firstObject, @(PYROWAVE_BITRATE_MIN_KBPS));
    XCTAssertEqualObjects(pyroWave.lastObject, @(PYROWAVE_BITRATE_MAX_KBPS));
    XCTAssertEqual(STOCK_BITRATE_MAX_KBPS, 2000000);
    XCTAssertEqual(PYROWAVE_BITRATE_MIN_KBPS, 5000);
    XCTAssertEqual(PYROWAVE_BITRATE_MAX_KBPS, 3000000);
    XCTAssertEqual(PYROWAVE_BITRATE_WARN_KBPS, 200000);
}

- (void) testTablesAscendAndStayShort {
    for (NSArray<NSNumber*>* list in @[table(NO), table(YES)]) {
        for (NSUInteger i = 1; i < list.count; i++) {
            XCTAssertLessThan(list[i - 1].intValue, list[i].intValue);
        }
        XCTAssertLessThanOrEqual(list.count, (NSUInteger)60);
    }
    XCTAssertEqual(table(NO).count, (NSUInteger)43);
    XCTAssertEqual(table(YES).count, (NSUInteger)38);
}

- (void) testSameNotchesWhereTheRangesOverlap {
    NSArray<NSNumber*>* stock = table(NO);
    NSArray<NSNumber*>* pyroWave = table(YES);
    NSArray* stockFrom5 = [stock filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"intValue >= %@", pyroWave.firstObject]];
    NSArray* pyroWaveTo2000 = [pyroWave filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"intValue <= %@", stock.lastObject]];
    XCTAssertEqualObjects(stockFrom5, pyroWaveTo2000);
}

- (void) testFineStepsAtCommonBitrates {
    // 0.5 Mbps up to 3 Mbps, 1 Mbps up to 10, then 12/15/18/20/25/30 and 10 Mbps up to 80
    NSArray* low = [table(NO) subarrayWithRange:NSMakeRange(0, 24)];
    NSArray* expected = @[@500, @1000, @1500, @2000, @2500, @3000, @4000, @5000, @6000, @7000, @8000, @9000,
                          @10000, @12000, @15000, @18000, @20000, @25000, @30000, @40000, @50000, @60000, @70000, @80000];
    XCTAssertEqualObjects(low, expected);
}

- (void) testNearestNotch {
    NSArray<NSNumber*>* stock = table(NO);
    NSArray<NSNumber*>* pyroWave = table(YES);
    XCTAssertEqual(nearest(NO, 500), 0);
    XCTAssertEqual(nearest(NO, 0), 0);
    XCTAssertEqual(nearest(NO, 3000000), (int)stock.count - 1);
    XCTAssertEqual(nearest(NO, 20000), indexOf(stock, 20000));
    XCTAssertEqual(nearest(NO, 22000), indexOf(stock, 20000));
    XCTAssertEqual(nearest(NO, 23000), indexOf(stock, 25000));
    // Ties go to the lower notch
    XCTAssertEqual(nearest(NO, 90000), indexOf(stock, 80000));
    XCTAssertEqual(nearest(NO, 90500), indexOf(stock, 100000));
    // PyroWave's table starts at 5 Mbps
    XCTAssertEqual(nearest(YES, 500), 0);
    XCTAssertEqual(nearest(YES, INT_MAX), (int)pyroWave.count - 1);
    XCTAssertEqual(nearest(YES, 2250000), indexOf(pyroWave, 2000000));
}

#pragma mark - Stock default bitrate (Moonlight Qt's formula)

- (void) testDefaultBitrate {
    XCTAssertEqual([TemporarySettings defaultBitrateForWidth:1280 height:720 fps:60], 10000);
    XCTAssertEqual([TemporarySettings defaultBitrateForWidth:1920 height:1080 fps:30], 10000);
    XCTAssertEqual([TemporarySettings defaultBitrateForWidth:1920 height:1080 fps:60], 20000);
    XCTAssertEqual([TemporarySettings defaultBitrateForWidth:2560 height:1440 fps:60], 40000);
    XCTAssertEqual([TemporarySettings defaultBitrateForWidth:3840 height:2160 fps:60], 80000);
    // Not linear above 60 FPS: 10 * sqrt(2) * 2 = 28.3
    XCTAssertEqual([TemporarySettings defaultBitrateForWidth:1920 height:1080 fps:120], 28000);
    // Capped at 100 Mbps
    XCTAssertEqual([TemporarySettings defaultBitrateForWidth:3840 height:2160 fps:120], 100000);
    // Clamped to the table's ends
    XCTAssertEqual([TemporarySettings defaultBitrateForWidth:320 height:240 fps:30], 1000);
    XCTAssertEqual([TemporarySettings defaultBitrateForWidth:7680 height:4320 fps:60], 80000);
    // Interpolated between 1080p and 1440p
    int between = [TemporarySettings defaultBitrateForWidth:2048 height:1152 fps:60];
    XCTAssertGreaterThan(between, 20000);
    XCTAssertLessThan(between, 40000);
}

#pragma mark - Host display scale (Android OwnerSettingsMigrationTest)

// The PyroWave default: the shared core's wire budget (Vibeshine canary docs/pyrowave-protocol.md
// "Rate control" table, same values as Moonlight Qt and Android), never below 200 Mbps
- (void) testPyroWaveDefaultBitrate {
    XCTAssertEqual([TemporarySettings defaultPyroWaveBitrateForWidth:1920 height:1080 fps:60 yuv444:NO hdr:NO], 285000);
    XCTAssertEqual([TemporarySettings defaultPyroWaveBitrateForWidth:2560 height:1440 fps:60 yuv444:NO hdr:NO], 360000);
    XCTAssertEqual([TemporarySettings defaultPyroWaveBitrateForWidth:3840 height:2160 fps:60 yuv444:NO hdr:NO], 365000);
    XCTAssertEqual([TemporarySettings defaultPyroWaveBitrateForWidth:3840 height:2160 fps:120 yuv444:YES hdr:YES], 910000);
    XCTAssertEqual([TemporarySettings defaultPyroWaveBitrateForWidth:1280 height:720 fps:30 yuv444:NO hdr:NO], PYROWAVE_BITRATE_WARN_KBPS);
    XCTAssertEqual([TemporarySettings defaultPyroWaveBitrateForWidth:0 height:0 fps:60 yuv444:NO hdr:NO], PYROWAVE_BITRATE_WARN_KBPS);
}

- (void) testHostDisplayScale {
    // 0 / unset means 100% on iOS (the stored default)
    XCTAssertEqual([TemporarySettings normalizedVirtualDisplayScale:0], 100);
    XCTAssertEqual([TemporarySettings normalizedVirtualDisplayScale:-10], 100);
    NSDictionary<NSNumber*, NSNumber*>* vectors = @{
        @20: @50, @37: @50, @49: @50, @50: @50, @75: @75,
        @100: @100, @112: @100, @113: @125, @120: @125, @150: @150,
        @199: @200, @200: @200, @225: @225, @300: @300, @1000: @300,
    };
    for (NSNumber* stored in vectors) {
        XCTAssertEqual([TemporarySettings normalizedVirtualDisplayScale:stored.integerValue], vectors[stored].intValue, @"%@", stored);
    }
}

// Wait Through Network Dropouts: same vectors as Qt tst_networkgrace and Android NetworkGraceTest
- (void) testNetworkDropGrace {
    for (NSNumber* choice in @[@0, @15, @20, @30, @60]) {
        XCTAssertEqual([TemporarySettings normalizedNetworkDropGrace:choice.integerValue], choice.intValue);
    }
    for (NSNumber* other in @[@-1, @1, @10, @14, @25, @45, @61, @3600]) {
        XCTAssertEqual([TemporarySettings normalizedNetworkDropGrace:other.integerValue], 0, @"%@", other);
    }
    XCTAssertEqual([TemporarySettings networkGracePeriodMsForSeconds:0], 0);
    XCTAssertEqual([TemporarySettings networkGracePeriodMsForSeconds:10], 0);
    XCTAssertEqual([TemporarySettings networkGracePeriodMsForSeconds:15], 15000);
    XCTAssertEqual([TemporarySettings networkGracePeriodMsForSeconds:60], 60000);
    XCTAssertTrue([TemporarySettings networkGraceMayHaveGivenUp:30 errorCode:-1]);
    XCTAssertFalse([TemporarySettings networkGraceMayHaveGivenUp:0 errorCode:-1]);
    XCTAssertFalse([TemporarySettings networkGraceMayHaveGivenUp:30 errorCode:0]);
    XCTAssertFalse([TemporarySettings networkGraceMayHaveGivenUp:30 errorCode:-100]);
    XCTAssertFalse([TemporarySettings networkGraceMayHaveGivenUp:30 errorCode:10054]);
}

#pragma mark - Old PyroWave bitrate migration (Android PyroWaveBitrateMigrationTest)

- (void) choosePyroWave:(BOOL)chosen {
#if TARGET_OS_TV
    [_defaults setObject:chosen ? @"4" : @"0" forKey:@"preferredCodec"];
#else
    [_defaults setBool:chosen forKey:@"preferPyroWave"];
#endif
}

// The bitrate the migration stores, or 0 when it leaves the main bitrate alone
- (NSInteger) migrateWithCurrentBitrate:(NSInteger)current {
    __block NSInteger stored = 0;
    __block int calls = 0;
    [TemporarySettings migrateLegacyPyroWaveBitrateInDefaults:_defaults currentBitrate:current store:^(NSInteger bitrateKbps) {
        stored = bitrateKbps;
        calls++;
    }];
    XCTAssertLessThanOrEqual(calls, 1);
    XCTAssertNil([_defaults objectForKey:@"pyroWaveBitrate"]);
    XCTAssertTrue([_defaults boolForKey:@"pyroWaveBitrateMerged"]);
    return stored;
}

- (NSInteger) migratePyroWaveUserWithLegacy:(id)legacy {
    [_defaults removePersistentDomainForName:_suiteName];
    [self choosePyroWave:YES];
    if (legacy != nil) {
        [_defaults setObject:legacy forKey:@"pyroWaveBitrate"];
    }
    return [self migrateWithCurrentBitrate:20000];
}

- (void) testPyroWaveBitrateBecomesTheVideoBitrate {
    XCTAssertEqual([self migratePyroWaveUserWithLegacy:@"300000"], 300000);
    XCTAssertEqual([self migratePyroWaveUserWithLegacy:@300000], 300000);
}

- (void) testOldDefaultBecomesTheWarningThreshold {
    // Unset (an install from before the setting) or the stored 150 Mbps default: not a choice,
    // and 150 Mbps would warn on every stream: both become 200 Mbps
    XCTAssertEqual([self migratePyroWaveUserWithLegacy:nil], 200000);
    XCTAssertEqual([self migratePyroWaveUserWithLegacy:@"150000"], 200000);
    // iOS keeps a main bitrate that is already higher
    [_defaults removePersistentDomainForName:_suiteName];
    [self choosePyroWave:YES];
    XCTAssertEqual([self migrateWithCurrentBitrate:500000], 500000);
}

- (void) testChosenLowPyroWaveBitrateIsKept {
    XCTAssertEqual([self migratePyroWaveUserWithLegacy:@"100000"], 100000);
}

- (void) testUnreadablePyroWaveBitrateCountsAsTheOldDefault {
    XCTAssertEqual([self migratePyroWaveUserWithLegacy:@"fast"], 200000);
    XCTAssertEqual([self migratePyroWaveUserWithLegacy:@"0"], 200000);
}

- (void) testPyroWaveBitrateIsClampedToTheSlider {
    XCTAssertEqual([self migratePyroWaveUserWithLegacy:@"9000000"], 3000000);
    XCTAssertEqual([self migratePyroWaveUserWithLegacy:@"100"], 5000);
}

- (void) testOtherCodecsKeepTheirVideoBitrate {
    [self choosePyroWave:NO];
    [_defaults setObject:@"300000" forKey:@"pyroWaveBitrate"];
    XCTAssertEqual([self migrateWithCurrentBitrate:20000], 0);
}

- (void) testNewInstallGetsNoBitrate {
    XCTAssertEqual([self migrateWithCurrentBitrate:20000], 0);
}

- (void) testRunsOnlyOnce {
    XCTAssertEqual([self migratePyroWaveUserWithLegacy:@"300000"], 300000);
    // The user then lowers the bitrate; later starts must not bring 300 or 200 Mbps back
    XCTAssertEqual([self migrateWithCurrentBitrate:50000], 0);

    // Nor does choosing PyroWave later count as an old PyroWave setup
    [_defaults removePersistentDomainForName:_suiteName];
    [self choosePyroWave:NO];
    XCTAssertEqual([self migrateWithCurrentBitrate:20000], 0);
    [self choosePyroWave:YES];
    XCTAssertEqual([self migrateWithCurrentBitrate:250000], 0);
}

#pragma mark - PyroWave calibration bitrate

- (void) testCalibrationBitrate {
    TemporarySettings* settings = [[TemporarySettings alloc] init];
    settings.preferredCodec = CODEC_PREF_PYROWAVE;
    settings.bitrate = @300000;
    XCTAssertEqual([settings pyroWaveCalibrationBitrateKbps], 300000);
    settings.bitrate = @1000;
    XCTAssertEqual([settings pyroWaveCalibrationBitrateKbps], 5000);
    settings.bitrate = @9000000;
    XCTAssertEqual([settings pyroWaveCalibrationBitrateKbps], 3000000);
    // Sized for another codec: calibrate at the 200 Mbps PyroWave needs
    settings.preferredCodec = CODEC_PREF_AUTO;
    settings.bitrate = @20000;
    XCTAssertEqual([settings pyroWaveCalibrationBitrateKbps], 200000);
}

#if TARGET_OS_TV
#pragma mark - tvOS Settings app Bitrate list

- (NSArray*) tvPreferences {
    NSString* bundle = [[NSBundle mainBundle] pathForResource:@"Settings" ofType:@"bundle"];
    XCTAssertNotNil(bundle, @"Settings.bundle missing from the test host");
    NSDictionary* root = [NSDictionary dictionaryWithContentsOfFile:[bundle stringByAppendingPathComponent:@"Root.plist"]];
    return root[@"PreferenceSpecifiers"];
}

- (NSDictionary*) tvBitrateSpecifier {
    for (NSDictionary* specifier in [self tvPreferences]) {
        if ([@"bitrate" isEqual:specifier[@"Key"]]) {
            return specifier;
        }
    }
    XCTFail(@"no bitrate specifier in Root.plist");
    return nil;
}

- (void) testTvBitrateListUsesTheSliderNotches {
    NSArray<NSNumber*>* list = [TemporarySettings tvBitrateListFromPreferences:[self tvPreferences]];
    NSArray<NSNumber*>* stock = table(NO);
    NSArray<NSNumber*>* pyroWave = table(YES);
    XCTAssertGreaterThan(list.count, (NSUInteger)0);
    for (NSUInteger i = 0; i < list.count; i++) {
        if (i > 0) {
            XCTAssertLessThan(list[i - 1].intValue, list[i].intValue);
        }
        XCTAssertTrue([stock containsObject:list[i]] || [pyroWave containsObject:list[i]], @"%@ is not a notch", list[i]);
    }
    XCTAssertEqualObjects(list.firstObject, @500);
    XCTAssertEqualObjects(list.lastObject, @(PYROWAVE_BITRATE_MAX_KBPS));
    // Above 500 Mbps the list has every notch (owner decision 10: no client-side cap)
    NSPredicate* above500 = [NSPredicate predicateWithFormat:@"intValue >= 500000"];
    XCTAssertEqualObjects([list filteredArrayUsingPredicate:above500], [pyroWave filteredArrayUsingPredicate:above500]);

    // Titles say the value; only the PyroWave-only entries say so
    NSDictionary* specifier = [self tvBitrateSpecifier];
    NSArray<NSString*>* titles = specifier[@"Titles"];
    XCTAssertEqual(titles.count, list.count);
    for (NSUInteger i = 0; i < MIN(titles.count, list.count); i++) {
        NSString* expected = [NSString stringWithFormat:@"%g Mbps%@", list[i].intValue / 1000.0,
                              list[i].intValue > STOCK_BITRATE_MAX_KBPS ? @" (PyroWave)" : @""];
        XCTAssertEqualObjects(titles[i], expected);
    }
    XCTAssertTrue([list containsObject:@([specifier[@"DefaultValue"] intValue])]);
}

- (NSInteger) tvFlip:(NSInteger)bitrate pyroWave:(BOOL)pyroWave width:(NSInteger)width height:(NSInteger)height {
    return [TemporarySettings tvBitrateAfterCodecChange:bitrate
                                         pyroWaveChosen:pyroWave
                                                  width:width
                                                 height:height
                                                    fps:60
                                            bitrateList:[TemporarySettings tvBitrateListFromPreferences:[self tvPreferences]]
                                               defaults:_defaults];
}

- (void) testTvFirstRunKeepsTheBitrate {
    XCTAssertEqual([self tvFlip:20000 pyroWave:NO width:1920 height:1080], 20000);
    XCTAssertNil([_defaults objectForKey:@"bitrate"]);
    XCTAssertFalse([_defaults boolForKey:@"pyroWaveLastChosen"]);
    XCTAssertNotNil([_defaults objectForKey:@"pyroWaveLastChosen"]);
    XCTAssertEqual([_defaults integerForKey:@"pyroWaveLastBitrate"], 20000);

    // A first run with PyroWave chosen keeps a high bitrate too
    [_defaults removePersistentDomainForName:_suiteName];
    XCTAssertEqual([self tvFlip:300000 pyroWave:YES width:1920 height:1080], 300000);
}

- (void) testTvChoosingPyroWaveRaisesTheBitrate {
    [self tvFlip:20000 pyroWave:NO width:1920 height:1080];
    // 1080p60 PyroWave default 285 Mbps: the list entry at or above it
    XCTAssertEqual([self tvFlip:20000 pyroWave:YES width:1920 height:1080], 300000);
    // Stored as the Settings app stores the list's values
    XCTAssertEqualObjects([_defaults objectForKey:@"bitrate"], @"300000");
    XCTAssertEqual([_defaults integerForKey:@"pyroWaveLastBitrate"], 300000);
    // Read again without a change: stays
    XCTAssertEqual([self tvFlip:300000 pyroWave:YES width:1920 height:1080], 300000);

    // 4K60 PyroWave default 365 Mbps -> 400 Mbps
    [_defaults removePersistentDomainForName:_suiteName];
    [self tvFlip:20000 pyroWave:NO width:3840 height:2160];
    XCTAssertEqual([self tvFlip:20000 pyroWave:YES width:3840 height:2160], 400000);
}

- (void) testTvChoosingPyroWaveFollowsYuv444AndHdr {
    [_defaults setBool:YES forKey:@"enableYUV444"];
    [_defaults setBool:YES forKey:@"enableHdr"];
    [self tvFlip:20000 pyroWave:NO width:1920 height:1080];
    NSInteger expected = [TemporarySettings defaultPyroWaveBitrateForWidth:1920 height:1080 fps:60 yuv444:YES hdr:YES];
    XCTAssertGreaterThan(expected, 285000);
    NSInteger adjusted = [self tvFlip:20000 pyroWave:YES width:1920 height:1080];
    XCTAssertGreaterThanOrEqual(adjusted, expected);
    XCTAssertLessThan(adjusted, expected + 100000);
}

- (void) testTvChoosingPyroWaveKeepsAHigherBitrate {
    [self tvFlip:300000 pyroWave:NO width:1920 height:1080];
    XCTAssertEqual([self tvFlip:300000 pyroWave:YES width:1920 height:1080], 300000);
}

- (void) testTvLeavingPyroWaveSetsTheStockDefault {
    [self tvFlip:200000 pyroWave:YES width:1920 height:1080];
    // 1080p60: 20 Mbps
    XCTAssertEqual([self tvFlip:200000 pyroWave:NO width:1920 height:1080], 20000);
    XCTAssertEqualObjects([_defaults objectForKey:@"bitrate"], @"20000");

    // 1440p60: 40 Mbps is not in the list, the entry below it is
    [_defaults removePersistentDomainForName:_suiteName];
    [self tvFlip:200000 pyroWave:YES width:2560 height:1440];
    XCTAssertEqual([self tvFlip:200000 pyroWave:NO width:2560 height:1440], 25000);

    // 4K60: 80 Mbps
    [_defaults removePersistentDomainForName:_suiteName];
    [self tvFlip:200000 pyroWave:YES width:3840 height:2160];
    XCTAssertEqual([self tvFlip:200000 pyroWave:NO width:3840 height:2160], 80000);
}

- (void) testTvBitrateChosenInTheSameVisitIsKept {
    [self tvFlip:200000 pyroWave:YES width:1920 height:1080];
    // The user left PyroWave and also picked 500 Mbps
    XCTAssertEqual([self tvFlip:500000 pyroWave:NO width:1920 height:1080], 500000);
    XCTAssertNil([_defaults objectForKey:@"bitrate"]);
    XCTAssertEqual([_defaults integerForKey:@"pyroWaveLastBitrate"], 500000);
}

- (void) testTvPyroWaveMinimum {
    [self tvFlip:20000 pyroWave:YES width:1920 height:1080];
    // Below PyroWave's 5 Mbps minimum while it stays chosen
    XCTAssertEqual([self tvFlip:1000 pyroWave:YES width:1920 height:1080], 5000);
    XCTAssertEqualObjects([_defaults objectForKey:@"bitrate"], @"5000");
}

- (void) testTvEmptyListFallsBackToTheStockDefault {
    [_defaults setBool:YES forKey:@"pyroWaveLastChosen"];
    [_defaults setInteger:200000 forKey:@"pyroWaveLastBitrate"];
    NSInteger adjusted = [TemporarySettings tvBitrateAfterCodecChange:200000 pyroWaveChosen:NO width:1920 height:1080 fps:60
                                                          bitrateList:@[] defaults:_defaults];
    XCTAssertEqual(adjusted, 20000);
}
#endif

@end
