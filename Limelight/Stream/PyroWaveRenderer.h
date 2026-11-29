#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>

#include <Limelight.h>

@interface PyroWaveRenderer : NSObject

- (instancetype)initWithWidth:(int)width height:(int)height holdLastFrame:(BOOL)holdLastFrame;
- (BOOL)matchesWidth:(int)width height:(int)height;
// Returns YES for unrecovered loss. The caller owns any returned sample.
- (BOOL)submitDecodeUnit:(PDECODE_UNIT)decodeUnit sampleBuffer:(CMSampleBufferRef*)sample;

@end
