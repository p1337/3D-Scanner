#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
void *rsBeginZip(const char *path);
int32_t rsAddFile(void *writer,const char *name,const char *path,int32_t compress);
int32_t rsAddBytes(void *writer,const char *name,const void *bytes,int32_t count);
int32_t rsFinishZip(void *writer);
void rsFreeZip(void *writer);
uint32_t rsChecksum(const void *bytes,int32_t count);
#ifdef __cplusplus
}
#endif
