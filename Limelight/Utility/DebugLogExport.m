//
//  DebugLogExport.m
//  Moonlight
//
//  Port of alantian/moonlight-qt app/diagnostics/debuglogs.cpp (exportLogs,
//  systemInfo) and diagnosticzip.cpp (writeZipFromMemory) to iOS.
//

#import "DebugLogExport.h"

#import <OSLog/OSLog.h>
#import <sys/sysctl.h>

// Number of most recent process logs included in an export.
static const NSUInteger kExportLogCount = 5;
// Per-file cap (the debug log stops at 32 MB).
static const NSUInteger kExportMaxFileBytes = 32 * 1024 * 1024;

static BOOL s_Exporting;

#pragma mark - ZIP (stored entries, as Qt's writeZipFromMemory)

static uint32_t Crc32(NSData* data) {
    static uint32_t table[256];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (uint32_t i = 0; i < 256; i++) {
            uint32_t c = i;
            for (int k = 0; k < 8; k++) {
                c = (c & 1) ? 0xEDB88320U ^ (c >> 1) : c >> 1;
            }
            table[i] = c;
        }
    });
    uint32_t crc = 0xFFFFFFFFU;
    const uint8_t* bytes = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) {
        crc = table[(crc ^ bytes[i]) & 0xFF] ^ (crc >> 8);
    }
    return crc ^ 0xFFFFFFFFU;
}

static void Put16(NSMutableData* d, uint16_t v) {
    uint8_t b[2] = { v & 0xFF, v >> 8 };
    [d appendBytes:b length:2];
}

static void Put32(NSMutableData* d, uint32_t v) {
    uint8_t b[4] = { v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, v >> 24 };
    [d appendBytes:b length:4];
}

// entries: array of @[name, data]. UTF-8 names, stored data, DOS date 1980-01-01.
static NSData* ZipFromMemory(NSArray<NSArray*>* entries) {
    NSMutableData* zip = [NSMutableData data];
    NSMutableData* central = [NSMutableData data];
    for (NSArray* entry in entries) {
        NSData* name = [entry[0] dataUsingEncoding:NSUTF8StringEncoding];
        NSData* data = entry[1];
        uint32_t crc = Crc32(data);
        uint32_t offset = (uint32_t)zip.length;

        Put32(zip, 0x04034b50); Put16(zip, 20); Put16(zip, 0x0800); Put16(zip, 0);
        Put16(zip, 0); Put16(zip, 33); Put32(zip, crc); Put32(zip, (uint32_t)data.length); Put32(zip, (uint32_t)data.length);
        Put16(zip, (uint16_t)name.length); Put16(zip, 0);
        [zip appendData:name];
        [zip appendData:data];

        Put32(central, 0x02014b50); Put16(central, 20); Put16(central, 20); Put16(central, 0x0800); Put16(central, 0);
        Put16(central, 0); Put16(central, 33); Put32(central, crc); Put32(central, (uint32_t)data.length); Put32(central, (uint32_t)data.length);
        Put16(central, (uint16_t)name.length); Put16(central, 0); Put16(central, 0); Put16(central, 0);
        Put16(central, 0); Put32(central, 0); Put32(central, offset);
        [central appendData:name];
    }
    uint32_t centralOffset = (uint32_t)zip.length;
    [zip appendData:central];
    Put32(zip, 0x06054b50); Put16(zip, 0); Put16(zip, 0); Put16(zip, (uint16_t)entries.count);
    Put16(zip, (uint16_t)entries.count); Put32(zip, (uint32_t)central.length); Put32(zip, centralOffset); Put16(zip, 0);
    return zip;
}

#pragma mark - Contents

static NSString* HardwareModel(void) {
    size_t size = 0;
    if (sysctlbyname("hw.machine", NULL, &size, NULL, 0) != 0 || size == 0) {
        return @"?";
    }
    char* machine = malloc(size);
    sysctlbyname("hw.machine", machine, &size, NULL, 0);
    NSString* model = [NSString stringWithUTF8String:machine];
    free(machine);
    return model ?: @"?";
}

// Plain-text environment summary (main thread: reads UIScreen)
static NSString* SystemInfo(void) {
    NSMutableString* s = [NSMutableString string];
    NSISO8601DateFormatter* iso = [[NSISO8601DateFormatter alloc] init];
    NSDictionary* info = [NSBundle mainBundle].infoDictionary;
    UIDevice* device = [UIDevice currentDevice];
    UIScreen* screen = [UIScreen mainScreen];

    [s appendString:@"Moonlight system information\n"];
    [s appendFormat:@"Generated: %@\n\n", [iso stringFromDate:[NSDate date]]];
    [s appendFormat:@"Build: Moonlight %@ (%@), %@\n", info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"], [NSBundle mainBundle].bundleIdentifier];
    [s appendFormat:@"OS: %@ %@\n", device.systemName, device.systemVersion];
    [s appendFormat:@"Device: %@ (%@)\n", device.model, HardwareModel()];
    [s appendFormat:@"Screen: %.0fx%.0f points, scale %.1f (native %.0fx%.0f), max %ld fps\n",
     screen.bounds.size.width, screen.bounds.size.height, screen.scale,
     screen.nativeBounds.size.width, screen.nativeBounds.size.height, (long)screen.maximumFramesPerSecond];
    if (@available(iOS 16.0, *)) {
        [s appendFormat:@"EDR headroom: current %.2f, potential %.2f\n", screen.currentEDRHeadroom, screen.potentialEDRHeadroom];
    }
    NSURL* current = LogCurrentDebugLogFile();
    [s appendFormat:@"Debug mode: %@\n", LogDebugModeEnabled() ? @"on" : @"off"];
    [s appendFormat:@"Log file: %@\n", current != nil ? current.lastPathComponent : @"(system log only)"];

    [s appendString:@"\nNotes: logs are redacted for export (host IP addresses replaced with <ip#N>, MAC addresses replaced with <mac#N>, pairing data, session keys, client unique id and tokens removed).\n"];
    [s appendString:@"system-log.txt holds this process's system log since it started; Moonlight-*.log are the debug log files of the most recent runs.\n"];
    return s;
}

// This process's unified log entries (NSLog/os_log), iOS 15+
static NSString* SystemLog(void) {
    NSError* error = nil;
    OSLogStore* store = [OSLogStore storeWithScope:OSLogStoreCurrentProcessIdentifier error:&error];
    if (store == nil) {
        return [NSString stringWithFormat:@"Unable to read the system log: %@\n", error.localizedDescription];
    }
    OSLogEnumerator* entries = [store entriesEnumeratorWithOptions:0 position:nil predicate:nil error:&error];
    if (entries == nil) {
        return [NSString stringWithFormat:@"Unable to read the system log: %@\n", error.localizedDescription];
    }
    NSDateFormatter* format = [[NSDateFormatter alloc] init];
    format.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    format.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
    NSMutableString* out = [NSMutableString string];
    for (OSLogEntry* entry in entries) {
        if (out.length >= kExportMaxFileBytes) {
            [out appendString:@"\n[export: truncated at 32 MB]\n"];
            break;
        }
        NSString* source = @"";
        if ([entry isKindOfClass:[OSLogEntryLog class]]) {
            OSLogEntryLog* log = (OSLogEntryLog*)entry;
            source = log.subsystem.length > 0 ? [NSString stringWithFormat:@" [%@:%@]", log.subsystem, log.category] : @"";
        }
        [out appendFormat:@"%@%@ %@\n", [format stringFromDate:entry.date], source, entry.composedMessage];
    }
    return out;
}

static NSData* ReadCapped(NSURL* url) {
    NSFileHandle* file = [NSFileHandle fileHandleForReadingFromURL:url error:nil];
    if (file == nil) {
        return nil;
    }
    NSMutableData* data = [[file readDataOfLength:kExportMaxFileBytes] mutableCopy];
    BOOL truncated = [file readDataOfLength:1].length > 0;
    [file closeFile];
    if (truncated) {
        [data appendData:[@"\n[export: truncated at 32 MB]\n" dataUsingEncoding:NSUTF8StringEncoding]];
    }
    return data;
}

static NSData* Redacted(NSData* data) {
    NSString* text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (text == nil) {
        text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    }
    return [LogRedactForExport(text ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
}

@implementation DebugLogExport

+ (void) exportFromViewController:(UIViewController*)viewController
                       sourceView:(UIView*)sourceView
                           status:(void (^)(NSString* message))status {
    if (s_Exporting) {
        return;
    }
    s_Exporting = YES;
    status(@"Exporting logs...");

    NSString* info = SystemInfo();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LogFlushDebugLog();

        NSMutableArray<NSArray*>* entries = [NSMutableArray array];
        [entries addObject:@[@"system-info.txt", Redacted([info dataUsingEncoding:NSUTF8StringEncoding])]];
        NSUInteger logs = 0;
        for (NSURL* url in LogDebugLogFiles()) {
            if (logs >= kExportLogCount) {
                break;
            }
            NSData* data = ReadCapped(url);
            if (data != nil) {
                [entries addObject:@[url.lastPathComponent, Redacted(data)]];
                logs++;
            }
        }
        [entries addObject:@[@"system-log.txt", Redacted([SystemLog() dataUsingEncoding:NSUTF8StringEncoding])]];

        // Only the newest export is kept
        NSFileManager* fm = [NSFileManager defaultManager];
        NSURL* dir = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:@"log-export" isDirectory:YES];
        [fm removeItemAtURL:dir error:nil];
        [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
        NSDateFormatter* nameFormatter = [[NSDateFormatter alloc] init];
        nameFormatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        nameFormatter.dateFormat = @"yyyyMMdd-HHmmss";
        NSURL* zipUrl = [dir URLByAppendingPathComponent:[NSString stringWithFormat:@"Moonlight-logs-%@.zip", [nameFormatter stringFromDate:[NSDate date]]]];
        NSData* zip = ZipFromMemory(entries);
        BOOL ok = zip.length < UINT32_MAX &&
            [fm createFileAtPath:zipUrl.path contents:zip
                      attributes:@{ NSFilePosixPermissions: @0600, NSFileProtectionKey: NSFileProtectionComplete }];

        dispatch_async(dispatch_get_main_queue(), ^{
            s_Exporting = NO;
            if (!ok) {
                status(@"Export failed: unable to write the ZIP file.");
                return;
            }
            UIActivityViewController* share = [[UIActivityViewController alloc] initWithActivityItems:@[zipUrl] applicationActivities:nil];
            share.popoverPresentationController.sourceView = sourceView;
            share.popoverPresentationController.sourceRect = sourceView.bounds;
            share.completionWithItemsHandler = ^(UIActivityType activityType, BOOL completed, NSArray* returnedItems, NSError* activityError) {
                if (completed) {
                    status([NSString stringWithFormat:@"Exported %lu log file(s) and system information.", (unsigned long)logs]);
                }
                else {
                    status(@"");
                }
            };
            [viewController presentViewController:share animated:YES completion:nil];
        });
    });
}

@end
