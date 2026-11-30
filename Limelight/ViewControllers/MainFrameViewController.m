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
#import "PyroWaveCalibrationAlert.h"
#import "PyroWaveLinkCalibrator.h"

#if !TARGET_OS_TV
#import "SettingsViewController.h"
#else
#import <sys/utsname.h>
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
    LoadingFrameViewController* _loadingFrame;
    UIScrollView* hostScrollView;
    FrontViewPosition currentPosition;
    NSArray* _sortedAppList;
    NSCache* _boxArtCache;
    bool _background;
    int _deepLinkRetries;
#if TARGET_OS_TV
    UITapGestureRecognizer* _menuRecognizer;
#endif
}
static NSMutableSet* hostList;

- (void)startPairing:(NSString *)PIN {
    // Needs to be synchronous to ensure the alert is shown before any potential
    // failure callback could be invoked.
    dispatch_sync(dispatch_get_main_queue(), ^{
        self->_pairAlert = [UIAlertController alertControllerWithTitle:@"Pairing"
                                                               message:[NSString stringWithFormat:@"Enter the following PIN on the host machine: %@\n\nIf your host PC is running Sunshine, navigate to the Sunshine web UI to enter the PIN.", PIN]
                                                        preferredStyle:UIAlertControllerStyleAlert];
        [self->_pairAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
            self->_pairAlert = nil;
            [self->_discMan startDiscovery];
            [self hideLoadingFrame: ^{
                [self showHostSelectionView];
            }];
        }]];
        [[self activeViewController] presentViewController:self->_pairAlert animated:YES completion:nil];
    });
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
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_pairAlert != nil) {
            [self->_pairAlert dismissViewControllerAnimated:YES completion:^{
                [self displayPairingFailureDialog:message];
            }];
            self->_pairAlert = nil;
        }
    });
}

- (void)pairSuccessful:(NSData*)serverCert {
    dispatch_async(dispatch_get_main_queue(), ^{
        // Store the cert from pairing with the host
        self->_selectedHost.serverCert = serverCert;
        
        [self->_pairAlert dismissViewControllerAnimated:YES completion:nil];
        self->_pairAlert = nil;
        
        [self->_discMan startDiscovery];
        [self alreadyPaired];
    });
}

- (void)disableUpButton {
#if !TARGET_OS_TV
    [self->_upButton setTitle:nil];
#endif
}

- (void)enableUpButton {
#if !TARGET_OS_TV
    [self->_upButton setTitle:@"Select New Host"];
#endif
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
#if TARGET_OS_TV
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
                [serverInfoResp populateHost:host];
                if (host.pairState == PairStatePaired) {
                    Log(LOG_I, @"Already Paired");
                    [self alreadyPaired];
                }
                // Only pair when this was the result of explicit user action
                else if (view != nil) {
                    Log(LOG_I, @"Trying to pair");
                    // Polling the server while pairing causes the server to screw up
                    [self->_discMan stopDiscoveryBlocking];
                    PairManager* pMan = [[PairManager alloc] initWithManager:hMan clientCert:self->_clientCert callback:self];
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
    UIViewController *topController = [UIApplication sharedApplication].keyWindow.rootViewController;

    while (topController.presentedViewController) {
        topController = topController.presentedViewController;
    }

    return topController;
}

- (void)hostLongClicked:(TemporaryHost *)host view:(UIView *)view {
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
    
    UIAlertController* longClickAlert = [UIAlertController alertControllerWithTitle:host.name message:message preferredStyle:UIAlertControllerStyleActionSheet];
    if (host.state != StateOnline) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Wake PC" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            UIAlertController* wolAlert = [UIAlertController alertControllerWithTitle:@"Wake-On-LAN" message:@"" preferredStyle:UIAlertControllerStyleAlert];
            [wolAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            if (host.mac == nil || [host.mac isEqualToString:@"00:00:00:00:00:00"]) {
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
        if (host.canSleep) {
            [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Sleep Host" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
                [self confirmSleepHost:host];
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

- (void) confirmSleepHost:(TemporaryHost *)host {
    NSString* message = @"The PC will be asked to sleep. Games and streams must be closed first; the host will refuse otherwise.";
    if (host.mac != nil && ![host.mac isEqualToString:@"00:00:00:00:00:00"]) {
        message = [message stringByAppendingString:@"\n\nYou can wake it later with \"Wake PC\" if Wake-on-LAN is set up."];
    }
    UIAlertController* confirm = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Put %@ to sleep?", host.name]
                                                                     message:message
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Sleep" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self sleepHost:host];
    }]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [[self activeViewController] presentViewController:confirm animated:YES completion:nil];
}

// Vibeshine power actions v1: fetch a one-time token, then one empty POST. Never
// retried automatically; a new attempt needs a new confirmation and a new token.
- (void) sleepHost:(TemporaryHost *)host {
    [self showLoadingFrame:^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
            
            HttpRawResponse* capabilities = [hMan executeRawRequestSynchronously:[hMan newPowerActionsRequest]];
            HttpResponse* capabilitiesXml = [capabilities xmlResponse];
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
                        
                        UIAlertController* hostNotFoundAlert = [UIAlertController alertControllerWithTitle:@"Add Host Manually" message:error preferredStyle:UIAlertControllerStyleAlert];
                        [Utils addHelpOptionToDialog:hostNotFoundAlert];
                        [hostNotFoundAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self hideLoadingFrame:^{
                                [[self activeViewController] presentViewController:hostNotFoundAlert animated:YES completion:nil];
                            }];
                        });
                    }
                }];
            });
        }];
    }]];
    [alertController addTextFieldWithConfigurationHandler:nil];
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
    
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* streamSettings = [dataMan getSettings];
    
    _streamConfig.frameRate = [streamSettings.framerate intValue];
    if (@available(iOS 10.3, *)) {
        // Don't stream more FPS than the display can show
        if (_streamConfig.frameRate > [UIScreen mainScreen].maximumFramesPerSecond) {
            _streamConfig.frameRate = (int)[UIScreen mainScreen].maximumFramesPerSecond;
            Log(LOG_W, @"Clamping FPS to maximum refresh rate: %d", _streamConfig.frameRate);
        }
    }
    
    _streamConfig.height = [streamSettings.height intValue];
    _streamConfig.width = [streamSettings.width intValue];
#if TARGET_OS_TV
    // Don't allow streaming 4K on the Apple TV HD
    struct utsname systemInfo;
    uname(&systemInfo);
    if (strcmp(systemInfo.machine, "AppleTV5,3") == 0 && _streamConfig.height >= 2160) {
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
    
    switch (streamSettings.preferredCodec) {
        case CODEC_PREF_AV1:
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN8;
            }
#endif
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
    
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
    // Add the AV1 Main10 format if AV1 and HDR are both enabled and supported
    if ((_streamConfig.supportedVideoFormats & VIDEO_FORMAT_MASK_AV1) && streamSettings.enableHdr &&
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN10;
    }
#endif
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
                                                        [serverInfoResp populateHost:app.host];
                                                    }
                                                }
                                                [self->_discMan resumeDiscoveryForHost:app.host];

                                                // If it fails, display an error and stop the current operation
                                                if (quitResponse.statusCode != 200) {
                                                    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Quitting App Failed"
                                                                                                message:@"Failed to quit app. If this app was started by "
                                                             "another device, you'll need to quit from that device."
                                                                                         preferredStyle:UIAlertControllerStyleAlert];
                                                    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                                                    dispatch_async(dispatch_get_main_queue(), ^{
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
    // If we moved back to the center position, we should save the settings
    if (position == FrontViewPositionLeft) {
        [(SettingsViewController*)[revealController rearViewController] saveSettings];
    }
    
    currentPosition = position;
}
#endif

#if TARGET_OS_TV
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

- (void)adjustScrollViewForSafeArea:(UIScrollView*)view {
    if (@available(iOS 11.0, *)) {
        if (self.view.safeAreaInsets.left >= 20 || self.view.safeAreaInsets.right >= 20) {
            view.contentInset = UIEdgeInsetsMake(0, 20, 0, 20);
        }
    }
}

// Adjust the subviews for the safe area on the iPhone X.
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    
    [self adjustScrollViewForSafeArea:self.collectionView];
    [self adjustScrollViewForSafeArea:self->hostScrollView];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
        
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
    
    self.navigationController.navigationBar.titleTextAttributes = [NSDictionary dictionaryWithObject:[UIColor whiteColor] forKey:NSForegroundColorAttributeName];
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
    hostScrollView.frame = CGRectMake(0, self.navigationController.navigationBar.frame.origin.y + self.navigationController.navigationBar.frame.size.height, self.view.frame.size.width, self.view.frame.size.height / 2);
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
        
    if ([hostList count] == 1) {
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

// The host is only ever matched against the locally paired PCs (UUID, then name, then
// address; findPairedHostsForDeepLink), never contacted as a new address. Same rule as the
// Qt and Android clients (deeplinkparser.cpp, DeepLinkParser.java):
//  - a paired PC's name: 1-64 characters (code points), not only whitespace, no control or
//    formatting characters (Unicode Cc, Cf, Zl, Zp: also bidi overrides, zero-width
//    characters, BOM, U+2028/2029) and none of / \ ? # @ (spaces and non-ASCII letters
//    are fine),
//  - or, for long DNS names, the address rule: starts with a letter, digit or '[', then
//    only letters, digits and . _ : % - [ ], up to 253 characters.
// The host is echoed in error dialogs, so these rules also keep a link from putting
// multi-line or reordered text into them.
static BOOL isValidDeepLinkPcName(NSString* host)
{
    // Code points; 0 if the string can't be converted (unpaired surrogate)
    NSUInteger count = [host lengthOfBytesUsingEncoding:NSUTF32LittleEndianStringEncoding] / 4;
    if (count < 1 || count > 64 ||
            [host stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length == 0) {
        return NO;
    }
    static NSCharacterSet* forbidden;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // controlCharacterSet is Cc + Cf (all planes); Zl and Zp are U+2028 and U+2029
        NSMutableCharacterSet* set = [NSCharacterSet.controlCharacterSet mutableCopy];
        [set addCharactersInString:@"\u2028\u2029/\\?#@"];
        forbidden = [set copy];
    });
    return [host rangeOfCharacterFromSet:forbidden].location == NSNotFound;
}

static BOOL isValidDeepLinkHost(NSString* host)
{
    static NSRegularExpression* addressRe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        addressRe = [NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z0-9\\[][A-Za-z0-9._:%\\-\\[\\]]*$" options:0 error:nil];
    });
    // U+FFFD: replacement for invalid UTF-8 (same check as Qt and Android)
    if (host.length == 0 || host.length > 253 || [host rangeOfString:@"\uFFFD"].location != NSNotFound) {
        return NO;
    }
    return isValidDeepLinkPcName(host) ||
        [addressRe numberOfMatchesInString:host options:0 range:NSMakeRange(0, host.length)] == 1;
}

// App names are free text, but reject control characters and absurd lengths
static BOOL isValidDeepLinkAppName(NSString* app)
{
    if (app.length == 0 || app.length > 256 ||
            [app stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length == 0) {
        return NO;
    }
    // Cc + Cf, plus U+2028/U+2029
    NSMutableCharacterSet* forbidden = [NSCharacterSet.controlCharacterSet mutableCopy];
    [forbidden addCharactersInString:@"  "];
    return [app rangeOfCharacterFromSet:forbidden].location == NSNotFound;
}

// YES for a well-formed stream link. Values are percent-decoded ('+' stays '+'); the
// first host/app item wins. Pair, quit and anything else return NO; *errorOut then says why.
static BOOL parseStreamDeepLink(NSURL* url, NSString** hostOut, NSString** appOut, NSString** errorOut)
{
    // Same wording as the Qt (cli/startstream.cpp) and Android (deeplink_invalid + deeplink_host_rule) clients
    *errorOut = @"Invalid moonlight:// link. Only moonlight://stream?host=…&app=… links are supported.\n\n"
        "The host must be the name, UUID or address of a paired PC. A name may be up to 64 characters long and may contain spaces and non-English letters, but no control or formatting characters and none of / \\ ? # @. Percent-encode it in the link, e.g. host=Gaming%20PC.";
    NSURLComponents* components = url != nil ? [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO] : nil;
    if (components == nil ||
            [components.scheme caseInsensitiveCompare:@"moonlight"] != NSOrderedSame ||
            components.host == nil ||
            [components.host caseInsensitiveCompare:@"stream"] != NSOrderedSame) {
        return NO;
    }

    NSString* host = nil;
    NSString* app = nil;
    for (NSURLQueryItem* item in components.queryItems) {
        if (host == nil && [item.name isEqualToString:@"host"]) {
            host = item.value ?: @"";
        }
        else if (app == nil && [item.name isEqualToString:@"app"]) {
            app = item.value ?: @"";
        }
    }

    if (!isValidDeepLinkHost(host) || !isValidDeepLinkAppName(app)) {
        return NO;
    }
    *hostOut = host;
    *appOut = app;
    return YES;
}

static BOOL deepLinkMatchesAddress(NSString* address, NSString* value)
{
    if (address == nil) {
        return NO;
    }
    if ([address caseInsensitiveCompare:value] == NSOrderedSame) {
        return YES;
    }
    NSString* bare = [Utils addressPortStringToAddress:address];
    return bare != nil && [bare caseInsensitiveCompare:value] == NSOrderedSame;
}

// Paired hosts (pinned server certificate from pairing) matching the link's host,
// case-insensitively as Qt's ComputerSeeker, without any network activity. Unpaired hosts
// are never candidates. A UUID match wins over a name match, which wins over an address
// match; more than one result (distinct UUIDs) means the link is ambiguous.
- (NSArray<TemporaryHost*>*) findPairedHostsForDeepLink:(NSString*)value {
    NSMutableArray<TemporaryHost*>* paired = [NSMutableArray array];
    @synchronized(hostList) {
        for (TemporaryHost* host in hostList) {
            if (host.serverCert != nil && host.uuid.length > 0) {
                [paired addObject:host];
            }
        }
    }

    for (int tier = 0; tier < 3; tier++) {
        NSMutableDictionary<NSString*, TemporaryHost*>* byUuid = [NSMutableDictionary dictionary];
        NSMutableArray<TemporaryHost*>* matches = [NSMutableArray array];
        for (TemporaryHost* host in paired) {
            BOOL match;
            switch (tier) {
                case 0:
                    match = [host.uuid caseInsensitiveCompare:value] == NSOrderedSame;
                    break;
                case 1:
                    match = host.name != nil && [host.name caseInsensitiveCompare:value] == NSOrderedSame;
                    break;
                default:
                    match = deepLinkMatchesAddress(host.address, value) ||
                        deepLinkMatchesAddress(host.localAddress, value) ||
                        deepLinkMatchesAddress(host.externalAddress, value) ||
                        deepLinkMatchesAddress(host.ipv6Address, value);
                    break;
            }
            NSString* key = host.uuid.lowercaseString;
            if (match && byUuid[key] == nil) {
                byUuid[key] = host;
                [matches addObject:host];
            }
        }
        if (matches.count > 0) {
            return matches;
        }
    }
    return @[];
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
    if (!parseStreamDeepLink(link, &hostValue, &appValue, &linkError)) {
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

-(void)handlePendingShortcutAction
{
    // Check if we have a pending shortcut action
    AppDelegate* delegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
    if (delegate.pcUuidToLoad != nil) {
        // Find the host it corresponds to
        TemporaryHost* matchingHost = nil;
        for (TemporaryHost* host in hostList) {
            if ([host.uuid isEqualToString:delegate.pcUuidToLoad]) {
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
    
    // Hide 1px border line
    UIImage* fakeImage = [[UIImage alloc] init];
    [self.navigationController.navigationBar setShadowImage:fakeImage];
    [self.navigationController.navigationBar setBackgroundImage:fakeImage forBarPosition:UIBarPositionAny barMetrics:UIBarMetricsDefault];
    
    // Check for a pending shortcut action when appearing
    [self handlePendingShortcutAction];
    [self handlePendingDeepLink];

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
            if (host.activeAddress == nil) {
                host.activeAddress = host.localAddress;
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
            Log(LOG_D, @"Host: \n{\n\t name:%@ \n\t address:%@ \n\t localAddress:%@ \n\t externalAddress:%@ \n\t ipv6Address:%@ \n\t uuid:%@ \n\t mac:%@ \n\t pairState:%d \n\t online:%d \n\t activeAddress:%@ \n}", host.name, host.address, host.localAddress, host.externalAddress, host.ipv6Address, host.uuid, host.mac, host.pairState, host.state, host.activeAddress);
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
    [hostScrollView setContentSize:CGSizeMake(prevEdge + addComp.frame.size.width, hostScrollView.frame.size.height)];
}

- (float) getCompViewX:(UIComputerView*)comp addComp:(UIComputerView*)addComp prevEdge:(float)prevEdge {
    float padding;
    
#if TARGET_OS_TV
    padding = 100;
#else
    padding = addComp.frame.size.width / 2;
#endif
    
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
    CGImageRef cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil);
    
    size_t width = CGImageGetWidth(cgImage);
    size_t height = CGImageGetHeight(cgImage);
    
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef imageContext =  CGBitmapContextCreate(NULL, width, height, 8, width * 4, colorSpace,
                                                       kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(colorSpace);

    CGContextDrawImage(imageContext, CGRectMake(0, 0, width, height), cgImage);
    
    CGImageRef outputImage = CGBitmapContextCreateImage(imageContext);

    boxArt = [UIImage imageWithCGImage:outputImage];
    
    CGImageRelease(outputImage);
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
    
    if (appView.bounds.size.width > 10.0) {
        CGFloat scale = cell.bounds.size.width / appView.bounds.size.width;
        [appView setCenter:CGPointMake(appView.bounds.size.width / 2 * scale, appView.bounds.size.height / 2 * scale)];
        appView.transform = CGAffineTransformMakeScale(scale, scale);
    }
    
    [cell.subviews.firstObject removeFromSuperview]; // Remove a view that was previously added
    [cell addSubview:appView];
    
    // Shadow opacity is controlled inside UIAppView based on whether the app
    // is hidden or not during the update cycle.
    UIBezierPath *shadowPath = [UIBezierPath bezierPathWithRect:cell.bounds];
    cell.layer.masksToBounds = NO;
    cell.layer.shadowColor = [UIColor blackColor].CGColor;
    cell.layer.shadowOffset = CGSizeMake(1.0f, 5.0f);
    cell.layer.shadowPath = shadowPath.CGPath;
    
#if !TARGET_OS_TV
    cell.layer.borderWidth = 1;
    cell.layer.borderColor = [[UIColor colorWithRed:0 green:0 blue:0 alpha:0.3f] CGColor];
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

#if !TARGET_OS_TV
- (BOOL)shouldAutorotate {
    return YES;
}
#endif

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

- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    
#if !TARGET_OS_TV
    if (context.nextFocusedView != nil) {
        [context.nextFocusedView setAlpha:0.8];
    }
    [context.previouslyFocusedView setAlpha:1.0];
#endif
}

@end
