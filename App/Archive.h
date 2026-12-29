#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
void *rsBeginZip(const char *path);
int32_t rsAddFile(void *writer,const char *name,const char *path,int32_t compress);
int32_t rsAddBytes(void *writer,const char *name,const void *bytes,int32_t count);
// bpp is 1 for Gray8, 2 for little-endian Gray16, 3 for interleaved RGB8.
int32_t rsAddPNG(void *writer,const char *name,const void *bytes,int32_t count,
                 int32_t width,int32_t height,int32_t bpp);
int32_t rsFinishZip(void *writer);
void rsFreeZip(void *writer);
uint32_t rsChecksum(const void *bytes,int32_t count);
#ifdef __cplusplus
}
#endif
