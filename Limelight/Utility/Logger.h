//
//  Logger.h
//  Moonlight
//
//  Created by Diego Waxemberg on 2/10/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#ifndef Limelight_Logger_h
#define Limelight_Logger_h

#import <stdarg.h>

typedef enum {
    LOG_D,
    LOG_I,
    LOG_W,
    LOG_E
} LogLevel;

#define PRFX_DEBUG @"<DEBUG>"
#define PRFX_INFO @"<INFO>"
#define PRFX_WARN @"<WARN>"
#define PRFX_ERROR @"<ERROR>"

// Settings > Debug logging (NSUserDefaults BOOL, default NO; same key as our Qt client)
#define PREF_DEBUG_LOGGING @"debuglogging"

#ifdef __cplusplus
extern "C" {
#endif

void Log(LogLevel level, NSString* fmt, ...);
void LogTag(LogLevel level, NSString* tag, NSString* fmt, ...);

// A preformatted line from moonlight-common-c: redacted, written to stderr
// (as before) and, in debug mode, to the debug log file.
void LogRaw(NSString* line);

// Reads PREF_DEBUG_LOGGING and follows later changes (in-app settings, tvOS
// Settings app). Debug mode: LOG_D level plus a private, redacted log file
// in Library/Caches/Logs. Off: nothing is written to disk.
void LogInitDebugMode(void);
BOOL LogDebugModeEnabled(void);
// Debug log files, newest first, and a flush of the current one.
NSArray<NSURL*>* LogDebugLogFiles(void);
NSURL* LogCurrentDebugLogFile(void);
void LogFlushDebugLog(void);

// Redaction, rule for rule as our Qt client (alantian/moonlight-qt). Live:
// applied to every logged line. Export: applied to each exported file.
void LogSetRedactedUniqueId(NSString* uniqueId);
NSString* LogRedactLive(NSString* text);
NSString* LogRedactForExport(NSString* text);

#ifdef __cplusplus
}
#endif

#endif
