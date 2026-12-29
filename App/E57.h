#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
int writeE57(const char *path, const float *xyz, const uint8_t *rgb, int count,
             const char *fileID, const char *scanID);
#ifdef __cplusplus
}
#endif
