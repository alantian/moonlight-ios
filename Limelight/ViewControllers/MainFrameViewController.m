//  MainFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/17/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@import ImageIO;

#import "MainFrameViewController.h"
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Connection.h"
#import "StreamManager.h"
#import "Utils.h"
#import "UIComputerView.h"
#import "UIAppView.h"
#import "DataManager.h"
#if TARGET_OS_TV
#import "TvHdmiModeSwitcher.h"
#endif
#import "TemporarySettings.h"
#import "WakeOnLanManager.h"
#import "AppListResponse.h"
#import "ServerInfoResponse.h"
#import "StreamFrameViewController.h"
#import "LoadingFrameViewController.h"
#import "ComputerScrollView.h"
#import "TemporaryApp.h"
#import "IdManager.h"
#import "ConnectionHelper.h"
#import "DeepLinkParser.h"
#import "PyroWaveCalibrationAlert.h"
#import "PyroWaveLinkCalibrator.h"

#if !TARGET_OS_TV
#import "SettingsViewController.h"
#endif

#import <VideoToolbox/VideoToolbox.h>

#include <Limelight.h>

@implementation MainFrameViewController {
    NSOperationQueue* _opQueue;
    TemporaryHost* _selectedHost;
    BOOL _showHiddenApps;
    NSString* _uniqueId;
    NSData* _clientCert;
    DiscoveryManager* _discMan;
    AppAssetManager* _appManager;
    StreamConfiguration* _streamConfig;
    UIAlertController* _pairAlert;
    PairManager* _pairManager;
    LoadingFrameViewController* _loadingFrame;
    UIScrollView* hostScrollView;
    FrontViewPosition currentPosition;
    NSArray* _sortedAppList;
    NSCache* _boxArtCache;
    bool _background;
    int _deepLinkRetries;
    NSString* _startupServerId;
    NSTimeInterval _startupDeadline;
    BOOL _largeAppTiles;
#if TARGET_OS_TV
    UITapGestureRecognizer* _menuRecognizer;
    NSString* _startupFocusedAppId;
#endif
}
static NSMutableSet* hostList;

- (void)startPairing:(NSString *)PIN {
    _pairAlert = [UIAlertController alertControllerWithTitle:@"Pairing"
                                                     message:[NSString stringWithFormat:@"Enter the following PIN on the host machine: %@\n\nIf your host PC is running Sunshine, navigate to the Sunshine web UI to enter the PIN.", PIN]
                                              preferredStyle:UIAlertControllerStyleAlert];
    [_pairAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
        self->_pairAlert = nil;
        [self->_pairManager cancel];
        self->_pairManager = nil;
        [self->_discMan startDiscovery];
        [self hideLoadingFrame: ^{
            [self showHostSelectionView];
        }];
    }]];
    [[self activeViewController] presentViewController:_pairAlert animated:YES completion:nil];
}

- (void)displayPairingFailureDialog:(NSString *)message {
    UIAlertController* failedDialog = [UIAlertController alertControllerWithTitle:@"Pairing Failed"
                                                                          message:message
                                                                   preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:failedDialog];
    [failedDialog addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    
    [_discMan startDiscovery];
    
    [self hideLoadingFrame: ^{
        [self showHostSelectionView];
        [[self activeViewController] presentViewController:failedDialog animated:YES completion:nil];
    }];
}

- (void)pairFailed:(NSString *)message {
    _pairManager = nil;
    if (_pairAlert != nil) {
        [_pairAlert dismissViewControllerAnimated:YES completion:^{
            [self displayPairingFailureDialog:message];
        }];
        _pairAlert = nil;
    } else {
        [self displayPairingFailureDialog:message];
    }
}

- (void)pairSuccessful:(NSData*)serverCert forHost:(TemporaryHost*)host {
    _pairManager = nil;
    
    if (host != nil) {
        @synchronized (host) {
            // Store the cert from pairing with the host (CA-trusted hosts keep serverCert == nil)
            host.serverCert = [host isCaTrustedIdentity] ? nil : serverCert;
            host.pairState = PairStatePaired;
        }
        DataManager* dataMan = [[DataManager alloc] init];
        [dataMan updateExistingHost:host];
    }
    
    if (_pairAlert != nil) {
        [_pairAlert dismissViewControllerAnimated:YES completion:nil];
        _pairAlert = nil;
    }
    
    [_discMan startDiscovery];
    if (host != nil && _selectedHost == host) {
        [self alreadyPaired];
    }
}

- (void)alreadyPairedForHost:(TemporaryHost*)host {
    _pairManager = nil;
    
    [_discMan startDiscovery];
    if (host != nil && _selectedHost == host) {
        [self alreadyPaired];
    }
}

- (void)disableUpButton {
#if !TARGET_OS_TV
    [self->_upButton setTitle:nil];
    self->_upButton.hidden = YES;
#endif
}

- (void)enableUpButton {
#if !TARGET_OS_TV
    [self->_upButton setTitle:@"Hosts"];
    self->_upButton.hidden = NO;
#endif
}

- (void)configureNavigationBarAppearance {
    UINavigationBar *navigationBar = self.navigationController.navigationBar;
    navigationBar.translucent = YES;
    navigationBar.tintColor = [UIColor whiteColor];

#if !TARGET_OS_TV
    // MainFrameViewController uses a dark background even when the system is in
    // Light Mode, so keep the navigation bar in Dark Mode for legibility and
    // dark translucent/Liquid Glass styling.
    navigationBar.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
    [appearance configureWithDefaultBackground];
    appearance.backgroundEffect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
    // Match Moonlight's dark charcoal palette (#1F2124) with translucency so the
    // bar stays clearly distinct from the gray canvas on both Hosts and App Grid.
    appearance.backgroundColor = [UIColor colorWithRed:0.122 green:0.129 blue:0.141 alpha:0.85];
    appearance.shadowColor = [UIColor colorWithWhite:1.0 alpha:0.15];
    appearance.titleTextAttributes = @{ NSForegroundColorAttributeName: [UIColor whiteColor] };

    navigationBar.standardAppearance = appearance;
    navigationBar.compactAppearance = appearance;
    navigationBar.scrollEdgeAppearance = appearance;
    navigationBar.compactScrollEdgeAppearance = appearance;
#else
    // tvOS doesn't support UINavigationBarAppearance
    navigationBar.barTintColor = [UIColor colorWithRed:0.122 green:0.129 blue:0.141 alpha:1.0];
    navigationBar.titleTextAttributes = @{ NSForegroundColorAttributeName: [UIColor whiteColor] };
#endif
}

- (CGRect)hostScrollViewFrame {
    // With a translucent navigation bar, the collection view extends full-screen
    // and its top adjustedContentInset places content y=0 right below the bar.
    UIEdgeInsets safeAreaInsets = self.view.safeAreaInsets;
    CGFloat height = MAX(0, self.view.bounds.size.height - safeAreaInsets.top - safeAreaInsets.bottom);
    return CGRectMake(0, 0, self.view.bounds.size.width, height);
}

- (void)updateTitle {
    if (_selectedHost != nil) {
        self.title = _selectedHost.name;
    }
    else if ([hostList count] == 0) {
        self.title = @"Searching for PCs on your network...";
    }
    else {
        self.title = @"Select Host";
    }
}

- (void)alreadyPaired {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self alreadyPaired];
        });
        return;
    }

    BOOL usingCachedAppList = false;
    
    // Capture the host here because it can change once we
    // leave the main thread
    TemporaryHost* host = _selectedHost;
    if (host == nil) {
        [self hideLoadingFrame: nil];
        return;
    }
    
    if ([host.appList count] > 0) {
        usingCachedAppList = true;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (host != self->_selectedHost) {
                [self hideLoadingFrame: nil];
                return;
            }
            
            [self updateAppsForHost:host];
            [self hideLoadingFrame: nil];
        });
    }
    Log(LOG_I, @"Using cached app list: %d", usingCachedAppList);
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // Exempt this host from discovery while handling the applist query
        [self->_discMan pauseDiscoveryForHost:host];
        
        AppListResponse* appListResp = [ConnectionHelper getAppListForHost:host];
        
        [self->_discMan resumeDiscoveryForHost:host];

        if (![appListResp isStatusOk] || [appListResp getAppList] == nil) {
            Log(LOG_W, @"Failed to get applist: %@", appListResp.statusMessage);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                
                UIAlertController* applistAlert = [UIAlertController alertControllerWithTitle:@"Connection Interrupted"
                                                                                      message:appListResp.statusMessage
                                                                               preferredStyle:UIAlertControllerStyleAlert];
                [Utils addHelpOptionToDialog:applistAlert];
                [applistAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [self hideLoadingFrame: ^{
                    [self showHostSelectionView];
                    [[self activeViewController] presentViewController:applistAlert animated:YES completion:nil];
                }];
                host.state = StateOffline;
            });
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self updateApplist:[appListResp getAppList] forHost:host];

                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                
                // Remember a successful library load, never a click or a failed request.
                @synchronized (host) {
                    if (host.pairState == PairStatePaired && host.serverId.length > 0 &&
                        (host.serverCert != nil || [host isCaTrustedIdentity])) {
                        [[NSUserDefaults standardUserDefaults] setObject:host.serverId forKey:PREF_LAST_PC_SERVER_ID];
                    }
                }
                [self updateAppsForHost:host];
                [self->_appManager stopRetrieving];
                [self->_appManager retrieveAssetsFromHost:host];
                [self hideLoadingFrame: nil];
            });
        }
    });
}

- (void) updateAppEntry:(TemporaryApp*)app forHost:(TemporaryHost*)host {
    DataManager* database = [[DataManager alloc] init];
    NSMutableSet* newHostAppList = [NSMutableSet setWithSet:host.appList];

    for (TemporaryApp* savedApp in newHostAppList) {
        if ([app.id isEqualToString:savedApp.id]) {
            savedApp.name = app.name;
            savedApp.hdrSupported = app.hdrSupported;
            savedApp.hidden = app.hidden;
            
            host.appList = newHostAppList;

            [database updateAppsForExistingHost:host];
            return;
        }
    }
}
    
- (void) updateApplist:(NSSet*) newList forHost:(TemporaryHost*)host {
    DataManager* database = [[DataManager alloc] init];
    NSMutableSet* newHostAppList = [NSMutableSet setWithSet:host.appList];
    
    for (TemporaryApp* app in newList) {
        BOOL appAlreadyInList = NO;
        for (TemporaryApp* savedApp in newHostAppList) {
            if ([app.id isEqualToString:savedApp.id]) {
                savedApp.name = app.name;
                savedApp.hdrSupported = app.hdrSupported;
                savedApp.uuid = app.uuid;
                savedApp.artVersion = app.artVersion;
                // Don't propagate hidden, because we want the local data to prevail
                appAlreadyInList = YES;
                break;
            }
        }
        if (!appAlreadyInList) {
            app.host = host;
            [newHostAppList addObject:app];
        }
    }
    
    BOOL appWasRemoved;
    do {
        appWasRemoved = NO;
        
        for (TemporaryApp* app in newHostAppList) {
            appWasRemoved = YES;
            for (TemporaryApp* mergedApp in newList) {
                if ([mergedApp.id isEqualToString:app.id]) {
                    appWasRemoved = NO;
                    break;
                }
            }
            if (appWasRemoved) {
                // Removing the app mutates the list we're iterating (which isn't legal).
                // We need to jump out of this loop and restart enumeration.
                
                [newHostAppList removeObject:app];
                
                // It's important to remove the app record from the database
                // since we'll have a constraint violation now that appList
                // doesn't have this app in it.
                [database removeApp:app];
                
                break;
            }
        }
        
        // Keep looping until the list is no longer being mutated
    } while (appWasRemoved);
    
    host.appList = newHostAppList;

    [database updateAppsForExistingHost:host];
    
    // This host may be eligible for a shortcut now that the app list
    // has been populated
    [self updateHostShortcuts];
}

- (void)showHostSelectionView {
    _startupServerId = nil;
#if TARGET_OS_TV
    _startupFocusedAppId = nil;
    self.collectionView.remembersLastFocusedIndexPath = YES;
    // Remove the menu button intercept to allow the app to exit
    // when at the host selection view.
    [self.navigationController.view removeGestureRecognizer:_menuRecognizer];
#endif
    
    [_appManager stopRetrieving];
    _showHiddenApps = NO;
    _selectedHost = nil;
    _sortedAppList = nil;
    
    [self updateTitle];
    [self disableUpButton];
    
    [self.collectionView reloadData];
    [self.collectionView setContentOffset:CGPointMake(0, -self.collectionView.adjustedContentInset.top) animated:NO];
    [self.view addSubview:hostScrollView];
}

- (void) receivedAssetForApp:(TemporaryApp*)app {
    // Drop any decoded copy first: the art may have been replaced because the
    // host's ArtVersion changed (Vibeshine)
    [_boxArtCache removeObjectForKey:app];
    
    // Update the box art cache now so we don't have to do it
    // on the main thread
    [self updateBoxArtCacheForApp:app];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.collectionView reloadData];
    });
}

- (void)displayDnsFailedDialog {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Network Error"
                                                                   message:@"Failed to resolve host."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:alert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

- (void) hostClicked:(TemporaryHost *)host view:(UIView *)view {
    _startupServerId = nil;
    // Treat clicks on offline hosts to be long clicks
    // This shows the context menu with wake, delete, etc. rather
    // than just hanging for a while and failing as we would in this
    // code path.
    if (host.state != StateOnline && view != nil) {
        [self hostLongClicked:host view:view];
        return;
    }
    
    Log(LOG_D, @"Clicked host: %@", host.name);
    _selectedHost = host;
    [self updateTitle];
    [self enableUpButton];
    [self disableNavigation];
    
#if TARGET_OS_TV
    // Intercept the menu key to go back to the host page
    [self.navigationController.view addGestureRecognizer:_menuRecognizer];
#endif
    
    // If we are online, paired, and have a cached app list, skip straight
    // to the app grid without a loading frame. This is the fast path that users
    // should hit most. Check for a valid view because we don't want to hit the fast
    // path after coming back from streaming, since we need to fetch serverinfo too
    // so that our active game data is correct.
    if (host.state == StateOnline && host.pairState == PairStatePaired && host.appList.count > 0 && view != nil) {
        [self alreadyPaired];
        return;
    }
    
    [self showLoadingFrame: ^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            // Wait for the PC's status to be known
            while (host.state == StateUnknown) {
                sleep(1);
            }
            
            // Don't bother polling if the server is already offline
            if (host.state == StateOffline) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        [self showHostSelectionView];
                    }];
                });
                return;
            }
            
            HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
            ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
            
            // Exempt this host from discovery while handling the serverinfo request
            [self->_discMan pauseDiscoveryForHost:host];
            [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
            [self->_discMan resumeDiscoveryForHost:host];
            
            if (![serverInfoResp isStatusOk]) {
                Log(LOG_W, @"Failed to get server info: %@", serverInfoResp.statusMessage);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (host != self->_selectedHost) {
                        [self hideLoadingFrame:nil];
                        return;
                    }
                    
                    UIAlertController* applistAlert = [UIAlertController alertControllerWithTitle:@"Connection Failed"
                                                                            message:serverInfoResp.statusMessage
                                                                                   preferredStyle:UIAlertControllerStyleAlert];
                    [Utils addHelpOptionToDialog:applistAlert];
                    [applistAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                    
                    // Only display an alert if this was the result of a real
                    // user action, not just passively entering the foreground again
                    [self hideLoadingFrame: ^{
                        [self showHostSelectionView];
                        if (view != nil) {
                            [[self activeViewController] presentViewController:applistAlert animated:YES completion:nil];
                        }
                    }];
                    
                    host.state = StateOffline;
                });
            } else {
                // Update the host object with this data
                @synchronized (host) {
                    [serverInfoResp populateHost:host];
                }
                [hMan setUseTrueUid:!host.isNvidiaServerSoftware];
                if (host.pairState == PairStatePaired) {
                    Log(LOG_I, @"Already Paired");
                    [self alreadyPaired];
                }
                // Only pair when this was the result of explicit user action
                else if (view != nil) {
                    Log(LOG_I, @"Trying to pair");
                    // Polling the server while pairing causes the server to screw up
                    [self->_discMan stopDiscoveryBlocking];
                    PairManager* pMan = [[PairManager alloc] initWithManager:hMan host:host clientCert:self->_clientCert callback:self];
                    dispatch_sync(dispatch_get_main_queue(), ^{
                        [self->_pairManager cancel];
                        self->_pairManager = pMan;
                    });
                    [self->_opQueue addOperation:pMan];
                }
                else {
                    // Not user action, so just return to host screen
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self hideLoadingFrame:^{
                            [self showHostSelectionView];
                        }];
                    });
                }
            }
        });
    }];
}

- (UIViewController*) activeViewController {
    UIWindow *window = self.view.window;
    if (window == nil) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *windowScene = (UIWindowScene*)scene;
                window = windowScene.keyWindow ?: windowScene.windows.firstObject;
                if (window != nil) {
                    break;
                }
            }
        }
    }
    UIViewController *topController = window.rootViewController;

    while (topController.presentedViewController) {
        topController = topController.presentedViewController;
    }

    return topController;
}

- (void)hostLongClicked:(TemporaryHost *)host view:(UIView *)view {
    _startupServerId = nil;
    Log(LOG_D, @"Long clicked host: %@", host.name);
    NSString* message;
    
    switch (host.state) {
        case StateOffline:
            message = @"Offline";
            break;
            
        case StateOnline:
            if (host.pairState == PairStatePaired) {
                message = @"Online - Paired";
            }
            else {
                message = @"Online - Not Paired";
            }
            break;
        
        case StateUnknown:
            message = @"Connecting";
            break;
            
        default:
            break;
    }
    
    // Vibeshine canary hosts report their OS (same "Host OS" wording as the Qt and Android details)
    NSString* hostOs = [host hostPlatformDisplayName];
    if (message != nil && hostOs != nil) {
        message = [NSString stringWithFormat:@"%@\nHost OS: %@", message, hostOs];
    }
    // The user's own wake MACs (same "Other Wake Addresses" line as the Qt and Android details)
    NSArray<NSString*>* wakeMacs = [WakeOnLanManager wakeAddressesForHost:host.uuid];
    if (message != nil && wakeMacs.count > 0) {
        message = [NSString stringWithFormat:@"%@\nOther Wake Addresses: %@", message, [wakeMacs componentsJoinedByString:@", "]];
    }

    UIAlertController* longClickAlert = [UIAlertController alertControllerWithTitle:host.name message:message preferredStyle:UIAlertControllerStyleActionSheet];
    if (host.state != StateOnline) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Wake PC" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            UIAlertController* wolAlert = [UIAlertController alertControllerWithTitle:@"Wake-On-LAN" message:@"" preferredStyle:UIAlertControllerStyleAlert];
            [wolAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            // The serverinfo MAC plus the user's "Other Wake Addresses"
            if (![WakeOnLanManager canWakeHost:host]) {
                wolAlert.message = @"Host MAC unknown, unable to send WOL Packet";
            } else {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                    [WakeOnLanManager wakeHost:host];
                });
                wolAlert.message = @"Successfully sent wake-up request. It may take a few moments for the PC to wake. If it never wakes up, ensure it's properly configured for Wake-on-LAN.";
            }
            [[self activeViewController] presentViewController:wolAlert animated:YES completion:nil];
        }]];
    }
    else if (host.pairState == PairStatePaired) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"View All Apps" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            self->_showHiddenApps = YES;
            [self hostClicked:host view:view];
        }]];
        // Vibeshine PyroWave link calibration (Moonlight Qt rules): runs only for idle hosts advertising
        // PyroWave unambiguously plus the UDP probe protocol (the calibrator re-checks a fresh serverinfo).
        // Other PyroWave hosts get an explanation instead of a missing menu entry.
        if (host.pyroWaveAdvertised) {
            [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Calibrate PyroWave Link" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
                NSString* reason = nil;
                if (!host.pyroWaveCalibrationSupported) {
                    reason = [NSString stringWithFormat:@"PyroWave streaming is available on %@. To calibrate, use a host version that supports UDP bandwidth testing.", host.name];
                }
                else if ([host isCaTrustedIdentity]) {
                    // The probe must use the exact IP chosen for UDP, which can differ
                    // from the DNS name on a CA-issued certificate.
                    reason = @"Link calibration requires a paired host with a pinned certificate. You can still stream with PyroWave.";
                }
                else if (![host canCalibratePyroWave]) {
                    reason = @"The host is busy. Finish the active stream before calibrating.";
                }
                if (reason) {
                    UIAlertController* info = [UIAlertController alertControllerWithTitle:@"Calibrate PyroWave Link" message:reason preferredStyle:UIAlertControllerStyleAlert];
                    [info addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                    [[self activeViewController] presentViewController:info animated:YES completion:nil];
                    return;
                }
                [PyroWaveCalibrationAlert presentForHost:host from:[self activeViewController]];
            }]];
        }

        // Vibeshine power actions: only when serverinfo advertises v1 and this device may use it
        // The host refuses sleep while an app is kept running for Resume, so with an app running
        // offer to quit it first instead
        if (host.canSleep) {
            NSString* currentGame = host.currentGame;
            BOOL quitFirst = currentGame != nil && ![currentGame isEqualToString:@"0"];
            [longClickAlert addAction:[UIAlertAction actionWithTitle:quitFirst ? @"Quit App and Sleep Host" : @"Sleep Host" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
                [self confirmSleepHost:host quitFirst:quitFirst];
            }]];
        }
        
#if !TARGET_OS_TV
        if (host.isNvidiaServerSoftware) {
            [longClickAlert addAction:[UIAlertAction actionWithTitle:@"NVIDIA GameStream End-of-Service" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
                [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/NVIDIA-GameStream-End-Of-Service-Announcement-FAQ"];
            }]];
        }
#endif
    }
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Test Network" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self showLoadingFrame:^{
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                // Perform the network test on a GCD worker thread. It may take a while.
                unsigned int portTestResult = LiTestClientConnectivity(CONN_TEST_SERVER, 443, ML_PORT_FLAG_ALL);
                dispatch_sync(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        NSString* message;
                        
                        if (portTestResult == 0) {
                            message = @"This network does not appear to be blocking Moonlight. If you still have trouble connecting, check your PC's firewall settings.\n\nVisit the Moonlight Setup Guide on GitHub for additional setup help and troubleshooting steps.";
                        }
                        else if (portTestResult == ML_TEST_RESULT_INCONCLUSIVE) {
                            message = @"The network test could not be performed because none of Moonlight's connection testing servers were reachable. Check your Internet connection or try again later.";
                        }
                        else {
                            char blockedPorts[512];
                            LiStringifyPortFlags(portTestResult, "\n", blockedPorts, sizeof(blockedPorts));
                            message = [NSString stringWithFormat:@"Your current network connection seems to be blocking Moonlight. Streaming may not work while connected to this network.\n\nThe following network ports were blocked:\n%s", blockedPorts];
                        }
                        
                        UIAlertController* netTestAlert = [UIAlertController alertControllerWithTitle:@"Network Test Complete" message:message preferredStyle:UIAlertControllerStyleAlert];
                        [netTestAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                        [[self activeViewController] presentViewController:netTestAlert animated:YES completion:nil];
                    }];
                });
            });
        }];
    }]];
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Other Wake Addresses" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self editWakeAddressesForHost:host];
    }]];
#if !TARGET_OS_TV
    if (host.state != StateOnline) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"NVIDIA GameStream End-of-Service" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/NVIDIA-GameStream-End-Of-Service-Announcement-FAQ"];
        }]];
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Connection Help" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting"];
        }]];
    }
#endif
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Remove Host" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
        [self->_discMan removeHostFromDiscovery:host];
        DataManager* dataMan = [[DataManager alloc] init];
        [dataMan removeHost:host];
        [WakeOnLanManager forgetWakeAddressesForHost:host.uuid];
        NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
        if ([host.serverId isEqualToString:[defaults stringForKey:PREF_LAST_PC_SERVER_ID]]) {
            [defaults removeObjectForKey:PREF_LAST_PC_SERVER_ID];
        }
        @synchronized(hostList) {
            [hostList removeObject:host];
            [self updateAllHosts:[hostList allObjects]];
        }
        
    }]];
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    
    // these two lines are required for iPad support of UIAlertSheet
    longClickAlert.popoverPresentationController.sourceView = view;
    
    longClickAlert.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0); // center of the view
    [[self activeViewController] presentViewController:longClickAlert animated:YES completion:nil];
}

// "Other Wake Addresses": MACs of the PC's other adapters, woken along with the serverinfo MAC
- (void) editWakeAddressesForHost:(TemporaryHost*)host {
    [self editWakeAddressesForHost:host text:[[WakeOnLanManager wakeAddressesForHost:host.uuid] componentsJoinedByString:@", "] error:nil];
}

- (void) editWakeAddressesForHost:(TemporaryHost*)host text:(NSString*)text error:(NSString*)error {
    NSString* help = @"Wake PC also sends Wake-on-LAN packets to these MAC addresses, for a network adapter of the PC that can wake it when the one used for streaming cannot. Separate them with commas or spaces. Leave empty to remove them.";
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Other Wake Addresses"
                                                                   message:error != nil ? [NSString stringWithFormat:@"%@\n\n%@", error, help] : help
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* textField) {
        textField.placeholder = @"00:11:22:33:44:55";
        textField.text = text;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.spellCheckingType = UITextSpellCheckingTypeNo;
        textField.keyboardType = UIKeyboardTypeASCIICapable;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController* weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        NSString* typed = weakAlert.textFields.firstObject.text ?: @"";
        NSArray<NSString*>* macs = [WakeOnLanManager parseWakeAddresses:typed];
        if (macs == nil) {
            // Ask again, keeping what was typed
            [self editWakeAddressesForHost:host text:typed
                                     error:@"Enter up to 8 MAC addresses, such as 00:11:22:33:44:55."];
            return;
        }
        [WakeOnLanManager setWakeAddresses:macs forHost:host.uuid];
    }]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

- (void) confirmSleepHost:(TemporaryHost *)host quitFirst:(BOOL)quitFirst {
    NSString* message = quitFirst ?
        @"The running app will be quit and the PC will then be asked to sleep. Any unsaved progress in the app will be lost." :
        @"The PC will be asked to sleep. Games and streams must be closed first; the host will refuse otherwise.";
    if ([WakeOnLanManager canWakeHost:host]) {
        message = [message stringByAppendingString:@"\n\nYou can wake it later with \"Wake PC\" if Wake-on-LAN is set up."];
    }
    UIAlertController* confirm = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:quitFirst ? @"Quit the running app on %@ and put it to sleep?" : @"Put %@ to sleep?", host.name]
                                                                     message:message
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:quitFirst ? @"Quit and Sleep" : @"Sleep" style:quitFirst ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self sleepHost:host quitFirst:quitFirst];
    }]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [[self activeViewController] presentViewController:confirm animated:YES completion:nil];
}

// Quit and Sleep: discovery is re-read (never the sleep POST) this often / this long while the
// host grants sleep but is still tearing down the app that was just quit
static const useconds_t kSleepAvailabilityPollUs = 500 * 1000;
static const NSTimeInterval kQuitAndSleepAvailabilityWait = 5.0;

// Quits the host's running app like "Quit App" does. Returns NO if the app is still running
// (e.g. it was started by another device) or the request failed.
- (BOOL) quitRunningAppForSleepOnHost:(TemporaryHost *)host httpManager:(HttpManager *)hMan {
    HttpResponse* quitResponse = [[HttpResponse alloc] init];
    [self->_discMan pauseDiscoveryForHost:host];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:quitResponse withUrlRequest:[hMan newQuitAppRequest]]];
    if (quitResponse.statusCode == 200) {
        ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
        [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                            fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
        if (![serverInfoResp isStatusOk] || [[serverInfoResp getStringTag:@"state"] hasSuffix:@"_SERVER_BUSY"]) {
            // Newer GFE versions report success even when another client's app didn't quit
            quitResponse.statusCode = 599;
        }
        else {
            [serverInfoResp populateHost:host];
        }
    }
    [self->_discMan resumeDiscoveryForHost:host];
    if (quitResponse.statusCode != 200) {
        return NO;
    }
    host.currentGame = @"0";
    return YES;
}

// Vibeshine power actions v1: fetch a one-time token, then one empty POST. Never
// retried automatically; a new attempt needs a new confirmation and a new token.
// quitFirst (Quit and Sleep): quit the running app first and ask for a token only if that worked.
- (void) sleepHost:(TemporaryHost *)host quitFirst:(BOOL)quitFirst {
    [self showLoadingFrame:^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
            
            if (quitFirst && ![self quitRunningAppForSleepOnHost:host httpManager:hMan]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self updateAppsForHost:host];
                    [self hideLoadingFrame:^{
                        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Quitting App Failed"
                                                                                       message:@"Failed to quit app, so the PC was not put to sleep. If this app was started by another device, you'll need to quit from that device."
                                                                                preferredStyle:UIAlertControllerStyleAlert];
                        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                        [[self activeViewController] presentViewController:alert animated:YES completion:nil];
                    }];
                });
                return;
            }
            
            // A newer discovery replaces the host's previous token, so only the last one is used
            NSDate* availabilityDeadline = [NSDate dateWithTimeIntervalSinceNow:quitFirst ? kQuitAndSleepAvailabilityWait : 0];
            HttpRawResponse* capabilities;
            HttpResponse* capabilitiesXml;
            for (;;) {
                capabilities = [hMan executeRawRequestSynchronously:[hMan newPowerActionsRequest]];
                capabilitiesXml = [capabilities xmlResponse];
                BOOL grantedButBusy = capabilities.httpStatus == 200 && [capabilitiesXml isStatusOk] &&
                    [[[capabilitiesXml getStringTag:@"PowerActionVersion"] trim] intValue] == 1 &&
                    [[[capabilitiesXml getStringTag:@"SleepSupported"] trim] intValue] == 1 &&
                    [[[capabilitiesXml getStringTag:@"SleepAllowed"] trim] intValue] == 1 &&
                    [[[capabilitiesXml getStringTag:@"SleepAvailable"] trim] intValue] != 1;
                if (!grantedButBusy ||
                    [availabilityDeadline timeIntervalSinceNow] < kSleepAvailabilityPollUs / 1000000.0) {
                    break;
                }
                usleep(kSleepAvailabilityPollUs);
            }
            NSString* token = [[capabilitiesXml getStringTag:@"SleepToken"] trim];
            
            NSString* title = @"Sleep Failed";
            NSString* message;
            if (capabilities.httpStatus != 200 || ![capabilitiesXml isStatusOk]) {
                if (capabilities.httpStatus == 401 || capabilities.httpStatus == 403) {
                    message = @"This device is not allowed to put the PC to sleep. The host administrator can allow it in the paired device settings.";
                }
                else if (capabilities.error != nil) {
                    message = [NSString stringWithFormat:@"The PC did not respond: %@", capabilities.error.localizedDescription];
                }
                else {
                    message = [NSString stringWithFormat:@"The PC refused the request (HTTP %ld).", (long)capabilities.httpStatus];
                }
            }
            // Vibeshine answers 200 with these flags when sleep is unsupported, not allowed for this
            // device, or the PC is busy (SleepAvailable=0 and an empty SleepToken)
            else if ([[[capabilitiesXml getStringTag:@"SleepSupported"] trim] intValue] != 1) {
                message = @"This PC does not support sleep.";
            }
            else if ([[[capabilitiesXml getStringTag:@"SleepAllowed"] trim] intValue] != 1) {
                message = @"This device is not allowed to put the PC to sleep. The host administrator can allow it in the paired device settings.";
            }
            else if ([[[capabilitiesXml getStringTag:@"SleepAvailable"] trim] intValue] != 1 || token.length == 0) {
                message = @"The PC is busy. End the running game and any streams (including Remote Monitor and Remote Input) first.";
            }
            else {
                HttpRawResponse* sleepResp = [hMan executeRawRequestSynchronously:[hMan newSleepRequestWithToken:token]];
                
                switch (sleepResp.httpStatus) {
                    case 202:
                        title = @"Sleep Requested";
                        message = [NSString stringWithFormat:@"%@ accepted the request and should go to sleep shortly.", host.name];
                        break;
                    case 409:
                    case 503:
                        message = @"The PC is busy. End the running game and any streams (including Remote Monitor and Remote Input) first.";
                        break;
                    case 401:
                    case 403:
                        message = @"This device is not allowed to put the PC to sleep. The host administrator can allow it in the paired device settings.";
                        break;
                    case 501:
                        message = @"This PC does not support sleep.";
                        break;
                    case 0:
                        // The request may have reached the PC before the answer got lost
                        title = @"Sleep Result Unknown";
                        message = @"The PC may have received the request. Check whether it is asleep before trying again.";
                        break;
                    default:
                        message = [NSString stringWithFormat:@"The PC refused the request (HTTP %ld).", (long)sleepResp.httpStatus];
                        break;
                }
            }
            
            dispatch_async(dispatch_get_main_queue(), ^{
                [self hideLoadingFrame:^{
                    UIAlertController* result = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
                    [result addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                    [[self activeViewController] presentViewController:result animated:YES completion:nil];
                }];
            });
        });
    }];
}

- (void) addHostClicked {
    _startupServerId = nil;
    Log(LOG_D, @"Clicked add host");
    UIAlertController* alertController = [UIAlertController alertControllerWithTitle:@"Add Host Manually" message:@"If Moonlight doesn't find your local gaming PC automatically,\nenter the IP address of your PC" preferredStyle:UIAlertControllerStyleAlert];
    [alertController addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alertController addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        NSString* hostAddress = [((UITextField*)[[alertController textFields] objectAtIndex:0]).text trim];
        [self showLoadingFrame:^{
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
                [self->_discMan discoverHost:hostAddress withCallback:^(TemporaryHost* host, NSString* error){
                    if (host != nil) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self hideLoadingFrame:^{
                                @synchronized(hostList) {
                                    [hostList addObject:host];
                                }
                                [self updateHosts];
                            }];
                        });
                    } else {
                        unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443,
                                                                                ML_PORT_FLAG_TCP_47984 | ML_PORT_FLAG_TCP_47989);
                        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
                            error = [error stringByAppendingString:@"\n\nYour device's network connection is blocking Moonlight. Streaming may not work while connected to this network."];
                        }
                        
                        dispatch_async(dispatch_get_main_queue(), ^{
                            UIAlertController* hostNotFoundAlert = [UIAlertController alertControllerWithTitle:@"Add Host Manually" message:error preferredStyle:UIAlertControllerStyleAlert];
                            [Utils addHelpOptionToDialog:hostNotFoundAlert];
                            [hostNotFoundAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                            [self hideLoadingFrame:^{
                                [[self activeViewController] presentViewController:hostNotFoundAlert animated:YES completion:nil];
                            }];
                        });
                    }
                }];
            });
        }];
    }]];
    [alertController addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.spellCheckingType = UITextSpellCheckingTypeNo;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.smartDashesType = UITextSmartDashesTypeNo;
        textField.smartQuotesType = UITextSmartQuotesTypeNo;
        textField.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
        textField.inlinePredictionType = UITextInlinePredictionTypeNo;
    }];
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

- (void) prepareToStreamApp:(TemporaryApp *)app {
    _streamConfig = [[StreamConfiguration alloc] init];
    _streamConfig.host = app.host.activeAddress;
    _streamConfig.httpsPort = app.host.httpsPort;
    _streamConfig.appID = app.id;
    _streamConfig.appName = [app displayName];
    _streamConfig.hostControl = [app hostControl];
    _streamConfig.serverCert = app.host.serverCert;
    _streamConfig.serverId = app.host.serverId;
    
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* streamSettings = [dataMan getSettings];
    
    _streamConfig.frameRate = [streamSettings.framerate intValue];
#if TARGET_OS_TV
    // 120 Hz HDMI Output (opt-in): the stream switches the HDMI output to a 120 Hz mode of
    // this size (StreamFrameViewController), so 120 FPS isn't clamped to the current mode's
    // rate. Without such a mode (or the private API) the stock clamp below applies.
    BOOL tv120HzOutput = streamSettings.tv120HzOutput && _streamConfig.frameRate == 120 &&
                         [TvHdmiModeSwitcher hdmiOffers120HzForWidth:[streamSettings.width intValue]
                                                              height:[streamSettings.height intValue]];
    if (tv120HzOutput) {
        Log(LOG_I, @"120 Hz HDMI output available: not clamping 120 FPS");
    }
#else
    BOOL tv120HzOutput = NO;
#endif
    // Don't stream more FPS than the display can show. The main screen isn't
    // necessarily the one we're on (like with the inner display of iPhone Duo).
    UIScreen* screen = self.view.window.windowScene.screen ?: [UIScreen mainScreen];
    if (!tv120HzOutput && _streamConfig.frameRate > screen.maximumFramesPerSecond) {
        _streamConfig.frameRate = (int)screen.maximumFramesPerSecond;
        Log(LOG_W, @"Clamping FPS to maximum refresh rate: %d", _streamConfig.frameRate);
    }
    
    if (streamSettings.resolutionMode == RESOLUTION_MODE_FULL ||
        streamSettings.resolutionMode == RESOLUTION_MODE_SAFE_AREA) {
        // Match the display we're about to stream on
        CGSize displayResolution = [Utils getDisplayResolutionForWindow:self.view.window
                                                               safeArea:streamSettings.resolutionMode == RESOLUTION_MODE_SAFE_AREA];
        _streamConfig.width = displayResolution.width;
        _streamConfig.height = displayResolution.height;
        Log(LOG_I, @"Matching display resolution: %dx%d", _streamConfig.width, _streamConfig.height);
    }
    else {
        _streamConfig.height = [streamSettings.height intValue];
        _streamConfig.width = [streamSettings.width intValue];
    }
#if TARGET_OS_TV
    // Don't allow streaming 4K on the Apple TV HD
    if (_streamConfig.height >= 2160 && [TemporarySettings tvStreamsAtMost1080p]) {
        Log(LOG_W, @"4K streaming not supported on Apple TV HD");
        _streamConfig.width = 1920;
        _streamConfig.height = 1080;
    }
#endif
    
    _streamConfig.bitRate = [streamSettings.bitrate intValue];
    _streamConfig.optimizeGameSettings = streamSettings.optimizeGames;
    _streamConfig.playAudioOnPC = streamSettings.playAudioOnPC;
    _streamConfig.useFramePacing = streamSettings.useFramePacing;
    _streamConfig.swapABXYButtons = streamSettings.swapABXYButtons;
    
    // multiController must be set before calling getConnectedGamepadMask
    _streamConfig.multiController = streamSettings.multiController;
    _streamConfig.gamepadMask = [ControllerSupport getConnectedGamepadMask:_streamConfig];
    _streamConfig.playStationGamepadMask = [ControllerSupport getConnectedPlayStationGamepadMask:_streamConfig] & _streamConfig.gamepadMask;
    
    // Probe for supported channel configurations
    int physicalOutputChannels = (int)[AVAudioSession sharedInstance].maximumOutputNumberOfChannels;
    Log(LOG_I, @"Audio device supports %d channels", physicalOutputChannels);
    
    int numberOfChannels = MIN([streamSettings.audioConfig intValue], physicalOutputChannels);
    Log(LOG_I, @"Selected number of audio channels %d", numberOfChannels);
    if (numberOfChannels >= 8) {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_71_SURROUND;
    }
    else if (numberOfChannels >= 6) {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_51_SURROUND;
    }
    else {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    }
    
    _streamConfig.serverCodecModeSupport = app.host.serverCodecModeSupport;
    
    if (streamSettings.preferredCodec == CODEC_PREF_PYROWAVE) {
        // StreamManager switches to PyroWave only if the host advertises it. The one bitrate
        // setting is sized for PyroWave then (up to 3000 Mbps), so a launch that ends up on a
        // standard codec uses the stock default bitrate instead, as Moonlight Qt does.
        _streamConfig.pyroWaveBitrate = MAX(PYROWAVE_BITRATE_MIN_KBPS, MIN(PYROWAVE_BITRATE_MAX_KBPS, _streamConfig.bitRate));
        _streamConfig.bitRate = [TemporarySettings defaultBitrateForWidth:_streamConfig.width
                                                                   height:_streamConfig.height
                                                                      fps:_streamConfig.frameRate];
        _streamConfig.pyroWaveHoldLastFrame = streamSettings.pyroWaveHoldLastFrame;
        // Same rules as Moonlight Qt: the HDR setting asks for 10-bit (HDR10 when the host display
        // is HDR), the YUV 4:4:4 setting for full chroma. StreamManager keeps what the decoder handles.
        int pyroWaveFormats = VIDEO_FORMAT_PYROWAVE;
        const BOOL pyroWaveHdr = streamSettings.enableHdr && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0;
        if (streamSettings.enableYUV444) {
            pyroWaveFormats |= VIDEO_FORMAT_PYROWAVE_444 | (pyroWaveHdr ? VIDEO_FORMAT_PYROWAVE_HDR10_444 : 0);
        }
        if (pyroWaveHdr) {
            pyroWaveFormats |= VIDEO_FORMAT_PYROWAVE_HDR10;
        }
        _streamConfig.pyroWaveVideoFormats = pyroWaveFormats;
        // Only a pace calibrated against this host (Calibrate PyroWave Link); 0 is not sent.
        _streamConfig.pyroWavePaceMbps = [PyroWaveLinkCalibrator calibratedPaceMbpsForHost:app.host.uuid];
    }
    else {
        // Stock codecs go up to 2000 Mbps: above that the host's bps conversion overflows
        // (tvOS lists 2500/3000 Mbps for PyroWave; such a value is capped here)
        _streamConfig.bitRate = MIN(_streamConfig.bitRate, STOCK_BITRATE_MAX_KBPS);
    }
    // Vibeshine/Apollo virtual display options (StreamManager drops them for other hosts)
    switch (streamSettings.virtualDisplayMode) {
        case VirtualDisplayModeAlways:
            _streamConfig.virtualDisplayRequest = VirtualDisplayRequestOn;
            break;
        case VirtualDisplayModeNever:
            _streamConfig.virtualDisplayRequest = VirtualDisplayRequestOff;
            break;
        default:
            _streamConfig.virtualDisplayRequest = VirtualDisplayRequestDefault;
            break;
    }
    _streamConfig.virtualDisplayScale = streamSettings.virtualDisplayScale;
    _streamConfig.clientName = streamSettings.clientName;
    _streamConfig.clientVrrRequested = streamSettings.clientVrrRequested;
    _streamConfig.networkGracePeriodMs = [TemporarySettings networkGracePeriodMsForSeconds:streamSettings.networkDropGrace];
    
    switch (streamSettings.preferredCodec) {
        case CODEC_PREF_AV1:
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN8;
            }
            // Fall-through
            
        case CODEC_PREF_PYROWAVE: // Stock formats, used if the host doesn't offer PyroWave
        case CODEC_PREF_AUTO:
        case CODEC_PREF_HEVC:
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
            }
            // Fall-through
            
        case CODEC_PREF_H264:
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H264;
            break;
    }
    
    // HEVC is supported if the user wants it (or it's required by the chosen resolution) and the SoC supports it
    if ((_streamConfig.width > 4096 || _streamConfig.height > 4096 || streamSettings.enableHdr) && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
        
        // HEVC Main10 is supported if the user wants it and the display supports it
        if (streamSettings.enableHdr && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265_MAIN10;
        }
    }
    
    // Add the AV1 Main10 format if AV1 and HDR are both enabled and supported
    if ((_streamConfig.supportedVideoFormats & VIDEO_FORMAT_MASK_AV1) && streamSettings.enableHdr &&
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN10;
    }
}

- (void)appLongClicked:(TemporaryApp *)app view:(UIView *)view {
    Log(LOG_D, @"Long clicked app: %@", app.name);
    
    [_appManager stopRetrieving];
    
#if !TARGET_OS_TV
    if (currentPosition != FrontViewPositionLeft) {
        // This must not be animated because we need the position
        // to change (and notify our callback to save settings data)
        // before we call prepareToStreamApp.
        [[self revealViewController] revealToggleAnimated:NO];
    }
#endif

    if ([app hostControl] != HostControlNone) {
        [self hostControlLongClicked:app view:view];
        return;
    }
    
    TemporaryApp* currentApp = [self findRunningApp:app.host];
    
    NSString* message;
    
    if (currentApp == nil || [app.id isEqualToString:currentApp.id]) {
        if (app.hidden) {
            message = @"Hidden";
        }
        else {
            message = @"";
        }
    }
    else {
        message = [NSString stringWithFormat:@"%@ is currently running", currentApp.name];
    }
    
    UIAlertController* alertController = [UIAlertController
                                          alertControllerWithTitle: app.name
                                          message:message
                                          preferredStyle:UIAlertControllerStyleActionSheet];
    
    [alertController addAction:[UIAlertAction
                                actionWithTitle:currentApp == nil ? @"Launch App" : ([app.id isEqualToString:currentApp.id] ? @"Resume App" : @"Resume Running App") style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        if (currentApp != nil) {
            Log(LOG_I, @"Resuming application: %@", currentApp.name);
            [self prepareToStreamApp:currentApp];
        }
        else {
            Log(LOG_I, @"Launching application: %@", app.name);
            [self prepareToStreamApp:app];
        }

        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    }]];
    
    // Vibeshine/Apollo: launch once with the other virtual display choice.
    // Only offered when the host advertises virtual display support.
    if (currentApp == nil && app.host.virtualDisplayCapable) {
        BOOL virtualByDefault = [[[DataManager alloc] init] getSettings].virtualDisplayMode == VirtualDisplayModeAlways;
        if (virtualByDefault || app.host.virtualDisplayDriverReady) {
            [alertController addAction:[UIAlertAction
                                        actionWithTitle:virtualByDefault ? @"Launch on Primary Display" : @"Launch in Virtual Display"
                                        style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
                Log(LOG_I, @"Launching application: %@ (virtual display: %d)", app.name, !virtualByDefault);
                [self prepareToStreamApp:app];
                self->_streamConfig.virtualDisplayRequest = virtualByDefault ? VirtualDisplayRequestOff : VirtualDisplayRequestOn;
                [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
            }]];
        }
    }
    
    if (currentApp != nil) {
        [alertController addAction:[UIAlertAction actionWithTitle:
                                    [app.id isEqualToString:currentApp.id] ? @"Quit App" : @"Quit Running App and Start" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action){
                                        Log(LOG_I, @"Quitting application: %@", currentApp.name);
                                        [self showLoadingFrame: ^{
                                            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                                                HttpManager* hMan = [[HttpManager alloc] initWithHost:app.host];
                                                HttpResponse* quitResponse = [[HttpResponse alloc] init];
                                                HttpRequest* quitRequest = [HttpRequest requestForResponse: quitResponse withUrlRequest:[hMan newQuitAppRequest]];
                                                
                                                // Exempt this host from discovery while handling the quit operation
                                                [self->_discMan pauseDiscoveryForHost:app.host];
                                                [hMan executeRequestSynchronously:quitRequest];
                                                if (quitResponse.statusCode == 200) {
                                                    ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
                                                    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                                                        fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
                                                    if (![serverInfoResp isStatusOk] || [[serverInfoResp getStringTag:@"state"] hasSuffix:@"_SERVER_BUSY"]) {
                                                        // On newer GFE versions, the quit request succeeds even though the app doesn't
                                                        // really quit if another client tries to kill your app. We'll patch the response
                                                        // to look like the old error in that case, so the UI behaves.
                                                        quitResponse.statusCode = 599;
                                                    }
                                                    else if ([serverInfoResp isStatusOk]) {
                                                        // Update the host object with this info
                                                        @synchronized (app.host) {
                                                            [serverInfoResp populateHost:app.host];
                                                        }
                                                    }
                                                }
                                                [self->_discMan resumeDiscoveryForHost:app.host];

                                                // If it fails, display an error and stop the current operation
                                                if (quitResponse.statusCode != 200) {
                                                    dispatch_async(dispatch_get_main_queue(), ^{
                                                        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Quitting App Failed"
                                                                                                    message:@"Failed to quit app. If this app was started by "
                                                                 "another device, you'll need to quit from that device."
                                                                                             preferredStyle:UIAlertControllerStyleAlert];
                                                        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                                                        [self updateAppsForHost:app.host];
                                                        [self hideLoadingFrame: ^{
                                                            [[self activeViewController] presentViewController:alert animated:YES completion:nil];
                                                        }];
                                                    });
                                                }
                                                else {
                                                    app.host.currentGame = @"0";
                                                    dispatch_async(dispatch_get_main_queue(), ^{
                                                        // If it succeeds and we're to start streaming, segue to the stream
                                                        if (![app.id isEqualToString:currentApp.id]) {
                                                            [self prepareToStreamApp:app];
                                                            [self hideLoadingFrame: ^{
                                                                [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
                                                            }];
                                                        }
                                                        else {
                                                            // Otherwise, just hide the loading icon
                                                            [self hideLoadingFrame:nil];
                                                        }
                                                    });
                                                }
                                            });
                                        }];
                                        
                                    }]];
    }

    if (currentApp == nil || ![app.id isEqualToString:currentApp.id] || app.hidden) {
        [alertController addAction:[UIAlertAction actionWithTitle:app.hidden ? @"Show App" : @"Hide App"
                                                            style:app.hidden ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive
                                                          handler:^(UIAlertAction* action) {
            app.hidden = !app.hidden;
            [self updateAppEntry:app forHost:app.host];
            
            // Don't call updateAppsForHost because that will nuke this
            // app immediately if we're not showing hidden apps.
        }]];
    }
    
    [alertController addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    // these two lines are required for iPad support of UIAlertSheet
    alertController.popoverPresentationController.sourceView = view;
    
    alertController.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0); // center of the view
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

#pragma mark - Vibeshine remote-session controls

// Long press on a host control: start it, or show/hide it (no quit/resume entries,
// which would act on the running game instead)
- (void)hostControlLongClicked:(TemporaryApp *)app view:(UIView *)view {
    UIAlertController* alertController = [UIAlertController alertControllerWithTitle:[app displayName]
                                                                             message:app.hidden ? @"Hidden" : @""
                                                                      preferredStyle:UIAlertControllerStyleActionSheet];
    [alertController addAction:[UIAlertAction actionWithTitle:[app isHostAction] ? @"Run" : @"Join" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self appClicked:app view:view];
    }]];
    [alertController addAction:[UIAlertAction actionWithTitle:app.hidden ? @"Show App" : @"Hide App"
                                                        style:app.hidden ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive
                                                      handler:^(UIAlertAction* action) {
        app.hidden = !app.hidden;
        [self updateAppEntry:app forHost:app.host];
    }]];
    [alertController addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    
    // Required for iPad support of UIAlertSheet
    alertController.popoverPresentationController.sourceView = view;
    alertController.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0);
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

- (void)confirmHostAction:(TemporaryApp *)app {
    if ([app hostControl] != HostControlTerminate) {
        [self performHostAction:app autoConfirm:NO];
        return;
    }
    
    // Terminate ends someone's stream: confirm here, then answer the host's own
    // "launch again to confirm" prompt once on the user's behalf
    UIAlertController* confirm = [UIAlertController alertControllerWithTitle:@"Terminate the stream?"
                                                                     message:@"This closes the active game stream on the host. Remote Monitor and Remote Input stay connected."
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Terminate" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
        [self performHostAction:app autoConfirm:YES];
    }]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [[self activeViewController] presentViewController:confirm animated:YES completion:nil];
}

// The host performs the action on /launch and answers 410 with the result message
- (void)performHostAction:(TemporaryApp *)app autoConfirm:(BOOL)autoConfirm {
    TemporaryHost* host = app.host;
    NSString* appId = app.id;
    NSString* appUuid = app.uuid;
    NSString* title = [app displayName];
    
    [self showLoadingFrame:^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
            
            // Exempt this host from discovery while the host changes its sessions
            [self->_discMan pauseDiscoveryForHost:host];
            HttpResponse* resp = [[hMan executeRawRequestSynchronously:[hMan newHostActionRequestWithAppId:appId appUuid:appUuid]] xmlResponse];
            if (autoConfirm && resp.statusCode == 410 &&
                [resp.statusMessage rangeOfString:@"again within" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                // The user already confirmed in our dialog
                resp = [[hMan executeRawRequestSynchronously:[hMan newHostActionRequestWithAppId:appId appUuid:appUuid]] xmlResponse];
            }
            [self->_discMan resumeDiscoveryForHost:host];
            
            NSString* message;
            if (resp.statusCode == 410 && resp.statusMessage.length > 0) {
                // 410 is the host's "done, no stream" reply; its message is the result
                message = [StreamManager sanitizeClientWarningMessage:resp.statusMessage] ?: @"Done.";
            }
            else if (resp.statusCode == 200) {
                message = @"The host did not report a result.";
            }
            else {
                NSString* reason = [StreamManager sanitizeClientWarningMessage:resp.statusMessage ?: @""];
                message = [NSString stringWithFormat:@"The host refused the request (%ld)%@", (long)resp.statusCode,
                           reason.length > 0 ? [@": " stringByAppendingString:reason] : @"."];
            }
            
            dispatch_async(dispatch_get_main_queue(), ^{
                [self hideLoadingFrame:^{
                    UIAlertController* result = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
                    [result addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                    [[self activeViewController] presentViewController:result animated:YES completion:nil];
                }];
            });
        });
    }];
}

- (void) appClicked:(TemporaryApp *)app view:(UIView *)view {
    Log(LOG_D, @"Clicked app: %@", app.name);
    
    [_appManager stopRetrieving];
    
#if !TARGET_OS_TV
    if (currentPosition != FrontViewPositionLeft) {
        // This must not be animated because we need the position
        // to change (and notify our callback to save settings data)
        // before we call prepareToStreamApp.
        [[self revealViewController] revealToggleAnimated:NO];
    }
#endif
    
    if ([app isHostAction]) {
        // Vibeshine Disconnect Monitor/Input / Terminate: no stream
        [self confirmHostAction:app];
    } else if ([app hostControl] != HostControlNone) {
        // Vibeshine Remote Monitor/Input / Resume / running-game copy join beside
        // the running game, so there is nothing to quit first
        [self prepareToStreamApp:app];
        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    } else if ([self findRunningApp:app.host]) {
        // If there's a running app, display a menu
        [self appLongClicked:app view:view];
    } else {
        [self prepareToStreamApp:app];
        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    }
}

- (TemporaryApp*) findRunningApp:(TemporaryHost*)host {
    for (TemporaryApp* app in host.appList) {
        if ([app.id isEqualToString:host.currentGame]) {
            return app;
        }
    }
    return nil;
}

#if !TARGET_OS_TV
- (void)revealController:(SWRevealViewController *)revealController didMoveToPosition:(FrontViewPosition)position {
    if (position != FrontViewPositionLeft) {
        _startupServerId = nil;
    }
    // If we moved back to the center position, we should save the settings
    if (position == FrontViewPositionLeft) {
        [(SettingsViewController*)[revealController rearViewController] saveSettings];
    }
    
    currentPosition = position;
}
#endif

#if TARGET_OS_TV
- (void)collectionView:(UICollectionView*)collectionView
        didUpdateFocusInContext:(UICollectionViewFocusUpdateContext*)context
        withAnimationCoordinator:(UIFocusAnimationCoordinator*)coordinator {
    NSIndexPath* path = context.nextFocusedIndexPath;
    if (!collectionView.remembersLastFocusedIndexPath && path != nil && path.item < _sortedAppList.count) {
        TemporaryApp* app = _sortedAppList[path.item];
        _startupFocusedAppId = app.id;
    }
}

- (NSIndexPath*)indexPathForPreferredFocusedViewInCollectionView:(UICollectionView*)collectionView {
    if (collectionView.remembersLastFocusedIndexPath || _sortedAppList.count == 0) {
        return nil;
    }
    NSUInteger index = [_sortedAppList indexOfObjectPassingTest:^BOOL(id obj, NSUInteger idx, BOOL* stop) {
        TemporaryApp* app = obj;
        return [app.id isEqualToString:self->_startupFocusedAppId];
    }];
    return [NSIndexPath indexPathForItem:index == NSNotFound ? 0 : index inSection:0];
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [self appClicked:_sortedAppList[indexPath.row] view:nil];
}
#endif

- (void)prepareForSegue:(UIStoryboardSegue *)segue sender:(id)sender {
    if ([segue.destinationViewController isKindOfClass:[StreamFrameViewController class]]) {
        StreamFrameViewController* streamFrame = segue.destinationViewController;
        streamFrame.streamConfig = _streamConfig;
    }
}

- (void) showLoadingFrame:(void (^)(void))completion {
    [_loadingFrame showLoadingFrame:completion];
}

- (void) hideLoadingFrame:(void (^)(void))completion {
    [self enableNavigation];
    [_loadingFrame dismissLoadingFrame:completion];
}

- (void)updateHostScrollViewInsets {
    if (hostScrollView == nil) {
        return;
    }

    UIEdgeInsets safeInsets = self.view.safeAreaInsets;
    CGFloat horizontalSafe = safeInsets.left + safeInsets.right;
    CGFloat availableWidth = MAX(0, hostScrollView.bounds.size.width - horizontalSafe);
    CGFloat extraHorizontal = MAX(0, (availableWidth - hostScrollView.contentSize.width) / 2.0);
    hostScrollView.contentInset = UIEdgeInsetsMake(0, safeInsets.left + extraHorizontal, 0, safeInsets.right + extraHorizontal);
}

// Adjust the subviews for the safe area on the iPhone X.
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    
    [self updateHostScrollViewInsets];
    [self.view setNeedsLayout];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    // Our view can change size (like when an iPhone Duo is folded or unfolded),
    // so keep the host list sized to it and lay the hosts out again if it changes.
    CGRect hostFrame = [self hostScrollViewFrame];
    if (hostScrollView != nil && !CGRectEqualToRect(hostScrollView.frame, hostFrame)) {
        hostScrollView.frame = hostFrame;
        [self updateHosts];
    }

#if !TARGET_OS_TV
    // The app tiles are scaled when their cells are configured, so reload them
    // if a display change means we now need a different tile size.
    BOOL largeAppTiles = [self shouldUseLargeAppTiles];
    if (largeAppTiles != _largeAppTiles) {
        _largeAppTiles = largeAppTiles;
        [self.collectionView reloadData];
    }
#endif
}

#if !TARGET_OS_TV
- (BOOL)shouldUseLargeAppTiles {
    // Use iPad-sized tiles on displays that are regular-sized in both dimensions, like
    // the inner display of iPhone Duo, rather than phone-sized tiles.
    return self.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular &&
        self.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassRegular;
}

- (CGSize)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)collectionViewLayout sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    CGSize itemSize = ((UICollectionViewFlowLayout*)collectionViewLayout).itemSize;
    if ([self shouldUseLargeAppTiles] && itemSize.width < 150) {
        // Same size as the iPad storyboard's tiles and our app views
        return CGSizeMake(150, 200);
    }
    return itemSize;
}
#endif

- (void)viewDidLoad
{
    [super viewDidLoad];

    [self configureNavigationBarAppearance];
#if TARGET_OS_TV
    UIImageSymbolConfiguration *settingsIconConfig = [UIImageSymbolConfiguration configurationWithPointSize:40 weight:UIImageSymbolWeightMedium];
    _settingsButton.image = [UIImage systemImageNamed:@"gearshape" withConfiguration:settingsIconConfig];
#else
    _settingsButton.image = [UIImage systemImageNamed:@"gearshape"];
#endif
    _settingsButton.title = nil;
    _settingsButton.accessibilityLabel = @"Settings";
    
    // For UI tests (MoonlightUITests, MoonlightTVUITests)
    _settingsButton.accessibilityIdentifier = @"settingsButton";
        
#if !TARGET_OS_TV
    // Set the side bar button action. When it's tapped, it'll show the sidebar.
    [_settingsButton setTarget:self.revealViewController];
    [_settingsButton setAction:@selector(revealToggle:)];
    
    // Set the host name button action. When it's tapped, it'll show the host selection view.
    [_upButton setTarget:self];
    [_upButton setAction:@selector(showHostSelectionView)];
    [self disableUpButton];
    
    // Set the gesture
    [self.view addGestureRecognizer:self.revealViewController.panGestureRecognizer];
    
    // Get callbacks associated with the viewController
    [self.revealViewController setDelegate:self];
    
    // Disable bounce-back on reveal VC otherwise the settings will snap closed
    // if the user drags all the way off the screen opposite the settings pane.
    self.revealViewController.bounceBackOnOverdraw = NO;

    // The navigation bar can sit below a reserved area at the top of the screen even
    // with the status bar hidden (like on iPhone Duo), so fill that area with the
    // navigation bar color instead of leaving a black band above the bar.
    self.navigationController.view.backgroundColor = [UIColor colorWithRed:0.122 green:0.129 blue:0.141 alpha:1.0];
#else
    // The settings button will direct the user into the Settings app on tvOS
    [_settingsButton setTarget:self];
    [_settingsButton setAction:@selector(openTvSettings:)];
    
    // Restore focus on the selected app on view controller pop navigation
    self.restoresFocusAfterTransition = NO;
    self.collectionView.remembersLastFocusedIndexPath = YES;
    
    _menuRecognizer = [[UITapGestureRecognizer alloc] init];
    [_menuRecognizer addTarget:self action: @selector(showHostSelectionView)];
    _menuRecognizer.allowedPressTypes = [[NSArray alloc] initWithObjects:[NSNumber numberWithLong:UIPressTypeMenu], nil];
#endif
    
    _loadingFrame = [self.storyboard instantiateViewControllerWithIdentifier:@"loadingFrame"];
    
    // Set the current position to the center
    currentPosition = FrontViewPositionLeft;
    
    // Set up crypto
    [CryptoManager generateKeyPairUsingSSL];
    _uniqueId = [IdManager getUniqueId];
    _clientCert = [CryptoManager readCertFromFile];

    _appManager = [[AppAssetManager alloc] initWithCallback:self];
    _opQueue = [[NSOperationQueue alloc] init];
    
    // Only initialize the host picker list once
    if (hostList == nil) {
        hostList = [[NSMutableSet alloc] init];
    }
    
    _boxArtCache = [[NSCache alloc] init];
        
    hostScrollView = [[ComputerScrollView alloc] init];
    hostScrollView.frame = [self hostScrollViewFrame];
    hostScrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [hostScrollView setShowsHorizontalScrollIndicator:NO];
    hostScrollView.delaysContentTouches = NO;
    
    self.collectionView.delaysContentTouches = NO;
    self.collectionView.allowsMultipleSelection = NO;
#if !TARGET_OS_TV
    self.collectionView.multipleTouchEnabled = NO;
#else
    // This is the only way to get long press events on a UICollectionViewCell :(
    UILongPressGestureRecognizer* cellLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleCollectionViewLongPress:)];
    cellLongPress.delaysTouchesBegan = YES;
    [self.collectionView addGestureRecognizer:cellLongPress];
#endif
    
    [self retrieveSavedHosts];
    _discMan = [[DiscoveryManager alloc] initWithHosts:[hostList allObjects] andCallback:self];
        
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    BOOL openLastPC = [defaults boolForKey:PREF_OPEN_LAST_PC];
    if (openLastPC) {
        _startupServerId = [defaults stringForKey:PREF_LAST_PC_SERVER_ID];
    }
    // Keep upstream's single-PC behavior when the preference is off.
    if (!openLastPC && [hostList count] == 1) {
        [self hostClicked:[hostList anyObject] view:nil];
    }
    else {
        [self updateTitle];
        [self.view addSubview:hostScrollView];
    }
}

#if TARGET_OS_TV
-(void)handleCollectionViewLongPress:(UILongPressGestureRecognizer *)gestureRecognizer
{
    // FIXME: Something is delaying touches so we only get to the Begin state
    // before we actually want to signal the long press.
    if (gestureRecognizer.state != UIGestureRecognizerStateBegan) {
        return;
    }
    
    CGPoint point = [gestureRecognizer locationInView:self.collectionView];
    NSIndexPath *indexPath = [self.collectionView indexPathForItemAtPoint:point];
    if (indexPath != nil) {
        [self appLongClicked:_sortedAppList[indexPath.row] view:nil];
    }
}

- (void)openTvSettings:(id)sender
{
    _startupServerId = nil;
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
}
#endif

-(void)beginForegroundRefresh
{
    if (!_background) {
        // This will kick off box art caching
        [self updateHosts];
        
        // Reset state first so we can rediscover hosts that were deleted before
        [_discMan resetDiscoveryState];
        [_discMan startDiscovery];
        
        // This will refresh the applist when a paired host is selected
        if (_selectedHost != nil && _selectedHost.pairState == PairStatePaired) {
            [self hostClicked:_selectedHost view:nil];
        }
    }
}

#pragma mark - moonlight:// links

// moonlight://stream?host=<name|uuid|address>&app=<app name>, same grammar, validation
// and wording as the Qt client (app/cli/deeplinkparser.cpp, cli/startstream.cpp). Any web
// page or app can open such a link, so: only the stream action exists (links never pair
// or quit), the host must already be known and paired locally (pinned server certificate)
// before anything contacts it, and the user always confirms the stream first.

// Parsing, validation and paired-host matching are in DeepLinkParser (unit tested).
- (NSArray<TemporaryHost*>*) findPairedHostsForDeepLink:(NSString*)value {
    NSArray<TemporaryHost*>* hosts;
    @synchronized(hostList) {
        hosts = [hostList allObjects];
    }
    return [DeepLinkParser pairedHosts:hosts matching:value];
}

- (void) showDeepLinkError:(NSString*)message {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Cannot Open Link"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

// A new link replaces any pending one and gets the full retry period
- (void) deepLinkReceived {
    _deepLinkRetries = 0;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(handlePendingDeepLink) object:nil];
    [self handlePendingDeepLink];
}

- (void) handlePendingDeepLink {
    AppDelegate* delegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
    if (delegate.pendingDeepLink != nil) {
        _startupServerId = nil;
    }
    if (delegate.pendingDeepLink == nil || _background) {
        // Nothing to do, or handled when we're back in the foreground
        return;
    }

    // Don't race a loading frame or another dialog (dismissing the loading frame would
    // also dismiss anything presented over it); retry shortly, for a bounded time.
    if (self.presentedViewController != nil || self.navigationController.topViewController != self) {
        if (_deepLinkRetries++ < 40) {
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(handlePendingDeepLink) object:nil];
            [self performSelector:@selector(handlePendingDeepLink) withObject:nil afterDelay:0.5];
        }
        else {
            Log(LOG_W, @"Dropping moonlight:// link: the UI stayed busy");
            delegate.pendingDeepLink = nil;
            _deepLinkRetries = 0;
            [self showDeepLinkError:@"Moonlight was busy, so the link was not opened. Please open it again."];
        }
        return;
    }

    NSURL* link = delegate.pendingDeepLink;
    delegate.pendingDeepLink = nil;
    _deepLinkRetries = 0;

    if ([StreamFrameViewController isStreamActive]) {
        [self showDeepLinkError:@"A stream is already running. End it before opening a moonlight:// link."];
        return;
    }

    NSString* hostValue;
    NSString* appValue;
    NSString* linkError;
    if (![DeepLinkParser parseStreamLink:link host:&hostValue app:&appValue error:&linkError]) {
        Log(LOG_W, @"Ignoring malformed or unsupported moonlight:// link");
        [self showDeepLinkError:linkError];
        return;
    }

    NSArray<TemporaryHost*>* candidates = [self findPairedHostsForDeepLink:hostValue];
    if (candidates.count == 0) {
        [self showDeepLinkError:[NSString stringWithFormat:@"Computer \"%@\" has not been paired. Please open Moonlight to pair before streaming.", hostValue]];
        return;
    }
    if (candidates.count > 1) {
        [self showDeepLinkError:[NSString stringWithFormat:@"More than one paired computer matches \"%@\". Use the computer's UUID in the link instead.", hostValue]];
        return;
    }
    TemporaryHost* host = candidates.firstObject;

    // A real app (case-insensitive name, as Qt) from the host's saved app list.
    // Vibeshine host controls (Terminate, Disconnect, Remote Input, ...) are never link targets.
    TemporaryApp* app = nil;
    for (TemporaryApp* candidate in host.appList) {
        if ([candidate hostControl] == HostControlNone && ![candidate isHostAction] &&
                candidate.name != nil && [candidate.name caseInsensitiveCompare:appValue] == NSOrderedSame) {
            app = candidate;
            break;
        }
    }
    if (app == nil) {
        [self showDeepLinkError:[NSString stringWithFormat:@"Failed to find application %@", appValue]];
        return;
    }

    // Plain-text alert: names from the host can't inject markup
    UIAlertController* confirm = [UIAlertController alertControllerWithTitle:@"Start streaming?"
                                                                     message:[NSString stringWithFormat:@"A link wants to start streaming \"%@\" from host \"%@\". Start streaming?", app.name, host.name]
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:@"No" style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Yes" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self startDeepLinkStream:app];
    }]];
    [[self activeViewController] presentViewController:confirm animated:YES completion:nil];
}

// After the user confirmed: refresh serverinfo, re-check pairing, then stream like a tap
// on the app (asking before quitting another running app)
- (void) startDeepLinkStream:(TemporaryApp*)app {
    if ([StreamFrameViewController isStreamActive]) {
        [self showDeepLinkError:@"A stream is already running. End it before opening a moonlight:// link."];
        return;
    }
    if (self.navigationController.topViewController != self) {
        [self showDeepLinkError:@"Moonlight was busy, so the link was not opened. Please open it again."];
        return;
    }

#if !TARGET_OS_TV
    if (currentPosition != FrontViewPositionLeft) {
        // Close (and save) the settings before prepareToStreamApp, as appClicked does
        [[self revealViewController] revealToggleAnimated:NO];
    }
#endif

    TemporaryHost* host = app.host;
    [self showLoadingFrame: ^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            // Give discovery a moment to find the host
            for (int i = 0; i < 10 && host.state == StateUnknown; i++) {
                sleep(1);
            }

            NSString* error = nil;
            if (host.state != StateOnline || host.activeAddress == nil) {
                error = [NSString stringWithFormat:@"Failed to connect to %@", host.name];
            }
            else {
                HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
                ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
                [self->_discMan pauseDiscoveryForHost:host];
                [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                    fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
                [self->_discMan resumeDiscoveryForHost:host];

                if (![serverInfoResp isStatusOk]) {
                    error = [NSString stringWithFormat:@"Failed to connect to %@", host.name];
                }
                else {
                    [serverInfoResp populateHost:host];
                    if (host.pairState != PairStatePaired) {
                        error = [NSString stringWithFormat:@"Computer %@ has not been paired. Please open Moonlight to pair before streaming.", host.name];
                    }
                }
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                [self hideLoadingFrame: ^{
                    if (error != nil) {
                        [self showDeepLinkError:error];
                        return;
                    }

                    NSString* currentGame = host.currentGame;
                    if (currentGame == nil || [currentGame isEqualToString:@"0"] || [currentGame isEqualToString:app.id]) {
                        [self prepareToStreamApp:app];
                        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
                        return;
                    }

                    TemporaryApp* running = [self findRunningApp:host];
                    NSString* runningName = running.name ?: @"<UNKNOWN>";
                    UIAlertController* quit = [UIAlertController alertControllerWithTitle:nil
                                                                                  message:[NSString stringWithFormat:@"Are you sure you want to quit %@? Any unsaved progress will be lost.", runningName]
                                                                           preferredStyle:UIAlertControllerStyleAlert];
                    [quit addAction:[UIAlertAction actionWithTitle:@"No" style:UIAlertActionStyleCancel handler:nil]];
                    [quit addAction:[UIAlertAction actionWithTitle:@"Yes" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
                        [self quitRunningAppAndStream:app];
                    }]];
                    [[self activeViewController] presentViewController:quit animated:YES completion:nil];
                }];
            });
        });
    }];
}

- (void) quitRunningAppAndStream:(TemporaryApp*)app {
    TemporaryHost* host = app.host;
    [self showLoadingFrame: ^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
            HttpResponse* quitResponse = [[HttpResponse alloc] init];
            [self->_discMan pauseDiscoveryForHost:host];
            [hMan executeRequestSynchronously:[HttpRequest requestForResponse:quitResponse withUrlRequest:[hMan newQuitAppRequest]]];
            if (quitResponse.statusCode == 200) {
                ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
                [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                    fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
                if (![serverInfoResp isStatusOk] || [[serverInfoResp getStringTag:@"state"] hasSuffix:@"_SERVER_BUSY"]) {
                    // Newer GFE versions accept the quit without quitting (see appLongClicked)
                    quitResponse.statusCode = 599;
                }
                else {
                    [serverInfoResp populateHost:host];
                }
            }
            [self->_discMan resumeDiscoveryForHost:host];

            dispatch_async(dispatch_get_main_queue(), ^{
                [self hideLoadingFrame: ^{
                    if (quitResponse.statusCode != 200) {
                        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Quitting App Failed"
                                                                                       message:@"Failed to quit app. If this app was started by "
                                                    "another device, you'll need to quit from that device."
                                                                                preferredStyle:UIAlertControllerStyleAlert];
                        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                        [[self activeViewController] presentViewController:alert animated:YES completion:nil];
                        return;
                    }
                    host.currentGame = @"0";
                    if ([StreamFrameViewController isStreamActive]) {
                        return;
                    }
                    [self prepareToStreamApp:app];
                    [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
                }];
            });
        });
    }];
}

// Discovery updates existing host objects in place, without a new host-list
// callback. Only watch the saved identity during the first few seconds.
- (void)tryOpeningLastPC {
    if (_startupServerId.length == 0) {
        return;
    }
    AppDelegate* delegate = (AppDelegate*)UIApplication.sharedApplication.delegate;
    if (_background || self.view.window == nil || _selectedHost != nil ||
        self.navigationController.topViewController != self || self.presentedViewController != nil ||
        currentPosition != FrontViewPositionLeft || delegate.pendingDeepLink != nil || delegate.pcUuidToLoad != nil ||
        NSProcessInfo.processInfo.systemUptime >= _startupDeadline) {
        _startupServerId = nil;
        return;
    }

    BOOL pending;
    TemporaryHost* host = [TemporaryHost startupHostIn:hostList.allObjects serverId:_startupServerId pending:&pending];
    if (pending) {
        [self performSelector:@selector(tryOpeningLastPC) withObject:nil afterDelay:0.2];
        return;
    }

    _startupServerId = nil;
    if (host != nil) {
#if TARGET_OS_TV
        // Keep the user’s app selected by ID when the cached list is refreshed.
        self.collectionView.remembersLastFocusedIndexPath = NO;
        _startupFocusedAppId = host.currentGame;
#endif
        // nil view is the passive path. It rechecks pairing without initiating it.
        [self hostClicked:host view:nil];
    }
}

-(void)handlePendingShortcutAction
{
    // Check if we have a pending shortcut action
    AppDelegate* delegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
    if (delegate.pcUuidToLoad != nil) {
        _startupServerId = nil;
        // Find the host it corresponds to
        TemporaryHost* matchingHost = nil;
        for (TemporaryHost* host in hostList) {
            if ([host.uuid isEqualToString:delegate.pcUuidToLoad] ||
                (host.serverId.length > 0 && [host.serverId isEqualToString:delegate.pcUuidToLoad])) {
                matchingHost = host;
                break;
            }
        }
        
        // Clear the pending shortcut action
        delegate.pcUuidToLoad = nil;
        
        // Complete the request
        if (delegate.shortcutCompletionHandler != nil) {
            delegate.shortcutCompletionHandler(matchingHost != nil);
            delegate.shortcutCompletionHandler = nil;
        }
        
        if (matchingHost != nil && _selectedHost != matchingHost) {
            // Navigate to the host page
            [self hostClicked:matchingHost view:nil];
        }
    }
}

-(void)handleReturnToForeground
{
    _background = NO;
    
    [self beginForegroundRefresh];
    
    // Check for a pending shortcut action when returning to foreground
    [self handlePendingShortcutAction];
    [self handlePendingDeepLink];
}

-(void)handleEnterBackground
{
    _startupServerId = nil;
    _background = YES;
    
    [_discMan stopDiscovery];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
#endif
    
    [self.navigationController setNavigationBarHidden:NO animated:YES];
    
    // Check for a pending shortcut action when appearing
    [self handlePendingShortcutAction];
    [self handlePendingDeepLink];

    if (_startupServerId.length > 0) {
        _startupDeadline = NSProcessInfo.processInfo.systemUptime + 5;
        // Defer until scene connection has delivered its cold-start URL.
        [self performSelector:@selector(tryOpeningLastPC) withObject:nil afterDelay:0];
    }

    // moonlight:// links opened while we're already running
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(deepLinkReceived)
                                                 name: MLDeepLinkReceivedNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleReturnToForeground)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleEnterBackground)
                                                 name: UIApplicationWillResignActiveNotification
                                               object: nil];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    
    // We can get here on home press while streaming
    // since the stream view segues to us just before
    // entering the background. We can't check the app
    // state here (since it's in transition), so we have
    // to use this function that will use our internal
    // state here to determine whether we're foreground.
    //
    // Note that this is neccessary here as we may enter
    // this view via an error dialog from the stream
    // view, so we won't get a return to active notification
    // for that which would normally fire beginForegroundRefresh.
    [self beginForegroundRefresh];
}

- (void)viewDidDisappear:(BOOL)animated
{
    _startupServerId = nil;
    [super viewDidDisappear:animated];
    
    // when discovery stops, we must create a new instance because
    // you cannot restart an NSOperation when it is finished
    [_discMan stopDiscovery];
    
    // Purge the box art cache
    [_boxArtCache removeAllObjects];
    
    // Remove our lifetime observers to avoid triggering them
    // while streaming
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void) retrieveSavedHosts {
    DataManager* dataMan = [[DataManager alloc] init];
    NSArray* hosts = [dataMan getHosts];
    @synchronized(hostList) {
        [hostList addObjectsFromArray:hosts];
        
        // Initialize the non-persistent host state
        for (TemporaryHost* host in hostList) {
            if ([host isCaTrustedIdentity]) {
                // Prefer the verified manual DNS hostname for CA-trusted hosts
                if (host.activeAddress == nil) {
                    host.activeAddress = host.address;
                }
                if (host.activeAddress == nil) {
                    host.activeAddress = host.localAddress;
                }
            } else {
                if (host.activeAddress == nil) {
                    host.activeAddress = host.localAddress;
                }
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.externalAddress;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.address;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.ipv6Address;
            }
        }
    }
}

- (void) updateAllHosts:(NSArray *)hosts {
    // We must copy the array here because it could be modified
    // before our main thread dispatch happens.
    NSArray* hostsCopy = [NSArray arrayWithArray:hosts];
    dispatch_async(dispatch_get_main_queue(), ^{
        Log(LOG_D, @"New host list:");
        for (TemporaryHost* host in hostsCopy) {
            Log(LOG_D, @"Host: \n{\n\t name:%@ \n\t address:%@ \n\t localAddress:%@ \n\t externalAddress:%@ \n\t ipv6Address:%@ \n\t uuid:%@ \n\t serverId:%@ \n\t mac:%@ \n\t pairState:%d \n\t online:%d \n\t activeAddress:%@ \n}", host.name, host.address, host.localAddress, host.externalAddress, host.ipv6Address, host.uuid, host.serverId, host.mac, host.pairState, host.state, host.activeAddress);
        }
        @synchronized(hostList) {
            [hostList removeAllObjects];
            [hostList addObjectsFromArray:hostsCopy];
        }
        [self updateHosts];
    });
}

- (void)updateHostShortcuts {
#if !TARGET_OS_TV
    NSMutableArray* quickActions = [[NSMutableArray alloc] init];
    
    @synchronized (hostList) {
        for (TemporaryHost* host in hostList) {
            // Pair state may be unknown if we haven't polled it yet, but the app list
            // count will persist from paired PCs
            if ([host.appList count] > 0) {
                UIApplicationShortcutItem* shortcut = [[UIApplicationShortcutItem alloc]
                                                       initWithType:@"PC"
                                                       localizedTitle:host.name
                                                       localizedSubtitle:nil
                                                       icon:[UIApplicationShortcutIcon iconWithType:UIApplicationShortcutIconTypePlay]
                                                       userInfo:[NSDictionary dictionaryWithObject:host.uuid forKey:@"UUID"]];
                [quickActions addObject: shortcut];
            }
        }
    }
    
    [UIApplication sharedApplication].shortcutItems = quickActions;
#endif
}

- (void)updateHosts {
    Log(LOG_I, @"Updating hosts...");
    [[hostScrollView subviews] makeObjectsPerformSelector:@selector(removeFromSuperview)];
    UIComputerView* addComp = [[UIComputerView alloc] initForAddWithCallback:self];
    UIComputerView* compView;
    float prevEdge = -1;
    @synchronized (hostList) {
        // Sort the host list in alphabetical order
        NSArray* sortedHostList = [[hostList allObjects] sortedArrayUsingSelector:@selector(compareName:)];
        for (TemporaryHost* comp in sortedHostList) {
            compView = [[UIComputerView alloc] initWithComputer:comp andCallback:self];
            compView.center = CGPointMake([self getCompViewX:compView addComp:addComp prevEdge:prevEdge], hostScrollView.frame.size.height / 2);
            prevEdge = compView.frame.origin.x + compView.frame.size.width;
            [hostScrollView addSubview:compView];
            
            // Start jobs to decode the box art in advance
            for (TemporaryApp* app in comp.appList) {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                    [self updateBoxArtCacheForApp:app];
                });
            }
        }
    }
    
    // Create or delete host shortcuts as needed
    [self updateHostShortcuts];
    
    // Update the title in case we now have a PC
    [self updateTitle];
    
    prevEdge = [self getCompViewX:addComp addComp:addComp prevEdge:prevEdge];
    addComp.center = CGPointMake(prevEdge, hostScrollView.frame.size.height / 2);
    
    [hostScrollView addSubview:addComp];
    CGFloat trailingPadding = [self hostPaddingForAddView:addComp];
    [hostScrollView setContentSize:CGSizeMake(CGRectGetMaxX(addComp.frame) + trailingPadding, hostScrollView.frame.size.height)];
    [self updateHostScrollViewInsets];
}

- (CGFloat)hostPaddingForAddView:(UIComputerView *)addComp {
#if TARGET_OS_TV
    return 100.0;
#else
    return addComp.frame.size.width / 2.0;
#endif
}

- (float) getCompViewX:(UIComputerView*)comp addComp:(UIComputerView*)addComp prevEdge:(float)prevEdge {
    CGFloat padding = [self hostPaddingForAddView:addComp];
    
    if (prevEdge == -1) {
        return hostScrollView.frame.origin.x + comp.frame.size.width / 2 + padding;
    } else {
        return prevEdge + comp.frame.size.width / 2 + padding;
    }
}

// This function forces immediate decoding of the UIImage, rather
// than the default lazy decoding that results in janky scrolling.
+ (UIImage*) loadBoxArtForCaching:(TemporaryApp*)app {
    UIImage* boxArt;
    
    NSData* imageData = [NSData dataWithContentsOfFile:[AppAssetManager boxArtPathForApp:app]];
    if (imageData == nil) {
        // No box art on disk
        return nil;
    }
    
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)imageData, NULL);
    if (source == NULL) {
        return nil;
    }
    
    CGImageRef cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil);
    if (cgImage == NULL) {
        CFRelease(source);
        return nil;
    }
    
    size_t width = CGImageGetWidth(cgImage);
    size_t height = CGImageGetHeight(cgImage);
    if (width == 0 || height == 0) {
        CGImageRelease(cgImage);
        CFRelease(source);
        return nil;
    }
    
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef imageContext =  CGBitmapContextCreate(NULL, width, height, 8, width * 4, colorSpace,
                                                       (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(colorSpace);
    if (imageContext == NULL) {
        CGImageRelease(cgImage);
        CFRelease(source);
        return nil;
    }

    CGContextDrawImage(imageContext, CGRectMake(0, 0, width, height), cgImage);
    
    CGImageRef outputImage = CGBitmapContextCreateImage(imageContext);
    if (outputImage != NULL) {
        boxArt = [UIImage imageWithCGImage:outputImage];
        CGImageRelease(outputImage);
    }
    
    CGContextRelease(imageContext);
    CGImageRelease(cgImage);
    CFRelease(source);
    
    return boxArt;
}

- (void) updateBoxArtCacheForApp:(TemporaryApp*)app {
    if ([_boxArtCache objectForKey:app] == nil) {
        UIImage* image = [MainFrameViewController loadBoxArtForCaching:app];
        if (image != nil) {
            // Add the image to our cache if it was present
            [_boxArtCache setObject:image forKey:app];
        }
    }
}

- (void) updateAppsForHost:(TemporaryHost*)host {
    if (host != _selectedHost) {
        Log(LOG_W, @"Mismatched host during app update");
        return;
    }
    
    _sortedAppList = [host.appList allObjects];
    // Vibeshine remote-session controls go after the regular apps
    _sortedAppList = [_sortedAppList sortedArrayUsingSelector:@selector(compareForDisplay:)];
    
    if (!_showHiddenApps) {
        NSMutableArray* visibleAppList = [NSMutableArray array];
        for (TemporaryApp* app in _sortedAppList) {
            if (!app.hidden) {
                [visibleAppList addObject:app];
            }
        }
        _sortedAppList = visibleAppList;
    }

    [hostScrollView removeFromSuperview];
    [self.collectionView reloadData];
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    UICollectionViewCell* cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"AppCell" forIndexPath:indexPath];
    
    TemporaryApp* app = _sortedAppList[indexPath.row];
    UIAppView* appView = [[UIAppView alloc] initWithApp:app cache:_boxArtCache andCallback:self];
    
    CGFloat scale = 1.0;
    if (appView.bounds.size.width > 10.0) {
        scale = cell.bounds.size.width / appView.bounds.size.width;
        [appView setCenter:CGPointMake(appView.bounds.size.width / 2 * scale, appView.bounds.size.height / 2 * scale)];
        appView.transform = CGAffineTransformMakeScale(scale, scale);
    }
    
    for (UIView *subview in [cell.contentView.subviews copy]) {
        [subview removeFromSuperview];
    }
    cell.clipsToBounds = NO;
    cell.contentView.clipsToBounds = NO;
    [cell.contentView addSubview:appView];
    
    cell.layer.masksToBounds = NO;
#if !TARGET_OS_TV
    // Shadow opacity is controlled inside UIAppView based on whether the app
    // is hidden or not during the update cycle.
    // On tvOS, UIImageView with adjustsImageWhenAncestorFocused provides its own
    // rounded corners and focus shadow; a rectangular cell shadowPath leaves
    // sharp black corners visible behind unselected tiles.
    CGFloat cornerRadius = appView.layer.cornerRadius * scale;
    UIBezierPath *shadowPath = [UIBezierPath bezierPathWithRoundedRect:cell.bounds cornerRadius:cornerRadius];
    cell.contentView.layer.masksToBounds = NO;
    cell.contentView.layer.shadowColor = [UIColor blackColor].CGColor;
    cell.contentView.layer.shadowOffset = CGSizeMake(0.0f, 4.0f);
    cell.contentView.layer.shadowRadius = 6.0f;
    cell.contentView.layer.shadowPath = shadowPath.CGPath;
    cell.exclusiveTouch = YES;
#endif

    return cell;
}

- (NSInteger)numberOfSectionsInCollectionView:(UICollectionView *)collectionView {
    return 1; // App collection only
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    if (_selectedHost != nil && _sortedAppList != nil) {
        return _sortedAppList.count;
    }
    else {
        return 0;
    }
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    
    // Purge the box art cache on low memory
    [_boxArtCache removeAllObjects];
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    [self.view endEditing:YES];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void) disableNavigation {
    self.navigationController.navigationBar.topItem.rightBarButtonItem.enabled = NO;
    self.navigationController.navigationBar.topItem.leftBarButtonItem.enabled = NO;
}

- (void) enableNavigation {
    self.navigationController.navigationBar.topItem.rightBarButtonItem.enabled = YES;
    self.navigationController.navigationBar.topItem.leftBarButtonItem.enabled = YES;
}

#if TARGET_OS_TV
- (BOOL)canBecomeFocused {
    return YES;
}
#endif

@end
