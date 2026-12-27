//
//  WakeOnLanManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/2/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "WakeOnLanManager.h"
#import "Utils.h"
#import <CoreFoundation/CoreFoundation.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <netdb.h>

@implementation WakeOnLanManager

#define NUM_STATIC_PORTS 2
#define NUM_DYNAMIC_PORTS 5
static const int staticPorts[NUM_STATIC_PORTS] = {
    9, // Standard WOL port (privileged port)
    47009, // Port opened by Moonlight Internet Hosting Tool for WoL (non-privileged port)
};
static const int dynamicPorts[NUM_DYNAMIC_PORTS] = {
    47998, 47999, 48000, 48002, 48010, // Ports opened by GFE/Sunshine
};

+ (void) populateAddress:(struct sockaddr_storage*)addr withPort:(unsigned short)port {
    if (addr->ss_family == AF_INET) {
        struct sockaddr_in *sin = (struct sockaddr_in*)addr;
        sin->sin_port = htons(port);
    }
    else if (addr->ss_family == AF_INET6) {
        struct sockaddr_in6 *sin6 = (struct sockaddr_in6*)addr;
        sin6->sin6_port = htons(port);
    }
}

static NSString* const kWakeAddressesKey = @"otherWakeAddresses";

+ (NSArray<NSString*>*) parseWakeAddresses:(NSString*)text {
    static NSRegularExpression* separated;
    static NSRegularExpression* bare;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        separated = [NSRegularExpression regularExpressionWithPattern:@"^[0-9a-f]{2}([:-])[0-9a-f]{2}(\\1[0-9a-f]{2}){4}$"
                                                              options:NSRegularExpressionCaseInsensitive error:nil];
        bare = [NSRegularExpression regularExpressionWithPattern:@"^[0-9a-f]{12}$"
                                                         options:NSRegularExpressionCaseInsensitive error:nil];
    });

    NSMutableCharacterSet* separators = [NSMutableCharacterSet whitespaceAndNewlineCharacterSet];
    [separators addCharactersInString:@",;"];

    NSMutableArray<NSString*>* macs = [NSMutableArray array];
    for (NSString* token in [text componentsSeparatedByCharactersInSet:separators]) {
        if (token.length == 0) {
            continue;
        }
        NSRange all = NSMakeRange(0, token.length);
        NSString* hex;
        if ([separated numberOfMatchesInString:token options:0 range:all] == 1) {
            hex = [[token stringByReplacingOccurrencesOfString:@":" withString:@""]
                   stringByReplacingOccurrencesOfString:@"-" withString:@""];
        }
        else if ([bare numberOfMatchesInString:token options:0 range:all] == 1) {
            hex = token;
        }
        else {
            return nil;
        }
        hex = hex.lowercaseString;
        if ([hex isEqualToString:@"000000000000"]) {
            return nil;
        }
        NSMutableString* mac = [NSMutableString string];
        for (NSUInteger i = 0; i < 12; i += 2) {
            if (i > 0) {
                [mac appendString:@":"];
            }
            [mac appendString:[hex substringWithRange:NSMakeRange(i, 2)]];
        }
        if ([macs containsObject:mac]) {
            continue;
        }
        if (macs.count >= WAKE_ADDRESSES_MAX) {
            return nil;
        }
        [macs addObject:mac];
    }
    return macs;
}

+ (NSArray<NSString*>*) allMacsForHostMac:(NSString*)hostMac extra:(NSArray<NSString*>*)extra {
    NSMutableArray<NSString*>* macs = [NSMutableArray array];
    if (hostMac != nil) {
        NSArray<NSString*>* host = [self parseWakeAddresses:hostMac];
        if (host.count == 1) {
            [macs addObject:host[0]];
        }
    }
    for (NSString* mac in extra) {
        if (![macs containsObject:mac]) {
            [macs addObject:mac];
        }
    }
    return macs;
}

+ (NSArray<NSString*>*) wakeAddressesForHost:(NSString*)uuid {
    if (uuid == nil) {
        return @[];
    }
    NSDictionary* all = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kWakeAddressesKey];
    id stored = all[uuid];
    if (![stored isKindOfClass:[NSArray class]]) {
        return @[];
    }
    // Read a damaged value as far as it is valid
    NSMutableArray<NSString*>* macs = [NSMutableArray array];
    for (id entry in stored) {
        if (![entry isKindOfClass:[NSString class]]) {
            continue;
        }
        NSArray<NSString*>* parsed = [self parseWakeAddresses:entry];
        if (parsed.count == 1 && ![macs containsObject:parsed[0]] && macs.count < WAKE_ADDRESSES_MAX) {
            [macs addObject:parsed[0]];
        }
    }
    return macs;
}

+ (void) setWakeAddresses:(NSArray<NSString*>*)macs forHost:(NSString*)uuid {
    if (uuid == nil) {
        return;
    }
    @synchronized (self) {
        NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
        NSMutableDictionary* all = [[defaults dictionaryForKey:kWakeAddressesKey] mutableCopy] ?: [NSMutableDictionary dictionary];
        if (macs.count == 0) {
            [all removeObjectForKey:uuid];
        }
        else {
            all[uuid] = [macs copy];
        }
        if (all.count == 0) {
            [defaults removeObjectForKey:kWakeAddressesKey];
        }
        else {
            [defaults setObject:all forKey:kWakeAddressesKey];
        }
    }
}

+ (void) forgetWakeAddressesForHost:(NSString*)uuid {
    [self setWakeAddresses:@[] forHost:uuid];
}

+ (BOOL) canWakeHost:(TemporaryHost*)host {
    return [self allMacsForHostMac:host.mac extra:[self wakeAddressesForHost:host.uuid]].count > 0;
}

+ (void) wakeHost:(TemporaryHost*)host {
    // The serverinfo MAC plus the user's "Other Wake Addresses"
    NSMutableArray<NSData*>* wolPayloads = [NSMutableArray array];
    for (NSString* mac in [self allMacsForHostMac:host.mac extra:[self wakeAddressesForHost:host.uuid]]) {
        NSData* payload = [WakeOnLanManager createPayloadForMac:mac];
        if (payload != nil) {
            [wolPayloads addObject:payload];
        }
    }
    if (wolPayloads.count == 0) {
        Log(LOG_W, @"No MAC address to wake %@", host.name);
        return;
    }
    
    for (int i = 0; i < 5; i++) {
        NSString* address;
        struct addrinfo hints, *res, *curr;
        
        // try all ip addresses
        if (i == 0 && host.localAddress != nil) {
            address = host.localAddress;
        } else if (i == 1 && host.externalAddress != nil) {
            address = host.externalAddress;
        } else if (i == 2 && host.address != nil) {
            address = host.address;
        } else if (i == 3 && host.ipv6Address != nil) {
            address = host.ipv6Address;
        } else if (i == 4) {
            address = @"255.255.255.255";
        } else {
            // Requested address wasn't present
            continue;
        }
        
        // Get the raw address and base port from the address+port string
        NSString* rawAddress = [Utils addressPortStringToAddress:address];
        unsigned short basePort = [Utils addressPortStringToPort:address];
        if (rawAddress.length == 0) {
            continue;
        }
        
        memset(&hints, 0, sizeof(hints));
        hints.ai_family = AF_UNSPEC;
        hints.ai_flags = AI_ADDRCONFIG;
        if (getaddrinfo([rawAddress UTF8String], NULL, &hints, &res) != 0 || res == NULL) {
            // Failed to resolve address
            Log(LOG_E, @"Failed to resolve WOL address");
            continue;
        }
        
        // Try all addresses that this DNS name resolves to. We have
        // to create a new socket each time because the addresses
        // may be different address families.
        for (curr = res; curr != NULL; curr = curr->ai_next) {
            int wolSocket;
            int val;
            
            wolSocket = socket(curr->ai_family, SOCK_DGRAM, IPPROTO_UDP);
            if (wolSocket < 0) {
                Log(LOG_E, @"Failed to create WOL socket");
                continue;
            }
            
            val = 1;
            setsockopt(wolSocket, SOL_SOCKET, SO_BROADCAST, &val, sizeof(val));
            
            struct sockaddr_storage addr;
            memset(&addr, 0, sizeof(addr));
            memcpy(&addr, curr->ai_addr, curr->ai_addrlen);
            
            // Every MAC on every port
            for (NSData* wolPayload in wolPayloads) {
                for (int j = 0; j < NUM_STATIC_PORTS; j++) {
                    [WakeOnLanManager populateAddress:&addr withPort:staticPorts[j]];
                    long err = sendto(wolSocket,
                                     [wolPayload bytes],
                                     [wolPayload length],
                                     0,
                                     (struct sockaddr*)&addr,
                                     curr->ai_addrlen);
                    Log(LOG_I, @"Sending WOL packet to port %u returned: %ld", staticPorts[j], err);
                }

                for (int j = 0; j < NUM_DYNAMIC_PORTS; j++) {
                    // Offset the WoL dynamic ports by the base port
                    unsigned short port = ((int)dynamicPorts[j] - 47989) + basePort;

                    [WakeOnLanManager populateAddress:&addr withPort:port];
                    long err = sendto(wolSocket,
                                     [wolPayload bytes],
                                     [wolPayload length],
                                     0,
                                     (struct sockaddr*)&addr,
                                     curr->ai_addrlen);
                    Log(LOG_I, @"Sending WOL packet to port %u returned: %ld", port, err);
                }
            }
            
            close(wolSocket);
        }
        freeaddrinfo(res);
    }
}

+ (NSData*) createPayloadForMac:(NSString*)mac {
    NSData* macAddress = [self macStringToBytes:mac];
    if (macAddress.length != 6) {
        return nil;
    }

    NSMutableData* payload = [[NSMutableData alloc] initWithCapacity:102];
    
    // 6 bytes of FF
    UInt8 header = 0xFF;
    for (int i = 0; i < 6; i++) {
        [payload appendBytes:&header length:1];
    }
    
    // 16 repetitions of MAC address
    for (int j = 0; j < 16; j++) {
        [payload appendData:macAddress];
    }
    
    return payload;
}

+ (NSData*) macStringToBytes:(NSString*)mac {
    NSString* macString = [mac stringByReplacingOccurrencesOfString:@":" withString:@""];
    Log(LOG_D, @"MAC: %@", macString);
    NSData* macBytes = [Utils hexToBytes:macString];
    return macBytes.length == 6 ? macBytes : nil;
}

@end
