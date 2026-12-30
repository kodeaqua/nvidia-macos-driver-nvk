#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

enum { VALUES = 256, FORMS = 8 };

static NSString *const SOURCE = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"template <typename T> void forms(T value, float y, device float *out) {\n"
"  out[0] = float(value) + 0.1f;\n"
"  out[1] = 0.3f - float(value);\n"
"  out[2] = float(value) < 0.25f ? 1.0f : 0.0f;\n"
"  out[3] = float(value) + y;\n"
"}\n"
"kernel void convert(device const uchar *bytes [[buffer(0)]], device const ushort *shorts [[buffer(1)]],\n"
"    device float *out [[buffer(2)]], constant float &y [[buffer(3)]], uint i [[thread_position_in_grid]]) {\n"
"  forms(bytes[i], y, out + i * 8);\n"
"  forms(shorts[i], y, out + i * 8 + 4);\n"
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
        [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"convert"] error:&error];
    if (!pipeline) fprintf(stderr, "%s\n", error.description.UTF8String);
    require(pipeline != nil, "create pipeline");

    id<MTLBuffer> bytes = [device newBufferWithLength:VALUES options:MTLResourceStorageModeShared];
    id<MTLBuffer> shorts = [device newBufferWithLength:VALUES * 2 options:MTLResourceStorageModeShared];
    id<MTLBuffer> output = [device newBufferWithLength:VALUES * FORMS * 4 options:MTLResourceStorageModeShared];
    for (int i = 0; i < VALUES; i++) {
        ((uint8_t *)bytes.contents)[i] = i;
        ((uint16_t *)shorts.contents)[i] = i;
    }
    const float y = 0.125f;
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
    id<MTLComputeCommandEncoder> compute = [commands computeCommandEncoder];
    [compute setComputePipelineState:pipeline];
    [compute setBuffer:bytes offset:0 atIndex:0];
    [compute setBuffer:shorts offset:0 atIndex:1];
    [compute setBuffer:output offset:0 atIndex:2];
    [compute setBytes:&y length:sizeof y atIndex:3];
    [compute dispatchThreads:MTLSizeMake(VALUES, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
    [compute endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    require(commands.status == MTLCommandBufferStatusCompleted, "command buffer completed");

    static const char *const names[4] = { "x + 0.1", "0.3 - x", "x < 0.25", "x + y" };
    const float *got = output.contents;
    int failures = 0;
    for (int form = 0; form < FORMS; form++) {
        int wrong = 0;
        for (int x = 0; x < VALUES; x++) {
            const float expected[4] = { x + 0.1f, 0.3f - x, x < 0.25f, x + y };
            wrong += !(fabsf(got[x * FORMS + form] - expected[form % 4]) <= 1e-4f);
        }
        printf("%-6s %-9s wrong %d of %d\n", form < 4 ? "uchar" : "ushort", names[form % 4], wrong, VALUES);
        failures += wrong;
    }
    return failures != 0;
} }
