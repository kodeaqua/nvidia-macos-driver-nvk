import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = (root / "plugin/NVMTLObjects.m").read_text()
start = source.index("static int fps;", source.index("- (void)nvmtlRecordDrawable:"))
end = source.index("\n    }", start)
stats = source[source.index("static _Atomic uint64_t frames, t0;", end):source.index("                uint64_t wns = 0, waits = 0;", end)]
finish = source[source.index("                lastn = n;", end):source.index("\n            }", source.index("                lastn = n;", end))]
program = r"""
#include <assert.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <time.h>
#include "nvmtl_fps_limit.h"

static _Atomic int initializations, waits;
static _Thread_local uint64_t elapsed;
#define nvlog(...) (++initializations)
#define clock_gettime_nsec_np(clock) (1 + elapsed)
static int fake_sleep(const struct timespec *request, struct timespec *remaining) {
    if (!elapsed) {
        elapsed = request->tv_sec * 1000000000ull + request->tv_nsec - 123;
        if (remaining) remaining->tv_nsec = 456;
        errno = EINTR;
        return -1;
    }
    assert(request->tv_nsec == 123);
    elapsed = 0;
    waits++;
    return 0;
}
#define nanosleep fake_sleep
static void present(void) {
""" + source[start:end] + r"""
}
static _Atomic int reports;
#undef clock_gettime_nsec_np
#define clock_gettime_nsec_np(clock) timestamp
static void sample(uint64_t timestamp) {
""" + stats + r"""
        assert(n > lastn);
        assert(lastwns == lastwaits && lastwaits == reports);
        uint64_t wns = ++reports, waits = wns;
""" + finish + r"""
    }
}
int main(void) {
    sample(100);
    sample(99);
    assert(reports == 0);
    dispatch_apply(128, DISPATCH_APPLY_AUTO, ^(size_t i) { sample(2000000100ull + i); });
    assert(reports == 1);
    sample(4000000300ull);
    assert(reports == 2);
    setenv("NVMTL_FPS_LIMIT", "60", 1);
    dispatch_apply(128, DISPATCH_APPLY_AUTO, ^(size_t i) { (void)i; present(); });
    assert(initializations == 1 && waits == 127);
}
"""
with tempfile.TemporaryDirectory() as tmp:
    binary = Path(tmp) / "pacing"
    subprocess.run(["xcrun", "clang", "-fblocks", "-Wall", "-Werror", "-I", str(root / "plugin"),
                    "-x", "c", "-", "-o", str(binary)], input=program, text=True, check=True)
    subprocess.run([binary], check=True)
