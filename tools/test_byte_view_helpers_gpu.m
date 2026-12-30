#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { THREADS = 1024, INPUT = 16, RESULTS = 8 };

static NSString *const SOURCE = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"#define HELPER __attribute__((noinline)) uint\n"
"struct Bytes { uchar b[8]; };\n"
"struct Words { uint a, b, c; };\n"
"struct Mixed { uint a; float f; uchar b[4]; };\n"
"HELPER float_at_4(thread Bytes *r) { r->b[0] = 0; return as_type<uint>(*(thread float *)((thread uchar *)r + 4)); }\n"
"HELPER uint_at_4(thread Bytes *r) { return *(thread uint *)((thread uchar *)r + 4); }\n"
"HELPER ushort_at_6(thread Bytes *r) { return *(thread ushort *)((thread uchar *)r + 6); }\n"
"HELPER words_byte(const thread Words *w, uint i) { return ((const thread uchar *)w)[i]; }\n"
"HELPER words_byte_5(const thread Words *w) { return ((const thread uchar *)w)[5]; }\n"
"HELPER mixed_byte(const thread Mixed *m, uint i) { return ((const thread uchar *)m)[i]; }\n"
"HELPER vector_byte(const thread float3 *v, uint i) { return ((const thread uchar *)v)[i]; }\n"
"kernel void views(device const uchar *in [[buffer(0)]], device uint *out [[buffer(1)]], uint t [[thread_position_in_grid]]) {\n"
"  device const uchar *p = in + t * 16;\n"
"  device const uint *q = (device const uint *)p;\n"
"  device uint *o = out + t * 8;\n"
"  Bytes r[2];\n"
"  for (int i = 0; i < 8; i++) { r[0].b[i] = p[i]; r[1].b[i] = p[i + 8]; }\n"
"  Words w = { q[0], q[1], q[2] };\n"
"  Mixed m = { q[0], as_type<float>(q[1]), { p[8], p[9], p[10], p[11] } };\n"
"  float3 v = float3(as_type<float>(q[0]), as_type<float>(q[1]), as_type<float>(q[2]));\n"
"  o[0] = float_at_4(&r[0]); o[1] = uint_at_4(&r[1]); o[2] = ushort_at_6(&r[t & 1]);\n"
"  o[3] = words_byte(&w, t % 12); o[4] = words_byte_5(&w); o[5] = mixed_byte(&m, t % 12);\n"
"  o[6] = vector_byte(&v, t % 12); o[7] = r[0].b[0];\n"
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
    require(library != nil, "compile shader");
    id<MTLComputePipelineState> pipeline =
        [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"views"] error:&error];
    require(pipeline != nil, "create pipeline");

    id<MTLBuffer> input = [device newBufferWithLength:THREADS * INPUT options:MTLResourceStorageModeShared];
    id<MTLBuffer> output = [device newBufferWithLength:THREADS * RESULTS * 4 options:MTLResourceStorageModeShared];
    uint8_t *bytes = input.contents;
    for (int i = 0; i < THREADS * INPUT; i++) bytes[i] = (uint8_t)((i * 37 + i / 256) % 120 + 1);
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
    id<MTLComputeCommandEncoder> compute = [commands computeCommandEncoder];
    [compute setComputePipelineState:pipeline];
    [compute setBuffer:input offset:0 atIndex:0];
    [compute setBuffer:output offset:0 atIndex:1];
    [compute dispatchThreads:MTLSizeMake(THREADS, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [compute endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    require(commands.status == MTLCommandBufferStatusCompleted, "command buffer completed");

    static const char *const names[RESULTS] = { "float at 4", "uint at 4", "ushort at 6", "struct byte", "struct byte 5",
                                                "mixed struct byte", "vector byte", "stored byte" };
    const uint32_t *got = output.contents;
    int wrong[RESULTS] = {0}, failures = 0;
    for (int t = 0; t < THREADS; t++) {
        const uint8_t *p = bytes + t * INPUT;
        uint32_t first, second;
        uint16_t half;
        memcpy(&first, p + 4, 4);
        memcpy(&second, p + 12, 4);
        memcpy(&half, p + (t & 1) * 8 + 6, 2);
        const uint32_t want[RESULTS] = { first, second, half, p[t % 12], p[5], p[t % 12], p[t % 12], 0 };
        for (int k = 0; k < RESULTS; k++) wrong[k] += got[t * RESULTS + k] != want[k];
    }
    for (int k = 0; k < RESULTS; k++) {
        printf("%s: wrong %d of %d\n", names[k], wrong[k], THREADS);
        failures += wrong[k] != 0;
    }
    printf("%s: %d failures\n", failures ? "FAIL" : "PASS", failures);
    return failures != 0;
} }
