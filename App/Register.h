#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// Column-major rigid transform, moving scan to reference scan. Keep gravity
// restricts the rotation to yaw. Distances are always metric, never rescaled.
typedef struct RSRegistration {
    int32_t status,matched;
    float rms,largest,overlap,before,after;
} RSRegistration;
RSRegistration rsRegister(const float* fixed,const float* moving,int32_t count,int32_t gravity,float* matrix);
RSRegistration rsPolish(const float* fixed,int32_t fixedCount,const float* moving,int32_t movingCount,
                        const float* targets,const float* marks,int32_t count,int32_t gravity,
                        float voxel,float* matrix);
#ifdef __cplusplus
}
#endif
