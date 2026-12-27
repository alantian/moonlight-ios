//
//  Logger.m
//  Moonlight
//
//  Created by Diego Waxemberg on 2/10/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "Logger.h"

#import <os/lock.h>
#import <stdatomic.h>
#import <sys/stat.h>

static _Atomic LogLevel LoggerLogLevel = LOG_I;

// Debug mode (Settings > Debug logging). The file is only touched on s_FileQueue.
static atomic_bool s_DebugEnabled;
static dispatch_queue_t s_FileQueue;
static NSFileHandle* s_File;
static NSURL* s_FileUrl;
static unsigned long long s_FileBytes;
static BOOL s_FileFull;
static NSDateFormatter* s_LineDateFormatter;

// Number of most recent debug logs kept (and exported), as Qt's export.
static const NSUInteger kLogCount = 5;
// Per-file cap, as Qt's debug mode.
static const unsigned long long kMaxLogBytes = 32ULL * 1024 * 1024;

static os_unfair_lock s_UniqueIdLock = OS_UNFAIR_LOCK_INIT;
static NSString* s_UniqueId;

void LogTagv(LogLevel level, NSString* tag, NSString* fmt, va_list args);
static void LogWriteToDebugFile(NSString* line);

void Log(LogLevel level, NSString* fmt, ...) {
    va_list args;
    va_start(args, fmt);
    LogTagv(level, NULL, fmt, args);
    va_end(args);
}

void LogTag(LogLevel level, NSString* tag, NSString* fmt, ...) {
    va_list args;
    va_start(args, fmt);
    LogTagv(level, tag, fmt, args);
    va_end(args);
}

void LogTagv(LogLevel level, NSString* tag, NSString* fmt, va_list args) {
    NSString* levelPrefix = @"";

    if (level < LoggerLogLevel) {
        return;
    }

    switch(level) {
        case LOG_D:
            levelPrefix = PRFX_DEBUG;
            break;
        case LOG_I:
            levelPrefix = PRFX_INFO;
            break;
        case LOG_W:
            levelPrefix = PRFX_WARN;
            break;
        case LOG_E:
            levelPrefix = PRFX_ERROR;
            break;
        default:
            levelPrefix = @"";
            assert(false);
            break;
    }

    // Format first so secrets in the arguments (URLs, ids) are redacted too
    NSString* message = LogRedactLive([[NSString alloc] initWithFormat:fmt arguments:args]);
    NSString* prefixedString;
    if (tag) {
        prefixedString = [NSString stringWithFormat:@"%@ (%@) %@", levelPrefix, tag, message];
    } else {
        prefixedString = [NSString stringWithFormat:@"%@ %@", levelPrefix, message];
    }
    NSLog(@"%@", prefixedString);

    if (atomic_load_explicit(&s_DebugEnabled, memory_order_relaxed)) {
        LogWriteToDebugFile([prefixedString stringByAppendingString:@"\n"]);
    }
}

void LogRaw(NSString* line) {
    @autoreleasepool {
        NSString* redacted = LogRedactLive(line);
        fputs(redacted.UTF8String, stderr);
        if (atomic_load_explicit(&s_DebugEnabled, memory_order_relaxed)) {
            LogWriteToDebugFile([redacted hasSuffix:@"\n"] ? redacted : [redacted stringByAppendingString:@"\n"]);
        }
    }
}

#pragma mark - Redaction (same rules as alantian/moonlight-qt)

void LogSetRedactedUniqueId(NSString* uniqueId) {
    os_unfair_lock_lock(&s_UniqueIdLock);
    s_UniqueId = uniqueId.length >= 8 ? [uniqueId copy] : nil;
    os_unfair_lock_unlock(&s_UniqueIdLock);
}

static NSString* ReplaceUniqueId(NSString* text) {
    os_unfair_lock_lock(&s_UniqueIdLock);
    NSString* uniqueId = s_UniqueId;
    os_unfair_lock_unlock(&s_UniqueIdLock);
    if (uniqueId == nil) {
        return text;
    }
    // The unique id is also printed outside URLs, so remove every literal occurrence
    return [text stringByReplacingOccurrencesOfString:uniqueId withString:@"<uniqueid>"
                                              options:NSCaseInsensitiveSearch range:NSMakeRange(0, text.length)];
}

static NSRegularExpression* Regex(NSString* pattern, BOOL caseInsensitive) {
    NSError* error = nil;
    NSRegularExpression* re = [NSRegularExpression regularExpressionWithPattern:pattern
                                                                        options:caseInsensitive ? NSRegularExpressionCaseInsensitive : 0
                                                                          error:&error];
    assert(re != nil);
    return re;
}

static NSString* Replace(NSRegularExpression* re, NSString* text, NSString* templ) {
    return [re stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:templ];
}

static NSRegularExpression *s_LiveRikey, *s_LiveRikeyId, *s_LivePairing, *s_LiveIdToken;
static NSRegularExpression *s_ExportParams, *s_XmlSecrets, *s_LegacySleepToken, *s_Mac, *s_Ipv4, *s_Ipv6, *s_VersionPrefix;

static void InitRegexes(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Live log (Qt app/main.cpp): session key and key id
        s_LiveRikey = Regex(@"&rikey=\\w+", NO);
        s_LiveRikeyId = Regex(@"&rikeyid=[\\d-]+", NO);
        // Pairing requests carry the PIN-derived salt/challenges and certificates.
        // Together they allow brute-forcing the 4-digit PIN, so never log them.
        s_LivePairing = Regex(@"\\b(salt|clientcert|clientchallenge|serverchallengeresp|clientpairingsecret)=[0-9A-Fa-f]+", NO);
        // The client unique id and one-time request tokens (power actions, PyroWave probe)
        s_LiveIdToken = Regex(@"\\b(uniqueid|token)=[^&\\s\"']+", NO);

        // Export (Qt app/diagnostics/debuglogs.cpp DebugLogs::redact)
        s_ExportParams = Regex(@"\\b(salt|clientcert|clientchallenge|serverchallengeresp|clientpairingsecret|rikey|rikeyid|pin|uniqueid|token)=[^&\\s\"']+", YES);
        s_XmlSecrets = Regex(@"<(plaincert|challengeresponse|pairingsecret|encodedcipher|secret|SleepToken)>[^<]*", YES);
        // Older debug logs printed NSDictionary values after parsing the XML.
        s_LegacySleepToken = Regex(@"\\bSleepToken\\s*=\\s*[^\\r\\n]*", YES);
        // MAC addresses (aa:bb:cc:dd:ee:ff or aa-bb-...), before IPv6, which would take them as 6 groups
        s_Mac = Regex(@"(?<![0-9A-Fa-f:-])[0-9A-Fa-f]{2}([:-])(?:[0-9A-Fa-f]{2}\\1){4}[0-9A-Fa-f]{2}(?![0-9A-Fa-f:-])", NO);
        s_Ipv4 = Regex(@"(?<![\\d.])(?:(?:25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)\\.){3}(?:25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)(?![\\d.])", NO);
        // IPv6: either 5+ colon-separated hex groups, or a "::"-compressed form
        // containing a digit. Clock times (12:34:56) have too few groups.
        s_Ipv6 = Regex(@"(?<![\\w:])(?:(?:[0-9a-fA-F]{1,4}:){4,7}[0-9a-fA-F]{1,4}"
                       @"|(?=[0-9a-fA-F:]*\\d)(?:[0-9a-fA-F]{1,4}:){1,6}:(?:[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4}){0,5})?)"
                       @"(?:%\\w+)?(?![\\w:])", NO);
        // Dotted version numbers (GFE/Sunshine "appversion") look like IPv4
        // addresses; keep them when the line talks about versions.
        s_VersionPrefix = Regex(@"(version|gfe)[\"'=:\\s]{0,4}$", YES);
    });
}

NSString* LogRedactLive(NSString* text) {
    if (text.length == 0) {
        return text;
    }
    InitRegexes();
    // Cheap pre-check: every rule needs one of these characters
    if ([text rangeOfString:@"="].location == NSNotFound && [text rangeOfString:@"<"].location == NSNotFound) {
        return ReplaceUniqueId(text);
    }
    text = Replace(s_LiveRikey, text, @"&rikey=REDACTED");
    text = Replace(s_LiveRikeyId, text, @"&rikeyid=REDACTED");
    text = Replace(s_LivePairing, text, @"$1=REDACTED");
    text = Replace(s_LiveIdToken, text, @"$1=REDACTED");
    // Pairing responses are logged in debug mode; keep their secrets out too
    text = Replace(s_XmlSecrets, text, @"<$1>REDACTED");
    text = Replace(s_LegacySleepToken, text, @"SleepToken = REDACTED");
    return ReplaceUniqueId(text);
}

static BOOL IsWholeMatch(NSRegularExpression* re, NSString* text) {
    NSTextCheckingResult* match = [re firstMatchInString:text options:NSMatchingAnchored range:NSMakeRange(0, text.length)];
    return match != nil && match.range.length == text.length;
}

// All-zero MAC (stock hosts without one) is kept like 0.0.0.0
static BOOL IsZeroMac(NSString* address) {
    NSCharacterSet* nonZero = [[NSCharacterSet characterSetWithCharactersInString:@"0:-"] invertedSet];
    return [address rangeOfCharacterFromSet:nonZero].location == NSNotFound;
}

static NSString* ReplaceMacs(NSString* text, NSMutableDictionary<NSString*, NSNumber*>* tokens) {
    NSMutableString* out = [NSMutableString stringWithCapacity:text.length];
    __block NSUInteger last = 0;
    [s_Mac enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length)
                         usingBlock:^(NSTextCheckingResult* match, NSMatchingFlags flags, BOOL* stop) {
        NSRange r = match.range;
        NSString* address = [text substringWithRange:r];
        [out appendString:[text substringWithRange:NSMakeRange(last, r.location - last)]];
        if (IsZeroMac(address)) {
            [out appendString:address];
        }
        else {
            NSString* key = address.lowercaseString;
            NSNumber* token = tokens[key];
            if (token == nil) {
                token = @(tokens.count + 1);
                tokens[key] = token;
            }
            [out appendFormat:@"<mac#%@>", token];
        }
        last = NSMaxRange(r);
    }];
    [out appendString:[text substringFromIndex:last]];
    return out;
}

static NSString* ReplaceAddresses(NSString* text, NSRegularExpression* re, NSMutableDictionary<NSString*, NSNumber*>* tokens) {
    NSMutableString* out = [NSMutableString stringWithCapacity:text.length];
    __block NSUInteger last = 0;
    [re enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length)
                      usingBlock:^(NSTextCheckingResult* match, NSMatchingFlags flags, BOOL* stop) {
        NSRange r = match.range;
        NSString* address = [text substringWithRange:r];
        [out appendString:[text substringWithRange:NSMakeRange(last, r.location - last)]];
        NSUInteger beforeStart = r.location > 24 ? r.location - 24 : 0;
        NSString* before = [text substringWithRange:NSMakeRange(beforeStart, r.location - beforeStart)];
        if ([address isEqualToString:@"127.0.0.1"] || [address isEqualToString:@"0.0.0.0"] ||
            [address isEqualToString:@"::1"] ||
            // A MAC still present here is a kept all-zero one, not an IPv6 address
            IsWholeMatch(s_Mac, address) ||
            [s_VersionPrefix firstMatchInString:before options:0 range:NSMakeRange(0, before.length)] != nil) {
            [out appendString:address];
        }
        else {
            NSString* key = address.lowercaseString;
            NSNumber* token = tokens[key];
            if (token == nil) {
                token = @(tokens.count + 1);
                tokens[key] = token;
            }
            [out appendFormat:@"<ip#%@>", token];
        }
        last = NSMaxRange(r);
    }];
    [out appendString:[text substringFromIndex:last]];
    return out;
}

NSString* LogRedactForExport(NSString* text) {
    InitRegexes();
    text = Replace(s_ExportParams, text, @"$1=REDACTED");
    text = ReplaceUniqueId(text);
    text = Replace(s_XmlSecrets, text, @"<$1>REDACTED");
    text = Replace(s_LegacySleepToken, text, @"SleepToken = REDACTED");

    // MAC addresses, numbered per file like the host addresses
    text = ReplaceMacs(text, [NSMutableDictionary dictionary]);

    // Host addresses: replace each distinct address with a stable token so
    // different hosts stay distinguishable. Loopback/unspecified are kept.
    // Tokens are numbered per exported file.
    NSMutableDictionary<NSString*, NSNumber*>* tokens = [NSMutableDictionary dictionary];
    text = ReplaceAddresses(text, s_Ipv6, tokens);
    text = ReplaceAddresses(text, s_Ipv4, tokens);
    return text;
}

#pragma mark - Debug mode

static NSURL* LogDirectory(void) {
    // Caches: the only local storage tvOS allows, and excluded from backups
    NSURL* caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:@"Logs" isDirectory:YES];
}

NSArray<NSURL*>* LogDebugLogFiles(void) {
    NSArray<NSURL*>* files = [[NSFileManager defaultManager] contentsOfDirectoryAtURL:LogDirectory()
                                                           includingPropertiesForKeys:nil options:0 error:nil];
    NSMutableArray<NSURL*>* logs = [NSMutableArray array];
    for (NSURL* url in files) {
        NSString* name = url.lastPathComponent;
        if ([name hasPrefix:@"Moonlight-"] && [name hasSuffix:@".log"]) {
            [logs addObject:url];
        }
    }
    // Names sort by time; newest first
    [logs sortUsingComparator:^NSComparisonResult(NSURL* a, NSURL* b) {
        return [b.lastPathComponent compare:a.lastPathComponent];
    }];
    return logs;
}

NSURL* LogCurrentDebugLogFile(void) {
    __block NSURL* url;
    if (s_FileQueue != nil) {
        dispatch_sync(s_FileQueue, ^{ url = s_FileUrl; });
    }
    return url;
}

void LogFlushDebugLog(void) {
    if (s_FileQueue != nil) {
        dispatch_sync(s_FileQueue, ^{
            if (s_File != nil) {
                [s_File synchronizeAndReturnError:nil];
            }
        });
    }
}

static void LogWriteToDebugFile(NSString* line) {
    dispatch_async(s_FileQueue, ^{
        if (s_File == nil || s_FileFull) {
            return;
        }
        NSData* data = [[NSString stringWithFormat:@"%@ %@", [s_LineDateFormatter stringFromDate:[NSDate date]], line]
                        dataUsingEncoding:NSUTF8StringEncoding];
        if (s_FileBytes + data.length >= kMaxLogBytes) {
            s_FileFull = YES;
            data = [@"Log size limit reached!\n" dataUsingEncoding:NSUTF8StringEncoding];
        }
        [s_File writeData:data error:nil];
        s_FileBytes += data.length;
    });
}

// Runs on s_FileQueue
static void OpenDebugLogFile(void) {
    NSFileManager* fm = [NSFileManager defaultManager];
    NSURL* dir = LogDirectory();
    [fm createDirectoryAtURL:dir withIntermediateDirectories:YES
                  attributes:@{ NSFilePosixPermissions: @0700 } error:nil];

    // Keep the newest kLogCount files including the new one
    NSArray<NSURL*>* existing = LogDebugLogFiles();
    for (NSUInteger i = kLogCount - 1; i < existing.count; i++) {
        [fm removeItemAtURL:existing[i] error:nil];
    }

    NSDateFormatter* nameFormatter = [[NSDateFormatter alloc] init];
    nameFormatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    nameFormatter.dateFormat = @"yyyyMMdd-HHmmss";
    NSURL* url = [dir URLByAppendingPathComponent:[NSString stringWithFormat:@"Moonlight-%@.log", [nameFormatter stringFromDate:[NSDate date]]]];
    // Owner-only; protected while the device is locked after first unlock
    if (![fm createFileAtPath:url.path contents:nil
                   attributes:@{ NSFilePosixPermissions: @0600,
                                 NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication }]) {
        return;
    }
    s_File = [NSFileHandle fileHandleForWritingAtPath:url.path];
    if (s_File == nil) {
        return;
    }
    [s_File truncateFileAtOffset:0];
    s_FileUrl = url;
    s_FileBytes = 0;
    s_FileFull = NO;
}

static void ApplyDebugMode(BOOL enabled) {
    if (enabled == atomic_load(&s_DebugEnabled)) {
        return;
    }
    if (enabled) {
        dispatch_sync(s_FileQueue, ^{ OpenDebugLogFile(); });
        LoggerLogLevel = LOG_D;
        atomic_store(&s_DebugEnabled, true);
        NSDictionary* info = [NSBundle mainBundle].infoDictionary;
        Log(LOG_I, @"Debug logging enabled: Moonlight %@ (%@), %@ %@, %@",
            info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"],
            [UIDevice currentDevice].systemName, [UIDevice currentDevice].systemVersion,
            [UIDevice currentDevice].model);
    }
    else {
        Log(LOG_I, @"Debug logging disabled");
        atomic_store(&s_DebugEnabled, false);
        LoggerLogLevel = LOG_I;
        dispatch_async(s_FileQueue, ^{
            [s_File closeFile];
            s_File = nil;
            s_FileUrl = nil;
        });
    }
}

BOOL LogDebugModeEnabled(void) {
    return atomic_load(&s_DebugEnabled);
}

void LogInitDebugMode(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s_FileQueue = dispatch_queue_create("com.moonlight.debuglog", DISPATCH_QUEUE_SERIAL);
        s_LineDateFormatter = [[NSDateFormatter alloc] init];
        s_LineDateFormatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        s_LineDateFormatter.dateFormat = @"HH:mm:ss.SSS";

        NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
        [defaults registerDefaults:@{ PREF_DEBUG_LOGGING: @NO }];
        ApplyDebugMode([defaults boolForKey:PREF_DEBUG_LOGGING]);

        // In-app settings and the tvOS Settings app both change it through NSUserDefaults.
        // Observed without a queue and re-dispatched: with queue:mainQueue the notification center
        // makes the thread that wrote the default wait for the main thread, which deadlocks when
        // that thread is a Core Data queue the main thread is waiting on (AppDelegate saveContext
        // writes the tvOS database to NSUserDefaults inside performBlock while DataManager does
        // performBlockAndWait on the main thread: tvOS hung at first launch).
        [[NSNotificationCenter defaultCenter] addObserverForName:NSUserDefaultsDidChangeNotification
                                                          object:nil queue:nil
                                                      usingBlock:^(NSNotification* note) {
            dispatch_async(dispatch_get_main_queue(), ^{
                ApplyDebugMode([[NSUserDefaults standardUserDefaults] boolForKey:PREF_DEBUG_LOGGING]);
            });
        }];
        // The tvOS Settings app changes it while we are in the background
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillEnterForegroundNotification
                                                          object:nil queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification* note) {
            ApplyDebugMode([[NSUserDefaults standardUserDefaults] boolForKey:PREF_DEBUG_LOGGING]);
        }];
    });
}
