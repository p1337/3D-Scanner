#include "Archive.h"
#include "StreamZip.hpp"
#include <cerrno>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

void *rsBeginZip(const char *path) {
    if(!path) return nullptr;
    try {return new rs::StreamZip(path);} catch(...) {return nullptr;}
}

int32_t rsAddFile(void *writer,const char *name,const char *path,int32_t compress) {
    if(!writer || !name || !path) return 0;
    auto& zip=*static_cast<rs::StreamZip*>(writer);
    try {
        // Open and validate the same object. Do not follow a link swapped in
        // after the initial Foundation checks on the staging directory.
        struct Input {
            int fd;
            ~Input() {if(fd>=0) ::close(fd);}
        } input{::open(path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)};
        struct stat info{};
        if(input.fd<0 || ::fstat(input.fd,&info)!=0 || !S_ISREG(info.st_mode)) return 0;
        zip.begin(name,compress!=0);
        std::array<char,65536> block;
        off_t total=0;
        for(;;) {
            const auto received=::read(input.fd,block.data(),block.size());
            if(received<0 && errno==EINTR) continue;
            if(received<0) return 0;
            if(received==0) break;
            total+=received;
            if(total>info.st_size) return 0;
            zip.write(block.data(),size_t(received));
        }
        if(total!=info.st_size) return 0;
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

// Row filter and bit depth are explicit. In particular no Core Graphics
// gamma conversion may change 16-bit metric optical depths.
int32_t rsAddPNG(void *writer,const char *name,const void *bytes,int32_t count,
                 int32_t width,int32_t height,int32_t bpp) {
    if(!writer || !name || !bytes || width<1 || height<1 || width>2048 ||
       height>2048 || width*height>1500000 || bpp<1 || bpp>3 ||
       count!=width*height*bpp) return 0;
    try {
        auto& zip=*static_cast<rs::StreamZip*>(writer);
        auto input=static_cast<const uint8_t*>(bytes);
        const int row=width*bpp;
        std::vector<uint8_t> filtered(size_t(row+1)*height);
        for(int y=0;y<height;y++) {
            const auto src=input+y*row;
            auto dst=filtered.data()+size_t(y)*(row+1);
            *dst++=1; // PNG Sub. First pixel uses a zero predecessor.
            for(int j=0;j<row;j++) {
                const int k=bpp==2 ? (j^1):j;
                dst[j]=uint8_t(src[k]-(j<bpp ? 0:src[k-bpp]));
            }
        }
        uLongf length=compressBound(uLong(filtered.size()));
        std::vector<uint8_t> packed(length);
        if(compress2(packed.data(),&length,filtered.data(),uLong(filtered.size()),3)!=Z_OK) return 0;
        auto put=[](uint8_t *p,uint32_t value) {
            for(int j=0;j<4;j++) p[j]=uint8_t(value>>(24-8*j));
        };
        auto chunk=[&](const char *id,const uint8_t *data,uint32_t size) {
            uint8_t n[4];
            put(n,size); zip.write(n,4); zip.write(id,4);
            auto crc=crc32(0,reinterpret_cast<const Bytef*>(id),4);
            if(size) { zip.write(data,size);crc=crc32(crc,data,size); }
            put(n,uint32_t(crc)); zip.write(n,4);
        };
        zip.begin(name,false);
        const uint8_t sig[8]={137,80,78,71,13,10,26,10};
        zip.write(sig,8);
        uint8_t header[13]{};
        put(header,uint32_t(width)); put(header+4,uint32_t(height));
        header[8]=bpp==2 ? 16:8;
        header[9]=bpp==3 ? 2:0;
        chunk("IHDR",header,13);
        chunk("IDAT",packed.data(),uint32_t(length));
        chunk("IEND",nullptr,0);
        zip.end();
        return 1;
    } catch(...) {return 0;}
}
