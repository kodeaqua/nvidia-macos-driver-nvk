import argparse
import re
import subprocess
import tempfile
from pathlib import Path

HARNESS = r"""
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef int VkResult;
enum { VK_SUCCESS = 0, VK_ERROR_OUT_OF_HOST_MEMORY = -1, VK_ERROR_OUT_OF_DEVICE_MEMORY = -2 };
#define vk_errorf(dev, code, ...) (code)
#define BITSET_TEST(set, i) ((set)[i])
#define BITSET_SET(set, i) ((set)[i] = 1)

struct nvk_device { bool memory_full; int grow_calls; };
struct nvk_descriptor_table {
   uint32_t alloc, max_alloc, next_desc, free_count, free_head, free_quarantine;
   uint8_t in_use[64];
   uint32_t free_table[64];
};

static VkResult
nvk_descriptor_table_grow_locked(struct nvk_device *dev, struct nvk_descriptor_table *table, uint32_t new_alloc)
{
   dev->grow_calls++;
   if (dev->memory_full)
      return VK_ERROR_OUT_OF_DEVICE_MEMORY;
   table->alloc = new_alloc;
   return VK_SUCCESS;
}

%s

static struct nvk_descriptor_table
full_table(void)
{
   struct nvk_descriptor_table t = { .alloc = 32, .max_alloc = 64, .next_desc = 32, .free_quarantine = 16 };
   memset(t.in_use, 1, 32);
   return t;
}

static void
release(struct nvk_descriptor_table *t, uint32_t index)
{
   t->in_use[index] = 0;
   t->free_table[(t->free_head + t->free_count++) %% t->alloc] = index;
}

#define CHECK(c) do { if (!(c)) { printf("line %%d: %%s\n", __LINE__, #c); return 1; } } while (0)

int
main(void)
{
   uint32_t index = 99;

   struct nvk_device roomy = { false, 0 };
   struct nvk_descriptor_table t = full_table();
   release(&t, 7);
   CHECK(nvk_descriptor_table_alloc_locked(&roomy, &t, &index) == VK_SUCCESS);
   CHECK(index == 32 && t.free_count == 1 && roomy.grow_calls == 1);

   struct nvk_device full = { true, 0 };
   t = full_table();
   release(&t, 7);
   release(&t, 3);
   CHECK(nvk_descriptor_table_alloc_locked(&full, &t, &index) == VK_SUCCESS && index == 7);
   CHECK(nvk_descriptor_table_alloc_locked(&full, &t, &index) == VK_SUCCESS && index == 3);
   CHECK(nvk_descriptor_table_alloc_locked(&full, &t, &index) == VK_ERROR_OUT_OF_DEVICE_MEMORY);
   CHECK(t.free_count == 0 && t.next_desc == 32);

   t = full_table();
   release(&t, 5);
   t.in_use[5] = 1;
   CHECK(nvk_descriptor_table_alloc_locked(&full, &t, &index) == VK_ERROR_OUT_OF_DEVICE_MEMORY);
   return 0;
}
"""

IOCTL_HARNESS = r"""
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/ioctl.h>

typedef uint32_t NvU32;
static int answer;
static int nvrm_xnu_ioctl(int fd, uint32_t cmd, void *data, uint32_t size) { return answer; }

%s

int
main(void)
{
   const int failures[] = { EBADF, EINVAL };
   for (int i = 0; i < 2; i++) {
      answer = failures[i];
      if (nvRmIoctl(3, 1, NULL, 0) >= 0) { printf("errno %%d reads as success\n", answer); return 1; }
   }
   answer = 0;
   return nvRmIoctl(3, 1, NULL, 0) != 0;
}
"""


def function(source, name):
    match = re.search(r"^(?:static )?\w+[\n ]" + name + r"\([^)]*\)\n\{.*?^\}", source, re.M | re.S)
    assert match is not None, name
    return match.group(0)


def run(code, what):
    with tempfile.TemporaryDirectory() as folder:
        source, binary = Path(folder, "case.c"), Path(folder, "case")
        source.write_text(code)
        subprocess.run(["cc", "-std=c11", "-Wall", "-Werror", "-fsanitize=address,undefined",
                        str(source), "-o", str(binary)], check=True)
        ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=20)
        assert ran.returncode == 0, f"{what}: {ran.stdout}{ran.stderr}"


def check(mesa):
    vulkan = mesa / "src/nouveau/vulkan"
    table = (vulkan / "nvk_descriptor_table.c").read_text()
    run(HARNESS % function(table, "nvk_descriptor_table_alloc_locked"), "descriptor table under memory pressure")
    rm_api = (vulkan / "nvkmd/nvrm/nvRmApi.c").read_text()
    run(IOCTL_HARNESS % function(rm_api, "nvRmIoctl"), "a failed kernel call")

    alloc_va = function((vulkan / "nvkmd/nvrm/nvkmd_nvrm_va.c").read_text(), "nvkmd_nvrm_alloc_va")
    after_calloc = alloc_va.split("simple_mtx_init", 1)[1]
    exits = after_calloc.split("return vk_error")[:-1]
    assert len(exits) == 4
    for before in exits:
        assert "nvkmd_va_free(&va->base);" in before[-200:], "a failed address allocation leaks its record"
    assert after_calloc.index("va->hMemoryVirt = hMemoryVirt;") < after_calloc.index("params.format != pte_kind"), \
        "a refused page kind leaks its RM object"


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("mesa", type=Path, help="Mesa source tree with the driver patch chain applied")
    check(parser.parse_args().mesa)
