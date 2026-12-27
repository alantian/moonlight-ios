//
//  CapabilityVectorsTests.m
//  MoonlightTests
//
//  Runs the shared host-capability vectors (moonlight-common-c tests/vectors/capability, rules
//  in the workspace's docs/capability-spec.md) through ServerInfoResponse populateHost: and
//  TemporaryApp hostControl, and compares the gating decisions with each vector's .expect file.
//  Moonlight Qt (capabilityselftest.cpp) and Android (CapabilityVectorsTest.java) check the same
//  files, so the clients stay on one set of rules. The vectors are copied into this test bundle
//  as the "capability" folder (folder reference to the submodule's directory).
//

#import <XCTest/XCTest.h>

#import "HttpManager.h"
#import "Logger.h"
#import "ServerInfoResponse.h"
#import "TemporaryApp.h"
#import "TemporaryHost.h"

static NSString* const kClient = @"ios";

@interface CapabilityVectorsTests : XCTestCase
@end

@implementation CapabilityVectorsTests

- (void)testLaunchExtensionsSurviveQueryEncoding {
    HttpManager* http = [[HttpManager alloc] initWithAddress:@"192.0.2.1:47989" httpsPort:47984 serverCert:[NSData data]];
    StreamConfiguration* config = [[StreamConfiguration alloc] init];
    config.appID = @"1";
    config.riKey = [NSMutableData dataWithLength:16];
    config.width = 1920;
    config.height = 1080;
    config.frameRate = 60;
    config.clientName = @"A&B + C";
    config.virtualDisplayRequest = VirtualDisplayRequestOn;
    config.virtualDisplayScale = 150;
    config.clientVrrRequested = YES;
    config.playStationGamepadMask = 3;
    for (NSString* verb in @[@"launch", @"resume"]) {
        NSURLRequest* request = [http newLaunchOrResumeRequest:verb config:config];
        NSURLComponents* url = [NSURLComponents componentsWithURL:request.URL resolvingAgainstBaseURL:NO];
        NSMutableDictionary* args = [NSMutableDictionary dictionary];
        for (NSURLQueryItem* item in url.queryItems) {
            args[item.name] = item.value;
        }
        XCTAssertEqualObjects(args[@"appid"], @"1");
        XCTAssertEqualObjects(args[@"mode"], @"1920x1080x60");
        XCTAssertEqualObjects(args[@"clientName"], config.clientName);
        XCTAssertEqualObjects(args[@"virtualDisplay"], @"1");
        XCTAssertEqualObjects(args[@"scaleFactor"], @"150");
        XCTAssertEqualObjects(args[@"clientVrrRequested"], @"1");
        XCTAssertEqualObjects(args[@"psmap"], @"3");
    }
}

- (void)testSleepTokenRedaction {
    for (NSString* record in @[@"<SleepToken>TEST_SECRET</SleepToken>", @"<SleepToken>TEST_SECRET",
                               @"Parsed XML data: {\n    SleepToken = \"TEST_SECRET\";\n}"]) {
        XCTAssertFalse([LogRedactLive(record) containsString:@"TEST_SECRET"]);
        XCTAssertFalse([LogRedactForExport(record) containsString:@"TEST_SECRET"]);
    }
}

- (NSURL*) root {
    NSURL* root = [[NSBundle bundleForClass:[self class]] URLForResource:@"capability" withExtension:nil];
    XCTAssertNotNil(root, @"capability vectors missing from the test bundle (is the moonlight-common-c submodule checked out?)");
    return root;
}

- (NSString*) read:(NSString*)relativePath {
    NSURL* url = [[self root] URLByAppendingPathComponent:relativePath];
    NSError* error = nil;
    NSString* text = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:&error];
    XCTAssertNotNil(text, @"cannot read %@: %@", relativePath, error);
    return text ?: @"";
}

- (NSArray<NSString*>*) manifest {
    NSMutableArray<NSString*>* entries = [NSMutableArray array];
    for (NSString* rawLine in [[self read:@"MANIFEST"] componentsSeparatedByString:@"\n"]) {
        NSString* line = [rawLine stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (line.length > 0 && ![line hasPrefix:@"#"]) {
            [entries addObject:line];
        }
    }
    XCTAssertGreaterThan(entries.count, (NSUInteger)0, @"empty MANIFEST");
    return entries;
}

// key=value lines; key@ios=value overrides key for this client (README.md "`.expect` format")
- (NSDictionary<NSString*, NSString*>*) expect:(NSString*)relativePath {
    NSMutableDictionary<NSString*, NSString*>* values = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString*, NSString*>* overrides = [NSMutableDictionary dictionary];
    for (NSString* rawLine in [[self read:relativePath] componentsSeparatedByString:@"\n"]) {
        NSString* line = [rawLine stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSRange eq = [line rangeOfString:@"="];
        if (line.length == 0 || [line hasPrefix:@"#"] || eq.location == NSNotFound) {
            continue;
        }
        NSString* key = [[line substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString* value = [[line substringFromIndex:eq.location + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSRange at = [key rangeOfString:@"@"];
        if (at.location == NSNotFound) {
            values[key] = value;
        }
        else if ([[key substringFromIndex:at.location + 1] isEqualToString:kClient]) {
            overrides[[key substringToIndex:at.location]] = value;
        }
    }
    [values addEntriesFromDictionary:overrides];
    return values;
}

static void check(NSMutableArray<NSString*>* failures, NSString* vector, NSDictionary<NSString*, NSString*>* expect,
                  NSString* key, NSString* actual)
{
    NSString* expected = expect[key];
    if (expected == nil) {
        [failures addObject:[NSString stringWithFormat:@"%@: no expectation for %@", vector, key]];
    }
    else if (![expected isEqualToString:actual]) {
        [failures addObject:[NSString stringWithFormat:@"%@: %@ expected '%@', got '%@'", vector, key, expected, actual]];
    }
}

static NSString* flag(BOOL value)
{
    return value ? @"1" : @"0";
}

- (void) testServerInfoVectors {
    NSMutableArray<NSString*>* failures = [NSMutableArray array];
    int vectors = 0;
    for (NSString* entry in [self manifest]) {
        if (![entry hasPrefix:@"serverinfo/"]) {
            continue;
        }
        vectors++;
        NSData* xml = [[self read:[entry stringByAppendingString:@".xml"]] dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary<NSString*, NSString*>* expect = [self expect:[entry stringByAppendingString:@".expect"]];

        ServerInfoResponse* response = [[ServerInfoResponse alloc] init];
        [response populateWithData:xml];
        XCTAssertTrue([response isStatusOk], @"%@", entry);
        TemporaryHost* host = [[TemporaryHost alloc] init];
        [response populateHost:host];

        check(failures, entry, expect, @"paired", flag(host.pairState == PairStatePaired));
        check(failures, entry, expect, @"gfe", flag(host.isNvidiaServerSoftware));
        check(failures, entry, expect, @"scm", [NSString stringWithFormat:@"%d", host.serverCodecModeSupport]);
        check(failures, entry, expect, @"pyrowave.advertised", flag(host.pyroWaveAdvertised));
        check(failures, entry, expect, @"pyrowave.calibration", flag(host.pyroWaveCalibrationSupported));
        check(failures, entry, expect, @"virtual_display.capable", flag(host.virtualDisplayCapable));
        check(failures, entry, expect, @"virtual_display.driver_ready", flag(host.virtualDisplayDriverReady));
        check(failures, entry, expect, @"virtual_display.hdr", flag(host.virtualDisplayHdrCapable));
        check(failures, entry, expect, @"sleep", flag(host.canSleep));
        check(failures, entry, expect, @"hardware_metrics", flag([response hardwareMetricsSupported]));
        check(failures, entry, expect, @"frame_limiter", [response frameLimiterDescription] ?: @"");
        check(failures, entry, expect, @"host_platform", host.hostPlatform ?: @"");
        // populateHost: and the pre-launch check (StreamManager) use the same PyroWave rule
        XCTAssertEqual([response isPyroWaveAdvertised], host.pyroWaveAdvertised, @"%@", entry);
    }
    XCTAssertGreaterThan(vectors, 0, @"no serverinfo vectors in MANIFEST");
    XCTAssertEqual(failures.count, (NSUInteger)0, @"capability vector mismatches:\n%@", [failures componentsJoinedByString:@"\n"]);
}

- (void) testHostControlVectors {
    XCTAssertTrue([[self manifest] containsObject:@"apps/host-controls"], @"apps/host-controls missing from MANIFEST");
    NSDictionary<NSString*, NSString*>* expect = [self expect:@"apps/host-controls.expect"];
    XCTAssertGreaterThan(expect.count, (NSUInteger)0, @"no host-control vectors");
    NSMutableArray<NSString*>* failures = [NSMutableArray array];
    for (NSString* uuid in expect) {
        TemporaryApp* app = [[TemporaryApp alloc] init];
        app.uuid = uuid;
        check(failures, @"apps/host-controls", expect, uuid, [NSString stringWithFormat:@"%d", (int)[app hostControl]]);
    }
    XCTAssertEqual(failures.count, (NSUInteger)0, @"host-control mismatches:\n%@", [failures componentsJoinedByString:@"\n"]);
}

- (void) testHostActionsAndLabels {
    TemporaryApp* app = [[TemporaryApp alloc] init];
    app.name = @"  Remote Input";
    // Disconnect Monitor/Input and Terminate are host actions (HTTP 410 + message, no stream)
    NSDictionary<NSNumber*, NSString*>* labels = @{
        @1: @"Resume session", @2: @"Disconnect monitor", @3: @"Disconnect input", @4: @"Terminate stream",
        @5: @"Join as extra monitor", @6: @"Join as input only",
    };
    for (int control = 1; control <= 6; control++) {
        app.uuid = [NSString stringWithFormat:@"9a1c5a25-58fe-40e0-b9aa-7d3f0000000%d", control];
        XCTAssertEqual([app isHostAction], control >= 2 && control <= 4, @"control %d", control);
        XCTAssertEqualObjects([app displayName], labels[@(control)], @"control %d", control);
    }
    app.uuid = @"9a1c5a25-58fe-40e0-b9aa-7d3f00000007";
    app.name = @"  Cyberpunk 2077 ";
    XCTAssertEqualObjects([app displayName], @"Join Cyberpunk 2077");
    // A normal app keeps its name
    app.uuid = @"00000000-0000-4000-8000-000000000005";
    XCTAssertEqualObjects([app displayName], @"  Cyberpunk 2077 ");
    XCTAssertFalse([app isHostAction]);
}

@end
