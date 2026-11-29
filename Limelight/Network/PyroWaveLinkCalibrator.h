// PyroWave link calibration (Vibeshine /pyrowave-udp-probe), the network step of
// Nonary Moonlight Qt's PyroWaveCalibrator: confirms a UDP budget for the selected
// PyroWave bitrate, then finds the fastest frame pace that delivers whole frames
// without loss. The pace is remembered per host and sent as pyrowavePaceMbps.

#import <Foundation/Foundation.h>

@class TemporaryHost;

@interface PyroWaveLinkCalibrator : NSObject

// Calibrated frame pace for this host in Mbps, or 0 when it was never calibrated.
+ (int) calibratedPaceMbpsForHost:(NSString*)hostUuid;
// One-line description of the saved result, or nil.
+ (NSString*) calibrationSummaryForHost:(NSString*)hostUuid;
+ (void) forgetCalibrationForHost:(NSString*)hostUuid;

- (instancetype) initWithHost:(TemporaryHost*)host;

// Runs in the background (tens of seconds). Probes only a paired, idle host whose fresh
// serverinfo advertises PyroWave, PyroWaveUdpProbeVersion=1, PyroWaveWireBudgetVersion=1
// and (for the frame-pace step) PyroWaveUdpProbeBurstVersion=1. progress and completion run on the main queue;
// saved is YES when a pace was stored for the host.
- (void) startWithFrameRate:(int)fps
                bitrateKbps:(int)bitrateKbps
                   progress:(void (^)(NSString* message))progress
                 completion:(void (^)(BOOL saved, NSString* message))completion;
// Stops after the current 2-second transfer.
- (void) cancel;

@end
