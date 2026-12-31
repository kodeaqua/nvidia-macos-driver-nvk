/* Reads and formats NVIDIA's user-shared-data block (class 0xde, public cl00de.h).
 * A field whose timestamp is invalid or mid-write prints "n/a" instead of a stale number. */
#pragma once
#include <stdio.h>
#include <string.h>
#include "class/cl00de.h"

static inline int rusd_ok(NvU64 ts) { return RUSD_SEQ_DATA_VALID(ts); }

static inline void rusd_read_field(const void *src, const volatile NvU64 *timestamp,
                                   void *dst, volatile NvU64 *copied_timestamp, size_t size)
{
    for (unsigned attempt = 0; attempt < 10; ++attempt) {
        const NvU64 before = __atomic_load_n(timestamp, __ATOMIC_ACQUIRE);
        if (before == RUSD_TIMESTAMP_INVALID) break;
        if (!rusd_ok(before)) continue;
        memcpy(dst, src, size);
        __atomic_thread_fence(__ATOMIC_ACQUIRE);
        if (before == __atomic_load_n(timestamp, __ATOMIC_RELAXED)) {
            *copied_timestamp = before;
            return;
        }
    }
    *copied_timestamp = RUSD_TIMESTAMP_INVALID;
}

static inline void rusd_snapshot(const NV00DE_SHARED_DATA *src, NV00DE_SHARED_DATA *dst)
{
#define RUSD_CAPTURE(field) rusd_read_field(&src->field, &src->field.lastModifiedTimestamp, \
                                           &dst->field, &dst->field.lastModifiedTimestamp, sizeof dst->field)
    RUSD_CAPTURE(temperatures[RUSD_TEMPERATURE_TYPE_GPU]);
    RUSD_CAPTURE(instPowerUsage);
    RUSD_CAPTURE(powerLimitGpu);
    RUSD_CAPTURE(clkPublicDomainInfos);
    RUSD_CAPTURE(perfCurrentPstate);
    RUSD_CAPTURE(perfDevUtil);
    RUSD_CAPTURE(clkThrottleInfo);
    RUSD_CAPTURE(fanCoolerStatus);
    RUSD_CAPTURE(pmaMemoryInfo);
#undef RUSD_CAPTURE
}

static inline void rusd_json_number(FILE *out, const char *name, int available, double value, int decimals)
{
    fprintf(out, ",\"%s\":", name);
    if (available) fprintf(out, "%.*f", decimals, value);
    else fputs("null", out);
}

static inline void rusd_format_json(const NV00DE_SHARED_DATA *d, FILE *out, unsigned long gpu, int flip_timeouts)
{
    fprintf(out, "{\"gpu_index\":%lu", gpu);
#define RUSD_JSON(name, field, value, decimals) \
    rusd_json_number(out, name, rusd_ok(d->field.lastModifiedTimestamp), value, decimals)
    const RUSD_TEMPERATURE *t = &d->temperatures[RUSD_TEMPERATURE_TYPE_GPU];
    rusd_json_number(out, "temperature_c", rusd_ok(t->lastModifiedTimestamp), t->temperature / 256.0, 3);
    RUSD_JSON("power_w", instPowerUsage, d->instPowerUsage.info.instGpuPower / 1000.0, 3);
    RUSD_JSON("power_limit_requested_w", powerLimitGpu, d->powerLimitGpu.info.requestedmW / 1000.0, 3);
    RUSD_JSON("power_limit_enforced_w", powerLimitGpu, d->powerLimitGpu.info.enforcedmW / 1000.0, 3);
    static const char *clocks[] = { "clock_mhz_graphics", "clock_mhz_memory", "clock_mhz_video", "clock_mhz_sm" };
    for (unsigned i = 0; i < sizeof clocks / sizeof clocks[0]; ++i)
        RUSD_JSON(clocks[i], clkPublicDomainInfos, d->clkPublicDomainInfos.info[i].actualClkKHz / 1000.0, 3);
    RUSD_JSON("pstate", perfCurrentPstate, d->perfCurrentPstate.currentPstate, 0);
    RUSD_JSON("util_gpu_pct", perfDevUtil, d->perfDevUtil.info.gpuPercentBusy, 0);
    RUSD_JSON("util_memory_pct", perfDevUtil, d->perfDevUtil.info.memoryPercentBusy, 0);
    RUSD_JSON("util_nvenc_pct", perfDevUtil, d->perfDevUtil.info.engUtil[RUSD_ENG_UTILIZATION_VID_ENG_NVENC].clkPercentBusy, 0);
    RUSD_JSON("util_nvdec_pct", perfDevUtil, d->perfDevUtil.info.engUtil[RUSD_ENG_UTILIZATION_VID_ENG_NVDEC].clkPercentBusy, 0);
    RUSD_JSON("throttle_reasons", clkThrottleInfo, d->clkThrottleInfo.reasonMask, 0);
    RUSD_JSON("fan_rpm", fanCoolerStatus, d->fanCoolerStatus.info.rpmCurr[0], 0);
#undef RUSD_JSON
    const RUSD_PMA_MEMORY_INFO *memory = &d->pmaMemoryInfo;
    if (rusd_ok(memory->lastModifiedTimestamp) && memory->totalPmaMemory &&
        memory->freePmaMemory <= memory->totalPmaMemory) {
        fprintf(out, ",\"vram_total_bytes\":%llu,\"vram_used_bytes\":%llu",
                (unsigned long long)memory->totalPmaMemory,
                (unsigned long long)(memory->totalPmaMemory - memory->freePmaMemory));
    } else {
        fputs(",\"vram_total_bytes\":null,\"vram_used_bytes\":null", out);
    }
    rusd_json_number(out, "system_flip_latch_timeouts", flip_timeouts >= 0, flip_timeouts, 0);
    fputs("}\n", out);
}

static inline void rusd_format(const NV00DE_SHARED_DATA *d, FILE *f)
{
    const RUSD_TEMPERATURE *t = &d->temperatures[RUSD_TEMPERATURE_TYPE_GPU];
    if (rusd_ok(t->lastModifiedTimestamp)) fprintf(f, "temperature_c %.1f\n", (double)t->temperature / 256.0);
    else fprintf(f, "temperature_c n/a\n");
    if (rusd_ok(d->instPowerUsage.lastModifiedTimestamp)) fprintf(f, "power_w %.3f\n", d->instPowerUsage.info.instGpuPower / 1000.0);
    else fprintf(f, "power_w n/a\n");
    if (rusd_ok(d->powerLimitGpu.lastModifiedTimestamp))
        fprintf(f, "power_limit_w requested %.1f enforced %.1f\n", d->powerLimitGpu.info.requestedmW / 1000.0, d->powerLimitGpu.info.enforcedmW / 1000.0);
    else fprintf(f, "power_limit_w n/a\n");
    static const char *dom[] = { "graphics", "memory", "video", "sm" };
    for (int i = 0; i < RUSD_CLK_PUBLIC_DOMAIN_MAX_TYPE; i++) {
        if (rusd_ok(d->clkPublicDomainInfos.lastModifiedTimestamp))
            fprintf(f, "clock_mhz_%s %.0f target %u\n", dom[i], d->clkPublicDomainInfos.info[i].actualClkKHz / 1000.0, d->clkPublicDomainInfos.info[i].targetClkMHz);
        else fprintf(f, "clock_mhz_%s n/a\n", dom[i]);
    }
    if (rusd_ok(d->perfCurrentPstate.lastModifiedTimestamp)) fprintf(f, "pstate P%u\n", d->perfCurrentPstate.currentPstate);
    else fprintf(f, "pstate n/a\n");
    if (rusd_ok(d->perfDevUtil.lastModifiedTimestamp)) {
        fprintf(f, "util_gpu_pct %u\nutil_memory_pct %u\n", d->perfDevUtil.info.gpuPercentBusy, d->perfDevUtil.info.memoryPercentBusy);
        fprintf(f, "util_nvenc_pct %u\nutil_nvdec_pct %u\n", d->perfDevUtil.info.engUtil[RUSD_ENG_UTILIZATION_VID_ENG_NVENC].clkPercentBusy,
                d->perfDevUtil.info.engUtil[RUSD_ENG_UTILIZATION_VID_ENG_NVDEC].clkPercentBusy);
    } else fprintf(f, "util n/a\n");
    if (rusd_ok(d->clkThrottleInfo.lastModifiedTimestamp)) fprintf(f, "throttle_reasons 0x%x\n", d->clkThrottleInfo.reasonMask);
    else fprintf(f, "throttle_reasons n/a\n");
    if (rusd_ok(d->fanCoolerStatus.lastModifiedTimestamp)) fprintf(f, "fan_rpm %u\n", d->fanCoolerStatus.info.rpmCurr[0]);
    else fprintf(f, "fan_rpm n/a\n");
}
