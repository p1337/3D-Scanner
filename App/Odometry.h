#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// Native camera coordinates (+x right, +y up, -z forward), all distances in metres.
// The opaque owner holds a snapshot of geometry, never camera images or ARFrames.
typedef struct RSDepth {
    void *owner;
    const uint8_t *gray;
    int32_t width, height, count;
} RSDepth;

typedef struct RSAlignment {
    int32_t accepted, pairs;
    float overlap, residual, structure;
} RSAlignment;

RSDepth rsDepth(const float *depth, int32_t zRowBytes, const uint8_t *quality, int32_t qRowBytes,
                int32_t width,int32_t height,float fx,float fy,float cx,float cy);
// ARKit quality zero is opt-in. The default keeps medium and high confidence.
RSDepth rsDepthFiltered(const float *depth,int32_t zRowBytes,const uint8_t *quality,int32_t qRowBytes,
                        int32_t width,int32_t height,float fx,float fy,float cx,float cy,int32_t minimum);
// Clear measurements outside the scan settings without cropping the original
// colour photo or disturbing depth features used for tracking.
int32_t rsClipPixels(RSDepth image,float range,int32_t minimum,uint8_t *pixels,int32_t bytes);
int32_t rsRangePreview(RSDepth image,float range,int32_t minimum,uint8_t *output,int32_t bytes);
void rsFreeDepth(RSDepth image);
// True when the snapshot has coherent normals in three directions. Cached
// for ICP. The optical depth preview itself never depends on this decision.
int32_t rsSupportsTracking(RSDepth image);
int32_t rsShadedDepth(RSDepth image,uint8_t *output,int32_t size);
// 8 bytes per sample: Float32 axial depth, RGB, confidence and visibility flags.
// 0 is invalid, 1/2 = medium/high, 3 = direct LiDAR, 5 = optional low.
int32_t rsFramePixels(RSDepth image,const uint8_t *y,int32_t yRow,const uint8_t *uv,
                      int32_t uvRow,int32_t width,int32_t height,uint8_t *dest,int32_t size);
int32_t rsGrayPoints(RSDepth image,const float *toScan,void *output,int32_t capacity);
// Only for an explicitly fixed camera position. Compare measured depths after
// applying an IMU rotation. This cannot observe translation along a flat wall.
typedef struct RSPivotCheck {
    int32_t accepted, pairs;
    float overlap, agreement;
} RSPivotCheck;
RSPivotCheck rsPivotCheck(RSDepth reference,RSDepth current,const float *rotation);
// Column-major transforms map current camera coords into the reference camera.
RSAlignment rsTrack(RSDepth reference,RSDepth current,const float *estimate,float *out,int32_t inertial);
#ifdef __cplusplus
}
#endif
