// "Calibrate PyroWave Link" host action (iOS, iPadOS and tvOS host long-press menu).

#import <UIKit/UIKit.h>

@class TemporaryHost;

@interface PyroWaveCalibrationAlert : NSObject

// Explains the test, then runs PyroWaveLinkCalibrator with the frame rate and
// PyroWave bitrate from Settings, showing progress and the result.
+ (void) presentForHost:(TemporaryHost*)host from:(UIViewController*)presenter;

@end
