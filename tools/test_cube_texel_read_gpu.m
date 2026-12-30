// Private GPU regression for texel reads of cube and cube-array textures at every mip level.
// clang -fobjc-arc -O2 tools/test_cube_texel_read_gpu.m -o cube-texel-read \
//   -framework Foundation -framework Metal -framework IOKit
// cube-texel-read /absolute/path/NVMTLDriver
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { SIZE = 8, LEVELS = 4, CUBES = 2 };

static NSString *const SOURCE = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct Args { uint level; uint side; };\n"
"template <typename T> uint slot(T p, constant Args &a) { return (p.z * a.side + p.y) * a.side + p.x; }\n"
"kernel void cube_float(texturecube<float, access::read> t [[texture(0)]], device float4 *o [[buffer(0)]],\n"
"    constant Args &a [[buffer(1)]], uint3 p [[thread_position_in_grid]]) { o[slot(p, a)] = t.read(p.xy, p.z, a.level); }\n"
"kernel void cube_uint(texturecube<uint, access::read> t [[texture(0)]], device float4 *o [[buffer(0)]],\n"
"    constant Args &a [[buffer(1)]], uint3 p [[thread_position_in_grid]]) { o[slot(p, a)] = float4(t.read(p.xy, p.z, a.level)); }\n"
"kernel void array_float(texturecube_array<float, access::read> t [[texture(0)]], device float4 *o [[buffer(0)]],\n"
"    constant Args &a [[buffer(1)]], uint3 p [[thread_position_in_grid]]) { o[slot(p, a)] = t.read(p.xy, p.z % 6, p.z / 6, a.level); }\n"
"kernel void array_uint(texturecube_array<uint, access::read> t [[texture(0)]], device float4 *o [[buffer(0)]],\n"
"    constant Args &a [[buffer(1)]], uint3 p [[thread_position_in_grid]]) { o[slot(p, a)] = float4(t.read(p.xy, p.z % 6, p.z / 6, a.level)); }\n";

static void require(BOOL ok, const char *message) {
    if (!ok) { fprintf(stderr, "FAIL: %s\n", message); exit(2); }
}

static uint8_t channel(NSUInteger x, NSUInteger y, NSUInteger slice, NSUInteger level, int component) {
    const NSUInteger values[4] = { x * 16 + y, slice * 16 + level, 200 - x * 8 - y, 255 };
    return (uint8_t)values[component];
}

static void finish(id<MTLCommandBuffer> commands) {
    [commands commit];
    [commands waitUntilCompleted];
    require(commands.status == MTLCommandBufferStatusCompleted, "command buffer completed");
}

int main(int argc, char **argv) { @autoreleasepool {
    require(argc == 2, "driver path required");
    setenv("NVMTL_PROCESS_ENV", "1", 1);
    require(dlopen(argv[1], RTLD_NOW | RTLD_LOCAL) != NULL, "load private driver");
    io_service_t accel = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVAccel"));
    require(accel != MACH_PORT_NULL, "find accelerator");
    id<MTLDevice> device = ((id (*)(id, SEL, mach_port_t))objc_msgSend)(
        [NSClassFromString(@"NVMTLDevice") alloc], NSSelectorFromString(@"initWithAcceleratorPort:"), accel);
    IOObjectRelease(accel);
    require(device != nil, "create private device");
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:SOURCE options:nil error:&error];
    require(library != nil, "compile shaders");
    id<MTLCommandQueue> queue = [device newCommandQueue];

    const struct { MTLPixelFormat format; const char *name; NSUInteger bytes; } formats[] = {
        { MTLPixelFormatRGBA8Unorm, "float", 4 },
        { MTLPixelFormatRGBA32Float, "float", 16 },
        { MTLPixelFormatRGBA8Uint, "uint", 4 },
    };
    int failures = 0;
    for (int cubes = 1; cubes <= CUBES; cubes++) for (int f = 0; f < 3; f++) {
        MTLTextureDescriptor *td = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:formats[f].format
                                                                                        size:SIZE mipmapped:YES];
        if (cubes > 1) { td.textureType = MTLTextureTypeCubeArray; td.arrayLength = cubes; }
        td.usage = MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModePrivate;
        id<MTLTexture> texture = [device newTextureWithDescriptor:td];
        require(texture && texture.mipmapLevelCount == LEVELS, "create cube texture");
        NSString *name = [NSString stringWithFormat:@"%s_%s", cubes > 1 ? "array" : "cube", formats[f].name];
        id<MTLComputePipelineState> pipeline =
            [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
        if (!pipeline) { printf("FAIL %s: no pipeline\n", name.UTF8String); failures++; continue; }

        const NSUInteger slices = 6 * cubes;
        for (uint32_t level = 0; level < LEVELS; level++) {
            const uint32_t side = SIZE >> level;
            const NSUInteger row = side * formats[f].bytes, image = row * side, texels = side * side * slices;
            id<MTLBuffer> upload = [device newBufferWithLength:image * slices options:MTLResourceStorageModeShared];
            id<MTLBuffer> output = [device newBufferWithLength:texels * 16 options:MTLResourceStorageModeShared];
            memset(output.contents, 0xAB, output.length);
            for (NSUInteger i = 0; i < texels * 4; i++) {
                const NSUInteger t = i / 4;
                const uint8_t value = channel(t % side, t / side % side, t / side / side, level, i % 4);
                if (formats[f].bytes == 16) ((float *)upload.contents)[i] = value;
                else ((uint8_t *)upload.contents)[i] = value;
            }
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
            for (NSUInteger slice = 0; slice < slices; slice++)
                [blit copyFromBuffer:upload sourceOffset:slice * image sourceBytesPerRow:row sourceBytesPerImage:image
                          sourceSize:MTLSizeMake(side, side, 1) toTexture:texture destinationSlice:slice
                    destinationLevel:level destinationOrigin:MTLOriginMake(0, 0, 0)];
            [blit endEncoding];
            id<MTLComputeCommandEncoder> compute = [commands computeCommandEncoder];
            const uint32_t args[2] = { level, side };
            [compute setComputePipelineState:pipeline];
            [compute setTexture:texture atIndex:0];
            [compute setBuffer:output offset:0 atIndex:0];
            [compute setBytes:args length:sizeof args atIndex:1];
            [compute dispatchThreadgroups:MTLSizeMake(side, side, slices) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
            [compute endEncoding];
            finish(commands);

            NSUInteger wrong = 0;
            const float *got = output.contents;
            for (NSUInteger i = 0; i < texels * 4; i++) {
                const NSUInteger t = i / 4;
                const float value = channel(t % side, t / side % side, t / side / side, level, i % 4);
                const float want = formats[f].format == MTLPixelFormatRGBA8Unorm ? value / 255.0f : value;
                if (!(got[i] - want < 1e-5f && want - got[i] < 1e-5f)) wrong++;
            }
            printf("%s %s format %lu level %u: %lu of %lu values wrong\n", wrong ? "FAIL" : "ok", name.UTF8String,
                   (unsigned long)formats[f].format, level, (unsigned long)wrong, (unsigned long)(texels * 4));
            failures += wrong != 0;
        }
    }
    printf("%s\n", failures ? "FAILED" : "PASS");
    return failures != 0;
}}
