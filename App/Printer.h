#pragma once
#include "Surface.h"
#ifdef __cplusplus
extern "C" {
#endif

// All input points and the display surface are in metres, upright on Y.
// Output dimensions and exported file coordinates are in millimetres, Z up.
typedef struct RSPrintPlan {
    float objectHeightMM, baseHeightMM, baseWidthMM;
    int32_t baseShape;     // 0 none, 1 round, 2 rectangle
    int32_t detail;        // 0 draft, 1 standard, 2 fine
    int32_t bridge;        // 0 small, 1 normal, 2 wide gaps
} RSPrintPlan;
typedef struct RSPrint {
    RSSurface surface;
    float widthMM, depthMM, heightMM, volumeCM3, baseWidthMM, retainedFraction;
    int32_t rejectedIslands, closed;
} RSPrint;
RSPrint rsPrintable(const float *xyz, int32_t count, float sourcePitch, RSPrintPlan plan);
void rsFreePrint(RSPrint model);
int32_t rsWriteSTL(RSPrint model,const char *path);
int32_t rsWrite3MF(RSPrint model,const char *path);
#ifdef __cplusplus
}
#endif
