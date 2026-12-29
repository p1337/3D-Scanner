#include "Surface.h"
#include "Atlas.hpp"
#include "StreamZip.hpp"
#include <cmath>
#include <cstddef>
#include <array>
#include <cstdio>
#include <iomanip>
#include <locale>
#include <sstream>

namespace {
// Validate before building a texture, where an index is used to fetch colours.
bool valid(RSSurface mesh) {
    if(!mesh.owner || !mesh.vertices || !mesh.indices || mesh.vertexCount<3 ||
       mesh.vertexCount>1'500'000 || mesh.indexCount<3 || mesh.indexCount>3'145'728 ||
       mesh.indexCount%3) return false;
    for(int i=0;i<mesh.indexCount;i++)
        if(mesh.indices[i]>=uint32_t(mesh.vertexCount)) return false;
    for(int i=0;i<mesh.vertexCount;i++) {
        const auto& p=mesh.vertices[i];
        if(!(std::abs(p.x)<20000 && std::abs(p.y)<20000 && std::abs(p.z)<20000 &&
             std::abs(p.nx)<=1.01 && std::abs(p.ny)<=1.01 && std::abs(p.nz)<=1.01 &&
             p.red>=0 && p.red<=1 && p.green>=0 && p.green<=1 && p.blue>=0 && p.blue<=1)) return false;
    }
    return true;
}

void obj(rs::StreamZip& out,RSSurface mesh,int side) {
    out.begin("RaumScan.obj");
    std::ostringstream s;
    s.imbue(std::locale::classic());
    s<<std::setprecision(9)<<"# RaumScan, meters, right-handed, Y up\nmtllib RaumScan.mtl\no Scan\n";
    for(int i=0;i<mesh.vertexCount;i++) {
        auto& p=mesh.vertices[i];
        s<<"v "<<p.x<<" "<<p.y<<" "<<p.z<<"\n";
        if(i%2048==2047) out.flush(s);
    }
    for(int i=0;i<mesh.vertexCount;i++) {
        auto& p=mesh.vertices[i];
        s<<"vn "<<p.nx<<" "<<p.ny<<" "<<p.nz<<"\n";
        if(i%2048==2047) out.flush(s);
    }
    for(int i=0;i<mesh.indexCount;i++) {
        auto uv=atlas::corner(i/3,i%3,side,atlas::tileSize(mesh));
        s<<"vt "<<uv.u<<" "<<uv.v<<"\n";
        if(i%3072==3071) out.flush(s);
    }
    s<<"usemtl Albedo\ns 1\n";
    for(int i=0;i<mesh.indexCount;i+=3) {
        s<<"f";
        for(int j=i;j<i+3;j++) {
            auto k=mesh.indices[j]+1;
            s<<" "<<k<<"/"<<j+1<<"/"<<k;
        }
        s<<"\n";
        if(i%3072==3069) out.flush(s);
    }
    out.flush(s);
    out.end();
    out.begin("RaumScan.mtl");
    out.text("newmtl Albedo\nKa 0 0 0\nKd 1 1 1\nKs 0 0 0\nd 1\nillum 1\nmap_Kd color.png\n");
    out.end();
    const auto png=atlas::texture(mesh,side);
    out.begin("color.png",false);
    out.write(png.data(),png.size());
    out.end();
    out.finish();
}

struct Vertex {
    float x,y,z,nx,ny,nz;
    uint16_t r,g,b,a;
};
static_assert(sizeof(Vertex)==32 && offsetof(Vertex,r)==24,"glTF vertex alignment");
uint16_t linear(float x) {
    const float y=x<=0.04045f?x/12.92f:std::pow((x+0.055f)/1.055f,2.4f);
    return uint16_t(std::clamp(std::lround(65535*y),0L,65535L));
}
struct Limits {
    float lo[3],hi[3];
    explicit Limits(RSSurface mesh,bool expanded=false) {
        const auto& p=mesh.vertices[expanded ? mesh.indices[0]:0];
        lo[0]=hi[0]=p.x; lo[1]=hi[1]=p.y; lo[2]=hi[2]=p.z;
        const int n=expanded ? mesh.indexCount:mesh.vertexCount;
        for(int i=1;i<n;i++) {
            auto& v=mesh.vertices[expanded ? mesh.indices[i]:i];
            const float a[]={v.x,v.y,v.z};
            for(int j=0;j<3;j++) {
                lo[j]=std::min(lo[j],a[j]);
                hi[j]=std::max(hi[j],a[j]);
            }
        }
    }
};

void photoGLB(std::ofstream& out,RSSurface mesh) {
    // A vertex belongs to several tiles. Expand face corners and use the same
    // positions/normals as USDZ. glTF texture V runs downwards from the top.
    const int side=atlas::dimension(mesh),tile=atlas::tileSize(mesh);
    const auto png=atlas::texture(mesh,side);
    const uint32_t count=mesh.indexCount;
    const uint32_t vbytes=count*32;
    const uint32_t padding=(4-png.size()%4)%4;
    const uint32_t length=vbytes+uint32_t(png.size())+padding;
    const Limits box(mesh,true);
    std::ostringstream doc;
    doc.imbue(std::locale::classic());
    doc<<std::setprecision(9);
    doc<<R"({"asset":{"version":"2.0","generator":"RaumScan"},"scene":0,)"
       <<R"("scenes":[{"nodes":[0]}],"nodes":[{"mesh":0,"name":"RaumScan"}],)"
       <<R"("meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"material":0}]}],)"
       <<R"("materials":[{"name":"Fotos","doubleSided":true,"pbrMetallicRoughness":{"metallicFactor":0,"roughnessFactor":0.86,"baseColorTexture":{"index":0}}}],)"
       <<R"("textures":[{"source":0,"sampler":0}],"images":[{"bufferView":1,"mimeType":"image/png"}],)"
       <<R"("samplers":[{"magFilter":9729,"minFilter":9729,"wrapS":33071,"wrapT":33071}],)"
       <<R"("buffers":[{"byteLength":)"<<length<<"}],"
       <<R"("bufferViews":[{"buffer":0,"byteLength":)"<<vbytes<<R"(,"byteStride":32,"target":34962},)"
       <<R"({"buffer":0,"byteOffset":)"<<vbytes<<R"(,"byteLength":)"<<png.size()<<"}],"
       <<R"("accessors":[{"bufferView":0,"byteOffset":0,"componentType":5126,"count":)"<<count
       <<R"(,"type":"VEC3","min":[)"<<box.lo[0]<<","<<box.lo[1]<<","<<box.lo[2]
       <<R"(],"max":[)"<<box.hi[0]<<","<<box.hi[1]<<","<<box.hi[2]<<"]},"
       <<R"({"bufferView":0,"byteOffset":12,"componentType":5126,"count":)"<<count<<R"(,"type":"VEC3"},)"
       <<R"({"bufferView":0,"byteOffset":24,"componentType":5126,"count":)"<<count<<R"(,"type":"VEC2"}]})";
    auto json=doc.str();
    while(json.size()%4)json.push_back(' ');
    const uint32_t jsonSize=uint32_t(json.size());
    const uint32_t header[]={0x46546c67,2,28+jsonSize+length,jsonSize,0x4e4f534a};
    out.write(reinterpret_cast<const char*>(header),sizeof(header));
    out.write(json.data(),json.size());
    const uint32_t binary[]={length,0x004e4942};
    out.write(reinterpret_cast<const char*>(binary),sizeof(binary));
    std::array<std::array<float,8>,1024> row;
    for(uint32_t i=0;i<count;i++) {
        const auto& p=mesh.vertices[mesh.indices[i]];
        const auto uv=atlas::corner(i/3,i%3,side,tile);
        const size_t j=i%row.size();
        row[j]={p.x,p.y,p.z,p.nx,p.ny,p.nz,uv.u,1-uv.v};
        if(j+1==row.size() || i==count-1)
            out.write(reinterpret_cast<const char*>(row.data()),(j+1)*32);
    }
    out.write(reinterpret_cast<const char*>(png.data()),png.size());
    const uint32_t zero=0;
    out.write(reinterpret_cast<const char*>(&zero),padding);
}

void glb(std::ofstream& out,RSSurface mesh) {
    // All supported iPhones and host tests are little-endian. Numeric offsets
    // are four-byte aligned, including the UTF-8 JSON chunk and index buffer.
    const uint32_t vbytes=mesh.vertexCount*sizeof(Vertex);
    const uint32_t ibytes=mesh.indexCount*sizeof(uint32_t);
    const Limits box(mesh);
    std::ostringstream doc;
    doc.imbue(std::locale::classic());
    doc<<std::setprecision(9);
    doc<<R"({"asset":{"version":"2.0","generator":"RaumScan"},"scene":0,)"
       <<R"("scenes":[{"nodes":[0]}],"nodes":[{"mesh":0,"name":"RaumScan"}],)"
       <<R"("meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"COLOR_0":2},"indices":3,"material":0}]}],)"
       <<R"("materials":[{"name":"Farbe","doubleSided":true,"pbrMetallicRoughness":{"metallicFactor":0,"roughnessFactor":0.86}}],)"
       <<R"("buffers":[{"byteLength":)"<<vbytes+ibytes<<"}],"
       <<R"("bufferViews":[{"buffer":0,"byteLength":)"<<vbytes<<R"(,"byteStride":32,"target":34962},)"
       <<R"({"buffer":0,"byteOffset":)"<<vbytes<<R"(,"byteLength":)"<<ibytes<<R"(,"target":34963}],)"
       <<R"("accessors":[{"bufferView":0,"byteOffset":0,"componentType":5126,"count":)"<<mesh.vertexCount
       <<R"(,"type":"VEC3","min":[)"<<box.lo[0]<<","<<box.lo[1]<<","<<box.lo[2]
       <<R"(],"max":[)"<<box.hi[0]<<","<<box.hi[1]<<","<<box.hi[2]<<"]},"
       <<R"({"bufferView":0,"byteOffset":12,"componentType":5126,"count":)"<<mesh.vertexCount<<R"(,"type":"VEC3"},)"
       <<R"({"bufferView":0,"byteOffset":24,"normalized":true,"componentType":5123,"count":)"<<mesh.vertexCount<<R"(,"type":"VEC4"},)"
       <<R"({"bufferView":1,"componentType":5125,"count":)"<<mesh.indexCount<<R"(,"type":"SCALAR"}]})";
    auto json=doc.str();
    while(json.size()%4)json.push_back(' ');
    const uint32_t jsonSize=uint32_t(json.size());
    const uint32_t header[]={0x46546c67,2,28+jsonSize+vbytes+ibytes,jsonSize,0x4e4f534a};
    out.write(reinterpret_cast<const char*>(header),sizeof(header));
    out.write(json.data(),json.size());
    const uint32_t binary[]={vbytes+ibytes,0x004e4942};
    out.write(reinterpret_cast<const char*>(binary),sizeof(binary));
    std::array<Vertex,1024> row;
    for(int i=0;i<mesh.vertexCount;i++) {
        auto& p=mesh.vertices[i];
        const size_t j=i%row.size();
        row[j]={p.x,p.y,p.z,p.nx,p.ny,p.nz,linear(p.red),linear(p.green),linear(p.blue),65535};
        if(j+1==row.size() || i==mesh.vertexCount-1)
            out.write(reinterpret_cast<const char*>(row.data()),(j+1)*sizeof(Vertex));
    }
    out.write(reinterpret_cast<const char*>(mesh.indices),ibytes);
}
}

int saveOBJ(RSSurface mesh,const char *path) {
    if(!path || !valid(mesh))return 0;
    try {
        rs::StreamZip file(path);
        obj(file,mesh,atlas::dimension(mesh));
        return 1;
    } catch(...) { std::remove(path); return 0; }
}
int saveGLB(RSSurface mesh,const char *path) {
    if(!path || !valid(mesh))return 0;
    try {
        std::ofstream file(path,std::ios::binary);
        file.exceptions(std::ios::badbit|std::ios::failbit);
        if(atlas::storage(mesh).photo.empty())glb(file,mesh);
        else photoGLB(file,mesh);
        file.close();
        return 1;
    } catch(...) { std::remove(path); return 0; }
}
