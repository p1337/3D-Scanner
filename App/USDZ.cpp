// Standalone, uncompressed USDZ packages with a 64-byte-aligned USD layer
// followed by the baked sRGB albedo. No external model or texture references.
#include "Surface.h"
#include "Atlas.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <cstdio>
#include <fstream>
#include <iomanip>
#include <locale>
#include <sstream>
#include <stdexcept>
#include <vector>
#include <zlib.h>

namespace {
class Package {
    struct Entry {
        std::string name;
        uint32_t offset;
        uint32_t crc=0, size=0;
    };
    std::ofstream out;
    std::vector<Entry> directory;
    void put(uint32_t value, int width=4) {
        for(int j=0;j<width;j++) out.put(char((value>>(j*8))&255));
    }
    void header(const Entry &e,bool central,int extra) {
        put(central?0x02014b50:0x04034b50);
        if(central) put(20,2);
        put(20,2); put(0,2); put(0,2); put(0,2); put(33,2);
        put(e.crc); put(e.size); put(e.size);
        put(uint32_t(e.name.size()),2); put(extra,2);
        if(central) {
            put(0,2);put(0,2);put(0,2);put(0);put(e.offset);
        }
        out.write(e.name.data(),e.name.size());
        if(extra) {
            put(0x1986,2); put(extra-4,2);
            for(int i=4;i<extra;i++) out.put(0);
        }
    }
public:
    explicit Package(const char *path):out(path,std::ios::binary) {
        out.exceptions(std::ios::failbit | std::ios::badbit);
    }
    void begin(std::string name) {
        uint32_t offset=uint32_t(out.tellp());
        directory.push_back({name,offset});
        int extra=(64-(offset+30+name.size())%64)%64;
        if(extra>0 && extra<4) extra+=64;
        header(directory.back(),false,extra);
    }
    void bytes(const uint8_t *input, size_t n) {
        auto &e=directory.back();
        e.crc=uint32_t(crc32(e.crc,input,uInt(n)));
        e.size+=uint32_t(n);
        out.write(reinterpret_cast<const char*>(input),n);
    }
    void flush(std::ostringstream &s) {
        auto str=s.str();
        bytes(reinterpret_cast<const uint8_t*>(str.data()),str.size());
        s.str("");
    }
    void end() {
        auto &e=directory.back();
        auto pos=out.tellp();
        out.seekp(e.offset+14);
        put(e.crc); put(e.size); put(e.size);
        out.seekp(pos);
    }
    void finish() {
        auto start=uint32_t(out.tellp());
        for(const auto &e:directory) header(e,true,0);
        auto size=uint32_t(out.tellp())-start;
        put(0x06054b50);put(0,2);put(0,2);
        put(uint32_t(directory.size()),2);put(uint32_t(directory.size()),2);
        put(size);put(start);put(0,2);
        out.close();
    }
};

void layer(Package &archive, RSSurface mesh, int side) {
    std::ostringstream s;
    s.imbue(std::locale::classic());
    s<<std::setprecision(8)<<R"usd(#usda 1.0
(
    defaultPrim = "RaumScan"
    metersPerUnit = 1
    upAxis = "Y"
)
def Xform "RaumScan" (
    kind = "component"
)
{
    def Material "Albedo" {
        token outputs:surface.connect = </RaumScan/Albedo/Surface.outputs:surface>
        def Shader "Surface" {
            uniform token info:id = "UsdPreviewSurface"
            color3f inputs:diffuseColor.connect = </RaumScan/Albedo/Texture.outputs:rgb>
            float inputs:metallic = 0
            float inputs:roughness = 0.82
            token outputs:surface
        }
        def Shader "Texture" {
            uniform token info:id = "UsdUVTexture"
            asset inputs:file = @color.png@
            token inputs:sourceColorSpace = "sRGB"
            float2 inputs:st.connect = </RaumScan/Albedo/UV.outputs:result>
            float3 outputs:rgb
        }
        def Shader "UV" {
            uniform token info:id = "UsdPrimvarReader_float2"
            string inputs:varname = "st"
            float2 outputs:result
        }
    }
    def Mesh "Scan" (
        prepend apiSchemas = ["MaterialBindingAPI"]
    )
    {
        rel material:binding = </RaumScan/Albedo>
        uniform token subdivisionScheme = "none"
        uniform bool doubleSided = true
        point3f[] points = [)usd";
    float xmin=mesh.vertices[0].x,xmax=xmin,ymin=mesh.vertices[0].y,ymax=ymin,zmin=mesh.vertices[0].z,zmax=zmin;
    for(int i=0;i<mesh.vertexCount;i++) {
        auto &v=mesh.vertices[i];
        if(i) s<<",";
        s<<"("<<v.x<<","<<v.y<<","<<v.z<<")";
        xmin=std::min(xmin,v.x);xmax=std::max(xmax,v.x);
        ymin=std::min(ymin,v.y);ymax=std::max(ymax,v.y);
        zmin=std::min(zmin,v.z);zmax=std::max(zmax,v.z);
        if(i%4096==4095) archive.flush(s);
    }
    s<<"]\n        float3[] extent = [("<<xmin<<","<<ymin<<","<<zmin<<"),("<<xmax<<","<<ymax<<","<<zmax<<")]\n";
    s<<"        normal3f[] normals = [";
    for(int i=0;i<mesh.vertexCount;i++) {
        auto &v=mesh.vertices[i];
        if(i) s<<",";
        s<<"("<<v.nx<<","<<v.ny<<","<<v.nz<<")";
        if(i%4096==4095) archive.flush(s);
    }
    s<<"] (interpolation = \"vertex\")\n        int[] faceVertexCounts = [";
    for(int i=0;i<mesh.indexCount/3;i++) s<<(i?",3":"3");
    s<<"]\n        int[] faceVertexIndices = [";
    for(int i=0;i<mesh.indexCount;i++) {
        if(i) s<<",";
        s<<mesh.indices[i];
        if(i%8192==8191) archive.flush(s);
    }
    s<<"]\n        texCoord2f[] primvars:st = [";
    for(int i=0;i<mesh.indexCount/3;i++) {
        for(int j=0;j<3;j++) {
            const auto uv=atlas::corner(i,j,side,atlas::tileSize(mesh));
            if(i || j) s<<",";
            s<<"("<<uv.u<<","<<uv.v<<")";
        }
        if(i%2048==2047) archive.flush(s);
    }
    s<<"] (interpolation = \"faceVarying\")\n    }\n}\n";
    archive.flush(s);
}
} // namespace

int saveUSDZ(RSSurface mesh, const char *path) {
    if(!mesh.owner || !path || mesh.indexCount<=0 || mesh.vertexCount<=0) return 0;
    try {
        const int side=atlas::dimension(mesh);
        Package archive(path);
        archive.begin("scene.usda");
        layer(archive,mesh,side);
        archive.end();
        auto png=atlas::texture(mesh,side);
        archive.begin("color.png");
        archive.bytes(png.data(),png.size());
        archive.end();
        archive.finish();
        return 1;
    } catch(...) {
        std::remove(path);
        return 0;
    }
}
