#pragma once
#include "SurfaceStorage.hpp"
#include <algorithm>
#include <cmath>
#include <stdexcept>
#include <vector>
#include <zlib.h>

namespace atlas {
using Bytes = std::vector<uint8_t>;
inline void bigEndian(Bytes &bytes, uint32_t v) {
    for(int s=24;s>=0;s-=8) bytes.push_back(uint8_t(v>>s));
}
inline void chunk(Bytes &out, const char *type, const Bytes &data) {
    bigEndian(out,uint32_t(data.size()));
    auto offset=out.size();
    out.insert(out.end(),type,type+4);
    out.insert(out.end(),data.begin(),data.end());
    bigEndian(out,uint32_t(crc32(0,out.data()+offset,uInt(data.size()+4))));
}

inline const surface::Mesh& storage(RSSurface mesh) {
    return *static_cast<const surface::Mesh*>(mesh.owner);
}
inline int tileSize(RSSurface mesh) { return storage(mesh).tile; }

// A one-texel gutter around each triangle keeps bilinear filtering in its own
// tile. Clamp outside samples to the closest edge of the reference triangle.
inline void weights(int x,int y,int tile,float& u,float& v,float& w) {
    v=std::clamp(float(x-1)/(tile-3),0.f,1.f);
    w=std::clamp(float(y-1)/(tile-3),0.f,1.f);
    if(v+w>1) {
        const float delta=(v+w-1)*.5f;
        v-=delta;
        w-=delta;
    }
    u=std::max(0.f,1-v-w);
}
inline uint8_t byte(float x) {return uint8_t(std::clamp(std::lround(x),0L,255L));}

inline void base(RSSurface mesh,int side,int tile,uint8_t* pixels,int pitch) {
    const int across=side/tile;
    for(int t=0;t<mesh.indexCount/3;t++) {
        const auto &a=mesh.vertices[mesh.indices[t*3]];
        const auto &b=mesh.vertices[mesh.indices[t*3+1]];
        const auto &c=mesh.vertices[mesh.indices[t*3+2]];
        int x0=(t%across)*tile, y0=(t/across)*tile;
        for(int y=0;y<tile;y++) for(int x=0;x<tile;x++) {
            float u,v,w;
            weights(x,y,tile,u,v,w);
            auto p=&pixels[(y0+y)*pitch+3*(x0+x)];
            p[0]=byte((a.red*u+b.red*v+c.red*w)*255);
            p[1]=byte((a.green*u+b.green*v+c.green*w)*255);
            p[2]=byte((a.blue*u+b.blue*v+c.blue*w)*255);
        }
    }
}

inline Bytes texture(RSSurface mesh, int side) {
    int rowBytes=side*3+1;
    Bytes raw(rowBytes*side);
    const auto& bake=storage(mesh);
    if(!bake.photo.empty() && side==bake.side) {
        for(int y=0;y<side;y++) {
            std::copy_n(bake.photo.data()+y*side*3,side*3,raw.data()+y*rowBytes+1);
        }
    } else base(mesh,side,4,raw.data()+1,rowBytes);
    Bytes png{137,80,78,71,13,10,26,10}, header;
    bigEndian(header,side);
    bigEndian(header,side);
    header.insert(header.end(),{8,2,0,0,0});
    chunk(png,"IHDR",header);
    chunk(png,"sRGB",{0});
    uLongf length=compressBound(raw.size());
    Bytes data(length);
    if(compress2(data.data(),&length,raw.data(),raw.size(),Z_BEST_SPEED)!=Z_OK)
        throw std::runtime_error("PNG");
    data.resize(length);
    chunk(png,"IDAT",data);
    chunk(png,"IEND",{});
    return png;
}

inline int dimension(RSSurface mesh) {
    if(!mesh.owner || !mesh.vertices || !mesh.indices || mesh.indexCount<=0 ||
       mesh.vertexCount<=0 || mesh.indexCount%3!=0 || mesh.indexCount>3145728)
        throw std::runtime_error("invalid mesh");
    if(storage(mesh).side>0) return storage(mesh).side;
    int side=64;
    while((side/4)*(side/4)<mesh.indexCount/3) side*=2;
    return side;
}
struct UV {float u,v;};
inline UV corner(int t,int corner,int side,int tile) {
    const float x=(t%(side/tile))*tile+1.5f+(corner==1 ? float(tile-3):0.f);
    const float y=(t/(side/tile))*tile+1.5f+(corner==2 ? float(tile-3):0.f);
    return {x/side,1-y/side};
}
} // namespace atlas
