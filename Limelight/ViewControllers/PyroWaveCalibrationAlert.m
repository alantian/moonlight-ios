#import "PyroWaveCalibrationAlert.h"
#import "PyroWaveLinkCalibrator.h"
#import "DataManager.h"
#import "TemporaryHost.h"
#import "TemporarySettings.h"

@implementation PyroWaveCalibrationAlert

+ (void) presentForHost:(TemporaryHost*)host from:(UIViewController*)presenter
{
    TemporarySettings* settings = [[[DataManager alloc] init] getSettings];
    const int fps = settings.framerate.intValue;
    const int bitrateKbps = settings.bitrate.intValue; // the one bitrate setting (PyroWave uses it too)
    NSString* saved = [PyroWaveLinkCalibrator calibrationSummaryForHost:host.uuid];
    NSString* message = [NSString stringWithFormat:
        @"Measures UDP delivery from %@ to this device at your video bitrate (%d Mbps) and %d FPS, "
        "then finds the fastest frame pacing without packet loss. PyroWave streams to this host then ask it to pace frames at that speed.\n\n"
        "Takes about a minute and briefly uses the full link. End any stream on the host first.%@%@",
        host.name, bitrateKbps / 1000, fps, saved ? @"\n\n" : @"", saved ?: @""];
    UIAlertController* intro = [UIAlertController alertControllerWithTitle:@"Calibrate PyroWave Link"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [intro addAction:[UIAlertAction actionWithTitle:@"Start" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self runForHost:host fps:fps bitrateKbps:bitrateKbps from:presenter];
    }]];
    if (saved) {
        [intro addAction:[UIAlertAction actionWithTitle:@"Forget Calibration" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
            [PyroWaveLinkCalibrator forgetCalibrationForHost:host.uuid];
        }]];
    }
    [intro addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:intro animated:YES completion:nil];
}

+ (void) runForHost:(TemporaryHost*)host fps:(int)fps bitrateKbps:(int)bitrateKbps from:(UIViewController*)presenter
{
    PyroWaveLinkCalibrator* calibrator = [[PyroWaveLinkCalibrator alloc] initWithHost:host];
    UIAlertController* progress = [UIAlertController alertControllerWithTitle:@"Calibrating PyroWave Link"
                                                                      message:@"Checking host support…"
                                                               preferredStyle:UIAlertControllerStyleAlert];
    __block BOOL stopped = NO;
    [progress addAction:[UIAlertAction actionWithTitle:@"Stop" style:UIAlertActionStyleCancel handler:^(UIAlertAction* action) {
        stopped = YES;
        [calibrator cancel];
    }]];
    __weak UIAlertController* weakProgress = progress;
    // Start only once the progress alert is on screen: a fast failure would otherwise try to dismiss
    // it mid-presentation, UIKit ignores that, and the result would never be shown
    [presenter presentViewController:progress animated:YES completion:^{
    [calibrator startWithFrameRate:fps bitrateKbps:bitrateKbps progress:^(NSString* message) {
        weakProgress.message = message;
    } completion:^(BOOL saved, NSString* message) {
        void (^showResult)(void) = ^{
            UIAlertController* result = [UIAlertController alertControllerWithTitle:saved ? @"PyroWave Link Calibrated" : @"PyroWave Calibration"
                                                                            message:message
                                                                     preferredStyle:UIAlertControllerStyleAlert];
            [result addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [presenter presentViewController:result animated:YES completion:nil];
        };
        UIAlertController* shown = weakProgress;
        if (shown && shown.presentingViewController && !stopped) {
            [shown dismissViewControllerAnimated:YES completion:showResult];
        }
        else {
            showResult();
        }
    }];
    }];
}

@end
