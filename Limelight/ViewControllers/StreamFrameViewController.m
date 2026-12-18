//
//  StreamFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "StreamFrameViewController.h"
#import "MainFrameViewController.h"
#import "VideoDecoderRenderer.h"
#import "StreamManager.h"
#import "HostRuntimeControl.h"
#import "ControllerSupport.h"
#import "DataManager.h"
#import "TemporarySettings.h"

#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <Limelight.h>
#include <stdatomic.h>
#include <time.h>

#if TARGET_OS_TV
#import "TvHdmiModeSwitcher.h"
#import <AVFoundation/AVDisplayCriteria.h>
#import <AVKit/AVDisplayManager.h>
#import <AVKit/UIWindow.h>
#endif

@interface AVDisplayCriteria()
@property(readonly) int videoDynamicRange;
@property(readonly, nonatomic) float refreshRate;
- (id)initWithRefreshRate:(float)arg1 videoDynamicRange:(int)arg2;
@end

// Auto-reconnect limits, the same as our Qt client (qt-reconnect-deeplinks)
static const int kReconnectMaxAttempts = 5;
static const CFTimeInterval kReconnectBudgetSeconds = 60;
// Resume after the app was in the background only within the same 60 s as the reconnect
// budget (stock iOS also ends a stream after 60 s inactive); after longer, return to the
// app list instead
static const CFTimeInterval kBackgroundResumeSeconds = 60;

// Passes the callbacks of one stream (one StreamManager) to the view controller until
// it is closed. A reconnect closes the gate of the stream it stops, so late callbacks
// from that stream (e.g. a failure it reports while stopping) can't act on the next one.
@interface StreamCallbackGate : NSObject <ConnectionCallbacks>
- (instancetype)initWithTarget:(id<ConnectionCallbacks>)target;
- (void)close;
@end

@implementation StreamCallbackGate {
    __weak id<ConnectionCallbacks> _target;
    atomic_bool _open;
}

- (instancetype)initWithTarget:(id<ConnectionCallbacks>)target {
    self = [super init];
    _target = target;
    atomic_init(&_open, true);
    return self;
}

- (void)close {
    atomic_store(&_open, false);
}

- (id<ConnectionCallbacks>)openTarget {
    return atomic_load(&_open) ? _target : nil;
}

- (void)connectionStarted { [[self openTarget] connectionStarted]; }
- (void)connectionTerminated:(int)errorCode { [[self openTarget] connectionTerminated:errorCode]; }
- (void)stageStarting:(const char*)stageName { [[self openTarget] stageStarting:stageName]; }
- (void)stageComplete:(const char*)stageName { [[self openTarget] stageComplete:stageName]; }
- (void)stageFailed:(const char*)stageName withError:(int)errorCode portTestFlags:(int)portTestFlags {
    [[self openTarget] stageFailed:stageName withError:errorCode portTestFlags:portTestFlags];
}
- (void)launchFailed:(NSString*)message { [[self openTarget] launchFailed:message]; }
- (void)rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor {
    [[self openTarget] rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}
- (void)connectionStatusUpdate:(int)status { [[self openTarget] connectionStatusUpdate:status]; }
- (void)setHdrMode:(bool)enabled { [[self openTarget] setHdrMode:enabled]; }
- (void)rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger {
    [[self openTarget] rumbleTriggers:controllerNumber leftTrigger:leftTrigger rightTrigger:rightTrigger];
}
- (void)setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    [[self openTarget] setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}
- (void)setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    [[self openTarget] setControllerLed:controllerNumber r:r g:g b:b];
}
- (void)videoContentShown { [[self openTarget] videoContentShown]; }

@end
#if !TARGET_OS_TV
// How far a swipe from the left edge must go to end the stream. Taps and short
// drags near the edge (like on a dock at the side of the host's desktop) stay
// well under this, while a deliberate swipe easily covers it.
static const CGFloat MIN_EXIT_SWIPE_DISTANCE = 100;
#endif

@implementation StreamFrameViewController {
    ControllerSupport *_controllerSupport;
    StreamManager *_streamMan;
    TemporarySettings *_settings;
    NSTimer *_inactivityTimer;
    NSTimer *_statsUpdateTimer;
    UITapGestureRecognizer *_menuTapGestureRecognizer;
    UITapGestureRecognizer *_menuDoubleTapGestureRecognizer;
    UITapGestureRecognizer *_playPauseTapGestureRecognizer;
    UITextView *_overlayView;
    // Warnings shown in _overlayView when the stats overlay is off: the stock connection
    // status, and the PyroWave packet-loss warning (independent; both show when both apply)
    NSString *_connectionWarningText;
    NSString *_pyroWaveLossWarningText;
    UILabel *_stageLabel;
    UILabel *_tipLabel;
    UILabel *_warningLabel;
    UIActivityIndicatorView *_spinner;
    StreamView *_streamView;
    UIScrollView *_scrollView;
    BOOL _userIsInteracting;
    CGSize _keyboardSize;
    HostRuntimeControl *_hostRuntime;
    BOOL _streamMenuHintShown;
    NSUInteger _toastGeneration;
    
    // Auto-reconnect (main thread)
    int _initialVideoFormats;    // streamConfig before StreamManager's per-attempt
    int _initialBitrate;         // changes (PyroWave), restored for every attempt
    StreamCallbackGate *_callbackGate;
    BOOL _videoShown;            // the current connection has shown video
    BOOL _closing;               // returnToMainFrame was called
    BOOL _reconnecting;          // a reconnect is in progress
    BOOL _reconnectAttemptActive;
    BOOL _reconnectWhenActive;   // stopped for the background; reconnect when active
    int _reconnectAttempt;
    CFAbsoluteTime _reconnectStartTime;
    uint64_t _backgroundTimeNs;  // monotonic, including sleep: when the app last entered the background
    NSString *_reconnectTitle;
    NSTimer *_reconnectTimer;
    int _reconnectSecondsLeft;
    UIButton *_reconnectCancelButton;
    
#if !TARGET_OS_TV
    UIScreenEdgePanGestureRecognizer *_exitSwipeRecognizer;
#else
    // 120 Hz HDMI Output (opt-in); nil until a stream wants it
    TvHdmiModeSwitcher *_hdmi120Hz;
#endif
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
#endif
}

#if TARGET_OS_TV
- (void)controllerPauseButtonPressed:(id)sender { }
- (void)controllerPauseButtonDoublePressed:(id)sender {
    Log(LOG_I, @"Menu double-pressed -- backing out of stream");
    [self returnToMainFrame];
}
- (void)controllerPlayPauseButtonPressed:(id)sender {
    if ([self showStreamMenuIfSupported]) {
        return;
    }
    Log(LOG_I, @"Play/Pause button pressed -- backing out of stream");
    [self returnToMainFrame];
}
#endif


static BOOL s_streamActive = NO;

+ (BOOL)isStreamActive {
    return s_streamActive;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    s_streamActive = YES;
    
    [self.navigationController setNavigationBarHidden:YES animated:YES];
    
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    
    _settings = [[[DataManager alloc] init] getSettings];
    
    _stageLabel = [[UILabel alloc] init];
    [_stageLabel setUserInteractionEnabled:NO];
    [_stageLabel setText:[NSString stringWithFormat:@"Starting %@...", self.streamConfig.appName]];
    [_stageLabel sizeToFit];
    _stageLabel.textAlignment = NSTextAlignmentCenter;
    _stageLabel.textColor = [UIColor whiteColor];
    _stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
    
    _spinner = [[UIActivityIndicatorView alloc] init];
    [_spinner setUserInteractionEnabled:NO];
#if TARGET_OS_TV
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleLarge];
#else
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleMedium];
#endif
    [_spinner setColor:[UIColor whiteColor]];
    [_spinner sizeToFit];
    [_spinner startAnimating];
    _spinner.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    
    _controllerSupport = [[ControllerSupport alloc] initWithConfig:self.streamConfig delegate:self];
    _inactivityTimer = nil;
    
    _streamView = [[StreamView alloc] initWithFrame:self.view.bounds];
    _streamView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_streamView setupStreamView:_controllerSupport interactionDelegate:self config:self.streamConfig];
    
#if TARGET_OS_TV
    if (!_menuTapGestureRecognizer || !_menuDoubleTapGestureRecognizer || !_playPauseTapGestureRecognizer) {
        _menuTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonPressed:)];
        _menuTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];

        _playPauseTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPlayPauseButtonPressed:)];
        _playPauseTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypePlayPause)];
        
        _menuDoubleTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonDoublePressed:)];
        _menuDoubleTapGestureRecognizer.numberOfTapsRequired = 2;
        [_menuTapGestureRecognizer requireGestureRecognizerToFail:_menuDoubleTapGestureRecognizer];
        _menuDoubleTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];
    }
    
    [self.view addGestureRecognizer:_menuTapGestureRecognizer];
    [self.view addGestureRecognizer:_menuDoubleTapGestureRecognizer];
    [self.view addGestureRecognizer:_playPauseTapGestureRecognizer];

#else
    _exitSwipeRecognizer = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(edgeSwiped:)];
    _exitSwipeRecognizer.edges = UIRectEdgeLeft;
    
    // Only a finger can swipe to end the stream, so dragging a mouse
    // along the edge of the screen won't end it
    _exitSwipeRecognizer.allowedTouchTypes = @[@(UITouchTypeDirect)];
    
    _exitSwipeRecognizer.delaysTouchesBegan = NO;
    _exitSwipeRecognizer.delaysTouchesEnded = NO;
    
    [self.view addGestureRecognizer:_exitSwipeRecognizer];
#endif
    
    _tipLabel = [[UILabel alloc] init];
    [_tipLabel setUserInteractionEnabled:NO];
    
#if TARGET_OS_TV
    [_tipLabel setText:@"Tip: Tap the Play/Pause button on the Apple TV Remote to disconnect from your PC"];
#else
    [_tipLabel setText:@"Tip: Swipe from the left edge to disconnect from your PC"];
#endif
    
    [_tipLabel sizeToFit];
    _tipLabel.textColor = [UIColor whiteColor];
    _tipLabel.textAlignment = NSTextAlignmentCenter;
    _tipLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height * 0.9);
    
    _initialVideoFormats = self.streamConfig.supportedVideoFormats;
    _initialBitrate = self.streamConfig.bitRate;
#if TARGET_OS_TV
    [self update120HzOutputHdr:NO];
#endif
    [self startStream];
    
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applicationWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidBecomeActive:)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidEnterBackground:)
                                                 name: UIApplicationDidEnterBackgroundNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(pyroWaveStreamUnsupported:)
                                                 name: @"PyroWaveStreamUnsupported"
                                               object: nil];

    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(pyroWavePacketLossWarning:)
                                                 name: @"PyroWavePacketLossWarning"
                                               object: nil];

#if 0
    // FIXME: This doesn't work reliably on iPad for some reason. Showing and hiding the keyboard
    // several times in a row will not correctly restore the state of the UIScrollView.
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillShow:)
                                                 name: UIKeyboardWillShowNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillHide:)
                                                 name: UIKeyboardWillHideNotification
                                               object: nil];
#endif
    
    // Only enable scroll and zoom in absolute touch mode
    if (_settings.absoluteTouchMode) {
        _scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
        _scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
#if !TARGET_OS_TV
        [_scrollView.panGestureRecognizer setMinimumNumberOfTouches:2];
#endif
        [_scrollView setShowsHorizontalScrollIndicator:NO];
        [_scrollView setShowsVerticalScrollIndicator:NO];
        [_scrollView setDelegate:self];
        [_scrollView setMaximumZoomScale:10.0f];
        
        // Add StreamView inside a UIScrollView for absolute mode
        [_scrollView addSubview:_streamView];
        [self.view addSubview:_scrollView];
    }
    else {
        // Add StreamView directly in relative mode
        [self.view addSubview:_streamView];
    }
    
    [self.view addSubview:_stageLabel];
    [self.view addSubview:_spinner];
    [self.view addSubview:_tipLabel];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    // Our view can change size mid-stream (rotation, iPad multitasking, or
    // folding and unfolding a foldable like iPhone Duo), so keep the stream
    // filling it. The StreamView will adapt the video and on-screen controls.
    CGRect bounds = self.view.bounds;
    if (_scrollView != nil) {
        if (!CGRectEqualToRect(_scrollView.frame, bounds)) {
            [_scrollView setZoomScale:1.0f animated:NO];
            _scrollView.frame = bounds;
            _streamView.frame = bounds;
            _scrollView.contentSize = bounds.size;
        }
    }
    else if (!CGRectEqualToRect(_streamView.frame, bounds)) {
        _streamView.frame = bounds;
    }

    _stageLabel.center = CGPointMake(bounds.size.width / 2, bounds.size.height / 2);
    _spinner.center = CGPointMake(bounds.size.width / 2, bounds.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    _tipLabel.center = CGPointMake(bounds.size.width / 2, bounds.size.height * 0.9);
    if (_overlayView != nil) {
        _overlayView.center = CGPointMake(bounds.size.width / 2, _overlayView.frame.size.height / 2);
    }
    [self layoutWarningLabel];
#if !TARGET_OS_TV
    if (_reconnectCancelButton != nil && !_reconnectCancelButton.hidden) {
        _reconnectCancelButton.center = CGPointMake(bounds.size.width / 2,
                                                    CGRectGetMaxY(_stageLabel.frame) + _reconnectCancelButton.bounds.size.height);
    }
#endif
}

- (void)startStream {
    // Callbacks of an earlier stream of this view are no longer wanted
    [_callbackGate close];
    _callbackGate = [[StreamCallbackGate alloc] initWithTarget:self];
    _videoShown = NO;
    
    _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                            renderView:_streamView
                                   connectionCallbacks:_callbackGate];
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return _streamView;
}

- (void)willMoveToParentViewController:(UIViewController *)parent {
    // Only cleanup when we're being destroyed
    if (parent == nil) {
        s_streamActive = NO;
#if TARGET_OS_TV
        [_hdmi120Hz restore];
#endif
        [_controllerSupport cleanup];
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [_streamMan stopStream];
        [_hostRuntime stop];
        if (_inactivityTimer != nil) {
            [_inactivityTimer invalidate];
            _inactivityTimer = nil;
        }
        [[NSNotificationCenter defaultCenter] removeObserver:self];
    }
}

#if 0
- (void)keyboardWillShow:(NSNotification *)notification {
    _keyboardSize = [[[notification userInfo] objectForKey:UIKeyboardFrameBeginUserInfoKey] CGRectValue].size;

    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height -= self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}

-(void)keyboardWillHide:(NSNotification *)notification {
    // NOTE: UIKeyboardFrameEndUserInfoKey returns a different keyboard size
    // than UIKeyboardFrameBeginUserInfoKey, so it's unsuitable for use here
    // to undo the changes made by keyboardWillShow.
    
    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height += self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}
#endif

- (void)updateStatsOverlay {
    NSString* overlayText = [self->_streamMan getStatsOverlayText];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Vibeshine host lines (hardware metrics, frame limiter) while the overlay is shown
        [self->_hostRuntime pollHardwareMetricsIfDue];
        NSString* hostText = [self->_hostRuntime hostStatsText];
#if TARGET_OS_TV
        // 120 Hz HDMI Output: the mode the HDMI output is in, after the other fork lines
        NSString* hdmiText = self->_hdmi120Hz != nil ? [self->_hdmi120Hz currentModeDescription] : nil;
        if (overlayText != nil && hdmiText != nil) {
            hostText = hostText != nil ? [NSString stringWithFormat:@"%@\n%@", hostText, hdmiText] : hdmiText;
        }
#endif
        if (overlayText != nil && hostText != nil) {
            [self updateOverlayText:[NSString stringWithFormat:@"%@\n%@", overlayText, hostText]];
        }
        else {
            [self updateOverlayText:overlayText];
        }
    });
}

- (void)updateOverlayText:(NSString*)text {
    if (_overlayView == nil) {
        _overlayView = [[UITextView alloc] init];
#if !TARGET_OS_TV
        [_overlayView setEditable:NO];
#endif
        [_overlayView setUserInteractionEnabled:NO];
        [_overlayView setSelectable:NO];
        [_overlayView setScrollEnabled:NO];
        
        // HACK: If not using stats overlay, center the text
        if (_statsUpdateTimer == nil) {
            [_overlayView setTextAlignment:NSTextAlignmentCenter];
        }
        
        [_overlayView setTextColor:[UIColor lightGrayColor]];
        [_overlayView setBackgroundColor:[UIColor blackColor]];
#if TARGET_OS_TV
        [_overlayView setFont:[UIFont systemFontOfSize:24]];
#else
        [_overlayView setFont:[UIFont systemFontOfSize:12]];
#endif
        [_overlayView setAlpha:0.5];
        [self.view addSubview:_overlayView];
    }
    
    if (text != nil) {
        // We set our bounds to the maximum width in order to work around a bug where
        // sizeToFit interacts badly with the UITextView's line breaks, causing the
        // width to get smaller and smaller each time as more line breaks are inserted.
        [_overlayView setBounds:CGRectMake(self.view.frame.origin.x,
                                           _overlayView.frame.origin.y,
                                           self.view.frame.size.width,
                                           _overlayView.frame.size.height)];
        [_overlayView setText:text];
        [_overlayView sizeToFit];
        [_overlayView setCenter:CGPointMake(self.view.frame.size.width / 2, _overlayView.frame.size.height / 2)];
        [_overlayView setHidden:NO];
    }
    else {
        [_overlayView setHidden:YES];
    }
}

// Non-fatal launch warnings (e.g. Vibeshine's clientWarning) are shown as a
// transient toast near the bottom of the stream for 10 seconds.
- (void)layoutWarningLabel {
    if (_warningLabel == nil || _warningLabel.hidden) {
        return;
    }
    
    CGSize size = self.view.bounds.size;
    CGFloat padding = 12;
    CGFloat maxWidth = MIN(size.width - 40, 900);
    CGSize textSize = [_warningLabel sizeThatFits:CGSizeMake(maxWidth - 2 * padding, CGFLOAT_MAX)];
    CGFloat width = MIN(maxWidth, textSize.width + 2 * padding);
    CGFloat height = textSize.height + 2 * padding;
    _warningLabel.bounds = CGRectMake(0, 0, width, height);
    _warningLabel.center = CGPointMake(size.width / 2, size.height * 0.85 - height / 2);
}

- (void)showLaunchWarnings:(NSArray<NSString*>*)warnings {
    if (warnings.count == 0) {
        return;
    }
    
    [self showToast:[warnings componentsJoinedByString:@"\n\n"] duration:10];
}

- (void)showToast:(NSString*)text duration:(NSTimeInterval)duration {
    if (_warningLabel == nil) {
        _warningLabel = [[UILabel alloc] init];
        [_warningLabel setUserInteractionEnabled:NO];
        _warningLabel.numberOfLines = 0;
        _warningLabel.textAlignment = NSTextAlignmentCenter;
        _warningLabel.textColor = [UIColor whiteColor];
        _warningLabel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.7];
        _warningLabel.layer.cornerRadius = 8;
        _warningLabel.layer.masksToBounds = YES;
#if TARGET_OS_TV
        _warningLabel.font = [UIFont systemFontOfSize:28];
#else
        _warningLabel.font = [UIFont systemFontOfSize:14];
#endif
        [self.view addSubview:_warningLabel];
    }
    
    _warningLabel.text = text;
    _warningLabel.hidden = NO;
    [self.view bringSubviewToFront:_warningLabel];
    [self layoutWarningLabel];
    
    UILabel* label = _warningLabel;
    NSUInteger generation = ++_toastGeneration;
    __weak StreamFrameViewController* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(duration * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        // Don't hide a newer toast that replaced this one
        StreamFrameViewController* strongSelf = weakSelf;
        if (strongSelf != nil && strongSelf->_toastGeneration == generation) {
            label.hidden = YES;
        }
    });
}

- (void) returnToMainFrame {
    // Ends any reconnect; callbacks of the current stream are no longer wanted
    _closing = YES;
    _reconnecting = NO;
    _reconnectWhenActive = NO;
    [_reconnectTimer invalidate];
    _reconnectTimer = nil;
    [_callbackGate close];
#if !TARGET_OS_TV
    [_streamView cancelAllNativeTouches];
#endif
    
    // Reset display mode back to default
    [self updatePreferredDisplayMode:NO];
    
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    [_hostRuntime stop];
    
    [self.navigationController popToRootViewControllerAnimated:YES];
}

// This will fire if the user opens control center or gets a low battery message
- (void)applicationWillResignActive:(NSNotification *)notification {
#if !TARGET_OS_TV
    [_streamView cancelAllNativeTouches];
#endif
    
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
    }
    
#if !TARGET_OS_TV
    // Terminate the stream if the app is inactive for 60 seconds
    Log(LOG_I, @"Starting inactivity termination timer");
    _inactivityTimer = [NSTimer scheduledTimerWithTimeInterval:60
                                                      target:self
                                                    selector:@selector(inactiveTimerExpired:)
                                                    userInfo:nil
                                                     repeats:NO];
#endif
}

- (void)inactiveTimerExpired:(NSTimer*)timer {
    Log(LOG_I, @"Terminating stream after inactivity");

    [self returnToMainFrame];
    
    _inactivityTimer = nil;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    // Stop the background timer, since we're foregrounded again
    if (_inactivityTimer != nil) {
        Log(LOG_I, @"Stopping inactivity timer after becoming active again");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
    
    if (_reconnectWhenActive && !_closing) {
        // CLOCK_MONOTONIC_RAW keeps counting while the device sleeps (unlike
        // CACurrentMediaTime) and ignores wall clock changes
        double away = (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - _backgroundTimeNs) / 1e9;
        if (away > kBackgroundResumeSeconds) {
            Log(LOG_I, @"Active again after %.0f s in the background: not resuming", away);
            _reconnectWhenActive = NO;
            _reconnecting = NO;
            [self hideReconnectCancelButton];
            [_spinner stopAnimating];
            _stageLabel.hidden = YES;
            // Say why, briefly, then go back to the app list (sooner if the user leaves)
            [self showToast:@"Stream ended after 60 s in the background. The game is still running on the host." duration:3];
            __weak StreamFrameViewController* weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                StreamFrameViewController* strongSelf = weakSelf;
                if (strongSelf != nil && !strongSelf->_closing) {
                    [strongSelf returnToMainFrame];
                }
            });
            return;
        }
        Log(LOG_I, @"Active again: reconnecting to the host");
        _reconnectWhenActive = NO;
        _reconnecting = NO;
#if TARGET_OS_TV
        [self update120HzOutputHdr:NO];
#endif
        [self beginReconnect:nil];
    }
}

// This fires when the home button is pressed
- (void)applicationDidEnterBackground:(UIApplication *)application {
    _backgroundTimeNs = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
#if TARGET_OS_TV
    // Leave the Apple TV home screen in the user's display mode
    [_hdmi120Hz restore];
#endif
    
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
    
    // iOS can't keep streaming in the background. With auto-reconnect, stop the
    // stream but stay here, and resume the game when we're back within
    // kBackgroundResumeSeconds (kiyor/moonlight-ios). Same on Apple TV (Home/TV button).
    if (_settings.autoReconnect && !_closing && (_videoShown || _reconnecting)) {
        Log(LOG_I, @"Stopping stream for backgrounding; will reconnect when active again");
        [self pauseStreamForReconnect];
        _reconnecting = YES;
        _reconnectWhenActive = YES;
        _reconnectAttemptActive = NO;
        [self showReconnectStatus:@"Reconnecting..." cancellable:YES];
        [self stopStreamThen:nil];
        return;
    }
    
    Log(LOG_I, @"Terminating stream immediately for backgrounding");
    [self returnToMainFrame];
}

#pragma mark - Auto-reconnect

// Same rules as our Qt client: only transport failures reconnect. Host-sent reasons
// (graceful quit, early termination, DRM/encoder errors and host HRESULTs, which are
// negative as int) end the stream as before. Holds for GFE, Sunshine and Vibeshine.
static BOOL isTransportFailure(int errorCode)
{
    switch (errorCode) {
        case -1: // ENet disconnect/timeout
        case ML_ERROR_NO_VIDEO_TRAFFIC:
        case ML_ERROR_NO_VIDEO_FRAME:
            return YES;
        case ML_ERROR_GRACEFUL_TERMINATION:
        case ML_ERROR_UNEXPECTED_EARLY_TERMINATION:
        case ML_ERROR_PROTECTED_CONTENT:
        case ML_ERROR_FRAME_CONVERSION:
            return NO;
        default:
            // Socket errors (errno values) are small positive numbers
            return errorCode > 0 && errorCode <= 12000;
    }
}

// Stops the current stream; `next` runs on the main thread once it is fully stopped
- (void)stopStreamThen:(dispatch_block_t)next {
    [_callbackGate close];
    StreamManager* streamMan = _streamMan;
    ControllerSupport* controllerSupport = _controllerSupport;
    [streamMan stopStreamWithCompletion:^{
        [streamMan removeRendererFromView];
        // No more callbacks of the stopped connection: end the rumble it started
        [controllerSupport connectionStopped];
        if (next != nil) {
            next();
        }
    }];
}

// Stream-only UI and helpers go away while there is no connection
- (void)pauseStreamForReconnect {
#if !TARGET_OS_TV
    // Touches tracked in the old session must not continue (MOVE/UP without DOWN) in the new one
    [_streamView cancelAllNativeTouches];
#endif
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    _connectionWarningText = nil;
    _pyroWaveLossWarningText = nil;
    [self updateOverlayText:nil];
    [_hostRuntime stop];
    _hostRuntime = nil;
    [_reconnectTimer invalidate];
    _reconnectTimer = nil;
    [_controllerSupport connectionLost];
    if ([self.presentedViewController isKindOfClass:[UIAlertController class]]) {
        // The in-stream menu acts on the stopped stream
        [self dismissViewControllerAnimated:NO completion:nil];
    }
}

// `context` (optional) is shown before the status, e.g. "Connection lost."
- (void)beginReconnect:(NSString*)context {
    if (_closing || _reconnecting) {
        return;
    }
    _reconnecting = YES;
    _reconnectAttempt = 0;
    _reconnectStartTime = CFAbsoluteTimeGetCurrent();
    _reconnectTitle = context.length > 0 ? [context stringByAppendingString:@" "] : @"";
    [self pauseStreamForReconnect];
    [self showReconnectStatus:[_reconnectTitle stringByAppendingString:@"Reconnecting..."] cancellable:YES];
    [self stopStreamThen:^{
        [self startReconnectAttempt];
    }];
}

- (void)startReconnectAttempt {
    if (_closing || !_reconnecting || _reconnectWhenActive) {
        return;
    }
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) {
        _reconnectWhenActive = YES;
        return;
    }
    
    _reconnectAttempt++;
    _reconnectAttemptActive = YES;
    Log(LOG_I, @"Reconnect attempt %d of %d", _reconnectAttempt, kReconnectMaxAttempts);
    [self showReconnectStatus:[NSString stringWithFormat:@"%@Reconnecting (attempt %d of %d)...", _reconnectTitle, _reconnectAttempt, kReconnectMaxAttempts]
                  cancellable:YES];
    
    // Always /resume the running game (see StreamManager). StreamManager creates fresh
    // remote input AES key/IV for each attempt, so the new session never reuses the
    // old one's AES-GCM key with a restarted nonce sequence.
    StreamConfiguration* config = self.streamConfig;
    config.isReconnect = YES;
    // StreamManager narrows these to PyroWave once the renderer exists; start every
    // attempt from the original choice so it can fall back again
    config.supportedVideoFormats = _initialVideoFormats;
    config.bitRate = _initialBitrate;
    // The host gets the controllers connected now, as in Qt
    config.gamepadMask = [ControllerSupport getConnectedGamepadMask:config];
    config.playStationGamepadMask = [ControllerSupport getConnectedPlayStationGamepadMask:config] & config.gamepadMask;
    [self startStream];
}

// The current attempt failed before the stream started
- (void)reconnectAttemptFailed:(NSString*)reason {
    if (_closing || !_reconnecting || _reconnectWhenActive || !_reconnectAttemptActive) {
        return;
    }
    _reconnectAttemptActive = NO;
    Log(LOG_W, @"Reconnect attempt %d failed: %@", _reconnectAttempt, reason);
    
    [self stopStreamThen:^{
        if (self->_closing || !self->_reconnecting || self->_reconnectWhenActive) {
            return;
        }
        int delay = 1 << MIN(self->_reconnectAttempt - 1, 3); // 1, 2, 4, 8 s
        CFTimeInterval elapsed = CFAbsoluteTimeGetCurrent() - self->_reconnectStartTime;
        if (self->_reconnectAttempt >= kReconnectMaxAttempts || elapsed + delay > kReconnectBudgetSeconds) {
            [self reconnectGaveUp:reason];
            return;
        }
        self->_reconnectSecondsLeft = delay;
        [self updateReconnectCountdown];
        self->_reconnectTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                                 target:self
                                                               selector:@selector(reconnectCountdownTick:)
                                                               userInfo:nil
                                                                repeats:YES];
    }];
}

- (void)updateReconnectCountdown {
    [self showReconnectStatus:[NSString stringWithFormat:@"%@Retrying in %d s (attempt %d of %d)...",
                               _reconnectTitle, _reconnectSecondsLeft, _reconnectAttempt + 1, kReconnectMaxAttempts]
                  cancellable:YES];
}

- (void)reconnectCountdownTick:(NSTimer*)timer {
    if (--_reconnectSecondsLeft > 0) {
        [self updateReconnectCountdown];
        return;
    }
    [_reconnectTimer invalidate];
    _reconnectTimer = nil;
    [self startReconnectAttempt];
}

- (void)reconnectSucceeded {
    Log(LOG_I, @"Reconnected after %d attempt(s)", _reconnectAttempt);
    _reconnecting = NO;
    _reconnectAttemptActive = NO;
    [self hideReconnectCancelButton];
}

// The host streams PyroWave at a geometry this client can't follow (see PyroWaveRenderer): stop the
// stream with the reason. Not a transport failure, so no auto-reconnect.
- (void)pyroWaveStreamUnsupported:(NSNotification*)notification {
    if (_closing) {
        return;
    }
    _reconnecting = NO;
    _reconnectWhenActive = NO;
    [_reconnectTimer invalidate];
    _reconnectTimer = nil;
    [_callbackGate close]; // the stop below must not raise its own termination alert
    [_streamMan stopStream];
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Stream Stopped"
                                                                   message:notification.userInfo[@"message"]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:alert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        [self returnToMainFrame];
    }]];
    [self presentAlertDismissingStreamMenu:alert];
}

- (void)reconnectGaveUp:(NSString*)reason {
    Log(LOG_W, @"Giving up reconnecting after %d attempt(s)", _reconnectAttempt);
    _reconnecting = NO;
    _videoShown = NO;
    [self hideReconnectCancelButton];
    [_spinner stopAnimating];
    _stageLabel.hidden = YES;
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    
    NSString* message = [NSString stringWithFormat:@"Moonlight couldn't reconnect to your host PC.\n\n%@", reason];
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Lost"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:alert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        [self returnToMainFrame];
    }]];
    [self presentAlertDismissingStreamMenu:alert];
}

- (void)reconnectCancelTapped {
    Log(LOG_I, @"User cancelled the reconnect");
    [self returnToMainFrame];
}

- (void)showReconnectStatus:(NSString*)text cancellable:(BOOL)cancellable {
    [_spinner startAnimating];
    [self.view bringSubviewToFront:_spinner];
    _stageLabel.text = text;
    [_stageLabel sizeToFit];
    _stageLabel.center = CGPointMake(self.view.bounds.size.width / 2, self.view.bounds.size.height / 2);
    _stageLabel.hidden = NO;
    [self.view bringSubviewToFront:_stageLabel];
    
#if TARGET_OS_TV
    // The focus engine can't reach a button here; Play/Pause (and Menu double press)
    // already end the stream
    if (cancellable) {
        _stageLabel.text = [text stringByAppendingString:@" Press Play/Pause to cancel."];
        [_stageLabel sizeToFit];
        _stageLabel.center = CGPointMake(self.view.bounds.size.width / 2, self.view.bounds.size.height / 2);
    }
#else
    if (!cancellable) {
        [self hideReconnectCancelButton];
        return;
    }
    if (_reconnectCancelButton == nil) {
        _reconnectCancelButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_reconnectCancelButton setTitle:@"Cancel" forState:UIControlStateNormal];
        [_reconnectCancelButton addTarget:self action:@selector(reconnectCancelTapped) forControlEvents:UIControlEventPrimaryActionTriggered];
        [self.view addSubview:_reconnectCancelButton];
    }
    [_reconnectCancelButton sizeToFit];
    _reconnectCancelButton.center = CGPointMake(self.view.bounds.size.width / 2,
                                                CGRectGetMaxY(_stageLabel.frame) + _reconnectCancelButton.bounds.size.height);
    _reconnectCancelButton.hidden = NO;
    [self.view bringSubviewToFront:_reconnectCancelButton];
#endif
}

- (void)hideReconnectCancelButton {
    _reconnectCancelButton.hidden = YES;
}


#if !TARGET_OS_TV
- (void)edgeSwiped:(UIScreenEdgePanGestureRecognizer*)gesture {
    // Wait for a deliberate swipe, so a tap or short drag near the edge of
    // the screen (like on a dock at the side of the host's desktop) doesn't
    // end the stream
    if (gesture.state != UIGestureRecognizerStateEnded ||
        [gesture translationInView:self.view].x < MIN_EXIT_SWIPE_DISTANCE) {
        return;
    }
    
    if (_hostRuntime.runtimeBitrateSupported) {
        // Vibeshine runtime bitrate: the same swipe opens the stream menu instead
        [self showStreamMenuIfSupported];
        return;
    }
    
    Log(LOG_I, @"User swiped to end stream");
    
    [self returnToMainFrame];
}
#endif

#pragma mark - Vibeshine in-stream menu (runtime bitrate)

// The stream-start tip names the stock gesture (disconnect): the host's runtime bitrate
// support is only known once the stream runs. When it is confirmed, say once per stream
// view that the same gesture now opens the menu, unless another toast is showing.
- (void)showStreamMenuHint {
    // Once per stream view: never again after a reconnect, even if a toast hid it
    if (_streamMenuHintShown) {
        return;
    }
    _streamMenuHintShown = YES;
    if (_warningLabel != nil && !_warningLabel.hidden) {
        return;
    }
#if TARGET_OS_TV
    // "Tap" as in the stock stream-start tip
    [self showToast:@"Tip: Tap the Play/Pause button on the Apple TV Remote to open the stream menu" duration:4];
#else
    [self showToast:@"Tip: Swipe from the left edge to open the stream menu" duration:4];
#endif
}

// Only when the host confirmed runtime bitrate (Vibeshine /api/abr/capabilities).
// Returns NO otherwise so the caller keeps the stock behaviour (disconnect).
- (BOOL)showStreamMenuIfSupported {
    if (!_hostRuntime.runtimeBitrateSupported) {
        return NO;
    }
    if (self.presentedViewController != nil) {
        // Already showing a menu or an alert
        return YES;
    }
    
    UIAlertController* menu = [UIAlertController alertControllerWithTitle:self.streamConfig.appName
                                                                  message:[NSString stringWithFormat:@"Bitrate: %@ Mbps", [StreamFrameViewController formatMbps:_hostRuntime.currentBitrateKbps]]
                                                           preferredStyle:UIAlertControllerStyleActionSheet];
    [menu addAction:[UIAlertAction actionWithTitle:@"Increase Bitrate" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self->_hostRuntime requestBitrateStep:1];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Decrease Bitrate" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self->_hostRuntime requestBitrateStep:-1];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Set Bitrate..." style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self showBitratePresetMenu];
    }]];
    // Not on host-control sessions (Remote Monitor/Input): their reconnect re-sends
    // /launch, which the host may refuse (same rule as Qt/Android)
    if (![self isHostControlSession]) {
        [menu addAction:[UIAlertAction actionWithTitle:@"Resolution..." style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
            [self showResolutionMenu];
        }]];
        [menu addAction:[UIAlertAction actionWithTitle:@"Frame Rate..." style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
            [self showFrameRateMenu];
        }]];
    }
    [menu addAction:[UIAlertAction actionWithTitle:@"Disconnect" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
        Log(LOG_I, @"User disconnected from the stream menu");
        [self returnToMainFrame];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentStreamMenu:menu];
    return YES;
}

- (void)showBitratePresetMenu {
    if (!_hostRuntime.runtimeBitrateSupported) {
        return;
    }
    
    UIAlertController* menu = [UIAlertController alertControllerWithTitle:@"Set Bitrate"
                                                                  message:[NSString stringWithFormat:@"Current: %@ Mbps", [StreamFrameViewController formatMbps:_hostRuntime.currentBitrateKbps]]
                                                           preferredStyle:UIAlertControllerStyleActionSheet];
    int maxKbps = MAX(_hostRuntime.maxBitrateKbps, _hostRuntime.currentBitrateKbps);
    for (NSNumber* mbps in @[@5, @10, @20, @30, @50, @80, @100, @150, @200, @300, @500, @800, @1000, @1500, @2000]) {
        int kbps = mbps.intValue * 1000;
        if (kbps > maxKbps) {
            break;
        }
        NSString* title = [NSString stringWithFormat:@"%d Mbps%@", mbps.intValue,
                           kbps == _hostRuntime.currentBitrateKbps ? @" (current)" : @""];
        [menu addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
            [self->_hostRuntime requestBitrateKbps:kbps];
        }]];
    }
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentStreamMenu:menu];
}

// Vibeshine remote-session join (the host app belongs to another client)
- (BOOL)isHostControlSession {
    return self.streamConfig.hostControl != HostControlNone;
}

// In-stream resolution / frame rate change (kiyor/moonlight-ios): only this stream's
// settings change; it reconnects (/resume) with them, the game keeps running.
- (void)showResolutionMenu {
    CGSize native = UIScreen.mainScreen.nativeBounds.size;
    int nativeWidth = ((int)MAX(native.width, native.height)) & ~1;
    int nativeHeight = ((int)MIN(native.width, native.height)) & ~1;
    NSArray<NSArray<NSNumber*>*>* modes = @[@[@1280, @720], @[@1920, @1080], @[@2560, @1440], @[@3840, @2160],
                                             @[@(nativeWidth), @(nativeHeight)]];
    
    UIAlertController* menu = [UIAlertController alertControllerWithTitle:@"Resolution"
                                                                  message:[NSString stringWithFormat:@"Current: %dx%d. The stream reconnects with the new resolution.",
                                                                           self.streamConfig.width, self.streamConfig.height]
                                                           preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSUInteger i = 0; i < modes.count; i++) {
        int width = modes[i][0].intValue, height = modes[i][1].intValue;
        if (i == modes.count - 1) {
            BOOL duplicate = NO;
            for (NSUInteger j = 0; j < i; j++) {
                duplicate |= modes[j][0].intValue == width && modes[j][1].intValue == height;
            }
            if (duplicate) {
                break;
            }
        }
        BOOL current = width == self.streamConfig.width && height == self.streamConfig.height;
        NSString* title = [NSString stringWithFormat:@"%@%dx%d%@", i == modes.count - 1 ? @"Native: " : @"",
                           width, height, current ? @" (current)" : @""];
        [menu addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
            [self applyStreamWidth:width height:height frameRate:self.streamConfig.frameRate];
        }]];
    }
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentStreamMenu:menu];
}

- (void)showFrameRateMenu {
    UIAlertController* menu = [UIAlertController alertControllerWithTitle:@"Frame Rate"
                                                                  message:[NSString stringWithFormat:@"Current: %d FPS. The stream reconnects with the new frame rate.",
                                                                           self.streamConfig.frameRate]
                                                           preferredStyle:UIAlertControllerStyleActionSheet];
    NSInteger maxFps = MAX(60, UIScreen.mainScreen.maximumFramesPerSecond);
#if TARGET_OS_TV
    if ([self tv120HzOutputAllowedForWidth:self.streamConfig.width height:self.streamConfig.height frameRate:120]) {
        maxFps = 120;
    }
#endif
    for (NSNumber* fps in @[@30, @60, @90, @120]) {
        if (fps.integerValue > maxFps && fps.intValue != self.streamConfig.frameRate) {
            continue;
        }
        NSString* title = [NSString stringWithFormat:@"%d FPS%@", fps.intValue,
                           fps.intValue == self.streamConfig.frameRate ? @" (current)" : @""];
        [menu addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
            [self applyStreamWidth:self.streamConfig.width height:self.streamConfig.height frameRate:fps.intValue];
        }]];
    }
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentStreamMenu:menu];
}

- (void)applyStreamWidth:(int)width height:(int)height frameRate:(int)frameRate {
    StreamConfiguration* config = self.streamConfig;
    if (width == config.width && height == config.height && frameRate == config.frameRate) {
        return;
    }
    if (_closing || _reconnecting || [self isHostControlSession]) {
        return;
    }
    Log(LOG_I, @"Changing stream to %dx%d %d FPS (reconnecting)", width, height, frameRate);
    config.width = width;
    config.height = height;
    config.frameRate = frameRate;
    if (config.pyroWaveBitrate > 0) {
        // PyroWave chosen: the standard-codec (fallback) bitrate is the stock default for the
        // stream mode (see MainFrameViewController), so it follows the new mode
        _initialBitrate = [TemporarySettings defaultBitrateForWidth:width height:height fps:frameRate];
    }
    [_streamView setStreamAspectRatio:(float)width / (float)height];
#if TARGET_OS_TV
    if (_settings.tv120HzOutput) {
        // Switches to (or back from) a 120 Hz mode for the new settings before reconnecting
        [self updatePreferredDisplayMode:YES];
    }
#endif
    [self beginReconnect:@"Applying new stream settings."];
}

- (void)presentStreamMenu:(UIAlertController*)menu {
    // Required for action sheets on iPad: anchor at the left edge we swiped from
    menu.popoverPresentationController.sourceView = self.view;
    menu.popoverPresentationController.sourceRect = CGRectMake(0, self.view.bounds.size.height / 2, 1, 1);
    [self presentViewController:menu animated:YES completion:nil];
}

+ (NSString*)formatMbps:(int)kbps {
    return (kbps % 1000) != 0 ? [NSString stringWithFormat:@"%.1f", kbps / 1000.0] : [NSString stringWithFormat:@"%d", kbps / 1000];
}

// Hardware keyboard Ctrl+Alt+Shift+Up/Down (StreamView); NO = not ours, send to the host
- (BOOL)hostBitrateStepRequested:(int)direction {
    if (!_hostRuntime.runtimeBitrateSupported) {
        return NO;
    }
    [_hostRuntime requestBitrateStep:direction];
    return YES;
}

- (void) connectionStarted {
    Log(LOG_I, @"Connection started");
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_reconnecting) {
            [self reconnectSucceeded];
        }
        
        // Leave the spinner spinning until it's obscured by
        // the first frame of video.
        self->_stageLabel.hidden = YES;
        self->_tipLabel.hidden = YES;
        
        [self->_streamView showOnScreenControls];
        
#if !TARGET_OS_TV
        // Native multi-touch needs the raw touches, so the zoom and pan gestures have to go
        if (self->_scrollView != nil && [self->_streamView isNativeTouchActive]) {
            self->_scrollView.panGestureRecognizer.enabled = NO;
            self->_scrollView.pinchGestureRecognizer.enabled = NO;
            self->_scrollView.delaysContentTouches = NO;
        }
#endif
        
        [self->_controllerSupport connectionEstablished];
        
        [self showLaunchWarnings:[self->_streamMan getLaunchWarnings]];
        
        [self->_hostRuntime stop];
        self->_hostRuntime = [[HostRuntimeControl alloc] initWithConfig:self.streamConfig];
        __weak StreamFrameViewController* weakSelf = self;
        self->_hostRuntime.toastHandler = ^(NSString* text) {
            [weakSelf showToast:text duration:3];
        };
        self->_hostRuntime.runtimeBitrateSupportedHandler = ^{
            [weakSelf showStreamMenuHint];
        };
        // Probes Vibeshine runtime bitrate; until it answers (and on stock hosts) the
        // stock exit gestures stay as they are
        [self->_hostRuntime start];
        
        if (self->_settings.statsOverlay) {
            [self->_statsUpdateTimer invalidate];
            self->_statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                                       target:self
                                                                     selector:@selector(updateStatsOverlay)
                                                                     userInfo:nil
                                                                      repeats:YES];
        }
    });
}

// The in-stream menu (runtime bitrate) may still be up when the stream ends; UIKit refuses to
// present a second controller over it, so close it first or the error alert would be lost.
- (void) presentAlertDismissingStreamMenu:(UIAlertController*)alert {
    if (self.presentedViewController != nil) {
        [self dismissViewControllerAnimated:NO completion:^{
            [self presentViewController:alert animated:YES completion:nil];
        }];
    }
    else {
        [self presentViewController:alert animated:YES completion:nil];
    }
}

- (void)connectionTerminated:(int)reportedErrorCode {
    Log(LOG_I, @"Connection terminated: %d", reportedErrorCode);
    
    // The stream this callback belongs to: a reconnect or quality change may replace
    // _streamMan while the port test below runs
    StreamManager* streamMan = _streamMan;
    
    // A -1 (control stream dropped without a termination message) can also be a game that
    // exited on the host (see StreamManager hostHasNoRunningGame). If the host runs no game
    // any more, end the stream like a normal game exit: no reconnect, no error. Asked before
    // the reconnect decision; this callback isn't on the main thread.
    int errorCode = reportedErrorCode;
    if (errorCode == -1 && !_closing && [streamMan hostHasNoRunningGame]) {
        errorCode = ML_ERROR_GRACEFUL_TERMINATION;
    }
    
    // Only a stream that was really up (video shown) reconnects, so a host that
    // can't start the stream doesn't loop
    if (_settings.autoReconnect && _videoShown && isTransportFailure(errorCode)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_closing) {
                return;
            }
            Log(LOG_I, @"Connection lost (%d); reconnecting automatically", errorCode);
            [self beginReconnect:@"Connection lost."];
        });
        return;
    }
    
    unsigned int portFlags = LiGetPortFlagsFromTerminationErrorCode(errorCode);
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_reconnecting || self->_reconnectWhenActive) {
            // A reconnect (quality change, backgrounding) took over meanwhile
            return;
        }
        // This stream is over: don't reconnect it when going to the background
        self->_videoShown = NO;
        [self->_hostRuntime stop];
        
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* title;
        NSString* message;
        
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            title = @"Connection Error";
            message = @"Your device's network connection is blocking Moonlight. Streaming may not work while connected to this network.";
        }
        else {
            switch (errorCode) {
                case ML_ERROR_GRACEFUL_TERMINATION:
                    [self returnToMainFrame];
                    return;
                    
                case ML_ERROR_NO_VIDEO_TRAFFIC:
                    title = @"Connection Error";
                    message = @"No video received from host.";
                    if (portFlags != 0) {
                        char failingPorts[256];
                        LiStringifyPortFlags(portFlags, "\n", failingPorts, sizeof(failingPorts));
                        message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
                    }
                    break;
                    
                case ML_ERROR_NO_VIDEO_FRAME:
                    title = @"Connection Error";
                    message = @"Your network connection isn't performing well. Reduce your video bitrate setting or try a faster connection.";
                    break;
                    
                case ML_ERROR_UNEXPECTED_EARLY_TERMINATION:
                case ML_ERROR_PROTECTED_CONTENT:
                    title = @"Connection Error";
                    message = @"Something went wrong on your host PC when starting the stream.\n\nMake sure you don't have any DRM-protected content open on your host PC. You can also try restarting your host PC.\n\nIf the issue persists, try reinstalling your GPU drivers and GeForce Experience.";
                    break;
                    
                case ML_ERROR_FRAME_CONVERSION:
                    title = @"Connection Error";
                    message = @"The host PC reported a fatal video encoding error.\n\nTry disabling HDR mode, changing the streaming resolution, or changing your host PC's display resolution.";
                    break;
                    
                default:
                {
                    NSString* errorString;
                    if (abs(errorCode) > 1000) {
                        // We'll assume large errors are hex values
                        errorString = [NSString stringWithFormat:@"%08X", (uint32_t)errorCode];
                    }
                    else {
                        // Smaller values will just be printed as decimal (probably errno.h values)
                        errorString = [NSString stringWithFormat:@"%d", errorCode];
                    }
                    
                    title = @"Connection Terminated";
                    message = [NSString stringWithFormat: @"The connection was terminated\n\nError code: %@", errorString];
                    if ([TemporarySettings networkGraceMayHaveGivenUp:self->_settings.networkDropGrace errorCode:errorCode]) {
                        message = [NSString stringWithFormat:@"The connection stayed silent for longer than the %d-second wait set in \"Wait Through Network Dropouts\", or the host ended the session. If the host gave up first, raise its Ping Timeout and, on Vibeshine, its Control Peer Timeout as well.\n\n%@",
                                   self->_settings.networkDropGrace, message];
                    }
                    break;
                }
            }
        }
        
        UIAlertController* conTermAlert = [UIAlertController alertControllerWithTitle:title
                                                                              message:message
                                                                       preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:conTermAlert];
        [conTermAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentAlertDismissingStreamMenu:conTermAlert];
    });

    [streamMan stopStream];
}

- (void) stageStarting:(const char*)stageName {
    Log(LOG_I, @"Starting %s", stageName);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_reconnecting) {
            // Keep showing the reconnect status
            return;
        }
        NSString* lowerCase = [NSString stringWithFormat:@"%s in progress...", stageName];
        NSString* titleCase = [[[lowerCase substringToIndex:1] uppercaseString] stringByAppendingString:[lowerCase substringFromIndex:1]];
        [self->_stageLabel setText:titleCase];
        [self->_stageLabel sizeToFit];
        self->_stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self->_stageLabel.center.y);
    });
}

- (void) stageComplete:(const char*)stageName {
}

- (void) stageFailed:(const char*)stageName withError:(int)errorCode portTestFlags:(int)portTestFlags {
    Log(LOG_I, @"Stage %s failed: %d", stageName, errorCode);
    StreamManager* streamMan = _streamMan; // see connectionTerminated
    
    // Vibeshine answers RTSP 503 (Service Unavailable) when the host refuses to start the stream,
    // e.g. a startup request was canceled or expired while waiting for lifecycle ownership. The RTSP
    // server answered, so a port test can't explain it and would wrongly suggest a firewall problem.
    // Stock Sunshine/GFE don't send 503 here, so their path is unchanged.
    BOOL hostRefused = strcmp(stageName, LiGetStageName(STAGE_RTSP_HANDSHAKE)) == 0 && errorCode == 503;
    unsigned int portTestResults = hostRefused ? ML_TEST_RESULT_INCONCLUSIVE :
        LiTestClientConnectivity(CONN_TEST_SERVER, 443, portTestFlags);

    NSString* stage = @(stageName);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_reconnecting) {
            [self reconnectAttemptFailed:[NSString stringWithFormat:@"%@ failed with error %d", stage, errorCode]];
            return;
        }
        
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* message = [NSString stringWithFormat:@"%s failed with error %d", stageName, errorCode];
        if (hostRefused) {
            Log(LOG_W, @"RTSP handshake refused with 503; the host could not start the stream");
            message = @"The host could not start the stream (RTSP 503).\n\nCheck the host's streaming logs for the cause.";
        }
        else if (portTestFlags != 0) {
            char failingPorts[256];
            LiStringifyPortFlags(portTestFlags, "\n", failingPorts, sizeof(failingPorts));
            message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
        }
        // Vibeshine canary (7f767e0fe) rejects ANNOUNCE with RTSP 400 when the bitrate plus FEC
        // overhead exceeds its pacing_max_bitrate_kbps. common-c reports only the status code,
        // so this is a hint, not a diagnosis. GFE never gets it.
        if (strcmp(stageName, LiGetStageName(STAGE_RTSP_HANDSHAKE)) == 0 && errorCode == 400 &&
            !self.streamConfig.isNvidiaServerSoftware) {
            Log(LOG_W, @"RTSP handshake rejected with 400; on Vibeshine hosts this may mean the requested bitrate/FPS exceeds the host's video pacing limit");
            message = [message stringByAppendingString:@"\n\nThe host refused the stream settings. This may be because the requested bitrate or frame rate (plus FEC overhead) exceeds the host's video pacing limit. If so, lowering the bitrate or frame rate may help."];
        }
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            message = [message stringByAppendingString:@"\n\nYour device's network connection is blocking Moonlight. Streaming may not work while connected to this network."];
        }
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Failed"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentAlertDismissingStreamMenu:alert];
    });
    
    [streamMan stopStream];
}

- (void) launchFailed:(NSString*)message {
    Log(LOG_I, @"Launch failed: %@", message);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_reconnecting) {
            [self reconnectAttemptFailed:message];
            return;
        }
        
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Error"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentAlertDismissingStreamMenu:alert];
    });
}

- (void)rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor {
    Log(LOG_I, @"Rumble on gamepad %d: %04x %04x", controllerNumber, lowFreqMotor, highFreqMotor);
    
    [_controllerSupport rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

- (void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger {
    Log(LOG_I, @"Trigger rumble on gamepad %d: %04x %04x", controllerNumber, leftTrigger, rightTrigger);
    
    [_controllerSupport rumbleTriggers:controllerNumber leftTrigger:leftTrigger rightTrigger:rightTrigger];
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    Log(LOG_I, @"Set motion state on gamepad %d: %02x %u Hz", controllerNumber, motionType, reportRateHz);
    
    [_controllerSupport setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

- (void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    Log(LOG_I, @"Set controller LED on gamepad %d: l%02x%02x%02x", controllerNumber, r, g, b);
    
    [_controllerSupport setControllerLed:controllerNumber r:r g:g b:b];
}

- (void)connectionStatusUpdate:(int)status {
    Log(LOG_W, @"Connection status update: %d", status);

    // The stats overlay takes precedence over these warnings
    if (_statsUpdateTimer != nil) {
        return;
    }
    
    dispatch_async(dispatch_get_main_queue(), ^{
        switch (status) {
            case CONN_STATUS_OKAY:
                self->_connectionWarningText = nil;
                break;
                
            case CONN_STATUS_POOR:
                if ([self->_streamConfig negotiatedBitrate] > 5000) {
                    self->_connectionWarningText = @"Slow connection to PC\nReduce your bitrate";
                }
                else {
                    self->_connectionWarningText = @"Poor connection to PC";
                }
                break;
        }
        [self updateWarningOverlay];
    });
}

// PyroWave severe packet loss (posted by PyroWaveRenderer on the main queue when it changes)
- (void)pyroWavePacketLossWarning:(NSNotification*)notification {
    // Posted with object:nil, so it isn't filtered by the callback gate on its own: drop posts
    // that arrive while the stream is stopped or paused for a reconnect (a stale "visible" from
    // the old renderer would otherwise stay up through the next stream)
    if ([_callbackGate openTarget] == nil) return;
    BOOL visible = [notification.userInfo[@"visible"] boolValue];
    _pyroWaveLossWarningText = visible ? notification.userInfo[@"message"] : nil;
    Log(LOG_W, @"PyroWave packet-loss warning %s", visible ? "shown" : "cleared");
    [self updateWarningOverlay];
}

- (void)updateWarningOverlay {
    // The stats overlay takes precedence over these warnings
    if (_statsUpdateTimer != nil) {
        return;
    }
    NSMutableArray<NSString*>* lines = [NSMutableArray array];
    if (_connectionWarningText != nil) [lines addObject:_connectionWarningText];
    if (_pyroWaveLossWarningText != nil) [lines addObject:_pyroWaveLossWarningText];
    [self updateOverlayText:lines.count ? [lines componentsJoinedByString:@"\n"] : nil];
}

#if TARGET_OS_TV
#pragma mark - 120 Hz HDMI output

// The opt-in setting is on, the stream is 1080p/1440p at 120 FPS and the HDMI output offers a
// 120 Hz mode of that size
- (BOOL)tv120HzOutputAllowedForWidth:(int)width height:(int)height frameRate:(int)frameRate {
    return _settings.tv120HzOutput && frameRate == 120 &&
           [TvHdmiModeSwitcher hdmiOffers120HzForWidth:width height:height];
}

// Switches the HDMI output to the 120 Hz mode the stream wants (HDR10 or SDR), or back to the
// mode from before when the stream no longer wants one
- (void)update120HzOutputHdr:(BOOL)hdr {
    StreamConfiguration* config = self.streamConfig;
    if (!_closing && _settings.tv120HzOutput && config.frameRate == 120 &&
        [TvHdmiModeSwitcher isSupportedStreamWidth:config.width height:config.height]) {
        if (_hdmi120Hz == nil) {
            _hdmi120Hz = [[TvHdmiModeSwitcher alloc] init];
        }
        if ([_hdmi120Hz switchTo120HzForWidth:config.width height:config.height hdr:hdr]) {
            return;
        }
        if (hdr && _hdmi120Hz.switched) {
            // No HDR10 120 Hz mode: stay in the SDR one
            return;
        }
    }
    [_hdmi120Hz restore];
}
#endif

- (void) updatePreferredDisplayMode:(BOOL)streamActive {
#if TARGET_OS_TV
    UIWindow* window = self.view.window;
    if (window == nil) {
        window = [[[UIApplication sharedApplication] delegate] window];
    }
    if (window == nil) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                window = ((UIWindowScene*)scene).windows.firstObject;
                if (window != nil) {
                    break;
                }
            }
        }
    }
    AVDisplayManager* displayManager = [window avDisplayManager];
    
    // 120 Hz HDMI Output (opt-in; does nothing when off or not possible)
    if (streamActive) {
        // Drop display criteria from an earlier non-120 Hz mode (in-stream frame rate
        // change) before switching, so tvOS doesn't apply them over the 120 Hz mode
        if (!_closing && displayManager.preferredDisplayCriteria != nil &&
            [self tv120HzOutputAllowedForWidth:self.streamConfig.width
                                        height:self.streamConfig.height
                                     frameRate:self.streamConfig.frameRate]) {
            displayManager.preferredDisplayCriteria = nil;
        }
        [self update120HzOutputHdr:LiGetCurrentHostDisplayHdrMode()];
    }
    else {
        [_hdmi120Hz restore];
    }
    // While it has switched the HDMI output, it owns the display mode: stock display criteria
    // would ask tvOS for another mode, so none are set (and an unset one isn't set again)
    BOOL hdmi120HzActive = _hdmi120Hz.switched;
    
    // This logic comes from Kodi and MrMC
    if (streamActive && !hdmi120HzActive) {
        int dynamicRange;
        
        if (LiGetCurrentHostDisplayHdrMode()) {
            dynamicRange = 2; // HDR10
        }
        else {
            dynamicRange = 0; // SDR
        }
        
        AVDisplayCriteria* displayCriteria = [[AVDisplayCriteria alloc] initWithRefreshRate:(float)self.streamConfig.frameRate
                                                                          videoDynamicRange:dynamicRange];
        displayManager.preferredDisplayCriteria = displayCriteria;
    }
    else if (!hdmi120HzActive || displayManager.preferredDisplayCriteria != nil) {
        // Switch back to the default display mode
        displayManager.preferredDisplayCriteria = nil;
    }
#endif
}

- (void) setHdrMode:(bool)enabled {
    Log(LOG_I, @"HDR is now: %s", enabled ? "active" : "inactive");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePreferredDisplayMode:YES];
    });
}

- (void) videoContentShown {
    _videoShown = YES;
    [_spinner stopAnimating];
    [self.view setBackgroundColor:[UIColor blackColor]];
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    // Dispose of any resources that can be recreated.
}

- (void)gamepadPresenceChanged {
#if !TARGET_OS_TV
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];
#endif
}

- (void)mousePresenceChanged {
#if !TARGET_OS_TV
    [self setNeedsUpdateOfPrefersPointerLocked];
#endif
}

- (void) streamExitRequested {
    Log(LOG_I, @"Gamepad combo requested stream exit");
    
    [self returnToMainFrame];
}

- (void)userInteractionBegan {
    // Disable hiding home bar when user is interacting.
    // iOS will force it to be shown anyway, but it will
    // also discard our edges deferring system gestures unless
    // we willingly give up home bar hiding preference.
    _userIsInteracting = YES;
#if !TARGET_OS_TV
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];
#endif
}

- (void)userInteractionEnded {
    // Enable home bar hiding again if conditions allow
    _userIsInteracting = NO;
#if !TARGET_OS_TV
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];
#endif
}

#if !TARGET_OS_TV
// Require a confirmation when streaming to activate a system gesture
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    if ([_controllerSupport getConnectedGamepadCount] > 0 &&
        [_streamView getCurrentOscState] == OnScreenControlsLevelOff &&
        _userIsInteracting == NO) {
        // Autohide the home bar when a gamepad is connected
        // and the on-screen controls are disabled. We can't
        // do this all the time because any touch on the display
        // will cause the home indicator to reappear, and our
        // preferredScreenEdgesDeferringSystemGestures will also
        // be suppressed (leading to possible errant exits of the
        // stream).
        return YES;
    }
    
    return NO;
}

- (UIVerticalBarBehavior)preferredVerticalBarBehavior API_AVAILABLE(ios(27.1)) {
    // The stream is fullscreen video, so keep the vertical bar on
    // displays like the inner display of iPhone Duo out of the way
    return UIVerticalBarBehaviorDisabled;
}

- (BOOL)prefersPointerLocked {
    // Pointer lock breaks the UIKit mouse APIs, which is a problem because
    // GCMouse is horribly broken on iOS 14.0 for certain mice. Only lock
    // the cursor if there is a GCMouse present.
    return [GCMouse mice].count > 0;
}
#endif

@end
