//
//  DeepLinkParser.h
//  Moonlight
//
//  moonlight://stream?host=<name|uuid|address>&app=<app name> parsing and paired-host
//  matching, without UI or network activity (MainFrameViewController handles the link).
//  Same grammar, validation and wording as the Qt (app/cli/deeplinkparser.cpp,
//  cli/startstream.cpp) and Android (DeepLinkParser.java) clients; the unit tests share
//  their host vectors.
//

#import <Foundation/Foundation.h>

@class TemporaryHost;

NS_ASSUME_NONNULL_BEGIN

@interface DeepLinkParser : NSObject

// The link's host value: a paired PC's name (1-64 code points, not only whitespace, no
// control or formatting characters, none of / \ ? # @) or, for long DNS names, an address
// (starts with a letter, digit or '[', then letters, digits and . _ : % - [ ], up to 253)
+ (BOOL) isValidHost:(nullable NSString*)host;

// The link's app value: free text up to 256 UTF-16 units, not only whitespace, no control
// or formatting characters and no line/paragraph separator
+ (BOOL) isValidAppName:(nullable NSString*)app;

// YES for a well-formed stream link. Values are percent-decoded ('+' stays '+'); the
// first host/app item wins. Pair, quit and anything else return NO; *errorOut then says why.
+ (BOOL) parseStreamLink:(nullable NSURL*)url
                    host:(NSString* _Nullable * _Nonnull)hostOut
                     app:(NSString* _Nullable * _Nonnull)appOut
                   error:(NSString* _Nullable * _Nonnull)errorOut;

// Paired hosts (pinned certificate or paired CA identity, non-empty UUID) among hosts matching
// the link's host value, case-insensitively as Qt's ComputerSeeker. A UUID or server ID match wins over a
// name match, which wins over an address match (with or without a port); more than one result
// (distinct identities) means the link is ambiguous.
+ (NSArray<TemporaryHost*>*) pairedHosts:(NSArray<TemporaryHost*>*)hosts matching:(NSString*)value;

@end

NS_ASSUME_NONNULL_END
