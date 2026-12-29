#pragma once
#include "Surface.h"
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

// One small triangle per tile. The surrounding texels are padded by
// clamping barycentric weights to limit edge bleed during interpolation.
inline Bytes texture(RSSurface mesh, int side) {
    int rowBytes=side*3+1;
    Bytes raw(rowBytes*side);
    for(int t=0;t<mesh.indexCount/3;t++) {
        const auto &a=mesh.vertices[mesh.indices[t*3]];
        const auto &b=mesh.vertices[mesh.indices[t*3+1]];
        const auto &c=mesh.vertices[mesh.indices[t*3+2]];
        int x0=(t%(side/4))*4, y0=(t/(side/4))*4;
        for(int y=0;y<4;y++) for(int x=0;x<4;x++) {
            float v=std::clamp(x-1,0,1), w=std::clamp(y-1,0,1);
            if(v+w>1) v=w=0.5f;
            float u=1-v-w;
            auto p=&raw[(y0+y)*rowBytes+1+3*(x0+x)];
            p[0]=uint8_t(std::lround((a.red*u+b.red*v+c.red*w)*255));
            p[1]=uint8_t(std::lround((a.green*u+b.green*v+c.green*w)*255));
            p[2]=uint8_t(std::lround((a.blue*u+b.blue*v+c.blue*w)*255));
        }
    }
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
    int side=64;
    while((side/4)*(side/4)<mesh.indexCount/3) side*=2;
    return side;
}
struct UV {float u,v;};
inline UV corner(int t,int corner,int side) {
    const float x=(t%(side/4))*4+1.5f+(corner==1 ? 1.f:0.f);
    const float y=(t/(side/4))*4+1.5f+(corner==2 ? 1.f:0.f);
    return {x/side,1-y/side};
}
} // namespace atlas
