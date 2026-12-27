//
//  DeepLinkParser.m
//  Moonlight
//
//  Moved out of MainFrameViewController.m unchanged, so the unit tests can run it.
//

#import "DeepLinkParser.h"
#import "TemporaryHost.h"
#import "Utils.h"

// Any web page or app can open such a link, so: only the stream action exists (links never
// pair or quit), the host must already be known and paired locally (pinned server
// certificate) before anything contacts it, and the user always confirms the stream first.

// The host is only ever matched against the locally paired PCs (UUID, then name, then
// address; pairedHosts:matching:), never contacted as a new address. Same rule as the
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
    [forbidden addCharactersInString:@"\u2028\u2029"];
    return [app rangeOfCharacterFromSet:forbidden].location == NSNotFound;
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

@implementation DeepLinkParser

+ (BOOL) isValidHost:(NSString*)host {
    return isValidDeepLinkHost(host);
}

+ (BOOL) isValidAppName:(NSString*)app {
    return isValidDeepLinkAppName(app);
}

+ (BOOL) parseStreamLink:(NSURL*)url host:(NSString**)hostOut app:(NSString**)appOut error:(NSString**)errorOut {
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

+ (NSArray<TemporaryHost*>*) pairedHosts:(NSArray<TemporaryHost*>*)hosts matching:(NSString*)value {
    NSMutableArray<TemporaryHost*>* paired = [NSMutableArray array];
    for (TemporaryHost* host in hosts) {
        BOOL isPaired = [host isCaTrustedIdentity] ? host.pairState == PairStatePaired : host.serverCert != nil;
        if (isPaired && host.uuid.length > 0) {
            [paired addObject:host];
        }
    }

    for (int tier = 0; tier < 3; tier++) {
        NSMutableDictionary<NSString*, TemporaryHost*>* byUuid = [NSMutableDictionary dictionary];
        NSMutableArray<TemporaryHost*>* matches = [NSMutableArray array];
        for (TemporaryHost* host in paired) {
            BOOL match;
            switch (tier) {
                case 0:
                    match = [host.uuid caseInsensitiveCompare:value] == NSOrderedSame ||
                        (host.serverId.length > 0 && [host.serverId caseInsensitiveCompare:value] == NSOrderedSame);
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
            NSString* key = (host.serverId.length > 0 ? host.serverId : host.uuid).lowercaseString;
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

@end
