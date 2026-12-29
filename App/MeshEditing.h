#pragma once
#include "Surface.h"
#ifdef __cplusplus
extern "C" {
#endif

// Receives monotone fractional progress on the calling thread. Return zero to cancel.
typedef int32_t (*RSEditProgress)(void *context,float progress);
// A new point-coloured surface, ready for a fresh camera bake. The source
// positions, indices, atlas and point measurements are never overwritten.
RSSurface rsEditSurface(RSSurface source,int32_t smoothingPairs,int32_t keepPercent,
                        RSEditProgress callback,void *context);

#ifdef __cplusplus
}
#endif
