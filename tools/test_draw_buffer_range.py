import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[1]
source = (root / "plugin/nvmtl_vk.c").read_text()
start = source.index("static int nvmtl_buffer_range_ok(")
buffer_range = source[start:source.index("\n}", start) + 2]
start = source.index("static int nvmtl_index_range_ok(")
index_range = source[start:source.index("\n}", start) + 2]

with tempfile.TemporaryDirectory() as tmp:
    test = pathlib.Path(tmp) / "test.c"
    binary = pathlib.Path(tmp) / "test"
    test.write_text("""
#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#define nvlog(...) ((void)0)
typedef struct { void *buf; size_t size; } nvk_buffer;
""" + buffer_range + "\n" + index_range + """
int main(void)
{
    nvk_buffer b = { &b, 32 };
    assert(nvmtl_index_range_ok(&b, 8, 1, 6));
    assert(!nvmtl_index_range_ok(&b, 8, 1, 7));
    assert(!nvmtl_index_range_ok(&b, 2, 1, 1));
    assert(nvmtl_index_range_ok(&b, 30, 0, 1));
    assert(!nvmtl_index_range_ok(&b, 32, 0, 1));
    assert(nvmtl_buffer_range_ok(&b, 12, 4, 20));
    assert(!nvmtl_buffer_range_ok(&b, 12, 4, 24));
    assert(!nvmtl_buffer_range_ok(&b, 13, 4, 16));
    assert(!nvmtl_buffer_range_ok(&b, SIZE_MAX - 3, 4, 16));
    assert(!nvmtl_buffer_range_ok(NULL, 0, 4, 16));
    b.size = (size_t)UINT32_MAX + 1;
    assert(!nvmtl_index_range_ok(&b, 0, 1, 1));
    assert(!nvmtl_index_range_ok(&b, 4, 1, UINT32_MAX));
    return 0;
}
""")
    subprocess.run(["cc", "-std=c11", "-Wall", "-Werror", str(test), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
