#pragma once
#include "Surface.h"
#ifdef __cplusplus
extern "C" {
#endif

// Two passes bound memory to one decoded colour frame regardless of scan length.
// Camera transform is column-major, intrinsics normalized to the depth raster.
void* rsBeginPaint(RSSurface source,int32_t frames,float scale);
int32_t rsRankPhoto(void *handle,int32_t id,const uint8_t *depth,int32_t bytes,
                    int32_t w,int32_t h,const float *intrinsics,const float *matrix);
int32_t rsRankScaledPhoto(void *handle,int32_t id,const uint8_t *depth,int32_t bytes,
                          int32_t w,int32_t h,const float *intrinsics,const float *matrix,float scale);
int32_t rsPlanPaint(void *handle);
int32_t rsNeedsPhoto(void *handle,int32_t id);
int32_t rsApplyPhoto(void *handle,int32_t id,const uint8_t *depth,int32_t bytes,
                     const uint8_t *rgba,int32_t length,int32_t width,int32_t height);
RSSurface rsEndPaint(void *handle);
void rsFreePaint(void *handle);

typedef struct RSTexture {
    int32_t side,tile;
    const uint8_t *rgb;
} RSTexture;
RSTexture rsPhotoTexture(RSSurface mesh);
int32_t rsPhotoRows(RSSurface mesh,int32_t start,int32_t count,uint8_t *out,int32_t bytes);
// Positions, normals and bottom-left UV coordinates, one record per face corner.
int32_t rsExpandUV(RSSurface mesh,float *out,int32_t floats);

#ifdef __cplusplus
}
#endif
