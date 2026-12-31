#ifndef NVMTL_FETCH_DISJOINT_H
#define NVMTL_FETCH_DISJOINT_H
#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define NVMTL_CA_VERTEX_STRIDE 48u
#define NVMTL_FETCH_DISJOINT_MAX 256u

typedef struct {
    const uint8_t *vertices, *matrix, *indices;
    size_t vertex_bytes, matrix_bytes, index_bytes;
} nvmtl_fetch_geometry;

typedef struct { float lo[2], hi[2]; int missing_corner; } nvmtl_fetch_tri;

static inline int nvmtl_fetch_axis_aligned(const nvmtl_fetch_geometry *g)
{
    static const uint8_t zero_at[] = { 1, 3, 4, 7, 8, 9, 11 };
    float m[16];
    if (!g->matrix || g->matrix_bytes < sizeof m) return 0;
    memcpy(m, g->matrix, sizeof m);
    for (size_t i = 0; i < sizeof zero_at; i++) if (m[zero_at[i]] != 0.0f) return 0;
    return m[15] == 1.0f && isfinite(m[0]) && isfinite(m[5]) && isfinite(m[12]) && isfinite(m[13]);
}

static inline int nvmtl_fetch_tri_load(const nvmtl_fetch_geometry *g, const int64_t vertex[3], nvmtl_fetch_tri *t)
{
    float p[3][4];
    for (int v = 0; v < 3; v++) {
        if (vertex[v] < 0 || (uint64_t)vertex[v] >= g->vertex_bytes / NVMTL_CA_VERTEX_STRIDE) return 0;
        memcpy(p[v], g->vertices + (size_t)vertex[v] * NVMTL_CA_VERTEX_STRIDE, sizeof p[v]);
        if (!isfinite(p[v][0]) || !isfinite(p[v][1]) || p[v][3] != 1.0f) return 0;
    }
    for (int a = 0; a < 2; a++) {
        t->lo[a] = fminf(p[0][a], fminf(p[1][a], p[2][a]));
        t->hi[a] = fmaxf(p[0][a], fmaxf(p[1][a], p[2][a]));
    }
    unsigned corners = 0;
    for (int v = 0; v < 3; v++) {
        const int right = p[v][0] == t->hi[0], bottom = p[v][1] == t->hi[1];
        if ((!right && p[v][0] != t->lo[0]) || (!bottom && p[v][1] != t->lo[1])) { corners = 0; break; }
        corners |= 1u << (right | bottom << 1);
    }
    t->missing_corner = corners == 0xeu ? 0 : corners == 0xdu ? 1 : corners == 0xbu ? 2 : corners == 0x7u ? 3 : -1;
    return 1;
}

static inline int nvmtl_fetch_tri_empty(const nvmtl_fetch_tri *t)
{
    return t->lo[0] == t->hi[0] || t->lo[1] == t->hi[1];
}

static inline int nvmtl_fetch_tris_disjoint(const nvmtl_fetch_tri *a, const nvmtl_fetch_tri *b)
{
    for (int i = 0; i < 2; i++) if (a->hi[i] <= b->lo[i] || b->hi[i] <= a->lo[i]) return 1;
    return a->missing_corner >= 0 && b->missing_corner == 3 - a->missing_corner &&
           !memcmp(a->lo, b->lo, sizeof a->lo) && !memcmp(a->hi, b->hi, sizeof a->hi);
}

static inline uint32_t nvmtl_fetch_runs(const nvmtl_fetch_geometry *g, int is32, uint32_t tris,
                                        int32_t base_vertex, uint16_t run[NVMTL_FETCH_DISJOINT_MAX])
{
    nvmtl_fetch_tri t[NVMTL_FETCH_DISJOINT_MAX];
    if (!g->vertices || !g->indices || !tris || tris > NVMTL_FETCH_DISJOINT_MAX ||
        g->index_bytes / (is32 ? 4 : 2) < (size_t)tris * 3 || !nvmtl_fetch_axis_aligned(g)) return 0;
    uint32_t runs = 0, first = 0, occupied = 0;
    for (uint32_t i = 0; i < tris; i++) {
        int64_t vertex[3];
        for (uint32_t v = 0; v < 3; v++) {
            uint32_t index = 0;
            memcpy(&index, g->indices + (size_t)(i * 3 + v) * (is32 ? 4 : 2), is32 ? 4 : 2);
            vertex[v] = (int64_t)index + base_vertex;
        }
        nvmtl_fetch_tri tri;
        if (!nvmtl_fetch_tri_load(g, vertex, &tri)) return 0;
        if (nvmtl_fetch_tri_empty(&tri)) continue;
        for (uint32_t j = 0; j < occupied; j++) {
            if (nvmtl_fetch_tris_disjoint(&t[j], &tri)) continue;
            run[runs++] = (uint16_t)(i - first);
            first = i;
            occupied = 0;
            break;
        }
        t[occupied++] = tri;
    }
    run[runs++] = (uint16_t)(tris - first);
    return runs;
}
#endif
