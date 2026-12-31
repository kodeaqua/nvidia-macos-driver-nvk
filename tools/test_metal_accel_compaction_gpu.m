#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <Metal/Metal.h>
#import <objc/message.h>
#include <assert.h>
#include <dlfcn.h>
#include <stdio.h>

static void completed(id<MTLCommandBuffer> command)
{
    [command commit];
    [command waitUntilCompleted];
    if (command.status != MTLCommandBufferStatusCompleted) {
        fprintf(stderr, "command failed: %s\n", command.error.localizedDescription.UTF8String ?: "unknown");
        exit(1);
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 3 && argc != 4) {
            fprintf(stderr, "usage: %s NVMTLDriver NVK_LIBRARY [legacy]\n", argv[0]);
            return 2;
        }
        const BOOL legacy = argc == 4 && !strcmp(argv[3], "legacy");
        setenv("NVMTL_PROCESS_ENV", "1", 1);
        setenv("NVMTL_ICD_LIB", argv[2], 1);
        assert(dlopen(argv[1], RTLD_NOW | RTLD_LOCAL));
        io_service_t accel = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVAccel"));
        assert(accel);
        id<MTLDevice> device = ((id (*)(id, SEL, mach_port_t))objc_msgSend)(
            [NSClassFromString(@"NVMTLDevice") alloc], NSSelectorFromString(@"initWithAcceleratorPort:"), accel);
        IOObjectRelease(accel);
        assert(device && device.supportsRaytracing);

        const float triangle[] = {0, 0, 0, 1, 0, 0, 0, 1, 0};
        id<MTLBuffer> vertices = [device newBufferWithBytes:triangle length:sizeof triangle options:MTLResourceStorageModeShared];
        MTLAccelerationStructureTriangleGeometryDescriptor *geometry = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
        geometry.vertexBuffer = vertices;
        geometry.vertexStride = 12;
        geometry.triangleCount = 1;
        MTLPrimitiveAccelerationStructureDescriptor *descriptor = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
        descriptor.geometryDescriptors = @[geometry];
        MTLAccelerationStructureSizes sizes = [device accelerationStructureSizesWithDescriptor:descriptor];
        assert(sizes.accelerationStructureSize && sizes.buildScratchBufferSize);
        id<MTLAccelerationStructure> original = [device newAccelerationStructureWithSize:sizes.accelerationStructureSize + 65536];
        id<MTLBuffer> scratch = [device newBufferWithLength:sizes.buildScratchBufferSize options:MTLResourceStorageModePrivate];
        id<MTLBuffer> queried = [device newBufferWithLength:40 options:MTLResourceStorageModeShared];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        assert(original && scratch && queried && queue);
        memset(queried.contents, 0xa5, queried.length);

        id<MTLCommandBuffer> command = [queue commandBuffer];
        id<MTLAccelerationStructureCommandEncoder> build = [command accelerationStructureCommandEncoder];
        [build buildAccelerationStructure:original descriptor:descriptor scratchBuffer:scratch scratchBufferOffset:0];
        [build writeCompactedAccelerationStructureSize:original toBuffer:queried offset:4];
        [build writeCompactedAccelerationStructureSize:original toBuffer:queried offset:12 sizeDataType:MTLDataTypeULong];
        [build writeCompactedAccelerationStructureSize:original toBuffer:queried offset:24 sizeDataType:MTLDataTypeULong];
        [build endEncoding];
        completed(command);
        const uint32_t *result = queried.contents;
        const uint32_t compacted = result[1];
        const uint64_t wide = ((uint64_t)result[7] << 32) | result[6];
        printf("allocated=%lu compacted=%u wide=%llu\n", (unsigned long)original.size, compacted, (unsigned long long)wide);
        assert(compacted && compacted == wide && result[3] == compacted && result[4] == 0);
        assert(result[0] == 0xa5a5a5a5 && result[2] == 0xa5a5a5a5 && result[5] == 0xa5a5a5a5 && result[8] == 0xa5a5a5a5);
        assert(legacy ? compacted == original.size : compacted <= sizes.accelerationStructureSize);

        id<MTLAccelerationStructure> compact = [device newAccelerationStructureWithSize:compacted];
        assert(compact);
        printf("destination=%lu bytes\n", (unsigned long)compact.size);
        command = [queue commandBuffer];
        build = [command accelerationStructureCommandEncoder];
        [build copyAndCompactAccelerationStructure:original toAccelerationStructure:compact];
        [build writeCompactedAccelerationStructureSize:compact toBuffer:queried offset:8];
        [build endEncoding];
        completed(command);
        assert(result[2] == compact.size || result[2] == compacted);

        NSString *shader = @"#include <metal_stdlib>\n#include <metal_raytracing>\n"
            "using namespace metal; using namespace metal::raytracing;\n"
            "kernel void trace(primitive_acceleration_structure structure [[buffer(0)]], "
            "device float *out [[buffer(1)]], uint i [[thread_position_in_grid]]) {\n"
            "    ray r; r.origin = float3(i ? 2.0f : 0.25f, 0.25f, 1); r.direction = float3(0, 0, -1);\n"
            "    r.min_distance = 0; r.max_distance = 10;\n"
            "    intersector<triangle_data> query; auto hit = query.intersect(r, structure);\n"
            "    out[i] = hit.type == intersection_type::triangle ? hit.distance : -1.0f;\n}\n";
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:shader options:nil error:&error];
        id<MTLComputePipelineState> pipeline = library ? [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"trace"] error:&error] : nil;
        if (!pipeline) fprintf(stderr, "%s\n", error.localizedDescription.UTF8String ?: "pipeline unavailable");
        assert(pipeline);
        id<MTLBuffer> hits = [device newBufferWithLength:sizeof(float) * 2 options:MTLResourceStorageModeShared];
        assert(hits);
        for (id<MTLAccelerationStructure> structure in @[original, compact]) {
            command = [queue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
            [encoder setComputePipelineState:pipeline];
            [encoder setAccelerationStructure:structure atBufferIndex:0];
            [encoder setBuffer:hits offset:0 atIndex:1];
            [encoder dispatchThreads:MTLSizeMake(2, 1, 1) threadsPerThreadgroup:MTLSizeMake(2, 1, 1)];
            [encoder endEncoding];
            completed(command);
            const float *distances = hits.contents;
            printf("hit=%g miss=%g\n", distances[0], distances[1]);
            assert(distances[0] == 1.0f && distances[1] == -1.0f);
        }
        puts("PASS: compaction size queries and ray hits");
    }
    return 0;
}
