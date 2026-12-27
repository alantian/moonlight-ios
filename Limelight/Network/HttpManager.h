//
//  HttpManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/16/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "HttpResponse.h"
#import "HttpRequest.h"
#import "StreamConfiguration.h"
#import "TemporaryHost.h"

// Result of -executeRawRequestSynchronously: (host extensions with JSON bodies or
// meaningful HTTP status codes, which the XML-only path drops)
@interface HttpRawResponse : NSObject
@property (nonatomic) NSInteger httpStatus;          // 0 if no HTTP response arrived
@property (nonatomic) NSData* body;
@property (nonatomic) NSError* error;                 // transport error, if any
- (id) jsonObject;                                   // body as JSON, nil if not JSON
// The body parsed like a normal XML response. statusCode is the XML status_code
// attribute if present, otherwise the HTTP status (or the transport error code).
- (HttpResponse*) xmlResponse;
@end

@interface HttpManager : NSObject <NSURLSessionDataDelegate>

- (id) initWithHost:(TemporaryHost*) host;
- (id) initWithAddress:(NSString*) hostAddressPortString httpsPort:(unsigned short) httpsPort serverCert:(NSData*) serverCert;
- (id) initWithAddress:(NSString*) hostAddressPortString
             httpsPort:(unsigned short) httpsPort
            serverCert:(NSData*) serverCert
            useTrueUid:(BOOL) useTrueUid;
- (id) initWithAddress:(NSString*) hostAddressPortString
             httpsPort:(unsigned short) httpsPort
            serverCert:(NSData*) serverCert
            useTrueUid:(BOOL) useTrueUid
           preferHttps:(BOOL) preferHttps;
- (void) setUseTrueUid:(BOOL) useTrueUid;
- (void) setServerCert:(NSData*) serverCert;
- (NSData*) serverCert;
- (void) setPreferHttps:(BOOL) preferHttps;
- (void) setHttpsPort:(unsigned short) httpsPort;
- (unsigned short) httpsPort;
- (NSString*) hostAddress;
- (NSString*) expectedServerId;
- (NSString*) uniqueId;
- (NSURLRequest*) newAppListRequest;
- (NSURLRequest*) newServerInfoRequest:(bool)fastFail;
- (NSURLRequest*) newHttpServerInfoRequest:(bool)fastFail;
- (NSURLRequest*) newHttpServerInfoRequest;
// Vibeshine GET /pyrowave-udp-probe on the paired HTTPS port, addressed to the literal
// address the UDP receiver resolved (nil without a pinned certificate).
- (NSURLRequest*) newPyroWaveUdpProbeRequestToAddress:(NSString*)addressLiteral query:(NSString*)query;
- (NSURLRequest*) newLaunchOrResumeRequest:(NSString*)verb config:(StreamConfiguration*)config;
- (NSURLRequest*) newQuitAppRequest;
- (NSURLRequest*) newAppAssetRequestWithAppId:(NSString*)appId;
- (NSURLRequest*) newPowerActionsRequest;
- (NSURLRequest*) newSleepRequestWithToken:(NSString*)token;
- (NSURLRequest*) newHardwareMetricsRequest;
// Vibeshine runtime bitrate: capability probe (JSON) and GET /bitrate (XML)
- (NSURLRequest*) newAbrCapabilitiesRequest;
- (NSURLRequest*) newRuntimeBitrateRequest:(int)bitrateKbps;
// Vibeshine remote-session action tile (Disconnect Monitor/Input, Terminate): a
// /launch that never starts a stream (the host answers 410 + a message)
- (NSURLRequest*) newHostActionRequestWithAppId:(NSString*)appId appUuid:(NSString*)appUuid;
- (void) executeRequestSynchronously:(HttpRequest*)request;
// Single attempt: no fallback request and redirects are not followed
- (HttpRawResponse*) executeRawRequestSynchronously:(NSURLRequest*)request;
- (NSData*) executeRawRequestWithPath:(NSString*)path
                                query:(NSString*)query
                             useHttps:(BOOL)useHttps
                             postBody:(NSData*)postBody
                          contentType:(NSString*)contentType
                            timeoutMs:(uint32_t)timeoutMs
                           pinnedCert:(NSData*)pinnedCert
                                error:(NSError**)error;
- (void) cancel;

@end

