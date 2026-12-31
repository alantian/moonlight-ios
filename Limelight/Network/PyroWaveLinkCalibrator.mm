// Ported from the network step of Nonary Moonlight Qt
// app/streaming/video/pyrowave/pyrowavecalibrator.cpp (GPLv3). The Qt decoder
// sweep is not ported; the bitrate is the user's PyroWave bitrate setting.
#import "PyroWaveLinkCalibrator.h"
#import "PyroWaveUdpProbe.h"
#import "HttpManager.h"
#import "ServerInfoResponse.h"
#import "TemporaryHost.h"
#import "Utils.h"

#import <Network/Network.h>

#include "pyrowavecalibrationpolicy.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <memory>
#include <stdexcept>

int PyroWaveDefaultWireKbps(int width, int height, int fps, BOOL yuv444, BOOL hdr)
{
    if (width <= 0 || height <= 0 || fps <= 0) return 0;
    return PyroWaveCalibration::defaultWireKbps(width, height, fps, yuv444, hdr);
}

static NSString* const kCalibrationsKey = @"pyroWaveLinkCalibrations";
static std::atomic<bool> calibrationRunning { false };

namespace {
int roundUpKbps(double kbps)
{
    return int(std::ceil(kbps / PyroWaveLink::minimumKbps)) * PyroWaveLink::minimumKbps;
}

// Same wired-path hint the stream sends as pyrowaveLinkMbps (see Connection.m):
// iOS cannot read the link speed, so a wired path counts as 1 Gbps.
int wiredLinkMbps(NSString* host, unsigned short port)
{
    nw_endpoint_t endpoint = nw_endpoint_create_host(host.UTF8String, [NSString stringWithFormat:@"%u", port].UTF8String);
    nw_parameters_t parameters = nw_parameters_create_secure_udp(NW_PARAMETERS_DISABLE_PROTOCOL,
                                                                  NW_PARAMETERS_DEFAULT_CONFIGURATION);
    nw_connection_t connection = nw_connection_create(endpoint, parameters);
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    __block int linkMbps = 0;
    __weak nw_connection_t weakConnection = connection;
    nw_connection_set_state_changed_handler(connection, ^(nw_connection_state_t state, nw_error_t error) {
        if (state == nw_connection_state_ready) {
            nw_connection_t activeConnection = weakConnection;
            nw_path_t path = activeConnection ? nw_connection_copy_current_path(activeConnection) : nil;
            if (path && nw_path_uses_interface_type(path, nw_interface_type_wired)) {
                linkMbps = 1000;
            }
        } else if (state != nw_connection_state_failed) {
            return;
        }
        dispatch_semaphore_signal(ready);
    });
    nw_connection_set_queue(connection, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    nw_connection_start(connection);
    const int result = dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC)) == 0
        ? linkMbps : 0;
    nw_connection_cancel(connection);
    return result;
}

[[noreturn]] void fail(NSString* message)
{
    throw std::runtime_error(message.UTF8String);
}
}

@implementation PyroWaveLinkCalibrator {
    TemporaryHost* _host;
    std::shared_ptr<std::atomic<bool>> _cancelled;
}

+ (NSDictionary*) calibrationForHost:(NSString*)hostUuid
{
    if (hostUuid.length == 0) return nil;
    NSDictionary* entry = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kCalibrationsKey][hostUuid];
    return [entry isKindOfClass:[NSDictionary class]] ? entry : nil;
}

+ (int) calibratedPaceMbpsForHost:(NSString*)hostUuid
{
    NSNumber* pace = [self calibrationForHost:hostUuid][@"paceMbps"];
    return [pace isKindOfClass:[NSNumber class]] ? MAX(0, pace.intValue) : 0;
}

+ (NSString*) calibrationSummaryForHost:(NSString*)hostUuid
{
    NSDictionary* entry = [self calibrationForHost:hostUuid];
    if ([self calibratedPaceMbpsForHost:hostUuid] == 0) return nil;
    NSDate* date = entry[@"date"];
    NSString* when = [date isKindOfClass:[NSDate class]] ?
        [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle] : @"unknown date";
    return [NSString stringWithFormat:@"Calibrated frame pace %d Mbps%@ (budget %d Mbps at %d FPS, %@).",
            [entry[@"paceMbps"] intValue], [entry[@"qualified"] boolValue] ? @"" : @" (best available)",
            [entry[@"budgetKbps"] intValue] / 1000, [entry[@"fps"] intValue], when];
}

+ (void) forgetCalibrationForHost:(NSString*)hostUuid
{
    if (hostUuid.length == 0) return;
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary* all = [[defaults dictionaryForKey:kCalibrationsKey] mutableCopy];
    [all removeObjectForKey:hostUuid];
    [defaults setObject:all ?: @{} forKey:kCalibrationsKey];
}

+ (void) saveCalibration:(NSDictionary*)entry forHost:(NSString*)hostUuid
{
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary* all = [[defaults dictionaryForKey:kCalibrationsKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    all[hostUuid] = entry;
    [defaults setObject:all forKey:kCalibrationsKey];
}

- (instancetype) initWithHost:(TemporaryHost*)host
{
    self = [super init];
    _host = host;
    _cancelled = std::make_shared<std::atomic<bool>>(false);
    return self;
}

- (void) cancel
{
    _cancelled->store(true);
}

- (void) startWithFrameRate:(int)fps
                bitrateKbps:(int)bitrateKbps
                   progress:(void (^)(NSString*))progress
                 completion:(void (^)(BOOL, NSString*))completion
{
    void (^report)(NSString*) = ^(NSString* message) {
        dispatch_async(dispatch_get_main_queue(), ^{ progress(message); });
    };
    if (calibrationRunning.exchange(true)) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, @"A PyroWave calibration is already running."); });
        return;
    }
    TemporaryHost* host = _host;
    NSString* hostUuid = host.uuid;
    NSString* hostName = host.name;
    NSString* hostAddress = [Utils addressPortStringToAddress:host.activeAddress];
    // Fall back to the default GameStream HTTPS port so wired-link detection still has an endpoint
    const unsigned short httpsPort = host.httpsPort ? host.httpsPort : 47984;
    auto cancelled = _cancelled;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL saved = NO;
        NSString* message;
        try {
            if (host.pairState != PairStatePaired || host.serverCert == nil || hostUuid.length == 0 || hostAddress.length == 0) {
                fail(@"Choose an idle, online, paired host with PyroWave calibration support.");
            }
            if (fps < 10 || fps > 240) fail(@"Choose a valid frame rate first.");
            HttpManager* http = [[HttpManager alloc] initWithHost:host];
            ServerInfoResponse* serverInfo = [[ServerInfoResponse alloc] init];
            [http executeRequestSynchronously:[HttpRequest requestForResponse:serverInfo withUrlRequest:[http newServerInfoRequest:false]]];
            if (![serverInfo isStatusOk]) {
                fail([NSString stringWithFormat:@"Could not reach %@: %@", hostName, serverInfo.statusMessage ?: @"no response"]);
            }
            // A running stream would compete with the probe and skew every measurement.
            NSString* hostState = [[serverInfo getStringTag:TAG_STATE] trim];
            NSString* currentGame = [[serverInfo getStringTag:TAG_CURRENT_GAME] trim];
            if ([hostState hasSuffix:@"_SERVER_BUSY"] && currentGame.length > 0 && ![currentGame isEqualToString:@"0"]) {
                fail(@"The host is busy. Finish the active stream before calibrating.");
            }
            // Never probe a host that does not explicitly offer every feature used here.
            if (![serverInfo isPyroWaveAdvertised]) fail(@"This host does not support PyroWave.");
            if (![[[serverInfo getStringTag:@"PyroWaveUdpProbeVersion"] trim] isEqualToString:@"1"] ||
                ![[[serverInfo getStringTag:@"PyroWaveWireBudgetVersion"] trim] isEqualToString:@"1"]) {
                fail(@"Update Vibeshine to support UDP loss testing and FEC-aware calibration.");
            }
            if (![[[serverInfo getStringTag:@"PyroWaveUdpProbeBurstVersion"] trim] isEqualToString:@"1"]) {
                fail(@"Update Vibeshine to support frame-shaped bandwidth tests before calibrating PyroWave.");
            }
            const bool udpHandshake = [[[serverInfo getStringTag:@"PyroWaveUdpHandshakeVersion"] trim] isEqualToString:@"1"];
            const int hostLinkMbps = MAX(0, [[serverInfo getStringTag:@"PyroWaveHostLinkMbps"] intValue]);
            const HostRoute route = [Utils routeToHost:hostAddress];
            const int packetSize = HostRoutePacketSize(route);
            const int localLinkMbps = route == HostRouteRemote ? 0 : wiredLinkMbps(hostAddress, httpsPort);
            int capKbps = PyroWaveLink::maximumKbps;
            if (hostLinkMbps > 0) capKbps = std::min(capKbps, std::min(hostLinkMbps, 3000) * 1000);
            if (localLinkMbps > 0) capKbps = std::min(capKbps, std::min(localLinkMbps, 3000) * 1000);
            // Adapt: Qt searches up to its quality targets' largest wire rate plus
            // the 5% confirmation margin. Here the target is the PyroWave bitrate
            // setting, which Vibeshine (PyroWaveWireBudgetVersion=1) treats as the
            // total wire budget.
            if (bitrateKbps > 0) capKbps = std::min(capKbps, std::max(PyroWaveLink::minimumKbps, roundUpKbps(bitrateKbps / 0.95)));

            const auto probeCapacity = [&](int kbps) {
                report([NSString stringWithFormat:@"Testing %d Mbps including FEC: measuring throughput, loss and delivery timing…", kbps / 1000]);
                const auto result = PyroWaveUdp::probe(http, hostAddress, kbps, packetSize, *cancelled, udpHandshake);
                Log(LOG_I, @"PyroWave UDP probe: %d kbps, sent %u/%u, received %u, loss %.3f%%, worst 100ms %.3f%%, "
                    "delay p99 %.2f ms, growth %.2f ms, host duration %.2f ms, receiver read delay p99 %.2f ms, "
                    "host send retries %u, host send error %d: capacity %s, timing %s (%s)",
                    kbps, result.sent, result.expected, result.received, result.lossPercent, result.worstWindowLossPercent,
                    result.delayP99Ms, result.delayGrowthMs, result.senderMs, result.receiverReadDelayP99Ms,
                    result.hostSendRetries, result.hostLastSendError,
                    result.capacityQualified() ? "pass" : "fail", result.stable() ? "pass" : "fail", result.failureReason());
                return result;
            };
            const auto link = PyroWaveLink::search(capKbps, capKbps, probeCapacity, [&] { return cancelled->load(); }, false);
            if (cancelled->load()) fail(@"Calibration stopped.");
            if (!link.capacityQualified()) {
                fail([NSString stringWithFormat:@"No usable PyroWave network budget: %s. Last test %d Mbps: received %u/%u packets, "
                      "loss %.3f%%, delivery variation p99 %.2f ms, delay growth %.2f ms, host duration %.2f ms.",
                      link.failureReason(), link.requestedKbps / 1000, link.received, link.expected, link.lossPercent,
                      link.delayP99Ms, link.delayGrowthMs, link.senderMs]);
            }

            // The capacity probe spreads load evenly, but the stream sends each
            // frame back-to-back. Send the budget as frames at this frame rate and
            // find the fastest pace passing whole-frame and tail loss checks.
            int paceLinkMbps = 0;
            for (int known : {hostLinkMbps, localLinkMbps}) {
                if (known > 0) paceLinkMbps = paceLinkMbps ? std::min(paceLinkMbps, known) : known;
            }
            paceLinkMbps = std::min(paceLinkMbps, 9999);
            if (paceLinkMbps <= 0) {
                fail([NSString stringWithFormat:@"Measured %d Mbps, but frame pacing cannot be calibrated because neither wired link speed is known "
                      "(the host reports no PyroWaveHostLinkMbps and this device is not on Ethernet).", link.requestedKbps / 1000]);
            }
            int budgetKbps = link.requestedKbps;
            if (bitrateKbps >= PyroWaveLink::minimumKbps) budgetKbps = std::min(budgetKbps, bitrateKbps);
            const int burstFps = std::clamp(fps, 10, 500);
            const auto pace = PyroWaveLink::searchPace(paceLinkMbps * 1000, budgetKbps / 4 * 5, [&](int paceKbps) {
                report([NSString stringWithFormat:@"Testing frame pacing at %d Mbps: sending %d Mbps as whole frames and measuring packet loss…",
                        paceKbps / 1000, budgetKbps / 1000]);
                const auto result = PyroWaveUdp::probe(http, hostAddress, budgetKbps, packetSize, *cancelled, udpHandshake,
                                                       burstFps, std::max(paceKbps, budgetKbps));
                Log(LOG_I, @"PyroWave pace probe: %d kbps as %d FPS frames paced at %d kbps: sent %u/%u, received %u, "
                    "loss %.3f%%, worst 100ms %.3f%%, damaged frames %u/%u, frames losing more than 10%% %.3f%%, "
                    "missing tails %.3f%%, worst frame loss %.3f%%, host duration %.2f ms: %s",
                    budgetKbps, burstFps, paceKbps, result.sent, result.expected, result.received, result.lossPercent,
                    result.worstWindowLossPercent, result.damagedFrames, result.frames, result.excessiveLossFramePercent(),
                    result.missingTailFramePercent(), result.worstFrameLossPercent, result.senderMs,
                    PyroWaveLink::paceQualified(result) ? "frame loss pass" : "frame loss fail");
                return result;
            }, [&] { return cancelled->load(); });
            if (cancelled->load()) fail(@"Calibration stopped.");
            if (!pace.paceKbps) fail(@"No usable frame pacing measurement completed. Test again.");
            Log(LOG_I, @"PyroWave frame pace: %d kbps (%s, loss %.3f%%), link %d Mbps", pace.paceKbps,
                pace.qualified ? "frame loss confirmed" : "best available; loss limits not met", pace.probe.lossPercent, paceLinkMbps);

            [PyroWaveLinkCalibrator saveCalibration:@{
                @"paceMbps": @(pace.paceKbps / 1000),
                @"qualified": @(pace.qualified),
                @"capacityKbps": @(link.requestedKbps),
                @"budgetKbps": @(budgetKbps),
                @"fps": @(burstFps),
                @"linkMbps": @(paceLinkMbps),
                @"date": [NSDate date],
            } forHost:hostUuid];
            saved = YES;
            message = [NSString stringWithFormat:@"%@ → this device: confirmed %d Mbps including FEC (capacity packet loss %.2f%%, worst 100 ms %.2f%%, delivery variation p99 %.1f ms).\n\n",
                       hostName, link.requestedKbps / 1000, link.lossPercent, link.worstWindowLossPercent, link.delayP99Ms];
            message = [message stringByAppendingFormat:pace.qualified ?
                       @"Frame pacing: %d Mbps confirmed on this %d Mbps path. Packet loss %.2f%%; frames losing more than 10%%: %.2f%%; missing frame tails: %.2f%%; worst frame loss: %.2f%%." :
                       @"Warning: no tested packet speed met all loss limits. Best available: %d Mbps on this %d Mbps path. Packet loss %.2f%%; frames losing more than 10%%: %.2f%%; missing frame tails: %.2f%%; worst frame loss: %.2f%%. Visible damage may remain.",
                       pace.paceKbps / 1000, paceLinkMbps, pace.probe.lossPercent, pace.probe.excessiveLossFramePercent(),
                       pace.probe.missingTailFramePercent(), pace.probe.worstFrameLossPercent];
            if (bitrateKbps > link.requestedKbps) {
                message = [message stringByAppendingFormat:@"\n\nThe PyroWave bitrate setting (%d Mbps) is above the confirmed budget; lower it to %d Mbps or less.",
                           bitrateKbps / 1000, link.requestedKbps / 1000];
            }
            message = [message stringByAppendingString:@"\n\nPyroWave streams to this host now ask it to pace frames at this speed."];
        }
        catch (const std::exception& e) {
            message = cancelled->load() ? @"Calibration stopped." : (@(e.what()) ?: @"Calibration failed.");
        }
        calibrationRunning.store(false);
        dispatch_async(dispatch_get_main_queue(), ^{ completion(saved, message); });
    });
}

@end
