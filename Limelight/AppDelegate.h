//
//  AppDelegate.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/17/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import <UIKit/UIKit.h>

@interface AppDelegate : UIResponder <UIApplicationDelegate>

@property (strong, nonatomic) UIWindow *window;
@property (strong, nonatomic) NSString *pcUuidToLoad;
@property (strong, nonatomic) void (^shortcutCompletionHandler)(BOOL);
// moonlight:// link waiting for MainFrameViewController (validated, paired-only and
// confirmed by the user there). Main thread only.
@property (strong, nonatomic) NSURL *pendingDeepLink;

@property (readonly, strong, nonatomic) NSManagedObjectContext *managedObjectContext;
@property (readonly, strong, nonatomic) NSManagedObjectModel *managedObjectModel;
@property (readonly, strong, nonatomic) NSPersistentStoreCoordinator *persistentStoreCoordinator;

// Posted (main thread) when a moonlight:// link was stored in pendingDeepLink
extern NSString* const MLDeepLinkReceivedNotification;

- (void)saveContext;
// Called by the scene delegates for opened URLs (launch or while running)
- (void)handleOpenedURLs:(NSSet<UIOpenURLContext*>*)URLContexts API_AVAILABLE(ios(13.0), tvos(13.0));
- (NSURL *)applicationDocumentsDirectory;
- (NSURL*) getStoreURL;

@end

#if !TARGET_OS_TV
// Required by iOS 27: apps built with the current SDK must use the scene lifecycle
@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>

@property (strong, nonatomic) UIWindow *window;

@end
#endif
