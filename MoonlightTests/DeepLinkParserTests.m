//
//  DeepLinkParserTests.m
//  MoonlightTests
//
//  moonlight://stream host/app rules. The host vectors are the ones of the Android
//  (app/src/test/.../utils/DeepLinkParserTest.java) and Qt (tests/deeplink/tst_deeplinkparser.cpp)
//  clients: same rule, same results.
//

#import <XCTest/XCTest.h>

#import "DeepLinkParser.h"
#import "TemporaryHost.h"

@interface DeepLinkParserTests : XCTestCase
@end

@implementation DeepLinkParserTests

static NSString* repeat(NSString* s, NSUInteger n)
{
    return [@"" stringByPaddingToLength:s.length * n withString:s startingAtIndex:0];
}

static BOOL parse(NSString* link, NSString** host, NSString** app)
{
    NSString* error = nil;
    NSString* h = nil;
    NSString* a = nil;
    BOOL ok = [DeepLinkParser parseStreamLink:[NSURL URLWithString:link] host:&h app:&a error:&error];
    if (host != NULL) {
        *host = h;
    }
    if (app != NULL) {
        *app = a;
    }
    return ok;
}

- (void) valid:(NSString*)encodedHost decoded:(NSString*)decodedHost {
    NSString* link = [NSString stringWithFormat:@"moonlight://stream?host=%@&app=Desktop", encodedHost];
    NSString* host = nil;
    NSString* app = nil;
    XCTAssertTrue(parse(link, &host, &app), @"%@", encodedHost);
    XCTAssertEqualObjects(host, decodedHost, @"%@", encodedHost);
    XCTAssertEqualObjects(app, @"Desktop", @"%@", encodedHost);
}

- (void) invalid:(NSString*)encodedHost {
    NSString* link = [NSString stringWithFormat:@"moonlight://stream?host=%@&app=Desktop", encodedHost];
    XCTAssertFalse(parse(link, NULL, NULL), @"%@", encodedHost);
}

- (void) testAddressesAndUuidsStillWork {
    [self valid:@"192.168.1.5" decoded:@"192.168.1.5"];
    [self valid:@"%5Bfe80%3A%3A1%25eth0%5D" decoded:@"[fe80::1%eth0]"];
    [self valid:@"gaming-pc" decoded:@"gaming-pc"];
    [self valid:@"0123ABCD-4567-89ab-cdef-0123456789AB" decoded:@"0123ABCD-4567-89ab-cdef-0123456789AB"];
    NSString* longDns = [NSString stringWithFormat:@"%@.%@.example.com", repeat(@"a", 60), repeat(@"b", 60)];
    [self valid:longDns decoded:longDns]; // > 64 characters, but a DNS name
}

- (void) testPcNamesWithSpacesAndNonAscii {
    [self valid:@"Gaming%20PC" decoded:@"Gaming PC"];
    [self valid:@"B%C3%BCro" decoded:@"B\u00FCro"];
    [self valid:@"%E5%AE%A2%E5%BB%B3" decoded:@"\u5BA2\u5EF3"];
    [self valid:@"Tom's%20PC%20(2)" decoded:@"Tom's PC (2)"];
    [self valid:@"-leading-dash" decoded:@"-leading-dash"];
    [self valid:repeat(@"a", 64) decoded:repeat(@"a", 64)];
    [self valid:repeat(@"a", 65) decoded:repeat(@"a", 65)]; // DNS-name rule
}

- (void) testLengthCountsCodePoints {
    // U+1F3AE: 64 code points = 128 UTF-16 units
    [self valid:repeat(@"%F0%9F%8E%AE", 64) decoded:repeat(@"\U0001F3AE", 64)];
    [self invalid:repeat(@"%F0%9F%8E%AE", 65)];
    [self invalid:[repeat(@"a", 64) stringByAppendingString:@"%20"]];
}

- (void) testRejectedHosts {
    for (NSString* host in @[@"", @"Gaming%0APC", @"Gaming%09PC", @"Gaming%00PC", @"Gaming%7FPC",
                             @"a%2Fb", @"a%5Cb", @"a%3Fb", @"a%23b", @"user%40pc"]) {
        [self invalid:host];
    }
}

- (void) testRejectedInvisibleAndMultiLineHosts {
    // The host is echoed in error dialogs
    for (NSString* host in @[@"%20", @"%20%20%20",
                             @"Gaming%E2%80%A8PC",  // U+2028
                             @"Gaming%E2%80%A9PC",  // U+2029
                             @"Gaming%E2%80%AEPC",  // U+202E
                             @"Gaming%C2%85PC",     // U+0085
                             @"Gaming%E2%80%8BPC",  // U+200B
                             @"Gam%EF%BB%BFing",    // U+FEFF
                             // Invalid UTF-8
                             @"B%FCro", @"Gaming%C3PC",
                             @"Gaming%EF%BF%BDPC"]) { // U+FFFD
        [self invalid:host];
    }
}

- (void) testLeadingByteOrderMarkIsDropped {
    // Qt and Android reject a host that starts with U+FEFF. Foundation's percent-decoding drops a
    // leading BOM, so here the host is the plain name: nothing invisible reaches a dialog either.
    NSString* host = nil;
    if (parse(@"moonlight://stream?host=%EF%BB%BFGaming&app=Desktop", &host, NULL)) {
        XCTAssertEqualObjects(host, @"Gaming");
    }
}

- (void) testOnlyTheStreamActionIsAccepted {
    XCTAssertFalse(parse(@"moonlight://pair?host=Gaming%20PC&app=Desktop", NULL, NULL));
    XCTAssertFalse(parse(@"moonlight:stream?host=Gaming%20PC&app=Desktop", NULL, NULL));
    XCTAssertFalse(parse(@"moonlight://stream?host=Gaming%20PC", NULL, NULL));
    XCTAssertFalse(parse(@"moonlight://stream?app=Desktop", NULL, NULL));
    XCTAssertFalse(parse(@"https://stream?host=Gaming%20PC&app=Desktop", NULL, NULL));

    NSString* error = nil;
    NSString* host = nil;
    NSString* app = nil;
    XCTAssertFalse([DeepLinkParser parseStreamLink:nil host:&host app:&app error:&error]);
    XCTAssertTrue([error hasPrefix:@"Invalid moonlight:// link."]);
}

- (void) testSchemeAndActionAreCaseInsensitive {
    NSString* host = nil;
    NSString* app = nil;
    XCTAssertTrue(parse(@"MOONLIGHT://Stream?host=Gaming%20PC&app=Desktop", &host, &app));
    XCTAssertEqualObjects(host, @"Gaming PC");
}

- (void) testFirstItemWinsAndPlusStaysPlus {
    NSString* host = nil;
    NSString* app = nil;
    XCTAssertTrue(parse(@"moonlight://stream?host=pc1&app=A+B&host=pc2&app=C", &host, &app));
    XCTAssertEqualObjects(host, @"pc1");
    XCTAssertEqualObjects(app, @"A+B");
}

- (void) testAppNames {
    XCTAssertTrue([DeepLinkParser isValidAppName:@"Desktop"]);
    XCTAssertTrue([DeepLinkParser isValidAppName:@"Steam Big Picture"]);
    XCTAssertTrue([DeepLinkParser isValidAppName:@"\u30B2\u30FC\u30E0"]);
    XCTAssertTrue([DeepLinkParser isValidAppName:repeat(@"a", 256)]);
    XCTAssertFalse([DeepLinkParser isValidAppName:repeat(@"a", 257)]);
    XCTAssertFalse([DeepLinkParser isValidAppName:nil]);
    XCTAssertFalse([DeepLinkParser isValidAppName:@""]);
    XCTAssertFalse([DeepLinkParser isValidAppName:@"   "]);
    XCTAssertFalse([DeepLinkParser isValidAppName:@"Desk\ntop"]);
    XCTAssertFalse([DeepLinkParser isValidAppName:@"Desk\u2028top"]);
    XCTAssertFalse([DeepLinkParser isValidAppName:@"Desk\u202Etop"]);
}

#pragma mark - Paired-host matching

static TemporaryHost* makeHost(NSString* uuid, NSString* name, NSString* address, BOOL paired)
{
    TemporaryHost* host = [[TemporaryHost alloc] init];
    host.uuid = uuid;
    host.name = name;
    host.address = address;
    host.serverCert = paired ? [NSData dataWithBytes:"cert" length:4] : nil;
    return host;
}

- (void) testCaIdentityRequiresPairingAndDoesNotNeedAPin {
    TemporaryHost* host = makeHost(@"local-id", @"Gaming PC", @"pc.example.com", NO);
    host.serverId = @"ca-identity";
    XCTAssertEqualObjects([DeepLinkParser pairedHosts:@[host] matching:@"Gaming PC"], @[]);
    host.pairState = PairStatePaired;
    XCTAssertEqualObjects([DeepLinkParser pairedHosts:@[host] matching:@"ca-identity"], @[host]);
    XCTAssertEqualObjects([DeepLinkParser pairedHosts:@[host] matching:@"Gaming PC"], @[host]);
}

- (void) testMatchingPrefersUuidThenNameThenAddress {
    TemporaryHost* a = makeHost(@"0123ABCD-0000-0000-0000-00000000000A", @"Gaming PC", @"192.0.2.10:47989", YES);
    TemporaryHost* b = makeHost(@"0123ABCD-0000-0000-0000-00000000000B", @"192.0.2.10", @"192.0.2.20", YES);
    // A host named like another's UUID: the UUID wins
    TemporaryHost* c = makeHost(@"0123ABCD-0000-0000-0000-00000000000C", @"0123abcd-0000-0000-0000-00000000000a", nil, YES);
    NSArray* hosts = @[a, b, c];

    XCTAssertEqualObjects([DeepLinkParser pairedHosts:hosts matching:@"0123abcd-0000-0000-0000-00000000000a"], @[a]);
    XCTAssertEqualObjects([DeepLinkParser pairedHosts:hosts matching:@"gaming pc"], @[a]);
    // b's name beats a's address
    XCTAssertEqualObjects([DeepLinkParser pairedHosts:hosts matching:@"192.0.2.10"], @[b]);
    // Address with or without the port
    XCTAssertEqualObjects([DeepLinkParser pairedHosts:hosts matching:@"192.0.2.10:47989"], @[a]);
    XCTAssertEqualObjects([DeepLinkParser pairedHosts:hosts matching:@"192.0.2.20"], @[b]);
    XCTAssertEqualObjects([DeepLinkParser pairedHosts:hosts matching:@"Office PC"], @[]);
}

- (void) testNamesMatchNormalized {
    // Precomposed U+00FC in the link, "u" + U+0308 in the PC name (Qt and Android NFC-normalize)
    TemporaryHost* a = makeHost(@"0123ABCD-0000-0000-0000-00000000000A", @"Bu\u0308ro", nil, YES);
    XCTAssertEqualObjects([DeepLinkParser pairedHosts:@[a] matching:@"B\u00FCRO"], @[a]);
}

- (void) testUnpairedHostsAreNeverCandidates {
    TemporaryHost* unpaired = makeHost(@"0123ABCD-0000-0000-0000-00000000000D", @"Gaming PC", @"192.0.2.30", NO);
    TemporaryHost* noUuid = makeHost(@"", @"Gaming PC", @"192.0.2.31", YES);
    NSArray* hosts = @[unpaired, noUuid];
    XCTAssertEqualObjects([DeepLinkParser pairedHosts:hosts matching:@"Gaming PC"], @[]);
    XCTAssertEqualObjects([DeepLinkParser pairedHosts:hosts matching:@"192.0.2.30"], @[]);
}

- (void) testSameNameOnTwoPcsIsAmbiguous {
    TemporaryHost* a = makeHost(@"0123ABCD-0000-0000-0000-00000000000A", @"Gaming PC", nil, YES);
    TemporaryHost* b = makeHost(@"0123ABCD-0000-0000-0000-00000000000B", @"GAMING PC", nil, YES);
    // The same PC known twice (same UUID, other case) counts once
    TemporaryHost* a2 = makeHost(@"0123abcd-0000-0000-0000-00000000000a", @"Gaming PC", nil, YES);
    // (array literals outside the XCT macros: their commas would split the macro arguments)
    NSArray* twoPcs = @[a, b];
    NSArray* samePc = @[a, a2];
    XCTAssertEqual([DeepLinkParser pairedHosts:twoPcs matching:@"Gaming PC"].count, (NSUInteger)2);
    XCTAssertEqual([DeepLinkParser pairedHosts:samePc matching:@"Gaming PC"].count, (NSUInteger)1);
}

@end
