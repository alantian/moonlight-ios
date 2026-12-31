//
//  Connection.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/19/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "Connection.h"
#import "Utils.h"
#import "AudioJitterBuffer.h"
#import "TemporarySettings.h"

#include <stdatomic.h>

#import <VideoToolbox/VideoToolbox.h>
#import <Network/Network.h>

#if !__has_include(<SDL3/SDL.h>) || !__has_include("opus_multistream.h")
#error "Missing dependencies. Please run 'python3 setup-deps.py' to fetch prebuilt libraries."
#endif
#import <SDL3/SDL.h>

#include "Limelight.h"
#include "opus_multistream.h"

@implementation Connection {
    SERVER_INFORMATION _serverInfo;
    STREAM_CONFIGURATION _streamConfig;
    CONNECTION_LISTENER_CALLBACKS _clCallbacks;
    DECODER_RENDERER_CALLBACKS _drCallbacks;
    AUDIO_RENDERER_CALLBACKS _arCallbacks;
    char _hostString[256];
    char _appVersionString[32];
    char _gfeVersionString[32];
    char _rtspSessionUrl[128];
    // Wait Through Network Dropouts (LiSetNetworkGracePeriodMs); set once in init
    int _networkGracePeriodMs;
    // Guarded by @synchronized ([Connection class])
    BOOL _stopCompleted;
    NSMutableArray<dispatch_block_t>* _terminateCompletions;
    VideoDecoderRenderer* _renderer;
    id<ConnectionCallbacks> _connectionCallbacks;
    BOOL _terminated;
}

static dispatch_queue_t connectionLifecycleQueue;
static Connection* activeConnection;
static OpusMSDecoder* opusDecoder;
static id<ConnectionCallbacks> _callbacks;
static int lastFrameNumber;
static int activeVideoFormat;
static int activeSupportedVideoFormats;
static video_stats_t currentVideoStats;
static video_stats_t lastVideoStats;
static NSLock* videoStatsLock;
// Capture-latency history (see RecordCaptureLatency), guarded by videoStatsLock
#define CAPTURE_LATENCY_WINDOW_US 5000000
#define CAPTURE_LATENCY_CAPACITY 2560
typedef struct {
    uint64_t atUs;
    uint32_t latencyUs;
    uint32_t uncertaintyUs;
} capture_sample_t;
static capture_sample_t captureSamples[CAPTURE_LATENCY_CAPACITY];
static int captureSampleNext, captureSampleCount;
static uint64_t captureClockGeneration, captureClockLastUncertaintyUs, captureClockLastCaptureUs;
static int64_t captureClockOffsetUs;
static void ClearCaptureLatencyHistory(void);

static SDL_AudioStream* audioStream;
static OPUS_MULTISTREAM_CONFIGURATION audioConfig;
static void* audioBuffer;
static int audioFrameSize;
static BOOL usesIPadAudioBuffer, isIPadIdiom;
static AJB_STATE iPadAudioBuffer;
static BOOL audioCatchUpEnabled;
static AJB_CATCH_UP audioCatchUp;
static atomic_bool iPadAudioInterrupted;
static atomic_bool iPadAudioCheckBacklog;
static id iPadAudioInterruptionObserver, iPadAudioActiveObserver;

static VideoDecoderRenderer* renderer;

static int PyroWaveEthernetLinkMbps(const char* host, const char* rtspSessionUrl)
{
    NSNumber* rtspPort = [NSURLComponents componentsWithString:@(rtspSessionUrl)].port;
    NSString* port = rtspPort ? rtspPort.stringValue : @"48010";
    nw_endpoint_t endpoint = nw_endpoint_create_host(host, port.UTF8String);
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
                // Wired path (Apple TV Ethernet port or a USB Ethernet adapter): advertise a 1 Gbps line-rate ceiling.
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

+ (void)initialize {
    if (self == [Connection class]) {
        connectionLifecycleQueue = dispatch_queue_create("com.moonlight.connection.lifecycle", DISPATCH_QUEUE_SERIAL);
        videoStatsLock = [[NSLock alloc] init];
    }
}

int DrDecoderSetup(int videoFormat, int width, int height, int redrawRate, void* context, int drFlags)
{
    int result = [renderer setupWithVideoFormat:videoFormat width:width height:height frameRate:redrawRate];
    if (result != 0) {
        return result;
    }
    lastFrameNumber = 0;
    activeVideoFormat = videoFormat;
    if (videoFormat & VIDEO_FORMAT_MASK_PYROWAVE) {
        // The PyroWave bitstream has no version field; the host advertises the codec
        // revision, which must be in our bitstream family (v1).
        const char* hostBitstream = LiGetHostPyroWaveBitstreamId();
        if (hostBitstream[0] == 0) {
            Log(LOG_W, @"PyroWave host did not advertise its bitstream; this client decodes %s (e.g. %s)", PYROWAVE_BITSTREAM_FAMILY, PYROWAVE_BITSTREAM_ID);
        } else if (!LiIsPyroWaveBitstreamCompatible(hostBitstream)) {
            Log(LOG_W, @"PyroWave bitstream mismatch: host %s is not a known %s revision. Frames may not decode.", hostBitstream, PYROWAVE_BITSTREAM_FAMILY);
        }
    }
    memset(&currentVideoStats, 0, sizeof(currentVideoStats));
    memset(&lastVideoStats, 0, sizeof(lastVideoStats));
    [videoStatsLock lock];
    ClearCaptureLatencyHistory();
    [videoStatsLock unlock];
    return 0;
}

void DrStart(void)
{
    [renderer start];
}

void DrStop(void)
{
    [renderer stop];
}

-(BOOL) getVideoStats:(video_stats_t*)stats
{
    // We return lastVideoStats because it is a complete 1 second window
    [videoStatsLock lock];
    if (lastVideoStats.endTime != 0) {
        memcpy(stats, &lastVideoStats, sizeof(*stats));
        [videoStatsLock unlock];
        return YES;
    }
    
    // No stats yet
    [videoStatsLock unlock];
    return NO;
}

-(BOOL) getCaptureLatency:(capture_latency_t*)latency
{
    static uint32_t values[CAPTURE_LATENCY_CAPACITY];
    memset(latency, 0, sizeof(*latency));
    LI_CAPTURE_CLOCK_ESTIMATE clock;
    const bool haveClock = LiGetCaptureClockEstimate(0, &clock);
    const uint64_t nowUs = LiGetMicroseconds();
    [videoStatsLock lock];
    // Samples from an older clock generation are retired once the current bound moved on
    if (!haveClock || clock.generation != captureClockGeneration) {
        ClearCaptureLatencyHistory();
    }
    int count = 0;
    for (int i = 0; i < captureSampleCount; i++) {
        const capture_sample_t* sample = &captureSamples[i];
        if (nowUs - sample->atUs <= CAPTURE_LATENCY_WINDOW_US) {
            values[count++] = sample->latencyUs;
            latency->uncertaintyUs = MAX(latency->uncertaintyUs, sample->uncertaintyUs);
        }
    }
    if (count > 0) {
        qsort(values, count, sizeof(values[0]), compareUInt32);
        latency->samples = count;
        latency->medianUs = values[(count - 1) / 2];
        latency->p95Us = values[(count * 95 + 99) / 100 - 1];
    }
    [videoStatsLock unlock];
    return count > 0;
}

-(NSString*) getActiveCodecName
{
    switch (activeVideoFormat)
    {
        case VIDEO_FORMAT_PYROWAVE:
            return @"PyroWave";
        case VIDEO_FORMAT_PYROWAVE_444:
            return @"PyroWave 4:4:4";
        case VIDEO_FORMAT_PYROWAVE_HDR10:
            return LiGetCurrentHostDisplayHdrMode() ? @"PyroWave 10-bit HDR" : @"PyroWave 10-bit SDR";
        case VIDEO_FORMAT_PYROWAVE_HDR10_444:
            return LiGetCurrentHostDisplayHdrMode() ? @"PyroWave 10-bit HDR 4:4:4" : @"PyroWave 10-bit SDR 4:4:4";
        case VIDEO_FORMAT_H264:
            return @"H.264";
        case VIDEO_FORMAT_H264_HIGH8_444:
            return @"H.264 (4:4:4)";
        case VIDEO_FORMAT_H265:
            return @"HEVC";
        case VIDEO_FORMAT_H265_REXT8_444:
            return @"HEVC (4:4:4)";
        case VIDEO_FORMAT_H265_MAIN10:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"HEVC Main 10 HDR";
            }
            else {
                return @"HEVC Main 10 SDR";
            }
        case VIDEO_FORMAT_H265_REXT10_444:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"HEVC Main 10 HDR (4:4:4)";
            }
            else {
                return @"HEVC Main 10 SDR (4:4:4)";
            }
        case VIDEO_FORMAT_AV1_MAIN8:
            return @"AV1";
        case VIDEO_FORMAT_AV1_HIGH8_444:
            return @"AV1 (4:4:4)";
        case VIDEO_FORMAT_AV1_MAIN10:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"AV1 10-bit HDR";
            }
            else {
                return @"AV1 10-bit SDR";
            }
        case VIDEO_FORMAT_AV1_HIGH10_444:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"AV1 10-bit HDR (4:4:4)";
            }
            else {
                return @"AV1 10-bit SDR (4:4:4)";
            }
        default:
            return @"UNKNOWN";
    }
}

// Host capture start -> handed to the display layer, when the host sent capture timestamps
// (Vibeshine canary) and the capture clock is mapped. Same rules as Moonlight Qt
// (Nonary b7557cb8, CapturePresentationHistory): each sample uses LiGetCaptureClockEstimate()
// at its own capture timestamp; history is discarded when no bound exists for a capture, the
// clock generation changes, or two bounds disagree beyond both uncertainties plus 500 ppm
// drift over the capture distance. Five-second window, 2560 samples (480 FPS).

// Caller holds videoStatsLock
static void ClearCaptureLatencyHistory(void)
{
    captureSampleNext = captureSampleCount = 0;
    captureClockGeneration = 0;
}

static void RecordCaptureLatency(PDECODE_UNIT decodeUnit)
{
    LI_CAPTURE_CLOCK_ESTIMATE clock;
    if (decodeUnit->captureStartHostUs == 0) {
        return;
    }
    const bool haveClock = LiGetCaptureClockEstimate(decodeUnit->captureStartHostUs, &clock);
    const uint64_t nowUs = LiGetMicroseconds();
    [videoStatsLock lock];
    if (!haveClock) {
        ClearCaptureLatencyHistory();
        [videoStatsLock unlock];
        return;
    }
    if (captureClockGeneration != 0) {
        const uint64_t captureUs = decodeUnit->captureStartHostUs;
        const uint64_t captureDistanceUs = captureUs < captureClockLastCaptureUs ?
            captureClockLastCaptureUs - captureUs : captureUs - captureClockLastCaptureUs;
        const long double offsetDeltaUs = fabsl((long double)clock.offsetUs - (long double)captureClockOffsetUs);
        if (clock.generation != captureClockGeneration ||
            offsetDeltaUs > (long double)clock.uncertaintyUs + captureClockLastUncertaintyUs + captureDistanceUs / 2000.0L) {
            ClearCaptureLatencyHistory();
        }
    }
    captureClockGeneration = clock.generation;
    captureClockOffsetUs = clock.offsetUs;
    captureClockLastUncertaintyUs = clock.uncertaintyUs;
    captureClockLastCaptureUs = decodeUnit->captureStartHostUs;

    // Client time = host time + offsetUs
    const int64_t captureUs = (int64_t)decodeUnit->captureStartHostUs + clock.offsetUs;
    if (captureUs > 0 && (uint64_t)captureUs <= nowUs && nowUs - (uint64_t)captureUs <= 10000000) {
        captureSamples[captureSampleNext] = (capture_sample_t){
            nowUs, (uint32_t)(nowUs - (uint64_t)captureUs), (uint32_t)MIN(clock.uncertaintyUs, (uint64_t)UINT32_MAX)
        };
        captureSampleNext = (captureSampleNext + 1) % CAPTURE_LATENCY_CAPACITY;
        captureSampleCount = MIN(captureSampleCount + 1, CAPTURE_LATENCY_CAPACITY);
    }
    [videoStatsLock unlock];
}

static int compareUInt32(const void* a, const void* b)
{
    const uint32_t x = *(const uint32_t*)a, y = *(const uint32_t*)b;
    return x < y ? -1 : x > y;
}

int DrSubmitDecodeUnit(PDECODE_UNIT decodeUnit)
{
    CFTimeInterval now = CACurrentMediaTime();
    if (!lastFrameNumber) {
        currentVideoStats.startTime = now;
        lastFrameNumber = decodeUnit->frameNumber;
    }
    else {
        // Flip stats roughly every second
        if (now - currentVideoStats.startTime >= 1.0f) {
            currentVideoStats.endTime = now;
            currentVideoStats.isPyroWave = (activeVideoFormat & VIDEO_FORMAT_MASK_PYROWAVE) != 0;
            
            [videoStatsLock lock];
            lastVideoStats = currentVideoStats;
            [videoStatsLock unlock];
            
            memset(&currentVideoStats, 0, sizeof(currentVideoStats));
            currentVideoStats.startTime = now;
        }
        
        // Any frame number greater than m_LastFrameNumber + 1 represents a dropped frame
        currentVideoStats.networkDroppedFrames += decodeUnit->frameNumber - (lastFrameNumber + 1);
        currentVideoStats.totalFrames += decodeUnit->frameNumber - (lastFrameNumber + 1);
        lastFrameNumber = decodeUnit->frameNumber;
    }
    
    if (decodeUnit->frameHostProcessingLatency != 0) {
        if (currentVideoStats.minHostProcessingLatency == 0 || decodeUnit->frameHostProcessingLatency < currentVideoStats.minHostProcessingLatency) {
            currentVideoStats.minHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        if (decodeUnit->frameHostProcessingLatency > currentVideoStats.maxHostProcessingLatency) {
            currentVideoStats.maxHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        currentVideoStats.framesWithHostProcessingLatency++;
        currentVideoStats.totalHostProcessingLatency += decodeUnit->frameHostProcessingLatency;
    }
    
    currentVideoStats.receivedFrames++;
    currentVideoStats.totalFrames++;
    currentVideoStats.receivedBytes += decodeUnit->fullLength;

    // Time the frame spent queued between assembly and submission to the decoder
    if (decodeUnit->enqueueTimeUs != 0) {
        uint64_t nowUs = LiGetMicroseconds();
        if (nowUs >= decodeUnit->enqueueTimeUs) {
            currentVideoStats.totalQueueDelayUs += nowUs - decodeUnit->enqueueTimeUs;
            currentVideoStats.framesWithQueueDelay++;
        }
    }

    if (activeVideoFormat & VIDEO_FORMAT_MASK_PYROWAVE) {
        currentVideoStats.pyroWavePartialFrames += [renderer submitPyroWaveDecodeUnit:decodeUnit];
        RecordCaptureLatency(decodeUnit);
        // Every PyroWave frame is independent.
        return DR_OK;
    }

    int ret = [renderer submitDecodeUnit:decodeUnit];
    if (ret == DR_OK) {
        RecordCaptureLatency(decodeUnit);
    }
    return ret;
}

int ArInit(int audioConfiguration, POPUS_MULTISTREAM_CONFIGURATION opusConfig, void* context, int flags)
{
    int err;
    SDL_AudioSpec want;
    char samplesPerFrame[16];
    
    if (!SDL_InitSubSystem(SDL_INIT_AUDIO)) {
        Log(LOG_E, @"Failed to initialize audio subsystem: %s\n", SDL_GetError());
        return -1;
    }

    snprintf(samplesPerFrame, sizeof(samplesPerFrame), "%d", opusConfig->samplesPerFrame);
    SDL_SetHint(SDL_HINT_AUDIO_DEVICE_SAMPLE_FRAMES, samplesPerFrame);
        
    SDL_zero(want);
    want.freq = opusConfig->sampleRate;
    want.format = SDL_AUDIO_S16;
    want.channels = opusConfig->channelCount;

    audioStream = SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &want, NULL, NULL);
    if (audioStream == NULL) {
        Log(LOG_E, @"Failed to open audio device: %s\n", SDL_GetError());
        ArCleanup();
        return -1;
    }
    
    audioConfig = *opusConfig;
    audioFrameSize = opusConfig->samplesPerFrame * sizeof(short) * opusConfig->channelCount;
    audioBuffer = SDL_malloc(audioFrameSize);
    if (audioBuffer == NULL) {
        Log(LOG_E, @"Failed to allocate audio frame buffer");
        ArCleanup();
        return -1;
    }
    
    opusDecoder = opus_multistream_decoder_create(opusConfig->sampleRate,
                                                  opusConfig->channelCount,
                                                  opusConfig->streams,
                                                  opusConfig->coupledStreams,
                                                  opusConfig->mapping,
                                                  &err);
    if (opusDecoder == NULL) {
        Log(LOG_E, @"Failed to create Opus decoder");
        ArCleanup();
        return -1;
    }
    
    // Start playback
    usesIPadAudioBuffer = isIPadIdiom;
    audioCatchUpEnabled = usesIPadAudioBuffer && [[NSUserDefaults standardUserDefaults] boolForKey:PREF_AUDIO_CATCH_UP];
    AjbCatchUpInit(&audioCatchUp);
    atomic_store(&iPadAudioInterrupted, false);
    AjbInit(&iPadAudioBuffer, opusConfig->sampleRate * (Uint32)sizeof(short) * opusConfig->channelCount);
    // SDL opens the device paused. On iPad, collect a few packets before playback.
    if (!usesIPadAudioBuffer) {
        if (!SDL_ResumeAudioStreamDevice(audioStream)) {
            Log(LOG_E, @"Failed to resume audio device: %s\n", SDL_GetError());
            ArCleanup();
            return -1;
        }
    }
    else {
        // SDL stops consuming audio during an audio session interruption (call, Siri, ...),
        // but packets keep being queued, up to the 220 ms cap. Unlike the stock path there is
        // no backpressure to discard that backlog, so check for it when audio can play again.
        atomic_store(&iPadAudioCheckBacklog, false);
        iPadAudioInterruptionObserver =
            [[NSNotificationCenter defaultCenter] addObserverForName:AVAudioSessionInterruptionNotification
                                                              object:nil
                                                               queue:nil
                                                          usingBlock:^(NSNotification* note) {
            NSNumber* type = note.userInfo[AVAudioSessionInterruptionTypeKey];
            atomic_store(&iPadAudioInterrupted, type.unsignedIntegerValue == AVAudioSessionInterruptionTypeBegan);
            if (type.unsignedIntegerValue == AVAudioSessionInterruptionTypeEnded) {
                atomic_store(&iPadAudioCheckBacklog, true);
            }
        }];
        // The interruption-ended notification is not always delivered
        iPadAudioActiveObserver =
            [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                              object:nil
                                                               queue:nil
                                                          usingBlock:^(NSNotification* note) {
            atomic_store(&iPadAudioInterrupted, false);
            atomic_store(&iPadAudioCheckBacklog, true);
        }];
    }
    
    // Disable lowering volume of other audio streams (SDL sets AVAudioSessionCategoryOptionDuckOthers by default)
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
    
    return 0;
}

void ArCleanup(void)
{
    if (iPadAudioInterruptionObserver != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:iPadAudioInterruptionObserver];
        iPadAudioInterruptionObserver = nil;
    }
    if (iPadAudioActiveObserver != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:iPadAudioActiveObserver];
        iPadAudioActiveObserver = nil;
    }
    
    if (opusDecoder != NULL) {
        opus_multistream_decoder_destroy(opusDecoder);
        opusDecoder = NULL;
    }
    
    if (audioStream != NULL) {
        SDL_DestroyAudioStream(audioStream);
        audioStream = NULL;
    }
    
    if (audioBuffer != NULL) {
        SDL_free(audioBuffer);
        audioBuffer = NULL;
    }
    
    SDL_QuitSubSystem(SDL_INIT_AUDIO);
}

static void QueueIPadAudio(int samples, Uint32 now)
{
    Uint32 bytes = (Uint32)samples * (Uint32)sizeof(short) * audioConfig.channelCount;
    int queuedBytes = SDL_GetAudioStreamQueued(audioStream);
    Uint32 queued = queuedBytes > 0 ? (Uint32)queuedBytes : 0;
    Uint32 gapMs;

    BOOL resumed = atomic_exchange(&iPadAudioCheckBacklog, false);
    if (resumed && AjbIsBacklogStale(&iPadAudioBuffer, queued)) {
        Log(LOG_I, @"iPad audio: dropping %u ms of audio queued while output was stopped",
            (unsigned)((Uint64)queued * 1000 / iPadAudioBuffer.bytesPerSecond));
        SDL_PauseAudioStreamDevice(audioStream);
        SDL_ClearAudioStream(audioStream);
        AjbRestartPriming(&iPadAudioBuffer);
        queued = 0;
    }

    if (AjbShouldStartRefill(&iPadAudioBuffer, queued, now, &gapMs)) {
        SDL_PauseAudioStreamDevice(audioStream);
        Log(LOG_D, @"iPad audio refill: gap %u ms, target %u ms", gapMs, iPadAudioBuffer.primeMs);
    }

    if (!AjbShouldQueue(&iPadAudioBuffer, queued, bytes)) {
        return;
    }
    int16_t* pcm = audioBuffer;
    if (audioCatchUpEnabled) {
        if (resumed || atomic_load(&iPadAudioInterrupted)) {
            // An intentional pause is not an underrun. Observe playback afresh.
            AjbCatchUpInit(&audioCatchUp);
        } else {
            Uint32 skip = AjbCatchUp(&audioCatchUp, &iPadAudioBuffer, pcm, (Uint32)samples,
                                     audioConfig.channelCount, queued, now);
            pcm += skip * audioConfig.channelCount;
            bytes -= skip * audioConfig.channelCount * (Uint32)sizeof(*pcm);
        }
    }
    if (!SDL_PutAudioStreamData(audioStream, pcm, (int)bytes)) {
        Log(LOG_E, @"Failed to queue audio sample: %s\n", SDL_GetError());
        return;
    }
    if (AjbShouldResume(&iPadAudioBuffer, queued + bytes)) {
        SDL_ResumeAudioStreamDevice(audioStream);
    }
}

void ArDecodeAndPlaySample(char* sampleData, int sampleLength)
{
    int decodeLen;
    
    // Don't queue if there's already more than 30 ms of audio data waiting
    // in Moonlight's audio queue.
    if (!usesIPadAudioBuffer && LiGetPendingAudioDuration() > 30) {
        return;
    }
    
    decodeLen = opus_multistream_decode(opusDecoder, (unsigned char *)sampleData, sampleLength,
                                        (short*)audioBuffer, audioConfig.samplesPerFrame, 0);
    if (decodeLen > 0) {
        if (usesIPadAudioBuffer) {
            QueueIPadAudio(decodeLen, (Uint32)LiGetMillis());
            return;
        }
        // Provide backpressure on the queue to ensure too many frames don't build up
        // in SDL's audio queue.
        while (SDL_GetAudioStreamQueued(audioStream) / audioFrameSize > 10) {
            SDL_Delay(1);
        }
        
        if (!SDL_PutAudioStreamData(audioStream,
                                    audioBuffer,
                                    (int)(sizeof(short) * decodeLen * audioConfig.channelCount))) {
            Log(LOG_E, @"Failed to queue audio sample: %s\n", SDL_GetError());
        }
    }
}

static id<ConnectionCallbacks> getActiveCallbacks(void)
{
    @synchronized ([Connection class]) {
        if (activeConnection == nil || activeConnection->_terminated) {
            return nil;
        }
        return _callbacks;
    }
}

void ClStageStarting(int stage)
{
    [getActiveCallbacks() stageStarting:LiGetStageName(stage)];
}

void ClStageComplete(int stage)
{
    [getActiveCallbacks() stageComplete:LiGetStageName(stage)];
}

void ClStageFailed(int stage, int errorCode)
{
    // PyroWave is normally offered with the standard codecs (see StreamManager); only
    // without any of them can a host lacking the PyroWave DESCRIBE markers fail this way
    if (stage == STAGE_RTSP_HANDSHAKE && (activeSupportedVideoFormats & VIDEO_FORMAT_MASK_PYROWAVE) &&
        !(activeSupportedVideoFormats & ~VIDEO_FORMAT_MASK_PYROWAVE) &&
        !LiIsHostPyroWaveCapable()) {
        Log(LOG_W, @"RTSP handshake failed while requesting PyroWave only, and the host did not confirm PyroWave (DESCRIBE markers). Choose another video codec for this host.");
    }
    id<ConnectionCallbacks> callbacks = getActiveCallbacks();
    if (callbacks == nil) {
        return;
    }
    int portFlags = LiGetPortFlagsFromStage(stage);
    unsigned int portTestResults = (stage == STAGE_RTSP_HANDSHAKE && errorCode == 503)
        ? ML_TEST_RESULT_INCONCLUSIVE : LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
    [callbacks stageFailed:LiGetStageName(stage) withError:errorCode portTestFlags:portFlags portTestResults:portTestResults];
}

void ClConnectionStarted(void)
{
    [getActiveCallbacks() connectionStarted];
}

void ClConnectionTerminated(int errorCode)
{
    id<ConnectionCallbacks> callbacks = getActiveCallbacks();
    if (callbacks == nil) {
        return;
    }
    unsigned int portFlags = LiGetPortFlagsFromTerminationErrorCode(errorCode);
    unsigned int portTestResults = (errorCode == ML_ERROR_GRACEFUL_TERMINATION)
        ? 0
        : LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
    [callbacks connectionTerminated:errorCode portTestResults:portTestResults];
}

void ClRumble(unsigned short controllerNumber, unsigned short lowFreqMotor, unsigned short highFreqMotor)
{
    [getActiveCallbacks() rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

void ClConnectionStatusUpdate(int status)
{
    [getActiveCallbacks() connectionStatusUpdate:status];
}

void ClSetHdrMode(bool enabled)
{
    [renderer setHdrMode:enabled];
    [getActiveCallbacks() setHdrMode:enabled];
}

void ClRumbleTriggers(uint16_t controllerNumber, uint16_t leftTriggerMotor, uint16_t rightTriggerMotor)
{
    [getActiveCallbacks() rumbleTriggers:controllerNumber leftTrigger:leftTriggerMotor rightTrigger:rightTriggerMotor];
}

void ClSetMotionEventState(uint16_t controllerNumber, uint8_t motionType, uint16_t reportRateHz)
{
    [getActiveCallbacks() setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

void ClSetControllerLED(uint16_t controllerNumber, uint8_t r, uint8_t g, uint8_t b)
{
    [getActiveCallbacks() setControllerLed:controllerNumber r:r g:g b:b];
}

-(void) terminate
{
    [self terminateWithCompletion:nil];
}

-(void) terminateWithCompletion:(dispatch_block_t)completion
{
    BOOL shouldInterrupt;
    @synchronized ([Connection class]) {
        if (_stopCompleted) {
            if (completion != nil) {
                dispatch_async(dispatch_get_main_queue(), completion);
            }
            return;
        }
        if (completion != nil) {
            if (_terminateCompletions == nil) {
                _terminateCompletions = [[NSMutableArray alloc] init];
            }
            [_terminateCompletions addObject:completion];
        }
        if (_terminated) {
            return;
        }
        _terminated = YES;
        shouldInterrupt = (activeConnection == self);
    }
    
    if (shouldInterrupt) {
        // Interrupt any action blocking LiStartConnection(). This is
        // thread-safe and done outside connectionLifecycleQueue on purpose, since
        // LiStartConnection may be blocking on that queue.
        LiInterruptConnection();
    }
    
    // Dispatch asynchronously on the serial lifecycle queue so this can be safely
    // invoked from a callback thread inside moonlight-common-c while still
    // strictly ordering teardown before any subsequent Connection's start.
    dispatch_async(connectionLifecycleQueue, ^{
        BOOL wasActive = NO;
        @synchronized ([Connection class]) {
            if (activeConnection == self) {
                activeConnection = nil;
                _callbacks = nil;
                wasActive = YES;
            }
        }
        if (wasActive) {
            LiStopConnection();
            renderer = nil;
        }
        self->_renderer = nil;
        self->_connectionCallbacks = nil;
        NSArray<dispatch_block_t>* completions;
        @synchronized ([Connection class]) {
            self->_stopCompleted = YES;
            completions = self->_terminateCompletions;
            self->_terminateCompletions = nil;
        }
        for (dispatch_block_t block in completions) {
            dispatch_async(dispatch_get_main_queue(), block);
        }
    });
}

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    
    // UIKit is main-thread only; ArInit() runs on the connection thread
    isIPadIdiom = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
    
    NSString *rawAddress = [Utils addressPortStringToAddress:config.host];
    strncpy(_hostString,
            [rawAddress cStringUsingEncoding:NSUTF8StringEncoding],
            sizeof(_hostString) - 1);
    strncpy(_appVersionString,
            [config.appVersion cStringUsingEncoding:NSUTF8StringEncoding],
            sizeof(_appVersionString) - 1);
    if (config.gfeVersion != nil) {
        strncpy(_gfeVersionString,
                [config.gfeVersion cStringUsingEncoding:NSUTF8StringEncoding],
                sizeof(_gfeVersionString) - 1);
    }
    if (config.rtspSessionUrl != nil) {
        strncpy(_rtspSessionUrl,
                [config.rtspSessionUrl cStringUsingEncoding:NSUTF8StringEncoding],
                sizeof(_rtspSessionUrl) - 1);
    }

    LiInitializeServerInformation(&_serverInfo);
    _serverInfo.address = _hostString;
    _serverInfo.serverInfoAppVersion = _appVersionString;
    if (config.gfeVersion != nil) {
        _serverInfo.serverInfoGfeVersion = _gfeVersionString;
    }
    if (config.rtspSessionUrl != nil) {
        _serverInfo.rtspSessionUrl = _rtspSessionUrl;
    }
    _serverInfo.serverCodecModeSupport = config.serverCodecModeSupport;

    _renderer = myRenderer;
    _connectionCallbacks = callbacks;

    LiInitializeStreamConfiguration(&_streamConfig);
    _streamConfig.width = config.width;
    _streamConfig.height = config.height;
    _streamConfig.fps = config.frameRate;
    _streamConfig.bitrate = config.bitRate;
    // Standard-codec bitrate if PyroWave is offered but not negotiated (0 = off)
    _streamConfig.pyrowaveFallbackBitrate = config.pyroWaveFallbackBitrate;
    _streamConfig.supportedVideoFormats = config.supportedVideoFormats;
    _streamConfig.audioConfiguration = config.audioConfiguration;
    _networkGracePeriodMs = MAX(0, config.networkGracePeriodMs);
    if (_streamConfig.supportedVideoFormats & VIDEO_FORMAT_MASK_PYROWAVE) {
        _streamConfig.colorSpace = COLORSPACE_REC_709;
        _streamConfig.colorRange = COLOR_RANGE_LIMITED;
        // x-ss-video[0].pyrowavePaceMbps; hosts without pace support ignore it.
        _streamConfig.pyrowavePaceMbps = MAX(0, config.pyroWavePaceMbps);
    }
    
    // Since we require iOS 12 or above, we're guaranteed to be running
    // on a 64-bit device with ARMv8 crypto instructions, so we don't
    // need to check for that here.
    _streamConfig.encryptionFlags = ENCFLG_ALL;
    
    memcpy(_streamConfig.remoteInputAesKey, [config.riKey bytes], [config.riKey length]);
    memset(_streamConfig.remoteInputAesIv, 0, 16);
    int riKeyId = htonl(config.riKeyId);
    memcpy(_streamConfig.remoteInputAesIv, &riKeyId, sizeof(riKeyId));

    LiInitializeVideoCallbacks(&_drCallbacks);
    _drCallbacks.setup = DrDecoderSetup;
    _drCallbacks.start = DrStart;
    _drCallbacks.stop = DrStop;
    _drCallbacks.capabilities = CAPABILITY_PULL_RENDERER |
                                CAPABILITY_REFERENCE_FRAME_INVALIDATION_HEVC |
                                CAPABILITY_REFERENCE_FRAME_INVALIDATION_AV1;

    LiInitializeAudioCallbacks(&_arCallbacks);
    _arCallbacks.init = ArInit;
    _arCallbacks.cleanup = ArCleanup;
    _arCallbacks.decodeAndPlaySample = ArDecodeAndPlaySample;
    _arCallbacks.capabilities = CAPABILITY_SUPPORTS_ARBITRARY_AUDIO_DURATION;

    LiInitializeConnectionCallbacks(&_clCallbacks);
    _clCallbacks.stageStarting = ClStageStarting;
    _clCallbacks.stageComplete = ClStageComplete;
    _clCallbacks.stageFailed = ClStageFailed;
    _clCallbacks.connectionStarted = ClConnectionStarted;
    _clCallbacks.connectionTerminated = ClConnectionTerminated;
    _clCallbacks.rumble = ClRumble;
    _clCallbacks.connectionStatusUpdate = ClConnectionStatusUpdate;
    _clCallbacks.setHdrMode = ClSetHdrMode;
    _clCallbacks.rumbleTriggers = ClRumbleTriggers;
    _clCallbacks.setMotionEventState = ClSetMotionEventState;
    _clCallbacks.setControllerLED = ClSetControllerLED;

    return self;
}

-(void) start
{
    dispatch_async(connectionLifecycleQueue, ^{
        HostRoute route = [Utils routeToHost:[NSString stringWithUTF8String:self->_hostString]];
        self->_streamConfig.streamingRemotely = route == HostRouteRemote ? STREAM_CFG_REMOTE :
                                               route == HostRouteLocal ? STREAM_CFG_LOCAL : STREAM_CFG_AUTO;
        self->_streamConfig.packetSize = HostRoutePacketSize(route);
        if ((self->_streamConfig.supportedVideoFormats & VIDEO_FORMAT_MASK_PYROWAVE) &&
            self->_streamConfig.streamingRemotely != STREAM_CFG_REMOTE) {
            self->_streamConfig.pyrowaveLinkMbps = PyroWaveEthernetLinkMbps(self->_hostString, self->_rtspSessionUrl);
            Log(LOG_I, @"PyroWave receiver Ethernet hint: %d Mbps, calibrated pace %d Mbps",
                self->_streamConfig.pyrowaveLinkMbps, self->_streamConfig.pyrowavePaceMbps);
        }
        @synchronized ([Connection class]) {
            if (self->_terminated) {
                self->_renderer = nil;
                self->_connectionCallbacks = nil;
                return;
            }
            activeConnection = self;
            _callbacks = self->_connectionCallbacks;
        }
        
        renderer = self->_renderer;
        
        activeSupportedVideoFormats = self->_streamConfig.supportedVideoFormats;
        LiSetNetworkGracePeriodMs(self->_networkGracePeriodMs);
        int err = LiStartConnection(&self->_serverInfo,
                                    &self->_streamConfig,
                                    &self->_clCallbacks,
                                    &self->_drCallbacks,
                                    &self->_arCallbacks,
                                    NULL, 0,
                                    NULL, 0);
        if (err != 0) {
            @synchronized ([Connection class]) {
                if (activeConnection == self) {
                    activeConnection = nil;
                    _callbacks = nil;
                }
            }
            renderer = nil;
            self->_renderer = nil;
            self->_connectionCallbacks = nil;
        }
    });
}

@end
