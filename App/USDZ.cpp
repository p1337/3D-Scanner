// Standalone, uncompressed USDZ packages with a 64-byte-aligned USD layer
// followed by the baked sRGB albedo. No external model or texture references.
#include "Surface.h"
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
using Bytes = std::vector<uint8_t>;
void bigEndian(Bytes &bytes, uint32_t v) {
    for(int s=24;s>=0;s-=8) bytes.push_back(uint8_t(v>>s));
}
void chunk(Bytes &out, const char *type, const Bytes &data) {
    bigEndian(out,uint32_t(data.size()));
    auto offset=out.size();
    out.insert(out.end(),type,type+4);
    out.insert(out.end(),data.begin(),data.end());
    bigEndian(out,uint32_t(crc32(0,out.data()+offset,uInt(data.size()+4))));
}

// One small triangle per tile. The surrounding texels are padded by
// clamping barycentric weights to limit edge bleed during interpolation.
Bytes texture(RSSurface mesh, int side) {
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
        float u=((i%(side/4))*4+1.5f)/side;
        float v=1-((i/(side/4))*4+1.5f)/side;
        if(i) s<<",";
        s<<"("<<u<<","<<v<<"),("<<u+1.f/side<<","<<v<<"),("<<u<<","<<v-1.f/side<<")";
        if(i%2048==2047) archive.flush(s);
    }
    s<<"] (interpolation = \"faceVarying\")\n    }\n}\n";
    archive.flush(s);
}
} // namespace

int saveUSDZ(RSSurface mesh, const char *path) {
    if(!mesh.owner || !path || mesh.indexCount<=0 || mesh.vertexCount<=0) return 0;
    try {
        int side=64;
        while((side/4)*(side/4)<mesh.indexCount/3) side*=2;
        if(side>4096) return 0;
        Package archive(path);
        archive.begin("scene.usda");
        layer(archive,mesh,side);
        archive.end();
        auto png=texture(mesh,side);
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
