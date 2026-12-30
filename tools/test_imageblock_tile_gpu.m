#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>

enum { TILE = 32, GROUP = 20, TILES = 3, SIDE = TILE * TILES };

static NSString *const SOURCE = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct Cell { half4 data; };\n"
"kernel void tile_copy(imageblock<Cell, imageblock_layout_explicit> block,\n"
"    ushort2 tid [[thread_position_in_threadgroup]], ushort2 group [[threadgroup_position_in_grid]],\n"
"    texture2d<half, access::write> out [[texture(0)]]) {\n"
"  ushort2 cell = ushort2(tid.x * 2, tid.y * 2) - 4;\n"
"  if (cell.x < 32 && cell.y < 32) {\n"
"    for (ushort y = 0; y < 2; y++) for (ushort x = 0; x < 2; x++) {\n"
"      ushort2 at = ushort2(cell.x | x, cell.y | y);\n"
"      block.data(at)->data = half4(half(group.x * 32 + at.x), half(group.y * 32 + at.y), 7, 1);\n"
"    }\n"
"  }\n"
"  threadgroup_barrier(mem_flags::mem_threadgroup_imageblock);\n"
"  if (tid.x == 0 && tid.y == 0)\n"
"    out.write(block.slice(block.data(ushort2(0))->data, ushort2(32)), group * 32);\n"
"}\n";

static void require(BOOL ok, const char *message) {
    if (!ok) { fprintf(stderr, "FAIL: %s\n", message); exit(2); }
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
    if (!library) fprintf(stderr, "%s\n", error.description.UTF8String);
    require(library != nil, "compile shader");
    id<MTLComputePipelineState> pipeline =
        [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"tile_copy"] error:&error];
    if (!pipeline) fprintf(stderr, "%s\n", error.description.UTF8String);
    require(pipeline != nil, "create pipeline");

    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                 width:SIDE height:SIDE mipmapped:NO];
    td.usage = MTLTextureUsageShaderWrite;
    td.storageMode = MTLStorageModePrivate;
    id<MTLTexture> texture = [device newTextureWithDescriptor:td];
    id<MTLBuffer> pixels = [device newBufferWithLength:SIDE * SIDE * 8 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
    id<MTLComputeCommandEncoder> compute = [commands computeCommandEncoder];
    [compute setComputePipelineState:pipeline];
    [compute setTexture:texture atIndex:0];
    [compute setImageblockWidth:TILE height:TILE];
    [compute dispatchThreadgroups:MTLSizeMake(TILES, TILES, 1) threadsPerThreadgroup:MTLSizeMake(GROUP, GROUP, 1)];
    [compute endEncoding];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(SIDE, SIDE, 1) toBuffer:pixels destinationOffset:0
   destinationBytesPerRow:SIDE * 8 destinationBytesPerImage:SIDE * SIDE * 8];
    [blit endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    require(commands.status == MTLCommandBufferStatusCompleted, "command buffer completed");

    const __fp16 *p = pixels.contents;
    int wrong = 0;
    for (int y = 0; y < SIDE; y++) for (int x = 0; x < SIDE; x++, p += 4)
        if (p[0] != x || p[1] != y || p[2] != 7 || p[3] != 1) {
            if (wrong++ < 5) printf("(%d,%d) got %g %g %g %g\n", x, y, (float)p[0], (float)p[1], (float)p[2], (float)p[3]);
        }
    printf("imageblock tile: %d pixels, wrong %d\n", SIDE * SIDE, wrong);
    return wrong != 0;
} }
