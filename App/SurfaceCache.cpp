#include "SurfaceCache.h"
#include "SurfaceStorage.hpp"
#include <cmath>
#include <cstdio>
#include <memory>
#include <zlib.h>

namespace {
// Process-local ABI, never exported or embedded into a project backup.
// Each file has an exact size and a checksum covering metadata and all arrays.
struct Header {
    uint32_t magic,version,fingerprint;
    uint32_t vertices,indices,side,tile;
    float pitch;
    int32_t views,photos,coverage;
};
static_assert(sizeof(Header)==44 && sizeof(RSVertex)==40);
constexpr uint32_t magic = 0x434d5352, version = 1;

bool valid(const Header& h) {
    if(h.magic!=magic || h.version!=version || h.vertices<3 || h.vertices>450000 ||
       h.indices<3 || h.indices>3000000 || h.indices%3 ||
       !(h.pitch>0.f && h.pitch<1000.f) || h.views<0 || h.views>160 ||
       h.photos<0 || h.photos>64 || h.coverage<0 || h.coverage>100) return false;
    if(!h.photos) return !h.side && h.tile==4 && !h.coverage;
    if(h.tile<4 || h.tile>24 || h.side<64 || h.side>4096 || (h.side&(h.side-1))) return false;
    auto across=h.side/h.tile;
    return h.indices/3<=across*across;
}
bool sane(const surface::Mesh& mesh) {
    for(const auto& v:mesh.vertices) {
        for(float p:{v.x,v.y,v.z}) if(!(std::abs(p)<=1.0e6f)) return false;
        for(float n:{v.nx,v.ny,v.nz}) if(!(std::abs(n)<=1.001f)) return false;
        for(float c:{v.red,v.green,v.blue,v.alpha}) if(!(c>=-0.0001f && c<=1.0001f)) return false;
    }
    for(auto i:mesh.indices) if(i>=mesh.vertices.size())return false;
    return true;
}
size_t pixelBytes(const Header& h) {return size_t(h.side)*h.side*3;}
size_t byteCount(const Header& h) {
    return sizeof(Header) + h.vertices*sizeof(RSVertex) + h.indices*sizeof(uint32_t)
        + pixelBytes(h) + sizeof(uint32_t);
}
using Handle=std::unique_ptr<FILE,int(*)(FILE*)>;
struct Block {
    FILE* file;
    uint32_t crc=0;
    bool write(const void* src,size_t size) {
        if(!size)return true;
        crc=uint32_t(crc32(crc,static_cast<const Bytef*>(src),uInt(size)));
        return std::fwrite(src,1,size,file)==size;
    }
    bool read(void* dst,size_t size) {
        if(!size)return true;
        if(std::fread(dst,1,size,file)!=size) return false;
        crc=uint32_t(crc32(crc,static_cast<Bytef*>(dst),uInt(size)));
        return true;
    }
};
}

int32_t rsStoreSurface(RSCachedSurface data,uint32_t fingerprint,const char* file) {
    if(!file || !data.mesh.owner) return 0;
    const auto& m=*static_cast<const surface::Mesh*>(data.mesh.owner);
    Header h{magic,version,fingerprint,uint32_t(data.mesh.vertexCount),uint32_t(data.mesh.indexCount),
             uint32_t(m.side),uint32_t(m.tile),data.mesh.pitch,data.fusedViews,data.photos,data.coverage};
    if(!valid(h) || h.vertices!=m.vertices.size() || h.indices!=m.indices.size() ||
       m.photo.size()!=pixelBytes(h) || !sane(m))return 0;
    Handle out(std::fopen(file,"wb"),&fclose);
    if(!out) return 0;
    Block writer{out.get()};
    if(!writer.write(&h,sizeof(h)) ||
       !writer.write(m.vertices.data(),h.vertices*sizeof(RSVertex)) ||
       !writer.write(m.indices.data(),h.indices*sizeof(uint32_t)) ||
       !writer.write(m.photo.data(),m.photo.size()) ||
       std::fwrite(&writer.crc,sizeof(writer.crc),1,out.get())!=1)return 0;
    return std::fclose(out.release())==0;
}

RSCachedSurface rsReadSurface(uint32_t fingerprint,const char* file) {
    if(!file) return {};
    try {
        Handle in(std::fopen(file,"rb"),&fclose);
        if(!in || fseek(in.get(),0,SEEK_END)!=0)return {};
        auto length=ftell(in.get());
        if(length<0 || fseek(in.get(),0,SEEK_SET)!=0)return {};
        Block reader{in.get()};
        Header h{};
        if(!reader.read(&h,sizeof(h)) || !valid(h) || h.fingerprint!=fingerprint ||
           size_t(length)!=byteCount(h)) return {};
        auto m=std::make_unique<surface::Mesh>();
        m->vertices.resize(h.vertices);
        m->indices.resize(h.indices);
        m->side=int(h.side);
        m->tile=int(h.tile);
        m->photo.resize(pixelBytes(h));
        uint32_t stored=0;
        if(!reader.read(m->vertices.data(),h.vertices*sizeof(RSVertex)) ||
           !reader.read(m->indices.data(),h.indices*sizeof(uint32_t)) ||
           !reader.read(m->photo.data(),m->photo.size()) ||
           std::fread(&stored,sizeof(stored),1,in.get())!=1 || stored!=reader.crc ||
           !sane(*m))return {};
        RSSurface mesh{m->vertices.data(),m->indices.data(),int32_t(h.vertices),
                       int32_t(h.indices),h.pitch,m.release()};
        return {mesh,h.views,h.photos,h.coverage};
    } catch(...) {return {};}
}
