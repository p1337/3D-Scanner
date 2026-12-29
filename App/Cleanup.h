#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// All dimensions are metres in scan space, with gravity along -Y.
// Operations: 0 erase around seed, 1 retain tapped component, 2 retain largest,
// 3 remove small islands, 4 automatic ground, 5 ground through tapped point.
typedef struct RSSelection {
    int32_t result, kept, components;
    float slopeX, slopeZ, elevation, support;
} RSSelection;
RSSelection rsSelect(const float *xyz,int32_t count,int32_t operation,
                     const float *seed,float cell,float radius,int32_t minimum,
                     float margin,uint8_t *keep);

#ifdef __cplusplus
}
#endif
