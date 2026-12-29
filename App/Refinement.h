#pragma once
#include "Odometry.h"
#ifdef __cplusplus
extern "C" {
#endif

// One owner, one serial caller. Distances are radial metres, poses are column
// major camera-to-scan transforms. No pointers to caller data survive a call.
typedef struct RSMapPoint {
    float x,y,z;
    uint32_t rgb;
    // Signed byte normal XYZ towards the sensor, plus a display-only grade.
    uint32_t view;
} RSMapPoint;

typedef struct RSMapFit {
    int32_t applied, pairs;
    float before, after, overlap, shift, turn;
} RSMapFit;

typedef struct RSMapStats {
    int32_t count, used, added, updated, retired, confirmed, full;
    float pitch;
} RSMapStats;

void *rsMapCreate(float pitch,float range,int32_t adaptive,int32_t capacity);
void rsMapFree(void *map);
void rsMapConfidence(void *map,int32_t minimum);
// Optional crop in scan coordinates: centre XYZ + radius, and/or min XYZ + max XYZ.
int32_t rsMapClip(void *map,const float *sphere,const float *box);
RSMapFit rsMapAlign(void *map,RSDepth depth,const float *pose,float *corrected);
// projected: row-major Metal Sample (or identical CPU result). Missing pixels
// have rgb=0. nullptr selects the measured grayscale LiDAR geometry.
RSMapStats rsMapIntegrate(void *map,RSDepth depth,const float *pose,const void *projected,
                          int32_t sampleCount,int32_t step,uint8_t *rgba,int32_t bytes);
// A display mode changes only the preview. 0 quality, 1 shaded range,
// 2 camera-space surface normals. Reprojection never integrates or erases.
// Stabilize display colour in the previous camera's coordinates. The input
// validity mask, measured point colours and map statistics never change.
int32_t rsMapStabilize(void *map,const float *pose,double time,uint8_t *rgba,int32_t bytes);
void rsMapPaintMode(void *map,int32_t mode);
int32_t rsMapReproject(void *map,RSDepth depth,const float *pose,int32_t step,uint8_t *rgba,int32_t bytes);
// Interleave camera-local XYZ and linear RGBA (seven floats per vertex).
// Only co-visible neighbours are joined. Invoke before the next map call.
int32_t rsMapTriangles(const void *map,const uint8_t *rgba,int32_t pixels,
                       float *vertices,int32_t floats,uint32_t *indices,int32_t capacity);
// Archived RGB-D has float32 axial Z, RGB8 and confidence/mask per pixel.
// Replay returns the actual (unscaled) pose used for both colour and geometry.
RSMapStats rsMapReplay(void *map,const uint8_t *pixels,int32_t bytes,int32_t width,int32_t height,
                       const float *intrinsics,float scale,const float *pose,float *corrected,int32_t align,int32_t gray);
// A bounded, deterministic display sample, or all points if capacity >= count.
int32_t rsMapCopy(void *map,RSMapPoint *out,int32_t capacity);
// The recoverable prefix uses exactly the same 15-byte XYZRGB records as disk.
int32_t rsMapJournal(void *map,void *out,int32_t bytes);
// Fill missing display normals on legacy room projects, leaving measured
// directions and original coordinates untouched.
int32_t rsEstimateFaces(RSMapPoint *points,int32_t count,float pitch,const float *eye);

#ifdef __cplusplus
}
#endif
