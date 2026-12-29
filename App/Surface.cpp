// Surface nets over a bounded unsigned distance field. The surface is for
// visualization. We never replace the original points or measurement data.
#include "Surface.h"
#include <vector>
#include <array>
#include <algorithm>
#include <memory>
#include <cmath>
#include <thread>
#include <limits>
#include <stdexcept>

#include "SurfaceStorage.hpp"
namespace {
using namespace surface;
struct Sample {
    float distance=4;
    int source=-1;
};
struct ComplexSurface {};
constexpr size_t limit=370000;
constexpr float shell=1.41f;

std::unique_ptr<Mesh> reconstruct(const float *xyz, const uint8_t *rgb, int count,
                                  Vec start, Vec extent, float pitch) {
    auto mesh=std::make_unique<Mesh>();
    start=start-Vec{4,4,4}*pitch;
    const int w=int(std::ceil(extent.x/pitch))+10;
    const int h=int(std::ceil(extent.y/pitch))+10;
    const int d=int(std::ceil(extent.z/pitch))+10;
    const int plane=w*h;
    const int offset[8]={0,1,w,w+1,plane,plane+1,plane+w,plane+w+1};
    std::vector<Sample> field(plane*d);
    std::vector<Vec> local;
    local.reserve(count);
    std::vector<std::vector<int>> bins(d);
    for(int i=0;i<count;i++) {
        Vec p=(Vec{xyz[3*i],xyz[3*i+1],xyz[3*i+2]}-start)*(1/pitch);
        local.push_back(p);
        bins[int(p.z)].push_back(i);
    }
    // Exclusive slice ownership avoids concurrent writes to the distance field.
    const int workers=std::max(1,std::min(6,int(std::thread::hardware_concurrency())));
    auto fill=[&](int lane) {
        for(int z=lane;z<d;z+=workers) {
            for(int bin=std::max(z-2,0);bin<=std::min(z+1,d-1);bin++) {
                for(int index:bins[bin]) {
                    Vec p=local[index];
                    for(int y=int(p.y)-1;y<=int(p.y)+2;y++)
                        for(int x=int(p.x)-1;x<=int(p.x)+2;x++) {
                            float r=(p-Vec{float(x),float(y),float(z)}).sq();
                            auto &node=field[z*plane+y*w+x];
                            if(r<node.distance) { node.distance=r; node.source=index; }
                        }
                }
            }
        }
    };
    std::vector<std::thread> pool;
    pool.reserve(workers-1);
    try {
        for(int i=1;i<workers;i++) pool.emplace_back(fill,i);
    } catch(...) {
        for(auto &thread:pool) thread.join();
        throw;
    }
    fill(0);
    for(auto &thread:pool) thread.join();

    const int stride[3]={1,w,plane};
    const int bits[3]={1,2,4};
    const Vec axis[3]={{1,0,0},{0,1,0},{0,0,1}};
    // Only the preceding two layers of cell indices are needed.
    std::vector<uint32_t> vertexAt(2*plane);
    for(int z=0;z<d-1;z++) for(int y=0;y<h-1;y++) for(int x=0;x<w-1;x++) {
        const int base=z*plane+y*w+x;
        unsigned inside=0;
        for(int k=0;k<8;k++)
            if(field[base+offset[k]].distance < shell*shell) inside|=1u<<k;
        if(!inside || inside==255) continue;
        if(mesh->vertices.size()>=limit) throw ComplexSurface{};
        Vec position{},color{};
        int crossings=0;
        for(int a=0;a<3;a++) for(int k=0;k<8;k++) {
            if(k&bits[a]) continue;
            const int j=k|bits[a];
            const bool low=inside&(1u<<k);
            const bool high=inside&(1u<<j);
            if(low==high) continue;
            auto left=field[base+offset[k]], right=field[base+offset[j]];
            float fraction=(shell*shell-left.distance)/(right.distance-left.distance);
            auto corner=Vec{float(x+(k&1)),float(y+((k>>1)&1)),float(z+(k>>2))};
            position=position+corner+axis[a]*fraction;
            auto c=rgb+3*(low ? left.source : right.source);
            color=color+Vec{float(c[0]),float(c[1]),float(c[2])};
            ++crossings;
        }
        Vec p=start+position*(pitch/crossings);
        auto c=color*(1.f/(255*crossings));
        uint32_t id=uint32_t(mesh->vertices.size());
        mesh->vertices.push_back({p.x,p.y,p.z,0,0,0,c.x,c.y,c.z,1});
        auto cell=[&](int n)->uint32_t& {return vertexAt[n%(2*plane)];};
        cell(base)=id;
        for(int a=0;a<3;a++) {
            if(((inside>>bits[a])&1u)==(inside&1u)) continue;
            int u=stride[(a+1)%3], v=stride[(a+2)%3];
            mesh->quad(id,cell(base-u),cell(base-u-v),cell(base-v),!(inside&1u));
        }
    }
    for(auto &v:mesh->vertices) {
        float length=std::sqrt(v.nx*v.nx+v.ny*v.ny+v.nz*v.nz);
        if(length>1e-12f) { v.nx/=length; v.ny/=length; v.nz/=length; }
        else { v.nx=0; v.ny=1; v.nz=0; }
    }
    return mesh;
}
}

RSSurface buildSurface(const float *xyz, const uint8_t *rgb, int32_t count, float voxel) {
    return buildFineSurface(xyz,rgb,count,voxel,0);
}

RSSurface buildFineSurface(const float *xyz, const uint8_t *rgb, int32_t count, float voxel,int32_t level) {
    if(level<0 || level>2) return {};
    if(!xyz || !rgb || count<3 || count>750000 || !std::isfinite(voxel) || voxel<=0) return {};
    try {
        Vec minimum{xyz[0],xyz[1],xyz[2]}, maximum=minimum;
        for(int i=0;i<count;i++) {
            float x=xyz[3*i],y=xyz[3*i+1],z=xyz[3*i+2];
            if(!(std::abs(x)<10000 && std::abs(y)<10000 && std::abs(z)<10000)) return {};
            minimum={std::min(minimum.x,x),std::min(minimum.y,y),std::min(minimum.z,z)};
            maximum={std::max(maximum.x,x),std::max(maximum.y,y),std::max(maximum.z,z)};
        }
        Vec extent=maximum-minimum;
        float pitch=std::max({voxel*0.85f,extent.x/204,extent.y/204,extent.z/204,0.001f});
        if(level>0) {
            // Keep overlapping support for points sampled one voxel apart,
            // even near corners. Do not spend the volume budget on empty air
            // along the two short axes of a corridor.
            const float length=level==2 ? 600.f:395.f;
            const int64_t budget=level==2 ? 16400000:12200000;
            const float step=level==2 ? .59f:.71f;
            pitch=std::max({voxel*step,extent.x/length,extent.y/length,extent.z/length,.001f});
            while(true) {
                const int64_t nx=int(std::ceil(extent.x/pitch))+10;
                const int64_t ny=int(std::ceil(extent.y/pitch))+10;
                const int64_t nz=int(std::ceil(extent.z/pitch))+10;
                if(nx*ny*nz<=budget) break;
                pitch*=std::max(1.02f,float(std::cbrt(double(nx*ny*nz)/budget)*1.01));
            }
        }
        for(int attempt=0;attempt<(level==0 ? 5:12);attempt++) {
            try {
                auto result=reconstruct(xyz,rgb,count,minimum,extent,pitch);
                if(result->indices.empty()) return {};
                return {result->vertices.data(),result->indices.data(),
                        int32_t(result->vertices.size()),int32_t(result->indices.size()),
                        pitch,result.release()};
            } catch(ComplexSurface&) {pitch*=level==0 ? 1.5f:1.16f;}
        }
    } catch(...) {}
    return {};
}
void freeSurface(RSSurface surface) { delete static_cast<Mesh*>(surface.owner); }
