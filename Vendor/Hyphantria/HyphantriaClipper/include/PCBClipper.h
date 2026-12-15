#ifndef PCB_CLIPPER_H
#define PCB_CLIPPER_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct { int64_t *data; int64_t count; int32_t error; } HPGeometryResult;
// Input: ring count, then point count followed by XY pairs for each ring.
// Output: ring count, then region index, point count and XY pairs for each ring.
// 0 union, 1 intersection, 2 difference, 3 closed offset, 4 open round stroke.
HPGeometryResult hp_geometry(int32_t operation, const int64_t *a, int64_t na,
    const int64_t *b, int64_t nb, int64_t delta);
void hp_geometry_free(HPGeometryResult result);
#ifdef __cplusplus
}
#endif
#endif
