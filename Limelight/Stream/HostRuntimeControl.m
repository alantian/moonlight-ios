//
//  HostRuntimeControl.m
//  Moonlight
//

#import "HostRuntimeControl.h"
#import "HttpManager.h"

// Hardware metrics: low poll rate, never faster than the host's interval_ms
#define METRICS_MIN_POLL_INTERVAL_SEC 2.0
#define METRICS_MAX_BACKOFF_SEC 30.0
// The host answers 409 until our video transport is running
#define METRICS_STARTUP_GRACE_SEC 15.0

@implementation HostRuntimeControl {
    NSString* _hostAddress;
    unsigned short _httpsPort;
    NSData* _serverCert;
    dispatch_queue_t _queue;
    BOOL _stopped;

    // Hardware metrics (main thread)
    BOOL _metricsEnabled;
    BOOL _metricsInFlight;
    CFTimeInterval _metricsStart;
    CFTimeInterval _metricsNextPoll;
    CFTimeInterval _metricsBackoff;
    NSString* _metricsText;
}

- (id) initWithConfig:(StreamConfiguration*)config {
    self = [super init];
    _hostAddress = config.host;
    _httpsPort = config.httpsPort;
    _serverCert = config.serverCert;
    _queue = dispatch_queue_create("HostRuntimeControl", DISPATCH_QUEUE_SERIAL);

    // Without a pinned certificate there is no paired HTTPS channel
    _metricsEnabled = config.hostMetricsSupported && _serverCert != nil;
    _metricsStart = _metricsNextPoll = CACurrentMediaTime();
    _metricsBackoff = METRICS_MIN_POLL_INTERVAL_SEC;
    return self;
}

- (void) stop {
    _stopped = YES;
    _metricsEnabled = NO;
    _metricsText = nil;
}

- (HttpManager*) newHttpManager {
    return [[HttpManager alloc] initWithAddress:_hostAddress httpsPort:_httpsPort serverCert:_serverCert];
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
                [parts addObject:[NSString stringWithFormat:@"%.0f C", temperature.doubleValue]];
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
    return _metricsText;
}

@end
