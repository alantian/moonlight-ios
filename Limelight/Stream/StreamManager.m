//
//  StreamManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamManager.h"
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Utils.h"

#import "StreamView.h"
#import "ServerInfoResponse.h"
#import "HttpResponse.h"
#import "HttpRequest.h"
#import "IdManager.h"
#import "TemporaryApp.h"
#import "TemporarySettings.h" // PYROWAVE_BITRATE_WARN_KBPS

#include <Limelight.h>

#import "PyroWaveRenderer.h"
#import "TemporaryHost.h"

@interface StreamManager () <ConnectionCallbacks>
@end

@implementation StreamManager {
    StreamConfiguration* _config;

    UIView* _renderView;
    id<ConnectionCallbacks> _callbacks;
    HttpManager* _httpManager;
    Connection* _connection;
    VideoDecoderRenderer* _renderer;
    NSMutableArray<NSString*>* _launchWarnings;
    // Guarded by @synchronized(self)
    BOOL _stopped;
    BOOL _setupDone; // -main finished without a connection, or the connection was created
    NSMutableArray<dispatch_block_t>* _stopCompletions; // stopped before the connection existed
}

- (id) initWithConfig:(StreamConfiguration*)config renderView:(UIView*)view connectionCallbacks:(id<ConnectionCallbacks>)callbacks {
    self = [super init];
    _config = config;
    _renderView = view;
    _callbacks = callbacks;
    _config.riKey = [Utils randomBytes:16];
    _config.riKeyId = arc4random();
    _launchWarnings = [[NSMutableArray alloc] init];
    return self;
}

- (void) addLaunchWarning:(NSString*)warning {
    if (warning.length == 0) {
        return;
    }
    Log(LOG_W, @"Launch warning: %@", warning);
    @synchronized (_launchWarnings) {
        if (![_launchWarnings containsObject:warning]) {
            [_launchWarnings addObject:warning];
        }
    }
}

- (NSArray<NSString*>*) getLaunchWarnings {
    @synchronized (_launchWarnings) {
        return [_launchWarnings copy];
    }
}

// Host text is shown as plain text. Drop control and format characters (which could
// reorder or hide text) but keep the joiners that emoji and many scripts need, and
// limit line breaks. Overlong messages are treated as missing (as in Nonary/moonlight-qt).
+ (NSString*) sanitizeClientWarningMessage:(NSString*)raw {
    static const NSUInteger kMaxMessageBytes = 512;
    static const int kMaxLineBreaks = 3;
    
    NSMutableString* text = [[NSMutableString alloc] init];
    __block int lineBreaks = 0;
    NSCharacterSet* controls = [NSCharacterSet controlCharacterSet]; // Cc + Cf
    [raw enumerateSubstringsInRange:NSMakeRange(0, raw.length)
                            options:NSStringEnumerationByComposedCharacterSequences
                         usingBlock:^(NSString* seq, NSRange r, NSRange er, BOOL* stop) {
        if ([seq isEqualToString:@"\n"] || [seq isEqualToString:@"\r\n"] ||
            [seq isEqualToString:@"\u2028"] || [seq isEqualToString:@"\u2029"]) {
            [text appendString:(++lineBreaks <= kMaxLineBreaks) ? @"\n" : @" "];
            return;
        }
        if ([seq isEqualToString:@"\r"] || [seq isEqualToString:@"\t"]) {
            [text appendString:@" "];
            return;
        }
        // Remove stray control/format code units, keeping ZWNJ/ZWJ
        NSMutableString* kept = [[NSMutableString alloc] init];
        for (NSUInteger i = 0; i < seq.length; i++) {
            unichar c = [seq characterAtIndex:i];
            if ([controls characterIsMember:c] && c != 0x200C && c != 0x200D) {
                continue;
            }
            [kept appendFormat:@"%C", c];
        }
        [text appendString:kept];
    }];
    
    NSString* result = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([result lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > kMaxMessageBytes) {
        return nil;
    }
    return result;
}

// virtualDisplay/scaleFactor are Vibeshine/Apollo extensions: only send them when the
// host advertises VirtualDisplayCapable, so stock hosts see exactly the upstream request.
// A requested virtual display is not forced when the host reports its driver is not
// ready (the host's default display is used instead), as in our Qt client.
- (void) resolveVirtualDisplayOptions:(ServerInfoResponse*)serverInfoResp {
    BOOL capable = [serverInfoResp getFlagTag:TAG_VIRTUAL_DISPLAY_CAPABLE];
    if (!capable) {
        if (_config.virtualDisplayRequest == VirtualDisplayRequestOn) {
            Log(LOG_I, @"Host does not advertise VirtualDisplayCapable; not requesting a virtual display");
        }
        _config.virtualDisplayRequest = VirtualDisplayRequestDefault;
        _config.virtualDisplayScale = 0;
        return;
    }
    
    if (_config.virtualDisplayRequest == VirtualDisplayRequestOn) {
        if (![serverInfoResp getFlagTag:TAG_VIRTUAL_DISPLAY_DRIVER_READY]) {
            _config.virtualDisplayRequest = VirtualDisplayRequestDefault;
            [self addLaunchWarning:@"The host's virtual display driver is not ready. Streaming will use the host's default display."];
        }
        else if ((_config.supportedVideoFormats & VIDEO_FORMAT_MASK_10BIT) &&
                 ![serverInfoResp getFlagTag:TAG_VIRTUAL_DISPLAY_HDR_CAPABLE]) {
            [self addLaunchWarning:@"The host's virtual display doesn't support HDR. The stream may be SDR."];
        }
    }
}

// Vibeshine may attach a non-fatal clientWarning (+ clientWarningMessage) to a successful
// /launch or /resume. Recognized codes get local text; otherwise show the host's message.
// Stock hosts never send these fields.
- (void) handleClientWarningInResponse:(HttpResponse*)resp {
    NSString* code = [[resp getStringTag:@"clientWarning"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (code.length == 0) {
        return;
    }
    
    if ([code isEqualToString:@"virtual_display_disabled_by_client"]) {
        [self addLaunchWarning:@"Moonlight disabled the virtual display requested by the host. Streaming continues with the existing display. To use a virtual display, change \"Use a Virtual Display on the Host\" in Moonlight's settings."];
    }
    else {
        NSString* message = [resp getStringTag:@"clientWarningMessage"];
        if (message != nil) {
            [self addLaunchWarning:[StreamManager sanitizeClientWarningMessage:message]];
        }
        else {
            Log(LOG_W, @"Unknown host client warning without message: %@", code);
        }
    }
}

- (void)main {
    @try {
        if (![self launchAndCreateConnection]) {
            [self finishSetupWithoutConnection];
        }
    }
    @finally {
        @synchronized (self) {
            _httpManager = nil;
        }
    }
}

// -main ended without creating a connection (failure, or stopped meanwhile): only now is
// no request of this stream (e.g. a /resume with its remote input key) in flight anymore,
// so completions of an earlier stop can run.
- (void)finishSetupWithoutConnection {
    NSArray<dispatch_block_t>* completions;
    @synchronized (self) {
        _setupDone = YES;
        completions = _stopCompletions;
        _stopCompletions = nil;
    }
    for (dispatch_block_t block in completions) {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

- (BOOL)isStopped {
    @synchronized (self) {
        return _stopped;
    }
}

// Vibeshine (and Sunshine) send the termination and drop the ENet peer right after it when a
// game exits on the host; if both arrive in one ENet service round, ENet discards the
// termination and moonlight-common-c reports -1. Only an authenticated answer counts: the
// unpaired HTTP view never reports a running game. A non-zero game is asked about once more a
// second later (the host may still be tearing it down); no answer returns NO right away so a
// reconnect isn't delayed.
- (BOOL) hostHasNoRunningGame {
    for (int attempt = 0; attempt < 2; attempt++) {
        if (attempt > 0) {
            [NSThread sleepForTimeInterval:1.0];
        }
        
        BOOL isCaTrusted = [TemporaryHost isCaTrustedServerId:_config.serverId];
        if (!isCaTrusted && _config.serverCert == nil) {
            return NO;
        }
        HttpManager* hMan = [[HttpManager alloc] initWithAddress:_config.host httpsPort:_config.httpsPort
                                                     serverCert:isCaTrusted ? nil : _config.serverCert
                                                     useTrueUid:NO preferHttps:YES];
        ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
        [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:true]]];
        if (![serverInfoResp isStatusOk]) {
            Log(LOG_I, @"Connection dropped (-1) and the host did not answer /serverinfo");
            return NO;
        }
        if (![[[serverInfoResp getStringTag:TAG_PAIR_STATUS] trim] isEqualToString:@"1"]) {
            Log(LOG_I, @"Connection dropped (-1); /serverinfo answer is not authenticated");
            return NO;
        }
        
        // Same rule as ServerInfoResponse populateHost: currentgame only counts while busy
        NSString* state = [[serverInfoResp getStringTag:TAG_STATE] trim];
        NSString* currentGame = [[serverInfoResp getStringTag:TAG_CURRENT_GAME] trim];
        if (state == nil || currentGame == nil) {
            Log(LOG_I, @"Connection dropped (-1); /serverinfo lacks state/currentgame");
            return NO;
        }
        if (![state hasSuffix:@"_SERVER_BUSY"] || [currentGame intValue] == 0) {
            Log(LOG_I, @"Connection dropped (-1), but the host runs no game any more: the game ended on the host");
            return YES;
        }
        Log(LOG_I, @"Connection dropped (-1); host current game: %@", currentGame);
    }
    
    return NO;
}

// Returns YES once the connection creation was queued on the main thread
- (BOOL)launchAndCreateConnection {
    if ([self isStopped]) {
        return NO;
    }
    [CryptoManager generateKeyPairUsingSSL];
    BOOL isCaTrusted = [TemporaryHost isCaTrustedServerId:_config.serverId];
    HttpManager* hMan = [[HttpManager alloc] initWithAddress:_config.host
                                                   httpsPort:_config.httpsPort
                                                  serverCert:(isCaTrusted ? nil : _config.serverCert)
                                                  useTrueUid:NO
                                                 preferHttps:isCaTrusted];
    @synchronized (self) {
        if (self.isCancelled || [self isStopped]) {
            return NO;
        }
        _httpManager = hMan;
    }

    ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                       fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
    if ([self isStopped]) {
        return NO;
    }
    NSString* pairStatus = [serverInfoResp getStringTag:@"PairStatus"];
    NSString* appversion = [serverInfoResp getStringTag:@"appversion"];
    NSString* gfeVersion = [serverInfoResp getStringTag:@"GfeVersion"];
    NSString* serverState = [serverInfoResp getStringTag:@"state"];
    if (![serverInfoResp isStatusOk]) {
        [self launchFailed:serverInfoResp.statusMessage];
        return NO;
    }
    else if (pairStatus == NULL || appversion == NULL || serverState == NULL) {
        [self launchFailed:@"Failed to connect to PC"];
        return NO;
    }

    // Preserve the shared placeholder UID for GFE, but allow non-GFE hosts
    // to identify and manage this client using its real persisted UID.
    [hMan setUseTrueUid:![serverState containsString:@"MJOLNIR"]];
    
    if (![pairStatus isEqualToString:@"1"]) {
        // Not paired
        [self launchFailed:@"Device not paired to PC"];
        return NO;
    }
    
    // Only perform this check on GFE (as indicated by MJOLNIR in state value)
    if ((_config.width > 4096 || _config.height > 4096) && [serverState containsString:@"MJOLNIR"]) {
        // Pascal added support for 8K HEVC encoding support. Maxwell 2 could encode HEVC but only up to 4K.
        // We can't directly identify Pascal, but we can look for HEVC Main10 which was added in the same generation.
        NSString* codecSupport = [serverInfoResp getStringTag:@"ServerCodecModeSupport"];
        if (codecSupport == nil || !([codecSupport intValue] & 0x200)) {
            [self launchFailed:@"Your host PC's GPU doesn't support streaming video resolutions over 4K."];
            return NO;
        }
    }
    
    // Populate the config's version fields from serverinfo
    _config.appVersion = appversion;
    _config.gfeVersion = gfeVersion;

    NSString* codecSupport = [serverInfoResp getStringTag:@"ServerCodecModeSupport"];
    if (codecSupport != nil) {
        _config.serverCodecModeSupport = codecSupport.intValue;
    }
    PyroWaveRenderer* pyroWaveRenderer = nil;
    _config.pyroWaveFallbackBitrate = 0;
    if (_config.pyroWaveBitrate > 0) {
        // SCM_PYROWAVE alone is SCM_MPEG2 on stock Sunshine, so require an
        // unambiguous advertisement before switching to PyroWave and its bitrate.
        if ([serverInfoResp isPyroWaveAdvertised]) {
            pyroWaveRenderer = [[PyroWaveRenderer alloc] initWithWidth:_config.width
                                                               height:_config.height
                                                        holdLastFrame:_config.pyroWaveHoldLastFrame];
            if (pyroWaveRenderer == nil) {
                Log(LOG_W, @"PyroWave decoder unavailable on this device. Using the standard codec and bitrate.");
            }
        } else {
            Log(LOG_W, @"Host does not advertise PyroWave (ServerCodecModeSupport 0x%x). Using the standard codec and bitrate.",
                codecSupport.intValue);
        }
        if (pyroWaveRenderer != nil) {
            // Offer PyroWave plus the standard codecs this launch would use without it: a host
            // can advertise PyroWave in serverinfo yet leave it out of its RTSP DESCRIBE
            // response. moonlight-common-c then negotiates a standard codec and switches to the
            // standard bitrate (pyrowaveFallbackBitrate). 8-bit 4:2:0 is always offered; common-c
            // picks the best of the allowed HDR10 / 4:4:4 variants that the host advertises (as Moonlight Qt).
            const int decodable = [pyroWaveRenderer supportedVideoFormats];
            const int wanted = _config.pyroWaveVideoFormats | VIDEO_FORMAT_PYROWAVE;
            // Warn only for the PyroWave-specific 4:4:4 setting; the general HDR setting is often on
            // for HEVC and would otherwise warn on every PyroWave launch on MoltenVK-only devices.
            if (((wanted & ~decodable) & (VIDEO_FORMAT_PYROWAVE_444 | VIDEO_FORMAT_PYROWAVE_HDR10_444)) &&
                !_config.isReconnect) {
                [self addLaunchWarning:@"PyroWave YUV 4:4:4 isn't available with this device's PyroWave decoder. Using 4:2:0."];
            }
            // Only when no 10-bit PyroWave format is left: if just 10-bit 4:4:4 is missing,
            // common-c still streams 10-bit 4:2:0 HDR. wanted has 10-bit only with HDR on and
            // an HDR10 display, so this is no per-launch noise for SDR users.
            if ((wanted & VIDEO_FORMAT_MASK_10BIT) && !((wanted & decodable) & VIDEO_FORMAT_MASK_10BIT)) {
                // Same text as our Android and Qt clients; shown once per stream, not again
                // for each reconnect.
                Log(LOG_W, @"PyroWave HDR (10-bit) unavailable with this device's PyroWave decoder; using 8-bit");
                if (!_config.isReconnect) {
                    [self addLaunchWarning:@"This device can't decode 10-bit PyroWave, so PyroWave streams will be SDR."];
                }
            }
            int stockFormats = _config.supportedVideoFormats & ~VIDEO_FORMAT_MASK_PYROWAVE;
            if (!((wanted & decodable) & VIDEO_FORMAT_MASK_10BIT)) {
                // The launch HDR mode follows the offered formats; keep it as for PyroWave alone
                stockFormats &= ~VIDEO_FORMAT_MASK_10BIT;
            }
            if (stockFormats != 0) {
                _config.pyroWaveFallbackBitrate = _config.bitRate;
                Log(LOG_I, @"PyroWave requested with standard codec fallback 0x%x at %d Kbps",
                    stockFormats, _config.pyroWaveFallbackBitrate);
            }
            _config.supportedVideoFormats = (wanted & decodable) | stockFormats;
            _config.bitRate = _config.pyroWaveBitrate;
            // Shown once per stream, not again for each reconnect (as our Android client)
            if (_config.pyroWaveBitrate < PYROWAVE_BITRATE_WARN_KBPS && !_config.isReconnect) {
                [self addLaunchWarning:[NSString stringWithFormat:@"PyroWave is set to %d Mbps. It needs at least 200 Mbps; below that the picture loses detail.",
                                        _config.pyroWaveBitrate / 1000]];
            }
        }
    }
    
    [self resolveVirtualDisplayOptions:serverInfoResp];
    _config.hostMetricsSupported = [serverInfoResp hardwareMetricsSupported];
    _config.isNvidiaServerSoftware = [serverState containsString:@"MJOLNIR"];
    _config.frameLimiterDescription = [serverInfoResp frameLimiterDescription];
    
    if ([self isStopped]) {
        // Don't start or resume the app for a stream that was already stopped
        return NO;
    }
    
    // resumeApp and launchApp handle calling launchFailed
    NSString* sessionUrl;
    // Vibeshine dispatches its remote-session controls (Remote Monitor/Input,
    // Resume, the running-game copy) only from /launch; /resume would just
    // reattach to the running game.
    // An automatic reconnect always resumes: launching again could start a new
    // instance if the host already ended the game.
    if (([serverState hasSuffix:@"_SERVER_BUSY"] || _config.isReconnect) && _config.hostControl == HostControlNone) {
        // App already running, resume it
        if (![self resumeApp:hMan receiveSessionUrl:&sessionUrl]) {
            return NO;
        }
    } else {
        // Start app
        if (![self launchApp:hMan receiveSessionUrl:&sessionUrl]) {
            return NO;
        }
    }
    
    // Populate RTSP session URL from launch/resume response
    _config.rtspSessionUrl = sessionUrl;
    
    // Initializing the renderer must be done on the main thread
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL stopped;
        @synchronized (self) {
            stopped = self->_stopped;
        }
        if (stopped) {
            // stopStream came while we were talking to the host
            Log(LOG_I, @"Stream stopped before the connection was created");
            [self finishSetupWithoutConnection];
            return;
        }
        VideoDecoderRenderer* renderer = [[VideoDecoderRenderer alloc] initWithView:self->_renderView callbacks:self useFramePacing:self->_config.useFramePacing];
        self->_renderer = renderer;
        [renderer setPyroWaveRenderer:pyroWaveRenderer];
        Connection* connection = [[Connection alloc] initWithConfig:self->_config renderer:renderer connectionCallbacks:self];
        @synchronized (self) {
            if (self->_stopped) {
                [self finishSetupWithoutConnection];
                return;
            }
            self->_connection = connection;
            self->_setupDone = YES;
        }
        [connection start];
    });
    return YES;
}

// Must be called on the main thread
- (void) updateRendererLayout
{
    [_renderer updateDisplayLayerLayout];
}

- (void) dispatchToCallbacks:(void (^)(id<ConnectionCallbacks> callbacks))block
{
    if (self.isCancelled || [self isStopped]) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.isCancelled || [self isStopped]) {
            return;
        }
        id<ConnectionCallbacks> callbacks;
        @synchronized (self) {
            callbacks = self->_callbacks;
        }
        if (callbacks != nil) {
            block(callbacks);
        }
    });
}

- (void) terminateConnection
{
    Connection* connection;
    @synchronized (self) {
        connection = _connection;
        // Retain the connection until reconnect has waited for its teardown.
    }
    [connection terminate];
}

- (void) cancel
{
    [super cancel];
    HttpManager* httpManager;
    @synchronized (self) {
        httpManager = _httpManager;
    }
    [httpManager cancel];
}

- (void) stopStream
{
    [self stopStreamWithCompletion:nil];
}

// Must be called on the main thread (the connection is created there)
- (void) stopStreamWithCompletion:(dispatch_block_t)completion
{
    // NSOperation can skip -main entirely when cancelled before it starts.
    // Let -main drain the stop completions even then, and cancel HTTP directly.
    HttpManager* httpManager;
    Connection* connection;
    @synchronized (self) {
        _stopped = YES;
        httpManager = _httpManager;
        _callbacks = nil;
        connection = _connection;
        if (connection == nil && !_setupDone) {
            // Still talking to the host (e.g. /resume in flight): report the stop
            // only once that is over, so the next stream can't overlap with it
            [httpManager cancel];
            if (completion != nil) {
                if (_stopCompletions == nil) {
                    _stopCompletions = [[NSMutableArray alloc] init];
                }
                [_stopCompletions addObject:completion];
            }
            return;
        }
    }
    if (connection != nil) {
        [connection terminateWithCompletion:completion];
    }
    else if (completion != nil) {
        dispatch_async(dispatch_get_main_queue(), completion);
    }
}

// Must be called on the main thread
- (void) removeRendererFromView
{
    [_renderer removeDisplayLayer];
}

- (void) connectionStarted {
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks connectionStarted];
    }];
}

- (void) connectionTerminated:(int)errorCode portTestResults:(unsigned int)portTestResults {
    [self terminateConnection];
    // Check only the authenticated view and keep network I/O off the main queue.
    if (errorCode == -1 && ![self isStopped] && [self hostHasNoRunningGame]) {
        errorCode = ML_ERROR_GRACEFUL_TERMINATION;
        portTestResults = 0;
    }
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks connectionTerminated:errorCode portTestResults:portTestResults];
    }];
}

- (void) stageStarting:(const char*)stageName {
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks stageStarting:stageName];
    }];
}

- (void) stageComplete:(const char*)stageName {
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks stageComplete:stageName];
    }];
}

- (void) stageFailed:(const char*)stageName withError:(int)errorCode portTestFlags:(int)portTestFlags portTestResults:(unsigned int)portTestResults {
    [self terminateConnection];
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks stageFailed:stageName withError:errorCode portTestFlags:portTestFlags portTestResults:portTestResults];
    }];
}

- (void) launchFailed:(NSString*)message {
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks launchFailed:message];
    }];
}

- (void) rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor {
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
    }];
}

- (void) connectionStatusUpdate:(int)status {
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks connectionStatusUpdate:status];
    }];
}

- (void) setHdrMode:(bool)enabled {
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks setHdrMode:enabled];
    }];
}

- (void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger {
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks rumbleTriggers:controllerNumber leftTrigger:leftTrigger rightTrigger:rightTrigger];
    }];
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
    }];
}

- (void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks setControllerLed:controllerNumber r:r g:g b:b];
    }];
}

- (void) videoContentShown {
    [self dispatchToCallbacks:^(id<ConnectionCallbacks> callbacks) {
        [callbacks videoContentShown];
    }];
}

- (BOOL) launchApp:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl {
    HttpResponse* launchResp = [[HttpResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:launchResp withUrlRequest:[hMan newLaunchOrResumeRequest:@"launch" config:_config]]];
    if (self.isCancelled || [self isStopped]) {
        return FALSE;
    }
    NSString *gameSession = [launchResp getStringTag:@"gamesession"];
    if (![launchResp isStatusOk]) {
        [self launchFailed:launchResp.statusMessage];
        Log(LOG_E, @"Failed Launch Response: %@", launchResp.statusMessage);
        return FALSE;
    } else if (gameSession == NULL || [gameSession isEqualToString:@"0"]) {
        [self launchFailed:@"Failed to launch app"];
        Log(LOG_E, @"Failed to parse game session");
        return FALSE;
    }
    
    *sessionUrl = [launchResp getStringTag:@"sessionUrl0"];
    if (_config.hostControl == HostControlRemoteInput) {
        // Vibeshine Remote Input streams a black picture; make that expected
        [self addLaunchWarning:@"Input only: your keyboard, mouse and controllers drive the host. No video is streamed."];
    }
    [self handleClientWarningInResponse:launchResp];
    return TRUE;
}

- (BOOL) resumeApp:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl {
    HttpResponse* resumeResp = [[HttpResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:resumeResp withUrlRequest:[hMan newLaunchOrResumeRequest:@"resume" config:_config]]];
    if (self.isCancelled || [self isStopped]) {
        return FALSE;
    }
    NSString* resume = [resumeResp getStringTag:@"resume"];
    if (![resumeResp isStatusOk]) {
        [self launchFailed:resumeResp.statusMessage];
        Log(LOG_E, @"Failed Resume Response: %@", resumeResp.statusMessage);
        return FALSE;
    } else if (resume == NULL || [resume isEqualToString:@"0"]) {
        [self launchFailed:@"Failed to resume app"];
        Log(LOG_E, @"Failed to parse resume response");
        return FALSE;
    }
    
    *sessionUrl = [resumeResp getStringTag:@"sessionUrl0"];
    [self handleClientWarningInResponse:resumeResp];
    return TRUE;
}

- (NSString*) getStatsOverlayText {
    video_stats_t stats;
    
    Connection* connection;
    @synchronized (self) {
        connection = _connection;
    }
    if (!connection) {
        return nil;
    }
    
    if (![connection getVideoStats:&stats]) {
        return nil;
    }
    
    uint32_t rtt, variance;
    NSString* latencyString;
    if (LiGetEstimatedRttInfo(&rtt, &variance)) {
        latencyString = [NSString stringWithFormat:@"%u ms (variance: %u ms)", rtt, variance];
    }
    else {
        latencyString = @"N/A";
    }
    
    NSString* hostProcessingString;
    if (stats.framesWithHostProcessingLatency != 0) {
        hostProcessingString = [NSString stringWithFormat:@"\nHost processing latency min/max/avg: %.1f/%.1f/%.1f ms",
                                stats.minHostProcessingLatency / 10.f,
                                stats.maxHostProcessingLatency / 10.f,
                                (float)stats.totalHostProcessingLatency / stats.framesWithHostProcessingLatency / 10.f];
    }
    else {
        hostProcessingString = @"";
    }
    
    NSString* packetLossString = @"";
    if (stats.isPyroWave) {
        packetLossString = [NSString stringWithFormat:@"\nPyroWave frames with missing packets: %d/%d",
                            stats.pyroWavePartialFrames, stats.receivedFrames];
    }
    // Vibeshine capture timing: shown only when this connection negotiated it. Same label and
    // rules as Moonlight Qt (median / p95 / bound over 5 s, bound rounded up to 0.1 ms); iOS
    // measures to the display-layer submission, not to the actual present.
    NSString* captureLatencyString = @"";
    if (LiIsCaptureTimingEnabled()) {
        capture_latency_t capture;
        if ([connection getCaptureLatency:&capture]) {
            const uint64_t boundUs = capture.uncertaintyUs;
            captureLatencyString = [NSString stringWithFormat:@"\nGlass to Glass Latency (estimate): %.1f / %.1f / ±%.1f ms (to display submit)",
                                    capture.medianUs / 1000.0, capture.p95Us / 1000.0,
                                    (boundUs / 100 + (boundUs % 100 != 0)) / 10.0];
        }
        else {
            captureLatencyString = @"\nGlass to Glass Latency (estimate): N/A";
        }
    }
    NSString* queueDelayString;
    if (stats.framesWithQueueDelay != 0) {
        queueDelayString = [NSString stringWithFormat:@"\nAverage frame queue delay: %.2f ms",
                            (double)stats.totalQueueDelayUs / stats.framesWithQueueDelay / 1000.0];
    }
    else {
        queueDelayString = @"";
    }
    
    float interval = stats.endTime - stats.startTime;
    float droppedPercent = stats.totalFrames != 0 ? (float)stats.networkDroppedFrames / stats.totalFrames * 100.f : 0.f;
    return [NSString stringWithFormat:@"Video stream: %dx%d %.2f FPS (Codec: %@)\nBitrate: %.1f Mbps\nFrames dropped by your network connection: %.2f%%%@\nAverage network latency: %@%@%@%@",
            _config.width,
            _config.height,
            stats.totalFrames / interval,
            [connection getActiveCodecName],
            stats.receivedBytes * 8.0 / interval / 1000000.0,
            droppedPercent,
            packetLossString,
            latencyString,
            hostProcessingString,
            queueDelayString,
            captureLatencyString];
}

@end
