//
//  WakeOnLanManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/2/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "TemporaryHost.h"

// "Other Wake Addresses": MAC addresses the user adds for a PC (the PC's other network
// adapters), woken along with the MAC the host reports in serverinfo. Client-side only, kept in
// NSUserDefaults by host UUID. Same rules as Qt (wakeaddresses.h) and Android (WakeAddresses.java).
#define WAKE_ADDRESSES_MAX 8

@interface WakeOnLanManager : NSObject

// Sends magic packets for the serverinfo MAC and the user's other wake addresses
+ (void) wakeHost:(TemporaryHost*)host;

// YES if there is any MAC to wake the host with
+ (BOOL) canWakeHost:(TemporaryHost*)host;

// The MACs typed for a PC, separated by spaces, lines, commas or semicolons, as
// 00:11:22:33:44:55, 00-11-22-33-44-55 or 001122334455; lowercase, colon-separated, each once.
// nil when one is not a MAC address, is all zeros, or there are more than WAKE_ADDRESSES_MAX.
+ (NSArray<NSString*>*) parseWakeAddresses:(NSString*)text;

// Every MAC to wake: the host-reported one first (if valid), then the user's own, each once
+ (NSArray<NSString*>*) allMacsForHostMac:(NSString*)hostMac extra:(NSArray<NSString*>*)extra;

+ (NSArray<NSString*>*) wakeAddressesForHost:(NSString*)uuid;
// An empty array removes them
+ (void) setWakeAddresses:(NSArray<NSString*>*)macs forHost:(NSString*)uuid;
+ (void) forgetWakeAddressesForHost:(NSString*)uuid;

// 6 x 0xFF, then the MAC 16 times (102 bytes)
+ (NSData*) createPayloadForMac:(NSString*)mac;

@end
