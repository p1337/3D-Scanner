#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
// Four float4 values, shared unchanged with Metal.
typedef struct RSGaussian {
    float x,y,z,alpha;
    float sx,sy,sz,support;
    float qx,qy,qz,qw;
    float red,green,blue,padding;
} RSGaussian;
typedef struct RSSplats {
    void *owner;
    const RSGaussian *data;
    int32_t count;
    float pitch;
} RSSplats;
typedef struct RSFitResult {
    int32_t pixels,updated;
    float meanSquaredError;
} RSFitResult;

RSSplats rsCreateSplats(const float *xyz,const uint8_t *rgb,int32_t count,float pitch,int32_t limit);
void rsFreeSplats(RSSplats scene);
// Optimise RGB and opacity only. Centre, orientation and extent are determined
// by the local geometry and remain fixed during fitting.
RSFitResult rsFitSplats(RSSplats scene,const uint8_t *rgbd,int32_t byteCount,int32_t width,int32_t height,
                         const float *intrinsics,const float *cameraToScan,float scale,float learningRate);
int32_t rsOrderSplats(RSSplats scene,float dx,float dy,float dz,uint32_t *order,int32_t capacity);
int32_t rsExportSplats(RSSplats scene,const char *path,int32_t ply);
#ifdef __cplusplus
}
#endif
