//
//  TemporaryApp.m
//  Moonlight
//
//  Created by Cameron Gutman on 9/30/15.
//  Copyright © 2015 Moonlight Stream. All rights reserved.
//

#import "TemporaryApp.h"

@implementation TemporaryApp

- (id) initFromApp:(App*)app withTempHost:(TemporaryHost*)tempHost {
    self = [self init];
    
    self.id = app.id;
    self.name = app.name;
    self.hdrSupported = app.hdrSupported;
    self.hidden = app.hidden;
    self.host = tempHost;
    
    return self;
}

- (void) propagateChangesToParent:(App*)parent withHost:(Host*)host {
    parent.id = self.id;
    parent.name = self.name;
    parent.hdrSupported = self.hdrSupported;
    parent.hidden = self.hidden;
    parent.host = host;
}

- (NSComparisonResult)compareName:(TemporaryApp *)other {
    return [self.name caseInsensitiveCompare:other.name];
}

- (HostControl) hostControl {
    // remote_session synthetic UUIDs: fixed prefix + the control number 1..7
    static NSString* const prefix = @"9a1c5a25-58fe-40e0-b9aa-7d3f0000000";
    NSString* uuid = self.uuid;
    if (uuid.length != prefix.length + 1 ||
        [uuid rangeOfString:prefix options:NSCaseInsensitiveSearch | NSAnchoredSearch].location == NSNotFound) {
        return HostControlNone;
    }
    
    unichar last = [uuid characterAtIndex:prefix.length];
    if (last >= '1' && last <= '7') {
        return (HostControl)(last - '0');
    }
    return HostControlNone;
}

- (BOOL) isHostAction {
    HostControl control = [self hostControl];
    return control == HostControlDisconnectMonitor || control == HostControlDisconnectInput || control == HostControlTerminate;
}

- (NSString*) displayName {
    switch ([self hostControl]) {
        case HostControlNone:
            return self.name;
        case HostControlRunningGame:
            // Resume-only copy of the game another client started
            return [NSString stringWithFormat:@"Join %@", [self.name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]];
        case HostControlResume:
            return @"Resume session";
        case HostControlRemoteMonitor:
            return @"Join as extra monitor";
        case HostControlRemoteInput:
            return @"Join as input only";
        case HostControlDisconnectMonitor:
            return @"Disconnect monitor";
        case HostControlDisconnectInput:
            return @"Disconnect input";
        case HostControlTerminate:
            return @"Terminate stream";
    }
    return self.name;
}

static int hostControlSortRank(HostControl control) {
    switch (control) {
        case HostControlNone:              return 0;
        case HostControlRunningGame:       return 1;
        case HostControlResume:            return 2;
        case HostControlRemoteMonitor:     return 3;
        case HostControlRemoteInput:       return 4;
        case HostControlDisconnectMonitor: return 5;
        case HostControlDisconnectInput:   return 6;
        case HostControlTerminate:         return 7;
    }
    return 0;
}

- (NSComparisonResult)compareForDisplay:(TemporaryApp *)other {
    int rank = hostControlSortRank([self hostControl]);
    int otherRank = hostControlSortRank([other hostControl]);
    if (rank != otherRank) {
        return rank < otherRank ? NSOrderedAscending : NSOrderedDescending;
    }
    if (rank == 0) {
        // Regular apps: exactly the upstream order
        return [self compareName:other];
    }
    NSCharacterSet* spaces = [NSCharacterSet whitespaceCharacterSet];
    return [[self.name stringByTrimmingCharactersInSet:spaces] caseInsensitiveCompare:[other.name stringByTrimmingCharactersInSet:spaces]];
}

- (NSUInteger)hash {
    return [self.host.uuid hash] * 31 + [self.id intValue];
}

- (BOOL)isEqual:(id)object {
    if (self == object) {
        return YES;
    }
    
    if (![object isKindOfClass:[self class]]) {
        return NO;
    }
    
    return [self.host.uuid isEqualToString:((App*)object).host.uuid] &&
    [self.id isEqualToString:((App*)object).id];
}

@end
