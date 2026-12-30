// Private GPU regression: a texture bound before the process creates its first pipeline still reaches the shader.
// clang -fobjc-arc -O2 tools/test_first_pipeline_bindings_gpu.m -o first-pipeline \
//   -framework Foundation -framework Metal -framework IOKit
// first-pipeline /absolute/path/NVMTLDriver compute|render
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static NSString *const SOURCE = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"kernel void copy(texture2d<float> t [[texture(0)]], device float4 *o [[buffer(0)]]) { *o = t.read(uint2(1, 1)); }\n"
"vertex float4 cover(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }\n"
"fragment float4 show(texture2d<float> t [[texture(0)]]) { return t.read(uint2(1, 1)); }\n";

static void require(BOOL ok, const char *message) {
    if (!ok) { fprintf(stderr, "FAIL: %s\n", message); exit(2); }
}

int main(int argc, char **argv) { @autoreleasepool {
    require(argc == 3, "driver path and compute|render required");
    const BOOL render = !strcmp(argv[2], "render");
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

    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float
                                                                                  width:4 height:4 mipmapped:NO];
    td.storageMode = MTLStorageModePrivate;
    td.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> source = [device newTextureWithDescriptor:td];
    td.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> target = [device newTextureWithDescriptor:td];
    id<MTLBuffer> upload = [device newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLBuffer> output = [device newBufferWithLength:256 options:MTLResourceStorageModeShared];
    for (int i = 0; i < 64; i++) ((float *)upload.contents)[i] = 42;

    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit copyFromBuffer:upload sourceOffset:0 sourceBytesPerRow:64 sourceBytesPerImage:256
              sourceSize:MTLSizeMake(4, 4, 1) toTexture:source destinationSlice:0 destinationLevel:0
       destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    if (render) {
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = target;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> encoder = [commands renderCommandEncoderWithDescriptor:pass];
        [encoder setFragmentTexture:source atIndex:0];
        MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
        pd.vertexFunction = [library newFunctionWithName:@"cover"];
        pd.fragmentFunction = [library newFunctionWithName:@"show"];
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
        id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:pd error:&error];
        require(pipeline != nil, "create render pipeline");
        [encoder setRenderPipelineState:pipeline];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [encoder endEncoding];
        blit = [commands blitCommandEncoder];
        [blit copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake(4, 4, 1) toBuffer:output destinationOffset:0
       destinationBytesPerRow:64 destinationBytesPerImage:256];
        [blit endEncoding];
    } else {
        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
        [encoder setTexture:source atIndex:0];
        [encoder setBuffer:output offset:0 atIndex:0];
        id<MTLComputePipelineState> pipeline =
            [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"copy"] error:&error];
        require(pipeline != nil, "create compute pipeline");
        [encoder setComputePipelineState:pipeline];
        [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
        [encoder endEncoding];
    }
    [commands commit];
    [commands waitUntilCompleted];
    require(commands.status == MTLCommandBufferStatusCompleted, "command buffer completed");
    const float value = *(const float *)output.contents;
    printf("%s: shader read %g, expected 42\n", argv[2], value);
    require(value == 42, "the texture bound before the first pipeline is lost");
    puts("PASS");
    return 0;
}}
