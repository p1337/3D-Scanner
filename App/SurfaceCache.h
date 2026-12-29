#pragma once
#include "Surface.h"
#ifdef __cplusplus
extern "C" {
#endif

// Local, disposable cache only. Call freeSurface on a successful read.
typedef struct RSCachedSurface {
    RSSurface mesh;
    int32_t fusedViews, photos, coverage;
} RSCachedSurface;
int32_t rsStoreSurface(RSCachedSurface data, uint32_t fingerprint, const char* file);
RSCachedSurface rsReadSurface(uint32_t fingerprint, const char* file);

#ifdef __cplusplus
}
#endif
