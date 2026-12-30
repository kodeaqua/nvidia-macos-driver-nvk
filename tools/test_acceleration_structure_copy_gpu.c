#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>
#define CK(x)                                                                                                               \
    do {                                                                                                                    \
        VkResult r_ = (x);                                                                                                  \
        if (r_) {                                                                                                           \
            printf("FAIL %s -> %d\n", #x, r_);                                                                              \
            return 1;                                                                                                       \
        }                                                                                                                   \
    } while (0)
static PFN_vkGetInstanceProcAddr gipa;
static VkInstance I;
static VkDevice D;
static VkPhysicalDevice P;
static PFN_vkGetDeviceProcAddr gdpa;
#define IP(n) PFN_##n n = (PFN_##n)gipa(I, #n)
#define DP(n) PFN_##n n = (PFN_##n)gdpa(D, #n)
typedef struct {
    VkBuffer b;
    VkDeviceMemory m;
    VkDeviceAddress a;
    void *p;
} Buf;
static Buf mk(VkDeviceSize s, VkBufferUsageFlags u) {
    DP(vkCreateBuffer);
    DP(vkGetBufferMemoryRequirements);
    DP(vkAllocateMemory);
    DP(vkBindBufferMemory);
    DP(vkMapMemory);
    DP(vkGetBufferDeviceAddress);
    IP(vkGetPhysicalDeviceMemoryProperties);
    Buf r = {0};
    VkBufferCreateInfo ci = {VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = s,
                             .usage = u | VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT};
    if (vkCreateBuffer(D, &ci, 0, &r.b))
        abort();
    VkMemoryRequirements q;
    vkGetBufferMemoryRequirements(D, r.b, &q);
    VkPhysicalDeviceMemoryProperties mp;
    vkGetPhysicalDeviceMemoryProperties(P, &mp);
    int t = -1;
    for (unsigned i = 0; i < mp.memoryTypeCount; i++)
        if ((q.memoryTypeBits >> i & 1) && (mp.memoryTypes[i].propertyFlags & 6) == 6) {
            t = i;
            break;
        }
    VkMemoryAllocateFlagsInfo f = {VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_FLAGS_INFO,
                                   .flags = VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT};
    VkMemoryAllocateInfo ai = {VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, &f, q.size, t};
    if (vkAllocateMemory(D, &ai, 0, &r.m) || vkBindBufferMemory(D, r.b, r.m, 0) ||
        vkMapMemory(D, r.m, 0, VK_WHOLE_SIZE, 0, &r.p))
        abort();
    memset(r.p, 0, s);
    VkBufferDeviceAddressInfo bi = {VK_STRUCTURE_TYPE_BUFFER_DEVICE_ADDRESS_INFO, .buffer = r.b};
    r.a = vkGetBufferDeviceAddress(D, &bi);
    return r;
}
int main(int c, char **v) {
    void *l = dlopen(v[1], RTLD_NOW);
    if (!l) {
        puts(dlerror());
        return 1;
    }
    gipa = (void *)dlsym(l, "vk_icdGetInstanceProcAddr");
    PFN_vkCreateInstance ci = (void *)gipa(0, "vkCreateInstance");
    VkApplicationInfo ap = {VK_STRUCTURE_TYPE_APPLICATION_INFO, .apiVersion = VK_API_VERSION_1_3};
    VkInstanceCreateInfo ii = {VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &ap};
    CK(ci(&ii, 0, &I));
    IP(vkEnumeratePhysicalDevices);
    IP(vkCreateDevice);
    gdpa = (void *)gipa(I, "vkGetDeviceProcAddr");
    uint32_t n = 1;
    vkEnumeratePhysicalDevices(I, &n, &P);
    if (!n)
        return 1;
    const char *ex[] = {"VK_KHR_acceleration_structure", "VK_KHR_deferred_host_operations"};
    float pr = 1;
    VkDeviceQueueCreateInfo qi = {VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueCount = 1, .pQueuePriorities = &pr};
    VkPhysicalDeviceAccelerationStructureFeaturesKHR af = {
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ACCELERATION_STRUCTURE_FEATURES_KHR, .accelerationStructure = 1};
    VkPhysicalDeviceVulkan12Features f2 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, &af,
                                           .bufferDeviceAddress = 1};
    VkDeviceCreateInfo di = {VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
                             &f2,
                             .queueCreateInfoCount = 1,
                             .pQueueCreateInfos = &qi,
                             .enabledExtensionCount = 2,
                             .ppEnabledExtensionNames = ex};
    CK(vkCreateDevice(P, &di, 0, &D));
    DP(vkGetDeviceQueue);
    DP(vkCreateCommandPool);
    DP(vkAllocateCommandBuffers);
    DP(vkBeginCommandBuffer);
    DP(vkEndCommandBuffer);
    DP(vkQueueSubmit);
    DP(vkQueueWaitIdle);
    DP(vkCmdPipelineBarrier);
    DP(vkCreateQueryPool);
    DP(vkCmdResetQueryPool);
    DP(vkGetQueryPoolResults);
    DP(vkGetAccelerationStructureBuildSizesKHR);
    DP(vkCreateAccelerationStructureKHR);
    DP(vkCmdBuildAccelerationStructuresKHR);
    DP(vkCmdWriteAccelerationStructuresPropertiesKHR);
    DP(vkCmdCopyAccelerationStructureKHR);
    VkQueue q;
    vkGetDeviceQueue(D, 0, 0, &q);
    VkCommandPoolCreateInfo pi = {VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
    VkCommandPool cp;
    CK(vkCreateCommandPool(D, &pi, 0, &cp));
    VkCommandBufferAllocateInfo ca = {VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = cp,
                                      .commandBufferCount = 2};
    VkCommandBuffer cb[2];
    CK(vkAllocateCommandBuffers(D, &ca, cb));
    enum { T = 5000 };
    Buf vb = mk(T * 36, VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT_KHR);
    float *f = vb.p;
    for (int i = 0; i < T; i++)
        for (int k = 0; k < 3; k++) {
            f[i * 9 + k * 3] = i % 71 + (k == 1);
            f[i * 9 + k * 3 + 1] = i / 71 + (k == 2);
            f[i * 9 + k * 3 + 2] = i % 7;
        }
    VkAccelerationStructureGeometryKHR g = {VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_GEOMETRY_KHR,
                                            .geometryType = VK_GEOMETRY_TYPE_TRIANGLES_KHR, .flags = 1};
    g.geometry.triangles = (VkAccelerationStructureGeometryTrianglesDataKHR){
        VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_GEOMETRY_TRIANGLES_DATA_KHR,
        .vertexFormat = VK_FORMAT_R32G32B32_SFLOAT,
        .vertexData.deviceAddress = vb.a,
        .vertexStride = 12,
        .maxVertex = T * 3 - 1,
        .indexType = VK_INDEX_TYPE_NONE_KHR};
    VkAccelerationStructureBuildGeometryInfoKHR bg = {VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_BUILD_GEOMETRY_INFO_KHR,
                                                      .type = VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR,
                                                      .flags = VK_BUILD_ACCELERATION_STRUCTURE_ALLOW_COMPACTION_BIT_KHR,
                                                      .geometryCount = 1, .pGeometries = &g};
    uint32_t cnt = T;
    VkAccelerationStructureBuildSizesInfoKHR sz = {VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_BUILD_SIZES_INFO_KHR};
    vkGetAccelerationStructureBuildSizesKHR(D, VK_ACCELERATION_STRUCTURE_BUILD_TYPE_DEVICE_KHR, &bg, &cnt, &sz);
    Buf s = mk(sz.accelerationStructureSize, VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_STORAGE_BIT_KHR),
        sc = mk(sz.buildScratchSize + 256, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT);
    VkAccelerationStructureCreateInfoKHR ac = {VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_CREATE_INFO_KHR, .buffer = s.b,
                                               .size = sz.accelerationStructureSize, .type = bg.type};
    VkAccelerationStructureKHR A, B;
    CK(vkCreateAccelerationStructureKHR(D, &ac, 0, &A));
    VkQueryPoolCreateInfo qp = {VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
                                .queryType = VK_QUERY_TYPE_ACCELERATION_STRUCTURE_COMPACTED_SIZE_KHR, .queryCount = 1};
    VkQueryPool Q;
    CK(vkCreateQueryPool(D, &qp, 0, &Q));
    bg.dstAccelerationStructure = A;
    bg.scratchData.deviceAddress = (sc.a + 255) & ~255ull;
    VkAccelerationStructureBuildRangeInfoKHR ri = {T};
    const VkAccelerationStructureBuildRangeInfoKHR *rp = &ri;
    VkMemoryBarrier mb = {VK_STRUCTURE_TYPE_MEMORY_BARRIER, .srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT,
                          .dstAccessMask = VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT};
    VkCommandBufferBeginInfo be = {VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
    CK(vkBeginCommandBuffer(cb[0], &be));
    vkCmdResetQueryPool(cb[0], Q, 0, 1);
    vkCmdBuildAccelerationStructuresKHR(cb[0], 1, &bg, &rp);
    vkCmdPipelineBarrier(cb[0], 0x10000, 0x10000, 0, 1, &mb, 0, 0, 0, 0);
    vkCmdWriteAccelerationStructuresPropertiesKHR(cb[0], 1, &A, qp.queryType, Q, 0);
    CK(vkEndCommandBuffer(cb[0]));
    VkSubmitInfo su = {VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cb[0]};
    CK(vkQueueSubmit(q, 1, &su, 0));
    CK(vkQueueWaitIdle(q));
    uint64_t got = 0;
    CK(vkGetQueryPoolResults(D, Q, 0, 1, 8, &got, 8, VK_QUERY_RESULT_64_BIT));
    printf("built size %llu, compacted size %llu\n", (unsigned long long)sz.accelerationStructureSize,
           (unsigned long long)got);
    if (!got || got > sz.accelerationStructureSize) {
        puts("FAIL size");
        return 1;
    }
    Buf d = mk(got, VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_STORAGE_BIT_KHR);
    ac.buffer = d.b;
    ac.size = got;
    CK(vkCreateAccelerationStructureKHR(D, &ac, 0, &B));
    VkCopyAccelerationStructureInfoKHR co = {VK_STRUCTURE_TYPE_COPY_ACCELERATION_STRUCTURE_INFO_KHR, .src = A, .dst = B,
                                             .mode = VK_COPY_ACCELERATION_STRUCTURE_MODE_COMPACT_KHR};
    CK(vkBeginCommandBuffer(cb[1], &be));
    vkCmdCopyAccelerationStructureKHR(cb[1], &co);
    CK(vkEndCommandBuffer(cb[1]));
    su.pCommandBuffers = &cb[1];
    CK(vkQueueSubmit(q, 1, &su, 0));
    CK(vkQueueWaitIdle(q));
    int same = !memcmp(s.p, d.p, got);
    int zero = 1;
    for (uint64_t i = 48; i < got; i++)
        zero &= !((char *)d.p)[i];
    printf("compact copy identical %d, empty %d\n", same, zero);
    if (same == 0 || zero)
        return 1;
    DP(vkCmdCopyAccelerationStructureToMemoryKHR);
    DP(vkCmdCopyMemoryToAccelerationStructureKHR);
    DP(vkResetCommandBuffer);
    (void)vkResetCommandBuffer;
    qp.queryType = VK_QUERY_TYPE_ACCELERATION_STRUCTURE_SERIALIZATION_SIZE_KHR;
    VkQueryPool Q2;
    CK(vkCreateQueryPool(D, &qp, 0, &Q2));
    ca.commandBufferCount = 2;
    CK(vkAllocateCommandBuffers(D, &ca, cb));
    CK(vkBeginCommandBuffer(cb[0], &be));
    vkCmdResetQueryPool(cb[0], Q2, 0, 1);
    vkCmdWriteAccelerationStructuresPropertiesKHR(cb[0], 1, &A, qp.queryType, Q2, 0);
    CK(vkEndCommandBuffer(cb[0]));
    su.pCommandBuffers = &cb[0];
    CK(vkQueueSubmit(q, 1, &su, 0));
    CK(vkQueueWaitIdle(q));
    uint64_t ser = 0;
    CK(vkGetQueryPoolResults(D, Q2, 0, 1, 8, &ser, 8, VK_QUERY_RESULT_64_BIT));
    printf("serialization size %llu, expected %llu\n", (unsigned long long)ser, (unsigned long long)ac.size + 56);
    if (ser != got + 56)
        return 1;
    enum { TAIL = 65536 };
    Buf m = mk(ser + TAIL, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT),
        big = mk(got + TAIL, VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_STORAGE_BIT_KHR);
    memset((char *)m.p + ser, 0xAB, TAIL);
    ac.buffer = big.b;
    ac.size = got + TAIL;
    VkAccelerationStructureKHR C;
    CK(vkCreateAccelerationStructureKHR(D, &ac, 0, &C));
    VkCopyAccelerationStructureToMemoryInfoKHR tm = {VK_STRUCTURE_TYPE_COPY_ACCELERATION_STRUCTURE_TO_MEMORY_INFO_KHR,
                                                     .src = A, .dst.deviceAddress = m.a,
                                                     .mode = VK_COPY_ACCELERATION_STRUCTURE_MODE_SERIALIZE_KHR};
    VkCopyMemoryToAccelerationStructureInfoKHR fm = {VK_STRUCTURE_TYPE_COPY_MEMORY_TO_ACCELERATION_STRUCTURE_INFO_KHR,
                                                     .src.deviceAddress = m.a, .dst = C,
                                                     .mode = VK_COPY_ACCELERATION_STRUCTURE_MODE_DESERIALIZE_KHR};
    CK(vkBeginCommandBuffer(cb[1], &be));
    vkCmdCopyAccelerationStructureToMemoryKHR(cb[1], &tm);
    vkCmdPipelineBarrier(cb[1], 0x10000, 0x10000, 0, 1, &mb, 0, 0, 0, 0);
    vkCmdCopyMemoryToAccelerationStructureKHR(cb[1], &fm);
    CK(vkEndCommandBuffer(cb[1]));
    su.pCommandBuffers = &cb[1];
    CK(vkQueueSubmit(q, 1, &su, 0));
    CK(vkQueueWaitIdle(q));
    same = !memcmp(s.p, big.p, got);
    int past = 0;
    for (int i = 0; i < TAIL; i++)
        past += ((unsigned char *)big.p)[got + i] != 0;
    printf("restored identical %d, bytes read past the data %d\n", same, past);
    return !same || past;
}
