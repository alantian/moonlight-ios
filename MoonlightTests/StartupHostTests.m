#import <XCTest/XCTest.h>
#import "TemporaryHost.h"

@interface StartupHostTests : XCTestCase
@end

@implementation StartupHostTests

- (void)testDiscoveryMustConfirmTheLastPairedHost {
    TemporaryHost* host = [[TemporaryHost alloc] init];
    host.serverId = @"spki-test";
    host.serverCert = [NSData dataWithBytes:"cert" length:4];
    host.pairState = PairStatePaired;
    host.activeAddress = @"192.0.2.1:47989";
    BOOL pending = NO;
    XCTAssertNil([TemporaryHost startupHostIn:@[host] serverId:@"spki-test" pending:&pending]);
    XCTAssertTrue(pending);
    host.state = StateOffline;
    XCTAssertNil([TemporaryHost startupHostIn:@[host] serverId:@"spki-test" pending:&pending]);
    XCTAssertFalse(pending);
    host.state = StateOnline;
    XCTAssertEqual([TemporaryHost startupHostIn:@[host] serverId:@"spki-test" pending:&pending], host);
    XCTAssertFalse(pending);
    host.pairState = PairStateUnpaired;
    XCTAssertNil([TemporaryHost startupHostIn:@[host] serverId:@"spki-test" pending:&pending]);
    host.pairState = PairStatePaired;
    host.serverCert = nil;
    XCTAssertNil([TemporaryHost startupHostIn:@[host] serverId:@"spki-test" pending:&pending]);
}

- (void)testOnlyTheExactStableIdentityMayOpen {
    TemporaryHost* host = [[TemporaryHost alloc] init];
    host.name = @"Desktop";
    host.uuid = @"legacy";
    host.serverId = @"ca-test";
    host.activeAddress = @"pc.example.com:47989";
    host.pairState = PairStatePaired;
    host.state = StateOnline;
    BOOL pending = NO;
    XCTAssertEqual([TemporaryHost startupHostIn:@[host] serverId:@"ca-test" pending:&pending], host);
    for (NSString* key in @[@"", @"legacy", @"Desktop", @"other"]) {
        XCTAssertNil([TemporaryHost startupHostIn:@[host] serverId:key pending:&pending]);
        XCTAssertFalse(pending);
    }
    TemporaryHost* duplicate = [[TemporaryHost alloc] init];
    duplicate.serverId = host.serverId;
    NSArray* ambiguous = @[host, duplicate];
    XCTAssertNil([TemporaryHost startupHostIn:ambiguous serverId:@"ca-test" pending:&pending]);
    XCTAssertFalse(pending);
}

@end
