//
//  HostRuntimeControl.m
//  Moonlight
//

#import "HostRuntimeControl.h"
#import "HttpManager.h"
#import "TemporaryHost.h"

#define MIN_RUNTIME_BITRATE_KBPS 500
// Vibeshine master (and older) clamp GET /bitrate at 500 Mbps. Canary (019f6add4)
// lifts that clamp; we only step above it once the host has shown it applies more.
#define LEGACY_MAX_RUNTIME_BITRATE_KBPS 500000
// Above the legacy cap: the stock-codec maximum of the bitrate setting (a host's int bps
// conversion overflows above ~2147 Mbps), or the host's own lower max
#define EXTENDED_MAX_RUNTIME_BITRATE_KBPS 2000000

typedef NS_ENUM(int, RuntimeSupport) {
    RuntimeSupportUnknown = 0,
    RuntimeSupportYes,
    RuntimeSupportNo,
};

// Hardware metrics: low poll rate, never faster than the host's interval_ms
#define METRICS_MIN_POLL_INTERVAL_SEC 2.0
#define METRICS_MAX_BACKOFF_SEC 30.0
// The host answers 409 until our video transport is running
#define METRICS_STARTUP_GRACE_SEC 15.0

@implementation HostRuntimeControl {
    NSString* _hostAddress;
    unsigned short _httpsPort;
    NSData* _serverCert;
    BOOL _isCaTrusted;
    dispatch_queue_t _queue;
    BOOL _stopped;
    BOOL _isNvidiaServerSoftware;
    
    // Runtime bitrate (main thread)
    BOOL _probeStarted;
    RuntimeSupport _runtimeBitrate;
    RuntimeSupport _uncapped; // host applies more than 500 Mbps
    int _currentBitrateKbps;
    int _requestedBitrateKbps;
    int _maxBitrateKbps;
    BOOL _bitrateInFlight;

    // Hardware metrics (main thread)
    BOOL _metricsEnabled;
    BOOL _metricsInFlight;
    CFTimeInterval _metricsStart;
    CFTimeInterval _metricsNextPoll;
    CFTimeInterval _metricsBackoff;
    NSString* _metricsText;
    
    // Static host info (frame limiter configuration)
    NSString* _hostInfoText;
}

- (id) initWithConfig:(StreamConfiguration*)config {
    self = [super init];
    _hostAddress = config.host;
    _httpsPort = config.httpsPort;
    _isCaTrusted = [TemporaryHost isCaTrustedServerId:config.serverId];
    _serverCert = _isCaTrusted ? nil : config.serverCert;
    _queue = dispatch_queue_create("HostRuntimeControl", DISPATCH_QUEUE_SERIAL);

    // GFE gets no requests at all; the runtime bitrate starts from the negotiated stream bitrate
    // (the PyroWave bitrate when PyroWave was negotiated, else the standard one), capped at
    // 500 Mbps until the host allows more
    _isNvidiaServerSoftware = config.isNvidiaServerSoftware;
    _currentBitrateKbps = _requestedBitrateKbps = [config negotiatedBitrate];
    _maxBitrateKbps = LEGACY_MAX_RUNTIME_BITRATE_KBPS;

    // A paired HTTPS channel uses a pin or a verified CA identity.
    _metricsEnabled = config.hostMetricsSupported && (_isCaTrusted || _serverCert != nil) && !_isNvidiaServerSoftware;
    _metricsStart = _metricsNextPoll = CACurrentMediaTime();
    _metricsBackoff = METRICS_MIN_POLL_INTERVAL_SEC;
    
    if (config.frameLimiterDescription.length > 0) {
        _hostInfoText = [NSString stringWithFormat:@"Host frame limiter: %@", config.frameLimiterDescription];
    }
    return self;
}

- (void) stop {
    _stopped = YES;
    _metricsEnabled = NO;
    _metricsText = nil;
}

- (HttpManager*) newHttpManager {
    return [[HttpManager alloc] initWithAddress:_hostAddress httpsPort:_httpsPort serverCert:_serverCert
                                       useTrueUid:!_isNvidiaServerSoftware preferHttps:_isCaTrusted];
}

// Runs 'request' on the private queue, then 'completion' on the main thread unless stopped
- (void) performRequest:(HttpRawResponse* (^)(HttpManager* hMan))request completion:(void (^)(HttpRawResponse* response))completion {
    __weak HostRuntimeControl* weakSelf = self;
    HttpManager* hMan = [self newHttpManager];
    dispatch_async(_queue, ^{
        HttpRawResponse* response = request(hMan);
        dispatch_async(dispatch_get_main_queue(), ^{
            HostRuntimeControl* strongSelf = weakSelf;
            if (strongSelf != nil && !strongSelf->_stopped) {
                completion(response);
            }
        });
    });
}

#pragma mark - Runtime bitrate

- (BOOL) runtimeBitrateSupported {
    return !_stopped && _runtimeBitrate == RuntimeSupportYes;
}

- (int) currentBitrateKbps {
    return _currentBitrateKbps;
}

- (int) maxBitrateKbps {
    return _maxBitrateKbps;
}

- (void) showToast:(NSString*)text {
    if (!_stopped && self.toastHandler != nil) {
        self.toastHandler(text);
    }
}

static NSString* formatMbps(int kbps) {
    return (kbps % 1000) != 0 ? [NSString stringWithFormat:@"%.1f", kbps / 1000.0] : [NSString stringWithFormat:@"%d", kbps / 1000];
}

- (void) start {
    // GFE has none of these endpoints, and nothing works without the paired channel
    if (_probeStarted || _stopped || _isNvidiaServerSoftware || (!_isCaTrusted && _serverCert == nil)) {
        return;
    }
    _probeStarted = YES;
    
    [self performRequest:^HttpRawResponse *(HttpManager *hMan) {
        return [hMan executeRawRequestSynchronously:[hMan newAbrCapabilitiesRequest]];
    } completion:^(HttpRawResponse *response) {
        [self handleCapabilitiesResponse:response];
    }];
}

- (void) handleCapabilitiesResponse:(HttpRawResponse*)response {
    // Stock Sunshine: 404 (or anything that isn't the JSON below) means unsupported
    id caps = response.httpStatus == 200 ? [response jsonObject] : nil;
    id features = [caps isKindOfClass:[NSDictionary class]] ? caps[@"features"] : nil;
    BOOL supported = [features isKindOfClass:[NSArray class]] && [(NSArray*)features containsObject:@"runtime_bitrate"];
    _runtimeBitrate = supported ? RuntimeSupportYes : RuntimeSupportNo;
    
    if (supported) {
        // Not sent by Vibeshine master or canary (as of 55001b69a); honoured if a host adds it
        id maxKbps = caps[@"max_bitrate_kbps"];
        if ([maxKbps isKindOfClass:[NSNumber class]] && [maxKbps doubleValue] > LEGACY_MAX_RUNTIME_BITRATE_KBPS) {
            _maxBitrateKbps = (int)MIN([maxKbps doubleValue], (double)EXTENDED_MAX_RUNTIME_BITRATE_KBPS);
            _uncapped = RuntimeSupportYes;
        }
    }
    Log(LOG_I, @"Host runtime bitrate support: %@ (HTTP %ld, max %d kbps)",
        supported ? @"yes" : @"no", (long)response.httpStatus, _maxBitrateKbps);
    
    if (supported && self.runtimeBitrateSupportedHandler != nil) {
        self.runtimeBitrateSupportedHandler();
    }
}

- (void) requestBitrateStep:(int)direction {
    if (!self.runtimeBitrateSupported) {
        return;
    }
    
    // Step by ~10%, at least 1 Mbps, rounded to whole Mbps above 5 Mbps (as in Qt/Android)
    int base = _requestedBitrateKbps;
    int step = MAX(1000, base / 10);
    int next = base + (direction > 0 ? step : -step);
    if (next > 5000) {
        next = ((next + 500) / 1000) * 1000;
    }
    [self requestBitrateKbps:next];
}

// Highest value we let the user ask for right now
- (int) bitrateCeilingKbps {
    if (_uncapped == RuntimeSupportUnknown && _requestedBitrateKbps >= LEGACY_MAX_RUNTIME_BITRATE_KBPS) {
        // Already at the legacy cap and we don't know yet whether the host lifts it:
        // allow one request above 500 Mbps and learn from the applied value.
        return EXTENDED_MAX_RUNTIME_BITRATE_KBPS;
    }
    // Never force a step down just because the launch bitrate was above the cap
    return MAX(_maxBitrateKbps, _requestedBitrateKbps);
}

- (void) requestBitrateKbps:(int)kbps {
    if (!self.runtimeBitrateSupported) {
        return;
    }
    
    kbps = MAX(MIN_RUNTIME_BITRATE_KBPS, MIN(kbps, [self bitrateCeilingKbps]));
    if (kbps == _requestedBitrateKbps && !_bitrateInFlight && kbps == _currentBitrateKbps) {
        [self showToast:[NSString stringWithFormat:@"Bitrate: %@ Mbps", formatMbps(kbps)]];
        return;
    }
    
    _requestedBitrateKbps = kbps;
    [self showToast:[NSString stringWithFormat:@"Bitrate: %@ Mbps...", formatMbps(kbps)]];
    [self sendPendingBitrate];
}

- (void) sendPendingBitrate {
    if (_bitrateInFlight || _stopped) {
        return;
    }
    
    int requested = _requestedBitrateKbps;
    _bitrateInFlight = YES;
    [self performRequest:^HttpRawResponse *(HttpManager *hMan) {
        return [hMan executeRawRequestSynchronously:[hMan newRuntimeBitrateRequest:requested]];
    } completion:^(HttpRawResponse *response) {
        [self handleBitrateResponse:response requested:requested];
    }];
}

- (void) handleBitrateResponse:(HttpRawResponse*)response requested:(int)requested {
    _bitrateInFlight = NO;
    
    HttpResponse* xml = [response xmlResponse];
    NSInteger applied = 0;
    BOOL ok = response.httpStatus == 200 && [xml isStatusOk] &&
              [xml getIntTag:@"bitrate" value:&applied] && applied > 0;
    
    if (ok) {
        Log(LOG_I, @"Runtime bitrate change: requested %d kbps, host applied %ld kbps", requested, (long)applied);
        if (requested > LEGACY_MAX_RUNTIME_BITRATE_KBPS && _uncapped == RuntimeSupportUnknown) {
            // First request above 500 Mbps: a host that applies more has lifted the legacy
            // clamp (Vibeshine canary). Otherwise keep the legacy cap for this stream.
            if (applied > LEGACY_MAX_RUNTIME_BITRATE_KBPS) {
                _uncapped = RuntimeSupportYes;
                _maxBitrateKbps = EXTENDED_MAX_RUNTIME_BITRATE_KBPS;
            }
            else {
                _uncapped = RuntimeSupportNo;
            }
        }
        _currentBitrateKbps = (int)applied;
    }
    else {
        Log(LOG_W, @"Runtime bitrate change to %d kbps failed: HTTP %ld, status %ld (%@)",
            requested, (long)response.httpStatus, (long)xml.statusCode, xml.statusMessage);
    }
    
    if (_requestedBitrateKbps != requested) {
        // The user asked for something else meanwhile
        [self sendPendingBitrate];
        return;
    }
    
    if (ok) {
        _requestedBitrateKbps = (int)applied;
        [self showToast:applied == requested ?
         [NSString stringWithFormat:@"Bitrate: %@ Mbps", formatMbps((int)applied)] :
         [NSString stringWithFormat:@"Bitrate: %@ Mbps (host limit)", formatMbps((int)applied)]];
    }
    else {
        // Back to what the host is actually using; show the host's reason when it gave one
        _requestedBitrateKbps = _currentBitrateKbps;
        NSString* reason;
        if (response.error != nil) {
            reason = response.error.localizedDescription;
        }
        else if (xml.statusMessage.length > 0 && ![xml.statusMessage isEqualToString:@"Server Error"]) {
            reason = [xml.statusMessage stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (reason.length > 200) {
                reason = [[reason substringWithRange:[reason rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 200)]] stringByAppendingString:@"..."];
            }
        }
        else {
            reason = [NSString stringWithFormat:@"HTTP %ld", (long)(xml.statusCode != 0 ? xml.statusCode : response.httpStatus)];
        }
        [self showToast:[NSString stringWithFormat:@"Bitrate change failed: %@", reason]];
    }
}

#pragma mark - Hardware metrics

static NSNumber* metricNumber(id object, NSString* key) {
    id value = [object isKindOfClass:[NSDictionary class]] ? object[key] : nil;
    return [value isKindOfClass:[NSNumber class]] ? value : nil;
}

static NSString* sanitizedHostString(id value, NSUInteger maxLength) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString* text = [[(NSString*)value componentsSeparatedByCharactersInSet:[NSCharacterSet controlCharacterSet]] componentsJoinedByString:@""];
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length > maxLength) {
        text = [text substringWithRange:[text rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, maxLength)]];
    }
    return text.length > 0 ? text : nil;
}

// Same wording as the Qt and Android overlays
+ (NSString*) formatHardwareMetrics:(NSDictionary*)root {
    NSMutableArray<NSString*>* lines = [NSMutableArray array];

    NSNumber* cpu = metricNumber(root[@"cpu"], @"cpu_usage_percent");
    if (cpu != nil) {
        [lines addObject:[NSString stringWithFormat:@"Host CPU usage: %.0f%%", cpu.doubleValue]];
    }

    id gpus = root[@"gpus"];
    if ([gpus isKindOfClass:[NSArray class]]) {
        for (id gpu in (NSArray*)gpus) {
            if (![gpu isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            id metrics = gpu[@"metrics"];
            NSMutableArray<NSString*>* parts = [NSMutableArray array];

            NSNumber* usage = metricNumber(metrics, @"gpu_usage_percent");
            NSNumber* encoder = metricNumber(metrics, @"gpu_encoder_percent");
            NSNumber* temperature = metricNumber(metrics, @"gpu_temperature_c");
            NSNumber* vramUsed = metricNumber(metrics, @"gpu_vram_used_mb");
            NSNumber* vramPercent = metricNumber(metrics, @"gpu_vram_usage_percent");
            if (usage != nil) {
                [parts addObject:[NSString stringWithFormat:@"%.0f%% load", usage.doubleValue]];
            }
            if (encoder != nil) {
                [parts addObject:[NSString stringWithFormat:@"%.0f%% encoder", encoder.doubleValue]];
            }
            if (temperature != nil) {
                [parts addObject:[NSString stringWithFormat:@"%.0f °C", temperature.doubleValue]];
            }
            if (vramUsed != nil) {
                NSString* vram = [NSString stringWithFormat:@"VRAM %.0f MB", vramUsed.doubleValue];
                if (vramPercent != nil) {
                    vram = [vram stringByAppendingFormat:@" (%.0f%%)", vramPercent.doubleValue];
                }
                [parts addObject:vram];
            }
            else if (vramPercent != nil) {
                [parts addObject:[NSString stringWithFormat:@"VRAM %.0f%%", vramPercent.doubleValue]];
            }

            if (parts.count > 0) {
                NSString* name = sanitizedHostString(gpu[@"name"], 40);
                [lines addObject:[NSString stringWithFormat:@"Host GPU%@: %@",
                                  name != nil ? [NSString stringWithFormat:@" (%@)", name] : @"",
                                  [parts componentsJoinedByString:@", "]]];
            }
        }
    }

    return lines.count > 0 ? [lines componentsJoinedByString:@"\n"] : nil;
}

- (void) pollHardwareMetricsIfDue {
    if (_stopped || !_metricsEnabled || _metricsInFlight || CACurrentMediaTime() < _metricsNextPoll) {
        return;
    }

    _metricsInFlight = YES;
    [self performRequest:^HttpRawResponse *(HttpManager *hMan) {
        return [hMan executeRawRequestSynchronously:[hMan newHardwareMetricsRequest]];
    } completion:^(HttpRawResponse *response) {
        [self handleMetricsResponse:response];
    }];
}

- (void) handleMetricsResponse:(HttpRawResponse*)response {
    _metricsInFlight = NO;
    CFTimeInterval now = CACurrentMediaTime();

    if (response.httpStatus == 200) {
        id root = [response jsonObject];
        CFTimeInterval interval = METRICS_MIN_POLL_INTERVAL_SEC;
        NSString* text = nil;
        if ([root isKindOfClass:[NSDictionary class]] && [metricNumber(root, @"version") intValue] == 1) {
            text = [HostRuntimeControl formatHardwareMetrics:root];
            interval = MAX(interval, [metricNumber(root, @"interval_ms") doubleValue] / 1000.0);
        }
        _metricsText = text;
        _metricsBackoff = METRICS_MIN_POLL_INTERVAL_SEC;
        _metricsNextPoll = now + interval;
    }
    else if (response.httpStatus == 403 ||
             (response.httpStatus == 409 && now - _metricsStart > METRICS_STARTUP_GRACE_SEC)) {
        // Disabled, not authorized, or no running video for us: stop for this stream
        Log(LOG_I, @"Host hardware metrics unavailable (HTTP %ld); polling stopped", (long)response.httpStatus);
        _metricsText = nil;
        _metricsEnabled = NO;
    }
    else {
        // 409 during stream startup, 503 busy, or a transport error: back off
        _metricsText = nil;
        _metricsNextPoll = now + _metricsBackoff;
        _metricsBackoff = MIN(_metricsBackoff * 2, METRICS_MAX_BACKOFF_SEC);
    }
}

- (NSString*) hostStatsText {
    if (_metricsText != nil && _hostInfoText != nil) {
        return [NSString stringWithFormat:@"%@\n%@", _metricsText, _hostInfoText];
    }
    return _metricsText ?: _hostInfoText;
}

@end
