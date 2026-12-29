#pragma once
#include "Surface.h"
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
// Truncated signed distance volume over the occupied region of the edited scan.
void *rsBeginFusion(const float *xyz,int32_t count,float spacing);
void rsFreeFusion(void *owner);
int32_t rsIntegrate(void *owner,const uint8_t *rgbd,int32_t byteCount,int32_t width,int32_t height,
                    const float *intrinsics,const float *cameraToScan,float scale,int32_t useMask);
RSSurface rsExtractFusion(void *owner,int32_t minimumViews);
#ifdef __cplusplus
}
#endif
