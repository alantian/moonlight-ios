//
//  MoonlightTVUITests.m
//  MoonlightTVUITests
//
//  Apple TV smoke test on the Simulator, without a streaming host, driven with the Siri Remote
//  (XCUIRemote): the main screen comes up with its Settings button and "Add Host Manually" tile,
//  focus reaches the tile, Select opens the add-host dialog and Menu closes it. (Settings opens
//  the system Settings app on tvOS, so it is only checked to be there.) Waits on UI state,
//  never on fixed delays.
//

#import <XCTest/XCTest.h>

@interface MoonlightTVUITests : XCTestCase
@end

@implementation MoonlightTVUITests

static const NSTimeInterval kLaunchTimeout = 60;
static const NSTimeInterval kTimeout = 15;

- (void) setUp {
    [super setUp];
    self.continueAfterFailure = NO;
}

- (void) waitFor:(XCUIElement*)element predicate:(NSString*)format {
    XCTNSPredicateExpectation* expectation =
        [[XCTNSPredicateExpectation alloc] initWithPredicate:[NSPredicate predicateWithFormat:format] object:element];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[expectation] timeout:kTimeout], XCTWaiterResultCompleted,
                   @"%@ never became %@", element, format);
}

- (void) testMainScreenAndAddHostWithRemote {
    XCUIApplication* app = [[XCUIApplication alloc] init];
    [app launch];

    XCUIElement* addHost = app.buttons[@"addHostButton"];
    XCTAssertTrue([addHost waitForExistenceWithTimeout:kLaunchTimeout], @"no Add Host Manually tile:\n%@", app.debugDescription);
    XCTAssertTrue([app.buttons[@"settingsButton"] waitForExistenceWithTimeout:kTimeout]);

    // Move the focus to the tile: it is the only item below the navigation bar
    XCUIRemote* remote = [XCUIRemote sharedRemote];
    XCUIRemoteButton moves[] = { XCUIRemoteButtonDown, XCUIRemoteButtonRight, XCUIRemoteButtonDown, XCUIRemoteButtonLeft };
    for (int i = 0; i < 8 && !addHost.hasFocus; i++) {
        [remote pressButton:moves[i % 4]];
    }
    XCTAssertTrue(addHost.hasFocus, @"focus never reached the Add Host Manually tile:\n%@", app.debugDescription);

    [remote pressButton:XCUIRemoteButtonSelect];
    XCUIElement* alert = app.alerts[@"Add Host Manually"];
    XCTAssertTrue([alert waitForExistenceWithTimeout:kTimeout]);
    XCTAssertTrue(alert.buttons[@"Cancel"].exists);

    [remote pressButton:XCUIRemoteButtonMenu];
    [self waitFor:alert predicate:@"exists == false"];
    XCTAssertEqual(app.state, XCUIApplicationStateRunningForeground);
}

@end
