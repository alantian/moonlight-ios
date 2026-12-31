// Based on DELOS-STREAM/DELOS-apple 6a5ad22dd8 and d741465926.
// Keep the classification independent of the live network for unit tests.
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

typedef enum {
    HostRouteUnknown, // no unambiguous route, use the previous VPN heuristic
    HostRouteAuto,    // normal interface, let common-c resolve the destination
    HostRouteLocal,
    HostRouteRemote
} HostRoute;

static inline HostRoute ClassifyHostRoute(const char* name, bool pointToPoint, unsigned mtu,
                                          const uint8_t* host, const uint8_t* local,
                                          const uint8_t* mask, size_t size) {
    static const uint8_t nat64[12] = {0, 0x64, 0xff, 0x9b};
    if (size == 16 && !memcmp(host, nat64, sizeof(nat64))) return HostRouteRemote;
    if (!name || !local || (size != 4 && size != 16)) return HostRouteUnknown;

    // A 1492-byte PPPoE link still fits a full-size video packet.
    if (pointToPoint || (mtu && mtu < 1492)) return HostRouteRemote;
    static const char* const tunnels[] = {"utun", "ipsec", "ppp", "tun", "tap", "feth", "zt", "pdp_ip"};
    for (size_t i = 0; i < sizeof(tunnels) / sizeof(tunnels[0]); ++i) {
        if (strncmp(name, tunnels[i], strlen(tunnels[i])) == 0) return HostRouteRemote;
    }

    if (!mask || !mask[0]) return HostRouteAuto;
    for (size_t i = 0; i < size; ++i) {
        if ((host[i] ^ local[i]) & mask[i]) return HostRouteAuto;
    }
    return HostRouteLocal;
}

static inline int HostRoutePacketSize(HostRoute route) {
    return route == HostRouteRemote ? 1024 : 1392;
}

// Calibration bypasses common-c's STREAM_CFG_AUTO. Apply its public-address
// caps here as well. A direct LAN or a known tunnel takes precedence.
static inline int HostRouteProbeSize(HostRoute route, const uint8_t* host, size_t size) {
    if (route != HostRouteAuto) return HostRoutePacketSize(route);
    if (size == 4) {
        bool local = host[0] == 10 || (host[0] == 172 && (host[1] & 0xf0) == 16) ||
                     (host[0] == 192 && host[1] == 168) || (host[0] == 169 && host[1] == 254);
        return local ? 1392 : 1024;
    }
    if (size == 16) {
        static const uint8_t nat64[12] = {0, 0x64, 0xff, 0x9b};
        if (!memcmp(host, nat64, sizeof(nat64))) return 1024;
        bool local = (host[0] == 0xfe && (host[1] & 0x80)) || (host[0] & 0xfe) == 0xfc;
        return local ? 1392 : 1184;
    }
    return 1392;
}
