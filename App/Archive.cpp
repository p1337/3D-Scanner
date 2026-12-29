#include "Archive.h"
#include "StreamZip.hpp"

void *rsBeginZip(const char *path) {
    if(!path) return nullptr;
    try {return new rs::StreamZip(path);} catch(...) {return nullptr;}
}

int32_t rsAddFile(void *writer,const char *name,const char *path,int32_t compress) {
    if(!writer || !name || !path) return 0;
    auto& zip=*static_cast<rs::StreamZip*>(writer);
    try {
        std::ifstream src(path,std::ios::binary);
        if(!src) return 0;
        zip.begin(name,compress!=0);
        std::array<char,65536> block;
        while(src.read(block.data(),block.size()) || src.gcount()) {
            zip.write(block.data(),src.gcount());
        }
        if(!src.eof()) return 0;
        zip.end();
        return 1;
    } catch(...) {return 0;}
}

int32_t rsAddBytes(void *writer,const char *name,const void *bytes,int32_t count) {
    if(!writer || !name || !bytes || count<=0) return 0;
    try {
        auto& zip=*static_cast<rs::StreamZip*>(writer);
        zip.begin(name);
        zip.write(bytes,size_t(count));
        zip.end();
        return 1;
    } catch(...) {return 0;}
}

int32_t rsFinishZip(void *writer) {
    if(!writer) return 0;
    try {static_cast<rs::StreamZip*>(writer)->finish();return 1;} catch(...) {return 0;}
}

void rsFreeZip(void *writer) {delete static_cast<rs::StreamZip*>(writer);}

uint32_t rsChecksum(const void *bytes,int32_t count) {
    if(!bytes || count<0) return 0;
    return uint32_t(crc32(0,static_cast<const unsigned char*>(bytes),uInt(count)));
}
