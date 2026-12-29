#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
// All buffers stay owned by the mesh until freeSurface().
typedef struct RSVertex {
    float x,y,z;
    float nx,ny,nz;
    float red,green,blue,alpha;
} RSVertex;
typedef struct RSSurface {
    const RSVertex *vertices;
    const uint32_t *indices;
    int32_t vertexCount, indexCount;
    float pitch;
    void *owner;
} RSSurface;

RSSurface buildSurface(const float *xyz, const uint8_t *rgb, int32_t count, float voxel);
RSSurface buildFineSurface(const float *xyz, const uint8_t *rgb, int32_t count, float voxel, int32_t level);
void freeSurface(RSSurface surface);
int saveUSDZ(RSSurface surface, const char *path);
int saveOBJ(RSSurface surface, const char *zipPath);
int saveGLB(RSSurface surface, const char *path);
#ifdef __cplusplus
}
#endif
