//
//  MoonlightUITests.m
//  MoonlightUITests
//
//  iPhone/iPad smoke test on the Simulator, without a streaming host: the main screen comes up
//  with its Settings button and "Add Host Manually" tile, the add-host dialog opens and closes,
//  and the Settings pane shows its labels. Waits on UI state, never on fixed delays.
//

#import <XCTest/XCTest.h>

@interface MoonlightUITests : XCTestCase
@end

@implementation MoonlightUITests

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

- (void) testMainScreenAddHostAndSettings {
    XCUIApplication* app = [[XCUIApplication alloc] init];
    [app launch];

    // Main screen
    XCUIElement* addHost = app.buttons[@"addHostButton"];
    XCTAssertTrue([addHost waitForExistenceWithTimeout:kLaunchTimeout], @"no Add Host Manually tile:\n%@", app.debugDescription);
    XCUIElement* settings = app.buttons[@"settingsButton"];
    XCTAssertTrue([settings waitForExistenceWithTimeout:kTimeout]);
    XCTAssertEqualObjects(settings.label, @"Settings");

    // Add Host Manually dialog
    [self waitFor:addHost predicate:@"hittable == true"];
    [addHost tap];
    XCUIElement* alert = app.alerts[@"Add Host Manually"];
    XCTAssertTrue([alert waitForExistenceWithTimeout:kTimeout]);
    XCTAssertTrue(alert.textFields.firstMatch.exists);
    XCTAssertTrue(alert.buttons[@"OK"].exists);
    [alert.buttons[@"Cancel"] tap];
    [self waitFor:alert predicate:@"exists == false"];

    // Settings pane (slides in from the left)
    [settings tap];
    for (NSString* label in @[@"Resolution", @"Frame Rate", @"Preferred Codec", @"Open last PC on startup"]) {
        XCUIElement* text = app.staticTexts[label];
        XCTAssertTrue([text waitForExistenceWithTimeout:kTimeout], @"no '%@' in Settings", label);
    }
    [self waitFor:app.staticTexts[@"Resolution"] predicate:@"hittable == true"];
    XCTAssertTrue([app.staticTexts matchingPredicate:[NSPredicate predicateWithFormat:@"label BEGINSWITH 'Bitrate: '"]].firstMatch.exists);
}

@end
