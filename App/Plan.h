#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct RSPlanEdge {
    float ax,ay,bx,by;
    int32_t support;
    float rms;
} RSPlanEdge;

typedef struct RSPlan {
    const float* points;
    const RSPlanEdge* edges;
    int32_t count,edgeCount,observations;
    float grid;
    void* owner;
} RSPlan;
// Packed points are in the section's own (u, v, normal) metric coordinates.
RSPlan rsSection(const float* xyz,int32_t count,float low,float high,float cell,float minEdge);
void rsFreeSection(RSPlan slice);

#ifdef __cplusplus
}
#endif
