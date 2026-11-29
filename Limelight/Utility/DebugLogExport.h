//
//  DebugLogExport.h
//  Moonlight
//
//  Settings > Debug logging > Export logs (ZIP), iPhone/iPad only (tvOS has no
//  share sheet). Same contents and redaction as our Qt client's export.
//

#import <UIKit/UIKit.h>

@interface DebugLogExport : NSObject

// Builds Moonlight-logs-<time>.zip (system-info.txt, the newest debug logs and
// this process's system log, all redacted) and presents the share sheet from
// sourceView. status is called on the main queue with a short result message.
+ (void) exportFromViewController:(UIViewController*)viewController
                       sourceView:(UIView*)sourceView
                           status:(void (^)(NSString* message))status;

@end
