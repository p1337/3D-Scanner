#pragma once
#include "Surface.h"
#ifdef __cplusplus
extern "C" {
#endif

// All input points and the display surface are in metres, upright on Y.
// Output dimensions and exported file coordinates are in millimetres, Z up.
typedef struct RSPrintPlan {
    float objectHeightMM, baseHeightMM, baseWidthMM;
    int32_t baseShape;     // 0 none, 1/2 legacy, 3 round 5mm, 1.5 × shadow diameter
    int32_t detail;        // 0 draft, 1 standard, 2 fine
    int32_t bridge;        // 0 small, 1 normal, 2 wide gaps
} RSPrintPlan;
typedef struct RSPrint {
    RSSurface surface;
    float widthMM, depthMM, heightMM, volumeCM3, baseWidthMM, retainedFraction;
    int32_t rejectedIslands, closed;
} RSPrint;
RSPrint rsPrintable(const float *xyz, int32_t count, float sourcePitch, RSPrintPlan plan);
// Colors are optional and owned by the mesh. The RGB array has 3*count
// sRGB bytes and face contains one palette index per triangle.
typedef struct RSPrintColors {
    int32_t count, base;
    const uint8_t *rgb, *face;
} RSPrintColors;
RSPrint rsPrintableRGB(const float *xyz, const uint8_t *rgb, int32_t count,
                       float sourcePitch, RSPrintPlan plan, int32_t maxMaterials);
RSPrintColors rsPrintColors(RSPrint model);
// Horizontal cross-section in exactly the XY coordinates of the print file.
// offsets contains loopCount+1 point indices. Each closed path omits its
// repeated last point. Free the section separately from the print object.
typedef struct RSPrintSection {
    const float *xy;
    const uint32_t *offsets;
    int32_t pointCount, loopCount;
    float areaMM2, perimeterMM;
    void *owner;
} RSPrintSection;
RSPrintSection rsPrintSection(RSPrint model, float zMM);
void rsFreePrintSection(RSPrintSection section);
void rsFreePrint(RSPrint model);
int32_t rsWriteSTL(RSPrint model,const char *path);
int32_t rsWrite3MF(RSPrint model,const char *path);
int32_t rsWrite3MFRGB(RSPrint model,const char *path,const uint8_t *palette,int32_t count);
#ifdef __cplusplus
}
#endif
