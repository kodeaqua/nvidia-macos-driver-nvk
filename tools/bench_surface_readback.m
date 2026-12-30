#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOSurface/IOSurface.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <sys/resource.h>
#include <time.h>
@interface NSObject (NVMTLProbe)
- (instancetype)initWithAcceleratorPort:(mach_port_t)port;
@end
static double cpuSeconds(void) {
    struct rusage u; getrusage(RUSAGE_SELF, &u);
    return u.ru_utime.tv_sec + u.ru_stime.tv_sec + (u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6;
}
int main(int argc, char **argv) { @autoreleasepool {
    if (argc < 2 || !dlopen(argv[1], RTLD_NOW | RTLD_LOCAL)) { fprintf(stderr, "usage: %s plugin [frames width height surfaces]\n%s\n", argv[0], dlerror() ?: ""); return 2; }
    const unsigned frames = argc > 2 ? atoi(argv[2]) : 120, width = argc > 3 ? atoi(argv[3]) : 1280;
    const unsigned height = argc > 4 ? atoi(argv[4]) : 800, count = argc > 5 ? atoi(argv[5]) : 3;
    const BOOL exact = argc > 6;
    if (!frames || !width || !height || !count || count > 64) return 2;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVAccel"));
    id<MTLDevice> device = (id)[[NSClassFromString(@"NVMTLDevice") alloc] initWithAcceleratorPort:service];
    if (!device) { fprintf(stderr, "no device\n"); return 2; }
    id<MTLCommandQueue> queue = [device newCommandQueue];
    NSMutableArray *surfaces = [NSMutableArray new], *textures = [NSMutableArray new];
    MTLTextureDescriptor *description = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO];
    description.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    const size_t row = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, width * 4);
    for (unsigned i = 0; i < count; i++) {
        NSMutableDictionary *properties = [@{ (id)kIOSurfaceWidth: @(width), (id)kIOSurfaceHeight: @(height),
            (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @(row), (id)kIOSurfacePixelFormat: @((unsigned)'BGRA') } mutableCopy];
        if (exact) properties[(id)kIOSurfaceAllocSize] = @(IOSurfaceAlignProperty(kIOSurfaceAllocSize, row * height));
        IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
        id<MTLTexture> texture = surface ? [device newTextureWithDescriptor:description iosurface:surface plane:0] : nil;
        if (!texture) { fprintf(stderr, "no surface texture\n"); return 2; }
        [surfaces addObject:(__bridge_transfer id)surface]; [textures addObject:texture];
    }
    dispatch_semaphore_t slots = dispatch_semaphore_create(3);
    __block _Atomic unsigned errors = 0;
    unsigned char expected[64];
    double begin = 0, cpu = 0;
    const unsigned warm = 2 * count;
    for (unsigned frame = 0; frame < frames + warm; frame++) { @autoreleasepool {
        if (frame == warm) { begin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; cpu = cpuSeconds(); }
        dispatch_semaphore_wait(slots, DISPATCH_TIME_FOREVER);
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = textures[frame % count];
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        expected[frame % count] = (unsigned char)(frame * 7 + 1);
        pass.colorAttachments[0].clearColor = MTLClearColorMake(expected[frame % count] / 255.0, 0, 1, 1);
        id<MTLCommandBuffer> command = [queue commandBuffer];
        [[command renderCommandEncoderWithDescriptor:pass] endEncoding];
        [command addCompletedHandler:^(id<MTLCommandBuffer> done) { if (done.status != MTLCommandBufferStatusCompleted) errors++; dispatch_semaphore_signal(slots); }];
        [command commit];
    } }
    for (unsigned i = 0; i < 3; i++) dispatch_semaphore_wait(slots, DISPATCH_TIME_FOREVER);
    for (unsigned i = 0; i < 3; i++) dispatch_semaphore_signal(slots);
    const double wall = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9 - begin;
    cpu = cpuSeconds() - cpu;
    unsigned bad = 0;
    for (unsigned i = 0; i < count; i++) {
        IOSurfaceRef surface = (__bridge IOSurfaceRef)surfaces[i];
        IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
        const unsigned char *base = IOSurfaceGetBaseAddress(surface);
        for (unsigned y = 0; y < height; y++) for (unsigned x = 0; x < width; x++) {
            const unsigned char *pixel = base + y * IOSurfaceGetBytesPerRow(surface) + x * 4;
            if (pixel[0] != 255 || pixel[1] || pixel[2] != expected[i] || pixel[3] != 255) bad++;
        }
        IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
    }
    printf("%ux%u row %zu alloc %zu surfaces %u frames %u: %.3f ms/frame, %.3f cpu ms/frame, errors %u, bad pixels %u\n",
           width, height, row, IOSurfaceGetAllocSize((__bridge IOSurfaceRef)surfaces[0]), count, frames, wall * 1000 / frames, cpu * 1000 / frames, (unsigned)errors, bad);
    return errors || bad ? 1 : 0;
} }
