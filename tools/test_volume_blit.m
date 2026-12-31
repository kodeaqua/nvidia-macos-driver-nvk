// GPU readback for chained buffer/volume copies, padded planes and nonzero mip/Z offsets.
// Usage: test_volume_blit /absolute/path/NVMTLDriver (never installs the driver).
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>

static void require(BOOL ok, const char *what) {
    if (!ok) { fprintf(stderr, "FAIL: %s\n", what); exit(1); }
}
int main(int argc, char **argv) { @autoreleasepool {
    require(argc == 2, "plugin path required");
    require(dlopen(argv[1], RTLD_NOW | RTLD_LOCAL) != NULL, "load plugin");
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVAccel"));
    require(service != MACH_PORT_NULL, "find accelerator");
    id<MTLDevice> device = ((id (*)(id, SEL, mach_port_t))objc_msgSend)(
        [NSClassFromString(@"NVMTLDevice") alloc], NSSelectorFromString(@"initWithAcceleratorPort:"), service);
    IOObjectRelease(service);
    require(device != nil, "create device");
    id<MTLCommandQueue> queue = [device newCommandQueue];
    MTLTextureDescriptor *desc = [MTLTextureDescriptor new];
    desc.textureType = MTLTextureType3D; desc.pixelFormat = MTLPixelFormatRGBA8Unorm;
    desc.width = 16; desc.height = 16; desc.depth = 40; desc.mipmapLevelCount = 2;
    desc.usage = MTLTextureUsageShaderRead; desc.storageMode = MTLStorageModeManaged;
    id<MTLTexture> texture = [device newTextureWithDescriptor:desc];
    require(texture != nil, "create volume");
    const NSUInteger row = 256, offset = 256, bytes = offset + row * 8 * 17;
    id<MTLBuffer> input = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
    id<MTLBuffer> output = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
    require(input && output, "create padded buffers");
    NSMutableData *cpu = [NSMutableData dataWithLength:bytes];
    for (unsigned frame = 0; frame < 24; frame++) { @autoreleasepool {
        const NSUInteger level = frame % 2, width = 5, height = 3, depth = frame < 16 ? 2 : 17;
        const NSUInteger plane = frame < 8 ? row * 8 : row * height + 4;
        const NSUInteger readPlane = frame < 8 ? plane : row * (height - 1) + width * 4 + 4;
        unsigned char *source = input.contents;
        memset(source, 0x5a, bytes);
        for (NSUInteger z = 0; z < depth; z++) for (NSUInteger y = 0; y < height; y++)
            for (NSUInteger x = 0; x < width * 4; x++)
                source[offset + z * plane + y * row + x] = (unsigned char)(frame * 19 + z * 73 + y * 11 + x);
        id<MTLCommandBuffer> command = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
        [blit fillBuffer:output range:NSMakeRange(0, bytes) value:0xa5];
        [blit copyFromBuffer:input sourceOffset:offset sourceBytesPerRow:row sourceBytesPerImage:plane
                 sourceSize:MTLSizeMake(width, height, depth) toTexture:texture destinationSlice:0
           destinationLevel:level destinationOrigin:MTLOriginMake(1, 2, 1)];
        [blit copyFromTexture:texture sourceSlice:0 sourceLevel:level sourceOrigin:MTLOriginMake(1, 2, 1)
                  sourceSize:MTLSizeMake(width, height, depth) toBuffer:output destinationOffset:offset
      destinationBytesPerRow:row destinationBytesPerImage:readPlane];
        [blit endEncoding]; [command commit]; [command waitUntilCompleted];
        require(command.status == MTLCommandBufferStatusCompleted, "complete chained volume copies");
        const unsigned char *result = output.contents;
        memset(cpu.mutableBytes, 0xa5, bytes);
        [texture getBytes:(uint8_t *)cpu.mutableBytes + offset bytesPerRow:row bytesPerImage:readPlane
            fromRegion:MTLRegionMake3D(1, 2, 1, width, height, depth) mipmapLevel:level slice:0];
        const unsigned char *readback = cpu.bytes;
        for (NSUInteger i = 0; i < bytes; i++) {
            unsigned char expected = 0xa5;
            if (i >= offset) {
                const NSUInteger z = (i - offset) / readPlane, inPlane = (i - offset) % readPlane;
                if (z < depth && inPlane / row < height && inPlane % row < width * 4)
                    expected = source[offset + z * plane + inPlane];
            }
            if (result[i] != expected)
                fprintf(stderr, "frame %u byte %lu: got %02x expected %02x\n", frame, (unsigned long)i, result[i], expected);
            require(result[i] == expected, "volume pixels and untouched buffer padding");
            require(readback[i] == expected, "CPU readback matches pixels and preserves padding");
        }
    }}
    memset(cpu.mutableBytes, 0xa5, bytes);
    [texture getBytes:cpu.mutableBytes bytesPerRow:row bytesPerImage:row
        fromRegion:MTLRegionMake3D(1, 1, 19, 1, 1, 2) mipmapLevel:1 slice:0];
    for (NSUInteger i = 0; i < bytes; ++i)
        require(((const uint8_t *)cpu.bytes)[i] == 0xa5, "a region crossing the mip depth leaves all CPU bytes untouched");
    puts("PASS: 24 chained volume blits with whole-row and pixel-aligned plane strides");
    return 0;
}}
