#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>

#include <Limelight.h>

@interface PyroWaveRenderer : NSObject

// nil when no PyroWave decoder works on this device (native Metal, else Vulkan via MoltenVK).
- (instancetype)initWithWidth:(int)width height:(int)height holdLastFrame:(BOOL)holdLastFrame;
// VIDEO_FORMAT_PYROWAVE* this device can decode: all four with the native Metal decoder,
// only 8-bit 4:2:0 with the MoltenVK fallback.
- (int)supportedVideoFormats;
// Creates the decoder for the negotiated format and geometry. NO if unsupported.
- (BOOL)prepareForVideoFormat:(int)videoFormat width:(int)width height:(int)height;
// Static HDR metadata (big-endian mdcv / clli, as for the HEVC path) attached to HDR frames.
- (void)setHdrMetadataMastering:(NSData*)mastering contentLight:(NSData*)contentLight;
// Returns YES for unrecovered loss. The caller owns any returned sample.
- (BOOL)submitDecodeUnit:(PDECODE_UNIT)decodeUnit sampleBuffer:(CMSampleBufferRef*)sample;

@end
