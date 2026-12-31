// Ported from Nonary Moonlight Qt app/backend/pyrowaveudpprobe.cpp and
// NvHTTP::probePyroWaveUdp (GPLv3): BSD sockets and NSURLSession instead of Qt.
#import "PyroWaveUdpProbe.h"
#import "HttpResponse.h"
#import "Utils.h"

#include <libxml2/libxml/parser.h>
#include <libxml2/libxml/tree.h>

#include <arpa/inet.h>
#include <mach/mach_time.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

namespace {
constexpr int kTimeoutMs = 6000;

[[noreturn]] void fail(NSString* message)
{
    throw std::runtime_error(message.UTF8String ?: "PyroWave UDP probe failed");
}

struct Remote {
    sockaddr_storage address {};
    socklen_t length = 0;
    NSString* literal = nil;
};

// Prefer IPv4 for a dual-stack name, keeping literal IPv6 and IPv6-only hosts.
// The HTTPS request is pinned to this same address so both agree on the family.
Remote resolve(NSString* host, const std::atomic<bool>& cancelled)
{
    if (cancelled.load()) fail(@"Calibration stopped.");
    if (host.length == 0) fail(@"The PyroWave UDP host is empty");
    addrinfo hints {};
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_DGRAM;
    addrinfo* results = nullptr;
    const int error = getaddrinfo(host.UTF8String, nullptr, &hints, &results);
    if (error != 0 || results == nullptr) {
        fail([NSString stringWithFormat:@"Could not resolve PyroWave UDP host '%@': %s", host, gai_strerror(error)]);
    }
    Remote remote;
    for (int family : {AF_INET, AF_INET6}) {
        for (addrinfo* entry = results; entry && remote.length == 0; entry = entry->ai_next) {
            if (entry->ai_family == family && entry->ai_addrlen <= sizeof(remote.address)) {
                memcpy(&remote.address, entry->ai_addr, entry->ai_addrlen);
                remote.length = entry->ai_addrlen;
            }
        }
    }
    freeaddrinfo(results);
    char literal[NI_MAXHOST];
    if (remote.length == 0 ||
        getnameinfo((sockaddr*)&remote.address, remote.length, literal, sizeof(literal), nullptr, 0, NI_NUMERICHOST) != 0) {
        fail([NSString stringWithFormat:@"Could not resolve PyroWave UDP host '%@'", host]);
    }
    remote.literal = @(literal);
    return remote;
}

bool sameHost(const sockaddr_storage& a, const sockaddr_storage& b)
{
    if (a.ss_family != b.ss_family) return false;
    if (a.ss_family == AF_INET) {
        return ((const sockaddr_in&)a).sin_addr.s_addr == ((const sockaddr_in&)b).sin_addr.s_addr;
    }
    return a.ss_family == AF_INET6 &&
        memcmp(&((const sockaddr_in6&)a).sin6_addr, &((const sockaddr_in6&)b).sin6_addr, sizeof(in6_addr)) == 0;
}

uint16_t portOf(const sockaddr_storage& address)
{
    return ntohs(address.ss_family == AF_INET6 ? ((const sockaddr_in6&)address).sin6_port :
                                                 ((const sockaddr_in&)address).sin_port);
}

// Owns the receiving socket. A dedicated thread drains it with Darwin kernel
// enqueue timestamps (SO_TIMESTAMP_MONOTONIC), independent of read scheduling,
// and repeats the handshake token every 100 ms until the first measured packet.
class Receiver {
public:
    Receiver(const Remote& remote, const std::string& token, int packetSize, uint32_t expected,
             bool useHandshake, const std::atomic<bool>& cancelled) :
        m_Remote(remote), m_Token(token), m_PacketSize(packetSize), m_UseHandshake(useHandshake),
        m_Cancelled(cancelled), arrivals(expected, -1)
    {
        readDelays.reserve(expected);
        m_Socket = socket(remote.address.ss_family, SOCK_DGRAM, IPPROTO_UDP);
        if (m_Socket < 0) fail([NSString stringWithFormat:@"Could not open the PyroWave UDP receiver: %s", strerror(errno)]);
        sockaddr_storage local {};
        local.ss_family = remote.address.ss_family;
        socklen_t localLength = remote.address.ss_family == AF_INET6 ? sizeof(sockaddr_in6) : sizeof(sockaddr_in);
        local.ss_len = (uint8_t)localLength;
        if (bind(m_Socket, (sockaddr*)&local, localLength) != 0 ||
            getsockname(m_Socket, (sockaddr*)&local, &localLength) != 0) {
            const int error = errno;
            close(m_Socket);
            fail([NSString stringWithFormat:@"Could not open the PyroWave UDP receiver: %s", strerror(error)]);
        }
        localPort = portOf(local);
        const int bufferSize = 8 * 1024 * 1024;
        setsockopt(m_Socket, SOL_SOCKET, SO_RCVBUF, &bufferSize, sizeof(bufferSize));
        const int enabled = 1;
        mach_timebase_info_data_t timebase;
        if (setsockopt(m_Socket, SOL_SOCKET, SO_TIMESTAMP_MONOTONIC, &enabled, sizeof(enabled)) != 0 ||
            mach_timebase_info(&timebase) != KERN_SUCCESS || timebase.denom == 0) {
            const int error = errno;
            close(m_Socket);
            fail([NSString stringWithFormat:@"Could not enable PyroWave UDP arrival timestamps: %s", strerror(error)]);
        }
        m_TimebaseNumer = timebase.numer;
        m_TimebaseDenom = timebase.denom;
        m_StartTicks = mach_absolute_time();
        m_Thread = std::thread([this] { run(); });
    }

    ~Receiver()
    {
        stop();
        close(m_Socket);
    }

    // Validates X-PyroWave-Udp-Port; returns an error message, or nil.
    NSString* startHandshake(NSString* header)
    {
        if (header.length == 0 || header.length > 5) {
            return @"The host did not announce a valid PyroWave UDP port; update Vibeshine to support the UDP handshake";
        }
        for (NSUInteger i = 0; i < header.length; i++) {
            const unichar digit = [header characterAtIndex:i];
            if (digit < '0' || digit > '9') return @"Invalid PyroWave UDP handshake port";
        }
        const int port = header.intValue;
        if (port < 1024 || port > 65535) {
            return @"The host did not announce a valid PyroWave UDP port; update Vibeshine to support the UDP handshake";
        }
        m_HandshakePort.store((uint16_t)port);
        return nil;
    }

    bool handshakeStarted() const { return m_HandshakePort.load() != 0; }

    // Joins the thread after a final drain. Results below are valid afterwards.
    void stop()
    {
        m_Stop.store(true);
        if (m_Thread.joinable()) m_Thread.join();
    }

    NSString* timeoutDescription() const
    {
        NSString* phase = m_SendError.length ? m_SendError :
            !m_UseHandshake ? @"Legacy probe without handshake" :
            !handshakeStarted() ? @"No valid HTTPS sender-port announcement arrived" :
            authenticatedPackets == 0 ? @"No authenticated measured UDP packets arrived after the handshake" :
            @"Measured UDP packets arrived, but the HTTPS result did not complete";
        return [NSString stringWithFormat:@"%@ (host %@, receiver port %u, sender port %u, tokens sent %llu, authenticated packets %llu)",
                phase, m_Remote.literal, localPort, m_HandshakePort.load(), m_TokensSent, authenticatedPackets];
    }

    NSString* sendError() const { return m_SendError; }

    uint16_t localPort = 0;
    std::vector<int64_t> arrivals;
    std::vector<double> readDelays;
    bool missingTimestamp = false;
    unsigned long long authenticatedPackets = 0;

private:
    int64_t ticksToUs(uint64_t ticks) const
    {
        return int64_t((static_cast<unsigned __int128>(ticks) * m_TimebaseNumer / m_TimebaseDenom) / 1000);
    }

    void sendToken(uint16_t port)
    {
        sockaddr_storage target = m_Remote.address;
        if (target.ss_family == AF_INET6) ((sockaddr_in6&)target).sin6_port = htons(port);
        else ((sockaddr_in&)target).sin_port = htons(port);
        if (sendto(m_Socket, m_Token.data(), m_Token.size(), 0, (sockaddr*)&target, m_Remote.length) != (ssize_t)m_Token.size()) {
            m_SendError = [NSString stringWithFormat:@"Could not send the PyroWave UDP handshake: %s", strerror(errno)];
        }
        else {
            ++m_TokensSent;
        }
    }

    void drain()
    {
        char packet[2048];
        alignas(cmsghdr) unsigned char control[256];
        // Bounded so a flood of unrelated traffic cannot starve the loop.
        for (int count = 0; count < 4096; ++count) {
            sockaddr_storage source {};
            iovec buffer { packet, sizeof(packet) };
            msghdr message {};
            message.msg_name = &source;
            message.msg_namelen = sizeof(source);
            message.msg_iov = &buffer;
            message.msg_iovlen = 1;
            message.msg_control = control;
            message.msg_controllen = sizeof(control);
            const ssize_t bytes = recvmsg(m_Socket, &message, MSG_DONTWAIT);
            if (bytes < 0) break;
            const uint64_t readTicks = mach_absolute_time();
            const uint16_t handshakePort = m_HandshakePort.load();
            if (bytes != m_PacketSize + 48 || !sameHost(source, m_Remote.address) ||
                (m_UseHandshake && (handshakePort == 0 || portOf(source) != handshakePort)) ||
                memcmp(packet, m_Token.data(), 32) != 0 || m_Cancelled.load()) {
                continue;
            }
            m_ReceivedPacket = true;
            ++authenticatedPackets;
            uint64_t ticks = 0;
            if (!(message.msg_flags & MSG_CTRUNC)) {
                for (cmsghdr* entry = CMSG_FIRSTHDR(&message); entry; entry = CMSG_NXTHDR(&message, entry)) {
                    if (entry->cmsg_level == SOL_SOCKET && entry->cmsg_type == SCM_TIMESTAMP_MONOTONIC &&
                        entry->cmsg_len >= CMSG_LEN(sizeof(ticks))) {
                        memcpy(&ticks, CMSG_DATA(entry), sizeof(ticks));
                        break;
                    }
                }
            }
            uint32_t sequence;
            memcpy(&sequence, packet + 32, sizeof(sequence));
            sequence = ntohl(sequence);
            if (sequence >= arrivals.size() || arrivals[sequence] >= 0) continue;
            // A missing native timestamp is never replaced by the read time.
            if (ticks < m_StartTicks || ticks > readTicks) {
                missingTimestamp = true;
                continue;
            }
            arrivals[sequence] = ticksToUs(ticks - m_StartTicks);
            readDelays.push_back(ticksToUs(readTicks - ticks) / 1000.0);
        }
    }

    void run()
    {
        uint64_t lastTokenUs = 0;
        pollfd descriptor { m_Socket, POLLIN, 0 };
        while (!m_Stop.load()) {
            const uint16_t handshakePort = m_HandshakePort.load();
            const int64_t nowUs = ticksToUs(mach_absolute_time() - m_StartTicks);
            if (m_UseHandshake && handshakePort != 0 && !m_ReceivedPacket && m_SendError.length == 0 &&
                !m_Cancelled.load() && (m_TokensSent == 0 || nowUs - (int64_t)lastTokenUs >= 100000)) {
                sendToken(handshakePort);
                lastTokenUs = nowUs;
            }
            if (poll(&descriptor, 1, 1) > 0) drain();
        }
        drain();
    }

    Remote m_Remote;
    std::string m_Token;
    int m_PacketSize;
    bool m_UseHandshake;
    const std::atomic<bool>& m_Cancelled;
    int m_Socket = -1;
    uint32_t m_TimebaseNumer = 0;
    uint32_t m_TimebaseDenom = 1;
    uint64_t m_StartTicks = 0;
    std::atomic<uint16_t> m_HandshakePort { 0 };
    std::atomic<bool> m_Stop { false };
    bool m_ReceivedPacket = false;
    unsigned long long m_TokensSent = 0;
    NSString* m_SendError = nil;
    std::thread m_Thread;
};

NSString* headerValue(NSHTTPURLResponse* response, NSString* name)
{
    for (NSString* key in response.allHeaderFields) {
        if ([key caseInsensitiveCompare:name] == NSOrderedSame) return response.allHeaderFields[key];
    }
    return nil;
}

// Compatibility for handshake hosts that send the complete result XML but keep
// their close-delimited connection open. Never bypasses explicit body framing.
bool completeCloseDelimitedResponse(NSHTTPURLResponse* response, NSData* body)
{
    if (response.statusCode != 200 || headerValue(response, @"Content-Length") ||
        headerValue(response, @"Transfer-Encoding") ||
        ![[headerValue(response, @"Connection") stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString isEqualToString:@"close"] ||
        !headerValue(response, @"X-PyroWave-Udp-Port") || body.length == 0 || body.length > 4096) {
        return false;
    }
    // A strict parse rejects partial documents and trailing junk.
    xmlDocPtr document = xmlReadMemory((const char*)body.bytes, (int)body.length, nullptr, nullptr,
                                       XML_PARSE_NONET | XML_PARSE_NOERROR | XML_PARSE_NOWARNING);
    if (document == nullptr) return false;
    bool complete = false;
    xmlNodePtr root = xmlDocGetRootElement(document);
    if (root && xmlStrcmp(root->name, (const xmlChar*)"root") == 0) {
        xmlChar* status = xmlGetProp(root, (const xmlChar*)"status_code");
        xmlChar* message = xmlGetProp(root, (const xmlChar*)"status_message");
        const bool success = status && xmlStrcmp(status, (const xmlChar*)"200") == 0;
        // The host can fail after announcing the port; deliver its reason too.
        bool hostError = status && xmlStrcmp(status, (const xmlChar*)"500") == 0 && message &&
            [[@((const char*)message) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] length] > 0;
        bool expected = false, sent = false, elapsed = false;
        for (xmlNodePtr child = root->children; child; child = child->next) {
            if (child->type != XML_ELEMENT_NODE) continue;
            expected |= xmlStrcmp(child->name, (const xmlChar*)"expected") == 0;
            sent |= xmlStrcmp(child->name, (const xmlChar*)"sent") == 0;
            elapsed |= xmlStrcmp(child->name, (const xmlChar*)"elapsedMs") == 0;
        }
        complete = hostError || (success && expected && sent && elapsed);
        if (status) xmlFree(status);
        if (message) xmlFree(message);
    }
    xmlFreeDoc(document);
    return complete;
}

bool parseUnsigned(NSString* value, unsigned long long& out)
{
    const char* text = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].UTF8String;
    if (text == nullptr || *text < '0' || *text > '9') return false;
    char* end = nullptr;
    errno = 0;
    out = strtoull(text, &end, 10);
    return errno == 0 && end && *end == '\0';
}

bool parseDouble(NSString* value, double& out)
{
    const char* text = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].UTF8String;
    if (text == nullptr || *text == '\0') return false;
    char* end = nullptr;
    out = strtod(text, &end);
    return end && *end == '\0' && std::isfinite(out);
}

bool parseInt(NSString* value, long long& out)
{
    const char* text = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].UTF8String;
    if (text == nullptr || *text == '\0') return false;
    char* end = nullptr;
    errno = 0;
    out = strtoll(text, &end, 10);
    return errno == 0 && end && *end == '\0';
}
} // namespace

// Delegate for one probe request: pins the certificate through HttpManager,
// reports the response headers as soon as they arrive (the handshake host
// announces its sender port before sending), and accumulates the body.
@interface PyroWaveUdpProbeTask : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, readonly) dispatch_semaphore_t done;
@property (nonatomic, readonly) NSMutableData* body;
@property (nonatomic) NSHTTPURLResponse* response;
@property (nonatomic) NSError* error;
@property (nonatomic) NSString* headerError;
@property (nonatomic) BOOL completeEarly;
@end

@implementation PyroWaveUdpProbeTask {
    HttpManager* _http;
    NSString* (^_onHeaders)(NSHTTPURLResponse*);
    BOOL _signalled;
    BOOL _closed;
}

- (instancetype)initWithHttp:(HttpManager*)http onHeaders:(NSString* (^)(NSHTTPURLResponse*))onHeaders
{
    self = [super init];
    _http = http;
    _onHeaders = onHeaders;
    _done = dispatch_semaphore_create(0);
    _body = [NSMutableData data];
    return self;
}

// After this, no callback touches the caller's receiver any more.
- (void)close
{
    @synchronized (self) {
        _closed = YES;
    }
}

- (void)finish
{
    if (!_signalled) {
        _signalled = YES;
        dispatch_semaphore_signal(_done);
    }
}

- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler
{
    [_http URLSession:session didReceiveChallenge:challenge completionHandler:completionHandler];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler
{
    self.response = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse*)response : nil;
    if (self.response && self.response.statusCode >= 200 && self.response.statusCode < 300 && _onHeaders) {
        @synchronized (self) {
            if (!_closed) self.headerError = _onHeaders(self.response);
        }
        if (self.headerError) {
            completionHandler(NSURLSessionResponseCancel);
            [self finish];
            return;
        }
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data
{
    [_body appendData:data];
    if (!_signalled && completeCloseDelimitedResponse(self.response, _body)) {
        self.completeEarly = YES;
        [self finish];
    }
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
    if (!_signalled) self.error = error;
    [self finish];
}

@end

NSString* PyroWaveUdp::probeAddress(NSString* host, const std::atomic<bool>& cancelled, int& packetSize)
{
    const Remote remote = resolve(host, cancelled);
    const HostRoute route = [Utils routeToHost:remote.literal];
    if (remote.address.ss_family == AF_INET) {
        const auto& addr = ((const sockaddr_in&)remote.address).sin_addr;
        packetSize = HostRouteProbeSize(route, (const uint8_t*)&addr, sizeof(addr));
    } else {
        const auto& addr = ((const sockaddr_in6&)remote.address).sin6_addr;
        packetSize = HostRouteProbeSize(route, (const uint8_t*)&addr, sizeof(addr));
    }
    return remote.literal;
}

PyroWaveLink::Result PyroWaveUdp::probe(HttpManager* http, NSString* hostAddress, int kbps, int packetSize,
                                        const std::atomic<bool>& cancelled, bool useHandshake,
                                        int burstFps, int paceKbps)
{
    if (kbps < PyroWaveLink::minimumKbps || kbps > PyroWaveLink::maximumKbps ||
        packetSize < 256 || packetSize > 1392 ||
        (burstFps && (burstFps < 10 || burstFps > 500 || paceKbps < kbps || paceKbps > 9999999))) {
        fail(@"Invalid PyroWave UDP probe");
    }
    const Remote remote = resolve(hostAddress, cancelled);
    // 32 lowercase hex characters, as the host requires.
    const std::string token = [[NSUUID UUID].UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""].lowercaseString.UTF8String;

    PyroWaveLink::Result result;
    result.requestedKbps = kbps;
    result.expected = uint32_t(uint64_t(kbps) * PyroWaveLink::durationMs / (8 * (packetSize + 134)));
    result.kernelArrivalTimestamps = true;
    Receiver receiver(remote, token, packetSize, result.expected, useHandshake, cancelled);

    NSMutableString* query = [NSMutableString stringWithFormat:@"kbps=%d&port=%u&packetsize=%d&token=%s",
                              kbps, receiver.localPort, packetSize, token.c_str()];
    if (useHandshake) [query appendString:@"&handshake=1"];
    if (burstFps) [query appendFormat:@"&fps=%d&pacekbps=%d", burstFps, paceKbps];
    NSURLRequest* request = [http newPyroWaveUdpProbeRequestToAddress:remote.literal query:query];
    if (request == nil) fail(@"A paired HTTPS host is required for PyroWave calibration");

    Receiver* receiverRef = &receiver;
    NSString* (^onHeaders)(NSHTTPURLResponse*) = nil;
    if (useHandshake) {
        onHeaders = ^NSString*(NSHTTPURLResponse* response) {
            return receiverRef->startHandshake(headerValue(response, @"X-PyroWave-Udp-Port"));
        };
    }
    PyroWaveUdpProbeTask* task = [[PyroWaveUdpProbeTask alloc] initWithHttp:http onHeaders:onHeaders];
    NSURLSession* session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                          delegate:task delegateQueue:nil];
    [[session dataTaskWithRequest:request] resume];
    bool completed = false;
    for (int waitedMs = 0; waitedMs < kTimeoutMs && !cancelled.load(); waitedMs += 50) {
        if (dispatch_semaphore_wait(task.done, dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC)) == 0) {
            completed = true;
            break;
        }
    }
    [task close];
    [session invalidateAndCancel];
    if (cancelled.load()) fail(@"Calibration stopped.");
    if (!completed) {
        receiver.stop();
        NSString* message = [NSString stringWithFormat:@"PyroWave UDP test timed out after %d ms: %@. No bandwidth recommendation is available.",
                             kTimeoutMs, receiver.timeoutDescription()];
        Log(LOG_W, @"%@", message);
        fail(message);
    }

    // Allow a bounded reordered tail; its delay is still scored against the
    // sender schedule, never forgiven as good throughput.
    usleep(100 * 1000);
    receiver.stop();

    if (task.headerError) fail(task.headerError);
    if (task.error && !task.completeEarly) fail(task.error.localizedDescription ?: @"PyroWave UDP probe request failed");
    if (task.response.statusCode >= 400) {
        // The host explains rejected tests (for example, while a stream is active) in plain text.
        NSString* reason = [[[NSString alloc] initWithData:[task.body subdataWithRange:NSMakeRange(0, MIN(task.body.length, (NSUInteger)1024))]
                                                  encoding:NSUTF8StringEncoding]
                            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (reason.length == 0) {
            reason = [NSString stringWithFormat:@"The host rejected the bandwidth test (HTTP %ld).", (long)task.response.statusCode];
        }
        Log(LOG_W, @"PyroWave UDP test rejected: %ld %@", (long)task.response.statusCode, reason);
        fail([NSString stringWithFormat:@"PyroWave UDP test: %@", reason]);
    }
    if (useHandshake && !receiver.handshakeStarted()) fail(@"Update Vibeshine to support the PyroWave UDP handshake");
    if (receiver.sendError().length) fail(receiver.sendError());

    HttpResponse* reply = [[HttpResponse alloc] init];
    [reply populateWithData:task.body];
    if (![reply isStatusOk]) fail(reply.statusMessage ?: @"PyroWave UDP probe failed");
    unsigned long long expected = 0, sent = 0;
    double senderMs = 0;
    if (!parseUnsigned([reply getStringTag:@"expected"], expected) || expected != result.expected ||
        !parseUnsigned([reply getStringTag:@"sent"], sent) || sent > expected ||
        !parseDouble([reply getStringTag:@"elapsedMs"], senderMs)) {
        fail(@"Invalid PyroWave UDP probe result");
    }
    result.sent = uint32_t(sent);
    result.senderMs = senderMs;
    // Optional host send diagnostics; older hosts omit them.
    unsigned long long retries = 0;
    long long sendError = 0;
    if (parseUnsigned([reply getStringTag:@"sendRetries"], retries)) result.hostSendRetries = uint32_t(retries);
    if (parseInt([reply getStringTag:@"lastSendError"], sendError)) result.hostLastSendError = int(sendError);

    if (receiver.missingTimestamp) {
        fail(@"PyroWave UDP packets arrived without valid kernel timestamps; calibration cannot grade delivery timing");
    }
    // Burst-v1 uses this exact wire charge for its 1 ms groups. Keep the
    // final group's holes visible even when its last packet arrived.
    const int burstWireBytes = packetSize + 48 + 8 + (remote.address.ss_family == AF_INET6 ? 40 : 20) + 38;
    const uint32_t burstGroupPackets = uint32_t(std::max(1, paceKbps / 8 / burstWireBytes));
    PyroWaveLink::summarize(result, receiver.arrivals, burstFps, burstGroupPackets);
    if (!receiver.readDelays.empty()) {
        std::sort(receiver.readDelays.begin(), receiver.readDelays.end());
        result.receiverReadDelayP99Ms = receiver.readDelays[(receiver.readDelays.size() - 1) * 99 / 100];
    }
    return result;
}
