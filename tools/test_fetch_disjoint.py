#!/usr/bin/env python3
"""Runs of non-overlapping triangles in colour-reading Core Animation draws (plugin/nvmtl_fetch_disjoint.h).
Every run is rasterised in software: no pixel may be covered twice between two barriers.
  usage: test_fetch_disjoint.py [tree root]"""
import pathlib
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parents[1]

SOURCE = r"""
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include "nvmtl_fetch_disjoint.h"

enum { GRID = 24, VERTS = 40 };
static float vertices[VERTS][12];
static float matrix[16] = { .1f, 0, 0, 0, 0, .1f, 0, 0, 0, 0, 0, 0, -1, -1, 0, 1 };
static uint16_t indices[NVMTL_FETCH_DISJOINT_MAX * 3], run[NVMTL_FETCH_DISJOINT_MAX];

static void vertex(int i, float x, float y) { memset(vertices[i], 0, sizeof vertices[i]); vertices[i][0] = x; vertices[i][1] = y; vertices[i][3] = 1; }
static nvmtl_fetch_geometry geometry(void) {
    return (nvmtl_fetch_geometry){ (uint8_t *)vertices, (uint8_t *)matrix, (uint8_t *)indices, sizeof vertices, sizeof matrix, sizeof indices };
}
static uint32_t runs_of(uint32_t tris) { nvmtl_fetch_geometry g = geometry(); return nvmtl_fetch_runs(&g, 0, tris, 0, run); }

static int covers(const uint16_t *t, int px, int py) {
    const float *p[3] = { vertices[t[0]], vertices[t[1]], vertices[t[2]] };
    float area = (p[1][0] - p[0][0]) * (p[2][1] - p[0][1]) - (p[1][1] - p[0][1]) * (p[2][0] - p[0][0]);
    if (area == 0) return 0;
    if (area < 0) { const float *s = p[1]; p[1] = p[2]; p[2] = s; }
    for (int e = 0; e < 3; e++) {
        const float *a = p[e], *b = p[(e + 1) % 3];
        const float dx = b[0] - a[0], dy = b[1] - a[1], side = dx * (py - a[1]) - dy * (px - a[0]);
        if (side < 0 || (side == 0 && !(dy < 0 || (dy == 0 && dx > 0)))) return 0;
    }
    return 1;
}
static void check_exclusive(uint32_t runs, uint32_t tris) {
    uint32_t t = 0;
    for (uint32_t r = 0; r < runs; r++) {
        unsigned char seen[GRID][GRID] = {{0}};
        assert(run[r] > 0);
        for (uint32_t end = t + run[r]; t < end; t++)
            for (int y = 0; y < GRID; y++) for (int x = 0; x < GRID; x++)
                if (covers(&indices[t * 3], x, y)) { assert(!seen[y][x]); seen[y][x] = 1; }
    }
    assert(t == tris);
}
static void set(const uint16_t *list, int count) { memcpy(indices, list, count * sizeof *list); }

int main(void) {
    const uint16_t nine[] = { 0,1,5,5,4,0, 3,7,6,6,2,3, 10,11,15,15,14,10, 9,13,12,12,8,9, 1,2,6,6,5,1,
                              4,5,9,9,8,4, 6,7,11,11,10,6, 9,10,14,14,13,9, 5,6,10,10,9,5 };
    for (int flat = 0; flat < 2; flat++) {
        const float at[4] = { 2, 8, flat ? 8 : 12, 20 };
        for (int i = 0; i < 16; i++) vertex(i, at[i % 4], at[i / 4]);
        set(nine, 54);
        assert(runs_of(18) == 1 && run[0] == 18);
        check_exclusive(1, 18);
    }

    vertex(0, 0, 0); vertex(1, 10, 0); vertex(2, 10, 10); vertex(3, 0, 10); vertex(4, 9, 1);
    set((uint16_t[]){ 0,1,2,2,3,0 }, 6);
    assert(runs_of(2) == 1);
    set((uint16_t[]){ 0,1,2,0,1,2 }, 6);
    assert(runs_of(2) == 2);
    set((uint16_t[]){ 0,1,2,1,2,3 }, 6);
    assert(runs_of(2) == 2);
    set((uint16_t[]){ 0,1,2,2,4,0 }, 6);
    assert(runs_of(2) == 2);
    set((uint16_t[]){ 0,0,1,0,1,2,1,1,2,0,1,2,2,2,3 }, 15);
    assert(runs_of(5) == 2 && run[0] == 3 && run[1] == 2);
    check_exclusive(2, 5);

    set((uint16_t[]){ 0,1,2 }, 3);
    nvmtl_fetch_geometry g = geometry();
    assert(nvmtl_fetch_runs(&g, 0, 1, 0, run) == 1);
    assert(nvmtl_fetch_runs(&g, 0, 1, -1, run) == 0);
    assert(nvmtl_fetch_runs(&g, 0, 1, VERTS, run) == 0);
    assert(nvmtl_fetch_runs(&g, 0, NVMTL_FETCH_DISJOINT_MAX + 1, 0, run) == 0);
    g.index_bytes = 5; assert(nvmtl_fetch_runs(&g, 0, 1, 0, run) == 0);
    g = geometry(); g.vertex_bytes = 2 * NVMTL_CA_VERTEX_STRIDE + 47; assert(nvmtl_fetch_runs(&g, 0, 1, 0, run) == 0);
    g = geometry(); g.matrix = NULL; assert(nvmtl_fetch_runs(&g, 0, 1, 0, run) == 0);
    g = geometry(); g.vertices = NULL; assert(nvmtl_fetch_runs(&g, 0, 1, 0, run) == 0);
    g = geometry(); g.indices = NULL; assert(nvmtl_fetch_runs(&g, 0, 1, 0, run) == 0);
    matrix[1] = .01f; assert(runs_of(1) == 0); matrix[1] = 0;
    matrix[15] = 2; assert(runs_of(1) == 0); matrix[15] = 1;
    vertices[2][3] = .5f; assert(runs_of(1) == 0); vertices[2][3] = 1;
    vertices[2][0] = NAN; assert(runs_of(1) == 0);

    srand(1);
    unsigned merged = 0;
    for (int round = 0; round < 4000; round++) {
        const int span = 2 + rand() % 20;
        for (int i = 0; i < VERTS; i++) vertex(i, rand() % span, rand() % span);
        const uint32_t tris = 1 + rand() % 60;
        for (uint32_t i = 0; i < tris; i++) {
            const int quad = rand() % (VERTS / 4) * 4;
            if (i + 1 < tris && rand() % 2) {
                vertex(quad + 1, vertices[quad + 2][0], vertices[quad][1]);
                vertex(quad + 3, vertices[quad][0], vertices[quad + 2][1]);
                const uint16_t q[6] = { quad, quad + 1, quad + 2, quad + 2, quad + 3, quad };
                memcpy(&indices[i++ * 3], q, sizeof q);
            } else for (int v = 0; v < 3; v++) indices[i * 3 + v] = rand() % VERTS;
        }
        const uint32_t runs = runs_of(tris);
        assert(runs);
        merged += tris - runs;
        check_exclusive(runs, tris);
    }
    assert(merged > 1000);
    puts("ok   runs never cover a pixel twice, and doubtful input keeps one barrier per triangle");
    return 0;
}
"""

with tempfile.TemporaryDirectory() as tmp:
    source, binary = pathlib.Path(tmp, "t.c"), pathlib.Path(tmp, "t")
    source.write_text(SOURCE)
    subprocess.run(["cc", "-std=gnu11", "-O1", "-g", "-Wall", "-Werror", "-fsanitize=address,undefined",
                    "-fno-sanitize-recover=all", f"-I{ROOT / 'plugin'}", source, "-o", binary, "-lm"], check=True)
    sys.exit(subprocess.run([binary]).returncode)
