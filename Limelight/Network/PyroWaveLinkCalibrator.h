// PyroWave link calibration (Vibeshine /pyrowave-udp-probe), the network step of
// Nonary Moonlight Qt's PyroWaveCalibrator: confirms a UDP budget for the selected
// PyroWave bitrate, then finds the fastest frame pace that delivers whole frames
// without loss. The pace is remembered per host and sent as pyrowavePaceMbps.

#import <Foundation/Foundation.h>

@class TemporaryHost;

#ifdef __cplusplus
extern "C" {
#endif
// The PyroWave default for a stream mode, as Moonlight Qt's automatic PyroWave bitrate: the codec
// author's image recommendation converted to the total wire budget (critical FEC, packet headers,
// audio and control) with the built-in transport defaults, from the shared moonlight-pyrowave core
// (PyroWaveCalibration::defaultWireKbps). 1080p60 4:2:0 SDR: 285000. 0 for an invalid mode.
int PyroWaveDefaultWireKbps(int width, int height, int fps, BOOL yuv444, BOOL hdr);
#ifdef __cplusplus
}
#endif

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
