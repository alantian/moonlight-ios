//
//  IdManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/31/15.
//  Copyright © 2015 Moonlight Stream. All rights reserved.
//

#import "IdManager.h"
#import "KeychainManager.h"

@implementation IdManager

+ (NSString*) getUniqueId {
    static NSString* uniqueId = nil;
    @synchronized(self) {
        if (uniqueId != nil) {
            return uniqueId;
        }

        OSStatus status = errSecSuccess;
        NSString* kcUniqueId = [KeychainManager readUniqueId:&status];
        if (kcUniqueId.length > 0) {
            uniqueId = kcUniqueId;
            // Logged URLs and messages never show it (Settings > Debug logging redaction)
            LogSetRedactedUniqueId(uniqueId);
            return uniqueId;
        }

        if (status != errSecSuccess && status != errSecItemNotFound) {
            Log(LOG_E, @"Keychain unavailable while reading uniqueId (%d)", (int)status);
            return nil;
        }

        NSString* generatedUniqueId = [IdManager generateUniqueId];
        if (![KeychainManager writeUniqueId:generatedUniqueId]) {
            Log(LOG_E, @"Failed to store generated uniqueId in Keychain");
        }
        uniqueId = generatedUniqueId;
        // Logged URLs and messages never show it (Settings > Debug logging redaction)
        LogSetRedactedUniqueId(uniqueId);
        Log(LOG_I, @"No UUID found. Generated a new one.");
        return uniqueId;
    }
}

+ (NSString*) generateUniqueId {
    UInt64 uuidLong = ((UInt64) arc4random() << 32) | arc4random();
    return [NSString stringWithFormat:@"%016llx", uuidLong];
}

@end
