#pragma once
#include "Surface.h"
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
// Truncated signed distance volume over the occupied region of the edited scan.
void *rsBeginFusion(const float *xyz,int32_t count,float spacing);
// Levels 1 and 2 use progressively finer, occupancy-packed TSDF samples.
void *rsBeginFineFusion(const float *xyz,int32_t count,float spacing,int32_t level);
// Switch on slope-aware projection and supported smoothing before the first
// integration. Old saved recipes retain the original axial distance model.
int32_t rsUseNormalDistance(void *owner);
// If extraction exceeded the mesh budget, suggest one bounded retry.
float rsRecommendedPitch(const void *owner);
void rsFreeFusion(void *owner);
int32_t rsIntegrate(void *owner,const uint8_t *rgbd,int32_t byteCount,int32_t width,int32_t height,
                    const float *intrinsics,const float *cameraToScan,float scale,int32_t useMask);
// Optional final pass for a room scan. Confirm a single archived depth
// using the separately accumulated live surface normals. Zero-view,
// masked and out-of-volume samples can never be promoted.
int32_t rsConfirmDepth(void *owner,const float *xyz,const uint32_t *normals,
                       int32_t count,float spacing,float scale);
RSSurface rsExtractFusion(void *owner,int32_t minimumViews);
#ifdef __cplusplus
}
#endif
