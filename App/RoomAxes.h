#pragma once
#include "Refinement.h"
#ifdef __cplusplus
extern "C" {
#endif

// Y is vertical in the camera world. The metric point-cloud exports are Z-up.
// A missing component is deliberately left at the original camera reference.
typedef struct RSRoomBasis {
    int32_t floorPatches,wallPatches;
    float level,angle,levelError,wallError;
} RSRoomBasis;
typedef struct RSLocalPlane {
    int32_t support;
    float x,y,z,nx,ny,nz,error,radius;
} RSLocalPlane;
RSRoomBasis rsRoomBasis(const RSMapPoint *points,int32_t count,float pitch,float eyeY);
// kind: 0 unrestricted face, 1 vertical wall, 2 approximately horizontal floor
RSLocalPlane rsLocalPlane(const RSMapPoint *points,int32_t count,float pitch,
                          const float *hit,float radius,int32_t kind);

#ifdef __cplusplus
}
#endif
