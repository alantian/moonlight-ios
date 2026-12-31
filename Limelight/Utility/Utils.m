//
//  Utils.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "Utils.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <netdb.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <stddef.h>
#include <unistd.h>

@implementation Utils

+ (NSData*) randomBytes:(NSInteger)length {
    char* bytes = malloc(length);
    arc4random_buf(bytes, length);
    NSData* randomData = [NSData dataWithBytes:bytes length:length];
    free(bytes);
    return randomData;
}

static int hexNibbleValue(char c) {
    if (c >= '0' && c <= '9') {
        return c - '0';
    }
    if (c >= 'a' && c <= 'f') {
        return c - 'a' + 10;
    }
    if (c >= 'A' && c <= 'F') {
        return c - 'A' + 10;
    }
    return -1;
}

+ (NSData*) hexToBytes:(NSString*) hex {
    const char *chars = [hex UTF8String];
    if (chars == NULL) {
        return nil;
    }
    size_t byteLen = strlen(chars);
    if ((byteLen % 2) != 0) {
        return nil;
    }

    NSMutableData* data = [NSMutableData dataWithCapacity:byteLen / 2];
    for (size_t i = 0; i < byteLen; i += 2) {
        int hi = hexNibbleValue(chars[i]);
        int lo = hexNibbleValue(chars[i + 1]);
        if (hi < 0 || lo < 0) {
            return nil;
        }
        uint8_t wholeByte = (uint8_t)((hi << 4) | lo);
        [data appendBytes:&wholeByte length:1];
    }

    return data;
}

+ (NSString*) bytesToHex:(NSData*)data {
    const unsigned char* bytes = [data bytes];
    NSMutableString *hex = [[NSMutableString alloc] init];
    for (int i = 0; i < [data length]; i++) {
        [hex appendFormat:@"%02X" , bytes[i]];
    }
    return hex;
}

static const uint8_t* addressBytes(const struct sockaddr* address) {
    if (address->sa_family == AF_INET) {
        return (const uint8_t*)&((const struct sockaddr_in*)address)->sin_addr;
    }
    return (const uint8_t*)&((const struct sockaddr_in6*)address)->sin6_addr;
}

// UDP connect selects the source address without sending any traffic.
static HostRoute routeForAddress(const struct addrinfo* target, const struct ifaddrs* interfaces) {
    int family = target->ai_family;
    if (family != AF_INET && family != AF_INET6) return HostRouteUnknown;
    int fd = socket(family, SOCK_DGRAM, 0);
    if (fd < 0) return HostRouteUnknown;
    struct sockaddr_storage source = {0};
    socklen_t len = sizeof(source);
    BOOL selected = connect(fd, target->ai_addr, target->ai_addrlen) == 0 &&
                    getsockname(fd, (struct sockaddr*)&source, &len) == 0;
    close(fd);
    if (!selected || source.ss_family != family) return HostRouteUnknown;

    size_t size = family == AF_INET ? 4 : 16;
    const uint8_t* local = addressBytes((struct sockaddr*)&source);
    const struct ifaddrs* match = NULL;
    for (const struct ifaddrs* it = interfaces; it; it = it->ifa_next) {
        if (!it->ifa_addr || it->ifa_addr->sa_family != family || !(it->ifa_flags & IFF_UP) ||
            memcmp(addressBytes(it->ifa_addr), local, size)) continue;
        if (match) return HostRouteUnknown;
        match = it;
    }
    if (!match) return HostRouteUnknown;
    unsigned mtu = 0;
    for (const struct ifaddrs* it = interfaces; it; it = it->ifa_next) {
        if (it->ifa_addr && it->ifa_addr->sa_family == AF_LINK && it->ifa_data &&
            !strcmp(it->ifa_name, match->ifa_name)) {
            mtu = ((const struct if_data*)it->ifa_data)->ifi_mtu;
            break;
        }
    }
    // Darwin may supply a shortened netmask. Leave ambiguous prefixes to common-c.
    size_t offset = family == AF_INET ? offsetof(struct sockaddr_in, sin_addr) :
                                       offsetof(struct sockaddr_in6, sin6_addr);
    const uint8_t* mask = match->ifa_netmask && match->ifa_netmask->sa_family == family &&
                          match->ifa_netmask->sa_len >= offset + size ? addressBytes(match->ifa_netmask) : NULL;
    return ClassifyHostRoute(match->ifa_name, (match->ifa_flags & IFF_POINTOPOINT) != 0, mtu,
                             addressBytes(target->ai_addr), local, mask, size);
}

static HostRoute lookupRoute(NSString* host) {
    if (!host.length) return HostRouteUnknown;
    struct addrinfo hints = {0}, *addresses;
    hints.ai_socktype = SOCK_DGRAM;
    if (getaddrinfo(host.UTF8String, "48010", &hints, &addresses)) return HostRouteUnknown;

    HostRoute result = HostRouteUnknown;
    struct ifaddrs* interfaces;
    if (!getifaddrs(&interfaces)) {
        // A dual-stack host may be reached on either family by common-c.
        for (struct addrinfo* item = addresses; item; item = item->ai_next) {
            HostRoute route = routeForAddress(item, interfaces);
            if (item != addresses && route != result) {
                result = HostRouteUnknown;
                break;
            }
            result = route;
        }
        freeifaddrs(interfaces);
    }
    freeaddrinfo(addresses);
    return result;
}

+ (HostRoute)routeToHost:(NSString*)host {
    // Bound DNS time on the stream lifecycle and calibration queues.
    dispatch_group_t group = dispatch_group_create();
    __block HostRoute route = HostRouteUnknown;
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        route = lookupRoute(host);
    });
    if (dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC)) == 0 &&
        route != HostRouteUnknown) return route;
    return [self isActiveNetworkVPN] ? HostRouteRemote : HostRouteAuto;
}

+ (BOOL)isActiveNetworkVPN {
    NSDictionary *dict = CFBridgingRelease(CFNetworkCopySystemProxySettings());
    NSArray *keys = [dict[@"__SCOPED__"] allKeys];
    for (NSString *key in keys) {
        if ([key containsString:@"tap"] ||
            [key containsString:@"tun"] ||
            [key containsString:@"ppp"] ||
            [key containsString:@"ipsec"]) {
            return YES;
        }
    }
    return NO;
}

#if !TARGET_OS_TV
+ (void) launchUrl:(NSString*)urlString {
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:urlString] options:@{} completionHandler:nil];
}
#endif

+ (void) addHelpOptionToDialog:(UIAlertController*)dialog {
#if !TARGET_OS_TV
    // tvOS doesn't have a browser
    [dialog addAction:[UIAlertAction actionWithTitle:@"Help" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting"];
    }]];
#endif
}

+ (BOOL) isValidIpAddress:(NSString*)address {
    const char* cStr = [address UTF8String];
    if (cStr == NULL) {
        return NO;
    }
    struct in_addr addr4;
    struct in6_addr addr6;
    return inet_pton(AF_INET, cStr, &addr4) == 1 || inet_pton(AF_INET6, cStr, &addr6) == 1;
}

+ (BOOL) parseAddressPortString:(NSString*)addressPort address:(NSRange*)address port:(NSRange*)port {
    if (![addressPort containsString:@":"]) {
        // If there's no port or IPv6 separator, the whole thing is an address
        *address = NSMakeRange(0, [addressPort length]);
        *port = NSMakeRange(NSNotFound, 0);
        return TRUE;
    }
    
    NSInteger locationOfOpeningBracket = [addressPort rangeOfString:@"["].location;
    NSInteger locationOfClosingBracket = [addressPort rangeOfString:@"]"].location;
    if (locationOfOpeningBracket != NSNotFound || locationOfClosingBracket != NSNotFound) {
        // If we have brackets, it's an IPv6 address
        if (locationOfOpeningBracket == NSNotFound || locationOfClosingBracket == NSNotFound ||
            locationOfClosingBracket < locationOfOpeningBracket) {
            // Invalid address format
            return FALSE;
        }
        
        // Cut at the brackets
        *address = NSMakeRange(locationOfOpeningBracket + 1, locationOfClosingBracket - locationOfOpeningBracket - 1);
    }
    else {
        // It's an IPv4 address, so just cut at the port separator
        *address = NSMakeRange(0, [addressPort rangeOfString:@":"].location);
    }
    
    NSUInteger remainingStringLocation = address->location + address->length;
    NSRange remainingStringRange = NSMakeRange(remainingStringLocation, [addressPort length] - remainingStringLocation);
    NSInteger locationOfPortSeparator = [addressPort rangeOfString:@":" options:0 range:remainingStringRange].location;
    if (locationOfPortSeparator != NSNotFound) {
        *port = NSMakeRange(locationOfPortSeparator + 1, [addressPort length] - locationOfPortSeparator - 1);
    }
    else {
        *port = NSMakeRange(NSNotFound, 0);
    }
    
    return TRUE;
}

+ (NSString*) addressPortStringToAddress:(NSString*)addressPort {
    NSRange addressRange, portRange;
    if (![self parseAddressPortString:addressPort address:&addressRange port:&portRange]) {
        return nil;
    }
    
    return [addressPort substringWithRange:addressRange];
}

+ (unsigned short) addressPortStringToPort:(NSString*)addressPort {
    NSRange addressRange, portRange;
    if (![self parseAddressPortString:addressPort address:&addressRange port:&portRange] || portRange.location == NSNotFound) {
        return 47989;
    }
    
    return [[addressPort substringWithRange:portRange] integerValue];
}

+ (NSString*) addressAndPortToAddressPortString:(NSString*)address port:(unsigned short)port {
    if (address == nil) {
        return nil;
    }
    if ([address containsString:@":"]) {
        // IPv6 addresses require escaping
        return [NSString stringWithFormat:@"[%@]:%u", address, port];
    }
    else {
        return [NSString stringWithFormat:@"%@:%u", address, port];
    }
}

+ (CGSize) getDisplayResolutionForWindow:(UIWindow*)window safeArea:(BOOL)safeArea {
    if (window == nil) {
        // The caller may not be in a window yet, so use the first one we can find
        for (UIScene* scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                window = ((UIWindowScene*)scene).windows.firstObject;
                if (window != nil) {
                    break;
                }
            }
        }
    }

    UIScreen* screen = window.windowScene.screen ?: window.screen ?: [UIScreen mainScreen];
    CGRect bounds = window != nil ? window.bounds : screen.bounds;

    CGFloat width = bounds.size.width;
    if (safeArea && window != nil) {
        // The video is centered, so leave room for the larger inset on both sides
        // (the insets are one-sided on displays like those of iPhone Duo)
        width -= 2 * MAX(window.safeAreaInsets.left, window.safeAreaInsets.right);
    }

    // Use the native scale rather than the UI scale, so we match the physical pixels
    // of displays that downsample the UI (like the inner display of iPhone Duo, which
    // renders at 3x but has a 2670x1878 panel). Video encoders require even dimensions.
    CGFloat nativeScale = screen.nativeScale > 0 ? screen.nativeScale : screen.scale;
    NSInteger pixelWidth = MAX(256L, lround(width * nativeScale) & ~1L);
    NSInteger pixelHeight = MAX(256L, lround(bounds.size.height * nativeScale) & ~1L);
    return CGSizeMake(pixelWidth, pixelHeight);
}

@end

@implementation NSString (NSStringWithTrim)

- (NSString *)trim {
    return [self stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

@end
