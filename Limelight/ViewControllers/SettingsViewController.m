//
//  SettingsViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/27/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "SettingsViewController.h"
#import "TemporarySettings.h"
#import "RumbleShaper.h"
#import "DebugLogExport.h"
#import "DataManager.h"

#import <VideoToolbox/VideoToolbox.h>
#import <AVFoundation/AVFoundation.h>

@implementation SettingsViewController {
    NSInteger _bitrate;
    NSInteger _lastSelectedResolutionIndex;
    UIColor* _bitrateLabelColor;
    UILabel* _pyroWaveBitrateNote;
    BOOL _pyroWaveWasChosen;
    UILabel* _pyroWaveHoldLabel;
    UISegmentedControl* _pyroWaveHoldSelector;
    UILabel* _yuv444Label;
    UISegmentedControl* _yuv444Selector;
    
    // Code-built "Vibeshine Host Options" section (storyboards untouched)
    CGFloat _vibeNextY;
    UISegmentedControl* _virtualDisplaySelector;
    UILabel* _virtualDisplayScaleLabel;
    UISlider* _virtualDisplayScaleSlider;
    UITextField* _clientNameField;
    UISegmentedControl* _clientVrrSelector;
    UISegmentedControl* _autoReconnectSelector;
    UISegmentedControl* _rumbleFeelSelector;
    UILabel* _rumbleIntensityLabel;
    UISlider* _rumbleIntensitySlider;
    UISegmentedControl* _debugLoggingSelector;
    UIButton* _exportLogsButton;
    UILabel* _debugLogStatusLabel;
}

@dynamic overrideUserInterfaceStyle;

static NSString* bitrateFormat = @"Bitrate: %.1f Mbps";
// Shown under the codec options. The low-bitrate hint is worded as on our Qt and Android clients.
static NSString* const pyroWaveLowBitrateHint = @"PyroWave needs at least 200 Mbps; below that the picture loses detail.";
static NSString* const pyroWaveBitrateNoteText = @"PyroWave uses the Bitrate slider above, which goes up to 3000 Mbps while PyroWave is chosen. PyroWave needs at least 200 Mbps; below that the picture loses detail.";
// The slider's notches: fine steps at low bitrates, coarser above. Moonlight Qt and Android use
// the same notches (bitrate-slider-fine-control), so every client offers the same values.
static const int bitrateTable[] = {
    500,
    1000,
    1500,
    2000,
    2500,
    3000,
    4000,
    5000,
    6000,
    7000,
    8000,
    9000,
    10000,
    12000,
    15000,
    18000,
    20000,
    25000,
    30000,
    40000,
    50000,
    60000,
    70000,
    80000,
    100000,
    120000,
    150000,
    200000,
    250000,
    300000,
    350000,
    400000,
    450000,
    500000,
    // No client-side cap (owner decision 10): up to 2000 Mbps, the most a Sunshine/Vibeshine
    // host can encode (STOCK_BITRATE_MAX_KBPS). Same entries as the tvOS Bitrate list.
    600000,
    700000,
    800000,
    900000,
    1000000,
    1250000,
    1500000,
    1750000,
    2000000,
};

// PyroWave (Vibeshine extension) is an intra-only codec that needs far more bandwidth
// than H.264/HEVC/AV1. It uses the same bitrate setting; while it is chosen the slider
// goes from 5 to 3000 Mbps (as Moonlight Qt's). The tvOS Settings.bundle list has the
// same values above 500 Mbps.
static const int pyroWaveBitrateTable[] = {
    5000,
    6000,
    7000,
    8000,
    9000,
    10000,
    12000,
    15000,
    18000,
    20000,
    25000,
    30000,
    40000,
    50000,
    60000,
    70000,
    80000,
    100000,
    120000,
    150000,
    200000,
    250000,
    300000,
    350000,
    400000,
    450000,
    500000,
    600000,
    700000,
    800000,
    900000,
    1000000,
    1250000,
    1500000,
    1750000,
    2000000,
    2500000,
    3000000,
};

const int RESOLUTION_TABLE_SIZE = 7;
const int RESOLUTION_TABLE_CUSTOM_INDEX = RESOLUTION_TABLE_SIZE - 1;
CGSize resolutionTable[RESOLUTION_TABLE_SIZE];

// The slider's table: the stock one, or the wider PyroWave one while PyroWave is chosen
-(const int*)currentBitrateTable:(int*)count {
    if ([self getChosenCodecPreference] == CODEC_PREF_PYROWAVE) {
        *count = sizeof(pyroWaveBitrateTable) / sizeof(*pyroWaveBitrateTable);
        return pyroWaveBitrateTable;
    }
    *count = sizeof(bitrateTable) / sizeof(*bitrateTable);
    return bitrateTable;
}

// Index of the notch nearest to bitrate (ties go to the lower one), as on Qt and Android
-(int)getSliderValueForBitrate:(NSInteger)bitrate {
    int count;
    const int* table = [self currentBitrateTable:&count];
    int best = 0;
    
    for (int i = 1; i < count; i++) {
        if (labs(table[i] - bitrate) < labs(table[best] - bitrate)) {
            best = i;
        }
    }
    
    return best;
}

// Range and notch for the current codec. A bitrate between notches (a default, a migrated
// value) is shown exactly with the handle on the nearest notch; it is only replaced when the
// user moves the slider (bitrateSliderMoved).
-(void)configureBitrateSlider {
    int count;
    [self currentBitrateTable:&count];
    [self.bitrateSlider setMinimumValue:0];
    [self.bitrateSlider setMaximumValue:count - 1];
    [self.bitrateSlider setValue:[self getSliderValueForBitrate:_bitrate] animated:YES];
    [self updateBitrateText];
}

// This view is rooted at a ScrollView. To make it scrollable,
// we'll update content size here.
-(void)viewDidLayoutSubviews {
    CGFloat highestViewY = 0;
    
    // Enumerate the scroll view's subviews looking for the
    // highest view Y value to set our scroll view's content
    // size.
    for (UIView* view in self.scrollView.subviews) {
        // UIScrollViews have 2 default child views
        // which represent the horizontal and vertical scrolling
        // indicators. Ignore any views we don't recognize.
        if (![view isKindOfClass:[UILabel class]] &&
            ![view isKindOfClass:[UISegmentedControl class]] &&
            ![view isKindOfClass:[UISlider class]]) {
            continue;
        }
        
        CGFloat currentViewY = view.frame.origin.y + view.frame.size.height;
        if (currentViewY > highestViewY) {
            highestViewY = currentViewY;
        }
    }
    
    // Add a bit of padding so the view doesn't end right at the button of the display
    self.scrollView.contentSize = CGSizeMake(self.scrollView.contentSize.width,
                                             highestViewY + 20);
}

// Adjust the subviews for the safe area on the iPhone X.
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    
    if (@available(iOS 11.0, *)) {
        for (UIView* view in self.view.subviews) {
            // HACK: The official safe area is much too large for our purposes
            // so we'll just use the presence of any safe area to indicate we should
            // pad by 20.
            if (self.view.safeAreaInsets.left >= 20 || self.view.safeAreaInsets.right >= 20) {
                view.frame = CGRectMake(view.frame.origin.x + 20, view.frame.origin.y, view.frame.size.width, view.frame.size.height);
            }
        }
    }
}

BOOL isCustomResolution(CGSize res) {
    if (res.width == 0 && res.height == 0) {
        return NO;
    }
    
    for (int i = 0; i < RESOLUTION_TABLE_CUSTOM_INDEX; i++) {
        if (res.width == resolutionTable[i].width && res.height == resolutionTable[i].height) {
            return NO;
        }
    }
    
    return YES;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    // Always run settings in dark mode because we want the light fonts
    if (@available(iOS 13.0, tvOS 13.0, *)) {
        self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    }
    
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* currentSettings = [dataMan getSettings];
    
    // Shown as is; the slider handle goes to the nearest notch once the codec (which picks the
    // slider's range) is known
    _bitrate = [currentSettings.bitrate intValue];

    // Get the size of the screen with and without safe area insets
    UIWindow *window = UIApplication.sharedApplication.windows.firstObject;
    CGFloat screenScale = window.screen.scale;
    CGFloat safeAreaWidth = (window.frame.size.width - window.safeAreaInsets.left - window.safeAreaInsets.right) * screenScale;
    CGFloat fullScreenWidth = window.frame.size.width * screenScale;
    CGFloat fullScreenHeight = window.frame.size.height * screenScale;
    
    self.resolutionDisplayView.layer.cornerRadius = 10;
    self.resolutionDisplayView.clipsToBounds = YES;
    UITapGestureRecognizer *resolutionDisplayViewTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(resolutionDisplayViewTapped:)];
    [self.resolutionDisplayView addGestureRecognizer:resolutionDisplayViewTap];
    
    resolutionTable[0] = CGSizeMake(640, 360);
    resolutionTable[1] = CGSizeMake(1280, 720);
    resolutionTable[2] = CGSizeMake(1920, 1080);
    resolutionTable[3] = CGSizeMake(3840, 2160);
    resolutionTable[4] = CGSizeMake(safeAreaWidth, fullScreenHeight);
    resolutionTable[5] = CGSizeMake(fullScreenWidth, fullScreenHeight);
    resolutionTable[6] = CGSizeMake([currentSettings.width integerValue], [currentSettings.height integerValue]); // custom initial value
    
    // Don't populate the custom entry unless we have a custom resolution
    if (!isCustomResolution(resolutionTable[6])) {
        resolutionTable[6] = CGSizeMake(0, 0);
    }
    
    NSInteger framerate;
    switch ([currentSettings.framerate integerValue]) {
        case 30:
            framerate = 0;
            break;
        default:
        case 60:
            framerate = 1;
            break;
        case 120:
            framerate = 2;
            break;
    }

    NSInteger resolution = 1;
    for (int i = 0; i < RESOLUTION_TABLE_SIZE; i++) {
        if ((int) resolutionTable[i].height == [currentSettings.height intValue]
            && (int) resolutionTable[i].width == [currentSettings.width intValue]) {
            resolution = i;
            break;
        }
    }

    // Only show the 120 FPS option if we have a > 60-ish Hz display
    bool enable120Fps = false;
    if (@available(iOS 10.3, tvOS 10.3, *)) {
        if ([UIScreen mainScreen].maximumFramesPerSecond > 62) {
            enable120Fps = true;
        }
    }
    if (!enable120Fps) {
        [self.framerateSelector removeSegmentAtIndex:2 animated:NO];
    }

    // Disable codec selector segments for unsupported codecs
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
    if (!VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1))
#endif
    {
        [self.codecSelector removeSegmentAtIndex:2 animated:NO];
    }
    if (!VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
        [self.codecSelector removeSegmentAtIndex:1 animated:NO];

        // Only enable the 4K option for "recent" devices. We'll judge that by whether
        // they support HEVC decoding (A9 or later).
        [self.resolutionSelector setEnabled:NO forSegmentAtIndex:3];
    }
    // PyroWave goes right before Auto, which stays the last segment. It is only
    // used if the host advertises it (otherwise the stock codecs are used).
    [self.codecSelector insertSegmentWithTitle:@"PyroWave" atIndex:self.codecSelector.numberOfSegments - 1 animated:NO];
    switch (currentSettings.preferredCodec) {
        case CODEC_PREF_PYROWAVE:
            [self.codecSelector setSelectedSegmentIndex:self.codecSelector.numberOfSegments - 2];
            break;
            
        case CODEC_PREF_AUTO:
            [self.codecSelector setSelectedSegmentIndex:self.codecSelector.numberOfSegments - 1];
            break;
            
        // AV1 / HEVC sit at fixed positions only if this device kept their segments; otherwise
        // (e.g. a preference restored from a device with AV1 decode) that position now holds
        // PyroWave, which must never be selected implicitly -> fall back to Auto as upstream does.
        case CODEC_PREF_AV1:
            [self.codecSelector setSelectedSegmentIndex:2 < self.codecSelector.numberOfSegments - 2 ? 2 : self.codecSelector.numberOfSegments - 1];
            break;
            
        case CODEC_PREF_HEVC:
            [self.codecSelector setSelectedSegmentIndex:1 < self.codecSelector.numberOfSegments - 2 ? 1 : self.codecSelector.numberOfSegments - 1];
            break;
            
        case CODEC_PREF_H264:
            [self.codecSelector setSelectedSegmentIndex:0];
            break;
    }
    
    if (!VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) || !(AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10)) {
        [self.hdrSelector removeAllSegments];
        [self.hdrSelector insertSegmentWithTitle:@"Unsupported on this device" atIndex:0 animated:NO];
        [self.hdrSelector setEnabled:NO];
    }
    else {
        [self.hdrSelector setSelectedSegmentIndex:currentSettings.enableHdr ? 1 : 0];
    }
    
    [self.touchModeSelector setSelectedSegmentIndex:currentSettings.absoluteTouchMode ? 1 : 0];
    [self.touchModeSelector addTarget:self action:@selector(touchModeChanged) forControlEvents:UIControlEventValueChanged];
    [self.statsOverlaySelector setSelectedSegmentIndex:currentSettings.statsOverlay ? 1 : 0];
    [self.pencilAsPenSelector setSelectedSegmentIndex:currentSettings.pencilAsPen ? 1 : 0];
    [self.btMouseSelector setSelectedSegmentIndex:currentSettings.btMouseSupport ? 1 : 0];
    [self.optimizeSettingsSelector setSelectedSegmentIndex:currentSettings.optimizeGames ? 1 : 0];
    [self.framePacingSelector setSelectedSegmentIndex:currentSettings.useFramePacing ? 1 : 0];
    [self.multiControllerSelector setSelectedSegmentIndex:currentSettings.multiController ? 1 : 0];
    [self.swapABXYButtonsSelector setSelectedSegmentIndex:currentSettings.swapABXYButtons ? 1 : 0];
    [self.audioOnPCSelector setSelectedSegmentIndex:currentSettings.playAudioOnPC ? 1 : 0];
    NSInteger onscreenControls = [currentSettings.onscreenControls integerValue];
    _lastSelectedResolutionIndex = resolution;
    [self.resolutionSelector setSelectedSegmentIndex:resolution];
    [self.resolutionSelector addTarget:self action:@selector(newResolutionChosen) forControlEvents:UIControlEventValueChanged];
    [self.framerateSelector setSelectedSegmentIndex:framerate];
    [self.framerateSelector addTarget:self action:@selector(updateBitrate) forControlEvents:UIControlEventValueChanged];
    [self.onscreenControlSelector setSelectedSegmentIndex:onscreenControls];
    [self.onscreenControlSelector setEnabled:!currentSettings.absoluteTouchMode];
    _bitrateLabelColor = self.bitrateLabel.textColor;
    self.bitrateLabel.adjustsFontSizeToFitWidth = YES;
    [self.bitrateSlider addTarget:self action:@selector(bitrateSliderMoved) forControlEvents:UIControlEventValueChanged];
    [self configureBitrateSlider];
    [self updateResolutionDisplayViewText];
    [self addPyroWaveSettings:currentSettings];
    
    [self addVibeshineSettings:currentSettings];
}

// Appends the PyroWave rows below the storyboard's (fixed-frame) settings.
- (void) addPyroWaveSettings:(TemporarySettings*)currentSettings {
    CGFloat bottom = 0;
    for (UIView* view in self.scrollView.subviews) {
        if ([view isKindOfClass:[UILabel class]] || [view isKindOfClass:[UISegmentedControl class]] ||
            [view isKindOfClass:[UISlider class]]) {
            bottom = MAX(bottom, CGRectGetMaxY(view.frame));
        }
    }
    CGRect labelFrame = self.bitrateLabel.frame;
    CGFloat labelToControl = self.bitrateSlider.frame.origin.y - labelFrame.origin.y;
    
    // PyroWave has no bitrate of its own (one bitrate setting on every client): this note
    // explains the wider Bitrate slider and warns below 200 Mbps
    _pyroWaveBitrateNote = [[UILabel alloc] init];
    _pyroWaveBitrateNote.font = [UIFont systemFontOfSize:13];
    _pyroWaveBitrateNote.numberOfLines = 0;
    // Sized for the longer of its two texts (as addVibeLabel sizes its labels)
    _pyroWaveBitrateNote.text = pyroWaveBitrateNoteText;
    CGFloat noteWidth = self.bitrateSlider.frame.size.width;
    CGSize noteSize = [_pyroWaveBitrateNote sizeThatFits:CGSizeMake(noteWidth, CGFLOAT_MAX)];
    _pyroWaveBitrateNote.frame = CGRectMake(labelFrame.origin.x, bottom + 20, noteWidth, MAX(21, ceil(noteSize.height)));
    [self.scrollView addSubview:_pyroWaveBitrateNote];
    
    _pyroWaveHoldLabel = [[UILabel alloc] initWithFrame:CGRectMake(labelFrame.origin.x, CGRectGetMaxY(_pyroWaveBitrateNote.frame) + 20,
                                                                   labelFrame.size.width, labelFrame.size.height)];
    _pyroWaveHoldLabel.font = self.bitrateLabel.font;
    _pyroWaveHoldLabel.textColor = self.bitrateLabel.textColor;
    _pyroWaveHoldLabel.adjustsFontSizeToFitWidth = YES;
    _pyroWaveHoldLabel.text = @"Hold Last Good PyroWave Frame";
    [self.scrollView addSubview:_pyroWaveHoldLabel];
    
    CGRect selectorFrame = self.statsOverlaySelector.frame;
    _pyroWaveHoldSelector = [[UISegmentedControl alloc] initWithItems:@[@"No", @"Yes"]];
    _pyroWaveHoldSelector.frame = CGRectMake(selectorFrame.origin.x, _pyroWaveHoldLabel.frame.origin.y + labelToControl,
                                             selectorFrame.size.width, selectorFrame.size.height);
    _pyroWaveHoldSelector.selectedSegmentIndex = currentSettings.pyroWaveHoldLastFrame ? 1 : 0;
    [self.scrollView addSubview:_pyroWaveHoldSelector];
    
    _yuv444Label = [[UILabel alloc] initWithFrame:CGRectMake(labelFrame.origin.x, CGRectGetMaxY(_pyroWaveHoldSelector.frame) + 20,
                                                             labelFrame.size.width, labelFrame.size.height)];
    _yuv444Label.font = self.bitrateLabel.font;
    _yuv444Label.textColor = self.bitrateLabel.textColor;
    _yuv444Label.adjustsFontSizeToFitWidth = YES;
    _yuv444Label.text = @"YUV 4:4:4 (PyroWave)";
    [self.scrollView addSubview:_yuv444Label];
    
    _yuv444Selector = [[UISegmentedControl alloc] initWithItems:@[@"No", @"Yes"]];
    _yuv444Selector.frame = CGRectMake(selectorFrame.origin.x, _yuv444Label.frame.origin.y + labelToControl,
                                       selectorFrame.size.width, selectorFrame.size.height);
    _yuv444Selector.selectedSegmentIndex = currentSettings.enableYUV444 ? 1 : 0;
    [self.scrollView addSubview:_yuv444Selector];
    
    _pyroWaveWasChosen = [self getChosenCodecPreference] == CODEC_PREF_PYROWAVE;
    [self.codecSelector addTarget:self action:@selector(codecChanged) forControlEvents:UIControlEventValueChanged];
    [self updatePyroWaveSettingsState];
}

- (void) codecChanged {
    // PyroWave's useful bitrates are an order of magnitude above the other codecs'. One rule
    // on all our clients: choosing PyroWave raises the bitrate to at least the 200 Mbps it
    // needs; leaving PyroWave sets the stock default for the chosen resolution and frame rate.
    BOOL pyroWave = [self getChosenCodecPreference] == CODEC_PREF_PYROWAVE;
    if (pyroWave && !_pyroWaveWasChosen) {
        // At least what PyroWave needs
        _bitrate = MAX(_bitrate, (NSInteger)PYROWAVE_BITRATE_WARN_KBPS);
    }
    else if (!pyroWave && _pyroWaveWasChosen) {
        // Back to the stock default; the PyroWave value would be far too high
        _bitrate = [TemporarySettings defaultBitrateForWidth:[self getChosenStreamWidth]
                                                      height:[self getChosenStreamHeight]
                                                         fps:[self getChosenFrameRate]];
    }
    _pyroWaveWasChosen = pyroWave;
    
    // PyroWave's slider is 5-3000 Mbps; other codecs' 0.5-2000 Mbps
    [self configureBitrateSlider];
    [self updatePyroWaveSettingsState];
}

- (void) updatePyroWaveSettingsState {
    BOOL pyroWave = [self getChosenCodecPreference] == CODEC_PREF_PYROWAVE;
    _pyroWaveHoldSelector.enabled = pyroWave;
    _yuv444Selector.enabled = pyroWave;
    _pyroWaveHoldLabel.alpha = _yuv444Label.alpha = pyroWave ? 1.0 : 0.5;
    [self updatePyroWaveBitrateNote];
}

- (BOOL) pyroWaveBitrateTooLow {
    return [self getChosenCodecPreference] == CODEC_PREF_PYROWAVE && _bitrate < PYROWAVE_BITRATE_WARN_KBPS;
}

- (void) updatePyroWaveBitrateNote {
    if (_pyroWaveBitrateNote == nil) {
        return;
    }
    if ([self pyroWaveBitrateTooLow]) {
        _pyroWaveBitrateNote.text = pyroWaveLowBitrateHint;
        _pyroWaveBitrateNote.textColor = [UIColor orangeColor];
    }
    else {
        _pyroWaveBitrateNote.text = pyroWaveBitrateNoteText;
        _pyroWaveBitrateNote.textColor = [UIColor lightGrayColor];
    }
}

#pragma mark - Vibeshine host options

// These options only affect hosts that advertise support for them (Vibeshine/Apollo),
// so they are appended below the stock settings, built in code and stored in
// NSUserDefaults (see TemporarySettings.h).

- (UILabel*) addVibeLabel:(NSString*)text bold:(BOOL)bold {
    UILabel* label = [[UILabel alloc] init];
    label.text = text;
    label.numberOfLines = 0;
    label.font = bold ? [UIFont boldSystemFontOfSize:17] : [UIFont systemFontOfSize:13];
    label.textColor = bold ? [UIColor colorWithRed:0.939 green:0.9625 blue:1 alpha:1] : [UIColor lightGrayColor];
    CGRect templateFrame = self.statsOverlaySelector.frame;
    CGFloat width = templateFrame.size.width - 6;
    CGSize size = [label sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)];
    label.frame = CGRectMake(templateFrame.origin.x + 6, _vibeNextY, width, MAX(21, size.height));
    label.autoresizingMask = UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleBottomMargin;
    [self.scrollView addSubview:label];
    _vibeNextY = CGRectGetMaxY(label.frame) + 8;
    return label;
}

- (void) addVibeControl:(UIControl*)control height:(CGFloat)height {
    CGRect templateFrame = self.statsOverlaySelector.frame;
    control.frame = CGRectMake(templateFrame.origin.x, _vibeNextY, templateFrame.size.width, height);
    control.autoresizingMask = UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleBottomMargin;
    if ([control isKindOfClass:[UISegmentedControl class]]) {
        UIColor* tint = self.statsOverlaySelector.tintColor;
        control.tintColor = tint;
        if (@available(iOS 13.0, *)) {
            ((UISegmentedControl*)control).selectedSegmentTintColor = self.statsOverlaySelector.selectedSegmentTintColor;
        }
    }
    else if ([control isKindOfClass:[UITextField class]]) {
        ((UITextField*)control).textColor = [UIColor whiteColor];
        ((UITextField*)control).backgroundColor = [UIColor colorWithWhite:0.2 alpha:1];
        ((UITextField*)control).font = [UIFont systemFontOfSize:15];
    }
    else {
        control.tintColor = self.bitrateSlider.tintColor;
    }
    [self.scrollView addSubview:control];
    _vibeNextY = CGRectGetMaxY(control.frame) + 16;
}

- (UISegmentedControl*) addVibeSegmentedControl:(NSArray<NSString*>*)items selected:(NSInteger)selected {
    UISegmentedControl* control = [[UISegmentedControl alloc] initWithItems:items];
    control.selectedSegmentIndex = selected;
    [control addTarget:self action:@selector(saveVibeshineSettings) forControlEvents:UIControlEventValueChanged];
    [self addVibeControl:control height:28];
    return control;
}

- (void) addVibeshineSettings:(TemporarySettings*)currentSettings {
    // Start below the lowest storyboard control
    _vibeNextY = 0;
    for (UIView* view in self.scrollView.subviews) {
        if ([view isKindOfClass:[UILabel class]] || [view isKindOfClass:[UIControl class]]) {
            _vibeNextY = MAX(_vibeNextY, CGRectGetMaxY(view.frame));
        }
    }
    _vibeNextY += 32;
    
    // Same names, values and wording as our Android client (after DELOS)
    [self addVibeLabel:@"Rumble feel" bold:YES];
    _rumbleFeelSelector = [self addVibeSegmentedControl:@[@"Original", @"Haptic"] selected:[RUMBLE_FEEL_HAPTIC isEqualToString:currentSettings.rumbleFeel] ? 1 : 0];
    _vibeNextY -= 8;
    [self addVibeLabel:@"How game rumble feels on the controller. Original plays it as the host sends it. Haptic lifts quiet detail and preserves short transients for a crisp, DualSense-like feel." bold:NO];
    _vibeNextY += 8;
    
    _rumbleIntensityLabel = [self addVibeLabel:@"" bold:YES];
    _rumbleIntensitySlider = [[UISlider alloc] init];
    _rumbleIntensitySlider.minimumValue = RUMBLE_INTENSITY_MIN;
    _rumbleIntensitySlider.maximumValue = RUMBLE_INTENSITY_MAX;
    _rumbleIntensitySlider.value = currentSettings.controllerRumbleIntensity;
    [_rumbleIntensitySlider addTarget:self action:@selector(rumbleIntensityMoved) forControlEvents:UIControlEventValueChanged];
    [self addVibeControl:_rumbleIntensitySlider height:30];
    _vibeNextY -= 12;
    [self addVibeLabel:@"Scales controller and trigger rumble after Rumble feel. 100% is original strength; 0% turns it off." bold:NO];
    _vibeNextY += 24;
    [self updateRumbleIntensityText];
    
    [self addVibeLabel:@"Vibeshine Host Options" bold:YES];
    [self addVibeLabel:@"The virtual display and Host Display Scale are only sent to hosts that support them (Vibeshine, Apollo). Client Name and Request VRR from Host are sent to every host; hosts that don't know them ignore them. Reconnect Automatically works with any host." bold:NO];
    
    [self addVibeLabel:@"Use a Virtual Display on the Host" bold:YES];
    NSInteger vdIndex;
    switch (currentSettings.virtualDisplayMode) {
        case VirtualDisplayModeAlways: vdIndex = 1; break;
        case VirtualDisplayModeNever: vdIndex = 2; break;
        default: vdIndex = 0; break;
    }
    _virtualDisplaySelector = [self addVibeSegmentedControl:@[@"Automatic", @"Always", @"Never"] selected:vdIndex];
    
    _virtualDisplayScaleLabel = [self addVibeLabel:@"" bold:YES];
    _virtualDisplayScaleSlider = [[UISlider alloc] init];
    _virtualDisplayScaleSlider.minimumValue = VIBE_DISPLAY_SCALE_MIN;
    _virtualDisplayScaleSlider.maximumValue = VIBE_DISPLAY_SCALE_MAX;
    _virtualDisplayScaleSlider.value = currentSettings.virtualDisplayScale;
    [_virtualDisplayScaleSlider addTarget:self action:@selector(virtualDisplayScaleMoved) forControlEvents:UIControlEventValueChanged];
    [self addVibeControl:_virtualDisplayScaleSlider height:30];
    _vibeNextY -= 12;
    [self addVibeLabel:@"Size of the host's virtual display relative to the stream (e.g. 150% makes 1920x1080 render at 2880x1620). The stream resolution is unchanged." bold:NO];
    _vibeNextY += 8;
    [self updateVirtualDisplayScaleText];
    
    // Host Settings group on our other clients (owner decision 2026-11-30): virtual display,
    // host display scale and auto-reconnect together
    [self addVibeLabel:@"Reconnect Automatically" bold:YES];
    _autoReconnectSelector = [self addVibeSegmentedControl:@[@"No", @"Yes"] selected:currentSettings.autoReconnect ? 1 : 0];
    _vibeNextY -= 8;
    [self addVibeLabel:@"If the connection drops, or after you return to Moonlight from the background, resume the running game (up to 5 attempts). Works with any host." bold:NO];
    _vibeNextY += 8;
    
    [self addVibeLabel:@"Client Name" bold:YES];
    _clientNameField = [[UITextField alloc] init];
    _clientNameField.borderStyle = UITextBorderStyleRoundedRect;
    _clientNameField.autocorrectionType = UITextAutocorrectionTypeNo;
    _clientNameField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _clientNameField.returnKeyType = UIReturnKeyDone;
    _clientNameField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _clientNameField.placeholder = [TemporarySettings defaultClientName];
    NSString* savedName = [[NSUserDefaults standardUserDefaults] stringForKey:VIBE_PREF_CLIENT_NAME];
    _clientNameField.text = savedName;
    [_clientNameField addTarget:self action:@selector(clientNameEditingBegan) forControlEvents:UIControlEventEditingDidBegin];
    [_clientNameField addTarget:self action:@selector(clientNameEditingEnded) forControlEvents:UIControlEventEditingDidEnd];
    [_clientNameField addTarget:_clientNameField action:@selector(resignFirstResponder) forControlEvents:UIControlEventEditingDidEndOnExit];
    [self addVibeControl:_clientNameField height:34];
    _vibeNextY -= 12;
    [self addVibeLabel:@"Name shown by the host for this device's sessions and virtual displays. Leave empty to use the device name." bold:NO];
    _vibeNextY += 8;
    
    [self addVibeLabel:@"Request VRR from Host" bold:YES];
    _clientVrrSelector = [self addVibeSegmentedControl:@[@"No", @"Yes"] selected:currentSettings.clientVrrRequested ? 1 : 0];
    _vibeNextY -= 8;
    [self addVibeLabel:@"Ask the host to capture its virtual display with variable-refresh timing for lower latency (Vibeshine). Best on ProMotion displays." bold:NO];
    _vibeNextY += 24;
    
    // Same setting (key "debuglogging") and wording as our Qt client
    [self addVibeLabel:@"Debug logging" bold:YES];
    [self addVibeLabel:@"Enable debug logging" bold:NO];
    _debugLoggingSelector = [self addVibeSegmentedControl:@[@"No", @"Yes"] selected:LogDebugModeEnabled() ? 1 : 0];
    _vibeNextY -= 8;
    [self addVibeLabel:@"Writes detailed logs for troubleshooting (host requests and responses, stream setup) to a private log file. Takes effect immediately. Secrets, the client unique id and typed keys are never logged." bold:NO];
    _exportLogsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_exportLogsButton setTitle:@"Export logs (ZIP)" forState:UIControlStateNormal];
    _exportLogsButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    _exportLogsButton.titleLabel.font = [UIFont systemFontOfSize:17];
    [_exportLogsButton addTarget:self action:@selector(exportLogsTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addVibeControl:_exportLogsButton height:34];
    _vibeNextY -= 12;
    [self addVibeLabel:@"Share the newest logs and system information. Host IP and MAC addresses, pairing data, session keys, the client unique id and tokens are removed." bold:NO];
    _debugLogStatusLabel = [self addVibeLabel:@"" bold:NO];
}

- (void) exportLogsTapped {
    __weak UILabel* statusLabel = _debugLogStatusLabel;
    __weak UIButton* button = _exportLogsButton;
    button.enabled = NO;
    [DebugLogExport exportFromViewController:self sourceView:_exportLogsButton status:^(NSString* message) {
        statusLabel.text = message;
        if (![message isEqualToString:@"Exporting logs..."]) {
            button.enabled = YES;
        }
    }];
}

- (int) getChosenVirtualDisplayScale {
    // Snap to 25% steps
    return [TemporarySettings normalizedVirtualDisplayScale:lroundf(_virtualDisplayScaleSlider.value)];
}

- (int) getChosenRumbleIntensity {
    // Snap to 5% steps
    return (int)(lroundf(_rumbleIntensitySlider.value / RUMBLE_INTENSITY_STEP) * RUMBLE_INTENSITY_STEP);
}

- (void) updateRumbleIntensityText {
    _rumbleIntensityLabel.text = [NSString stringWithFormat:@"Controller rumble intensity: %d%%", [self getChosenRumbleIntensity]];
}

- (void) rumbleIntensityMoved {
    _rumbleIntensitySlider.value = [self getChosenRumbleIntensity];
    [self updateRumbleIntensityText];
    [self saveVibeshineSettings];
}

- (void) updateVirtualDisplayScaleText {
    int scale = [self getChosenVirtualDisplayScale];
    _virtualDisplayScaleLabel.text = scale == 100 ? @"Host Display Scale: 100% (Default)" : [NSString stringWithFormat:@"Host Display Scale: %d%%", scale];
}

- (void) virtualDisplayScaleMoved {
    _virtualDisplayScaleSlider.value = [self getChosenVirtualDisplayScale];
    [self updateVirtualDisplayScaleText];
    [self saveVibeshineSettings];
}

// The field sits at the bottom of the scroll view: make room so the keyboard doesn't hide it
- (void) clientNameEditingBegan {
    UIEdgeInsets insets = self.scrollView.contentInset;
    insets.bottom = 320;
    self.scrollView.contentInset = insets;
    [self.scrollView scrollRectToVisible:CGRectInset(_clientNameField.frame, 0, -40) animated:YES];
}

- (void) clientNameEditingEnded {
    UIEdgeInsets insets = self.scrollView.contentInset;
    insets.bottom = 0;
    self.scrollView.contentInset = insets;
    [self saveVibeshineSettings];
}

- (void) saveVibeshineSettings {
    if (_virtualDisplaySelector == nil) {
        // Section not built yet; nothing to save
        return;
    }
    
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    
    VirtualDisplayMode vdMode;
    switch (_virtualDisplaySelector.selectedSegmentIndex) {
        case 1: vdMode = VirtualDisplayModeAlways; break;
        case 2: vdMode = VirtualDisplayModeNever; break;
        default: vdMode = VirtualDisplayModeAuto; break;
    }
    [defaults setInteger:vdMode forKey:VIBE_PREF_VIRTUAL_DISPLAY_MODE];
    [defaults setInteger:[self getChosenVirtualDisplayScale] forKey:VIBE_PREF_VIRTUAL_DISPLAY_SCALE];
    
    [defaults setBool:_clientVrrSelector.selectedSegmentIndex == 1 forKey:VIBE_PREF_CLIENT_VRR];
    [defaults setBool:_autoReconnectSelector.selectedSegmentIndex == 1 forKey:PREF_AUTO_RECONNECT];
    [defaults setObject:_rumbleFeelSelector.selectedSegmentIndex == 1 ? RUMBLE_FEEL_HAPTIC : RUMBLE_FEEL_ORIGINAL forKey:PREF_RUMBLE_FEEL];
    [defaults setInteger:[self getChosenRumbleIntensity] forKey:PREF_CONTROLLER_RUMBLE_INTENSITY];
    // Applied at once by Logger (it observes NSUserDefaults)
    [defaults setBool:_debugLoggingSelector.selectedSegmentIndex == 1 forKey:PREF_DEBUG_LOGGING];
    
    NSString* clientName = [_clientNameField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (clientName.length > 0) {
        [defaults setObject:clientName forKey:VIBE_PREF_CLIENT_NAME];
    }
    else {
        [defaults removeObjectForKey:VIBE_PREF_CLIENT_NAME];
    }
}

- (void) touchModeChanged {
    // Disable on-screen controls in absolute touch mode
    [self.onscreenControlSelector setEnabled:[self.touchModeSelector selectedSegmentIndex] == 0];
}

- (void) updateBitrate {
    if ([self getChosenCodecPreference] == CODEC_PREF_PYROWAVE) {
        // The stock default is far below what PyroWave needs; keep the user's PyroWave bitrate
        return;
    }
    _bitrate = [TemporarySettings defaultBitrateForWidth:[self getChosenStreamWidth]
                                                  height:[self getChosenStreamHeight]
                                                     fps:[self getChosenFrameRate]];
    [self.bitrateSlider setValue:[self getSliderValueForBitrate:_bitrate] animated:YES];
    
    [self updateBitrateText];
}

- (void) newResolutionChosen {
    BOOL lastSegmentSelected = [self.resolutionSelector selectedSegmentIndex] + 1 == [self.resolutionSelector numberOfSegments];
    if (lastSegmentSelected) {
        [self promptCustomResolutionDialog];
    }
    else {
        [self updateBitrate];
        [self updateResolutionDisplayViewText];
        _lastSelectedResolutionIndex = [self.resolutionSelector selectedSegmentIndex];
    }
}

- (void) promptCustomResolutionDialog {
    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:@"Enter Custom Resolution" message:nil preferredStyle:UIAlertControllerStyleAlert];

    [alertController addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"Video Width";
        textField.clearButtonMode = UITextFieldViewModeAlways;
        textField.borderStyle = UITextBorderStyleRoundedRect;
        textField.keyboardType = UIKeyboardTypeNumberPad;
        
        if (resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].width == 0) {
            textField.text = @"";
        }
        else {
            textField.text = [NSString stringWithFormat:@"%d", (int) resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].width];
        }
    }];

    [alertController addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"Video Height";
        textField.clearButtonMode = UITextFieldViewModeAlways;
        textField.borderStyle = UITextBorderStyleRoundedRect;
        textField.keyboardType = UIKeyboardTypeNumberPad;
        
        if (resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].height == 0) {
            textField.text = @"";
        }
        else {
            textField.text = [NSString stringWithFormat:@"%d", (int) resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].height];
        }
    }];

    [alertController addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSArray * textfields = alertController.textFields;
        UITextField *widthField = textfields[0];
        UITextField *heightField = textfields[1];
        
        long width = [widthField.text integerValue];
        long height = [heightField.text integerValue];
        if (width <= 0 || height <= 0) {
            // Restore the previous selection
            [self.resolutionSelector setSelectedSegmentIndex:self->_lastSelectedResolutionIndex];
            return;
        }
        
        // H.264 maximum
        int maxResolutionDimension = 4096;
        if (@available(iOS 11.0, tvOS 11.0, *)) {
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
                // HEVC maximum
                maxResolutionDimension = 8192;
            }
        }
        
        // Cap to maximum valid dimensions
        width = MIN(width, maxResolutionDimension);
        height = MIN(height, maxResolutionDimension);
        
        // Cap to minimum valid dimensions
        width = MAX(width, 256);
        height = MAX(height, 256);

        resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX] = CGSizeMake(width, height);
        [self updateBitrate];
        [self updateResolutionDisplayViewText];
        self->_lastSelectedResolutionIndex = [self.resolutionSelector selectedSegmentIndex];
        
        UIAlertController *alertController = [UIAlertController alertControllerWithTitle:@"Custom Resolution Selected" message: @"Custom resolutions are not officially supported by GeForce Experience, so it will not set your host display resolution. You will need to set it manually while in game.\n\nResolutions that are not supported by your client or host PC may cause streaming errors." preferredStyle:UIAlertControllerStyleAlert];
        [alertController addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alertController animated:YES completion:nil];
    }]];

    [alertController addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        // Restore the previous selection
        [self.resolutionSelector setSelectedSegmentIndex:self->_lastSelectedResolutionIndex];
    }]];

    [self presentViewController:alertController animated:YES completion:nil];
}

- (void)resolutionDisplayViewTapped:(UITapGestureRecognizer *)sender {
    NSURL *url = [NSURL URLWithString:@"https://moonlight-stream.org/custom-resolution"];
    if ([[UIApplication sharedApplication] canOpenURL:url]) {
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
    }
}

- (void) updateResolutionDisplayViewText {
    NSInteger width = [self getChosenStreamWidth];
    NSInteger height = [self getChosenStreamHeight];
    CGFloat viewFrameWidth = self.resolutionDisplayView.frame.size.width;
    CGFloat viewFrameHeight = self.resolutionDisplayView.frame.size.height;
    CGFloat padding = 10;
    CGFloat fontSize = [UIFont smallSystemFontSize];
    
    for (UIView *subview in self.resolutionDisplayView.subviews) {
        [subview removeFromSuperview];
    }
    UILabel *label1 = [[UILabel alloc] init];
    label1.text = @"Set PC/Game resolution: ";
    label1.font = [UIFont systemFontOfSize:fontSize];
    [label1 sizeToFit];
    label1.frame = CGRectMake(padding, (viewFrameHeight - label1.frame.size.height) / 2, label1.frame.size.width, label1.frame.size.height);

    UILabel *label2 = [[UILabel alloc] init];
    label2.text = [NSString stringWithFormat:@"%ld x %ld", (long)width, (long)height];
    [label2 sizeToFit];
    label2.frame = CGRectMake(viewFrameWidth - label2.frame.size.width - padding, (viewFrameHeight - label2.frame.size.height) / 2, label2.frame.size.width, label2.frame.size.height);

    [self.resolutionDisplayView addSubview:label1];
    [self.resolutionDisplayView addSubview:label2];
}

- (void) bitrateSliderMoved {
    int count;
    const int* table = [self currentBitrateTable:&count];
    int index = (int)lroundf(self.bitrateSlider.value);
    assert(index >= 0 && index < count);
    // Store only a different notch (as Qt's onMoved), so the shown bitrate stays until the
    // handle reaches another notch
    if (table[index] != _bitrate) {
        _bitrate = table[index];
        [self updateBitrateText];
    }
}

- (void) updateBitrateText {
    // Display bitrate in Mbps
    if ([self pyroWaveBitrateTooLow]) {
        [self.bitrateLabel setText:[[NSString stringWithFormat:bitrateFormat, _bitrate / 1000.] stringByAppendingString:@" (PyroWave needs 200+)"]];
        self.bitrateLabel.textColor = [UIColor orangeColor];
    }
    else {
        [self.bitrateLabel setText:[NSString stringWithFormat:bitrateFormat, _bitrate / 1000.]];
        if (_bitrateLabelColor != nil) {
            self.bitrateLabel.textColor = _bitrateLabelColor;
        }
    }
    [self updatePyroWaveBitrateNote];
}

- (NSInteger) getChosenFrameRate {
    switch ([self.framerateSelector selectedSegmentIndex]) {
        case 0:
            return 30;
        case 1:
            return 60;
        case 2:
            return 120;
        default:
            abort();
    }
}

- (uint32_t) getChosenCodecPreference {
    // Auto is always the last segment
    if (self.codecSelector.selectedSegmentIndex == self.codecSelector.numberOfSegments - 1) {
        return CODEC_PREF_AUTO;
    }
    // PyroWave is always right before Auto
    else if (self.codecSelector.selectedSegmentIndex == self.codecSelector.numberOfSegments - 2) {
        return CODEC_PREF_PYROWAVE;
    }
    else {
        switch (self.codecSelector.selectedSegmentIndex) {
            case 0:
                return CODEC_PREF_H264;
                
            case 1:
                return CODEC_PREF_HEVC;
                
            case 2:
                return CODEC_PREF_AV1;
                
            default:
                abort();
        }
    }
}

- (NSInteger) getChosenStreamHeight {
    // because the 4k resolution can be removed
    BOOL lastSegmentSelected = [self.resolutionSelector selectedSegmentIndex] + 1 == [self.resolutionSelector numberOfSegments];
    if (lastSegmentSelected) {
        return resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].height;
    }

    return resolutionTable[[self.resolutionSelector selectedSegmentIndex]].height;
}

- (NSInteger) getChosenStreamWidth {
    // because the 4k resolution can be removed
    BOOL lastSegmentSelected = [self.resolutionSelector selectedSegmentIndex] + 1 == [self.resolutionSelector numberOfSegments];
    if (lastSegmentSelected) {
        return resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].width;
    }

    return resolutionTable[[self.resolutionSelector selectedSegmentIndex]].width;
}

- (void) saveSettings {
    DataManager* dataMan = [[DataManager alloc] init];
    NSInteger framerate = [self getChosenFrameRate];
    NSInteger height = [self getChosenStreamHeight];
    NSInteger width = [self getChosenStreamWidth];
    NSInteger onscreenControls = [self.onscreenControlSelector selectedSegmentIndex];
    BOOL optimizeGames = [self.optimizeSettingsSelector selectedSegmentIndex] == 1;
    BOOL multiController = [self.multiControllerSelector selectedSegmentIndex] == 1;
    BOOL swapABXYButtons = [self.swapABXYButtonsSelector selectedSegmentIndex] == 1;
    BOOL audioOnPC = [self.audioOnPCSelector selectedSegmentIndex] == 1;
    uint32_t preferredCodec = [self getChosenCodecPreference];
    // PyroWave settings are stored in NSUserDefaults (see TemporarySettings); Core Data
    // keeps Auto as the stock-codec fallback, so the stored settings stay valid for
    // builds without PyroWave.
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:preferredCodec == CODEC_PREF_PYROWAVE forKey:@"preferPyroWave"];
    if (preferredCodec == CODEC_PREF_PYROWAVE) {
        preferredCodec = CODEC_PREF_AUTO;
    }
    if (_pyroWaveHoldSelector != nil) {
        [defaults setBool:_pyroWaveHoldSelector.selectedSegmentIndex == 1 forKey:@"pyroWaveHoldLastFrame"];
        [defaults setBool:_yuv444Selector.selectedSegmentIndex == 1 forKey:@"enableYUV444"];
    }
    BOOL btMouseSupport = [self.btMouseSelector selectedSegmentIndex] == 1;
    BOOL useFramePacing = [self.framePacingSelector selectedSegmentIndex] == 1;
    BOOL absoluteTouchMode = [self.touchModeSelector selectedSegmentIndex] == 1;
    BOOL statsOverlay = [self.statsOverlaySelector selectedSegmentIndex] == 1;
    BOOL pencilAsPen = [self.pencilAsPenSelector selectedSegmentIndex] == 1;
    BOOL enableHdr = [self.hdrSelector selectedSegmentIndex] == 1;
    [dataMan saveSettingsWithBitrate:_bitrate
                           framerate:framerate
                              height:height
                               width:width
                         audioConfig:2 // Stereo
                    onscreenControls:onscreenControls
                       optimizeGames:optimizeGames
                     multiController:multiController
                     swapABXYButtons:swapABXYButtons
                           audioOnPC:audioOnPC
                      preferredCodec:preferredCodec
                      useFramePacing:useFramePacing
                           enableHdr:enableHdr
                      btMouseSupport:btMouseSupport
                   absoluteTouchMode:absoluteTouchMode
                        statsOverlay:statsOverlay];
    [[NSUserDefaults standardUserDefaults] setBool:pencilAsPen forKey:PREF_PENCIL_AS_PEN];
    [self saveVibeshineSettings];
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    // Dispose of any resources that can be recreated.
}


#pragma mark - Navigation

- (void)prepareForSegue:(UIStoryboardSegue *)segue sender:(id)sender {
}


@end
