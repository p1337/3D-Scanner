#include "Printer.h"
#include "StreamZip.hpp"
#include <cmath>
#include <cstdio>
#include <cstring>
#include <iomanip>
#include <locale>

namespace {
struct Pt {
    float x,y,z;
    Pt operator-(Pt b) const {return {x-b.x,y-b.y,z-b.z};}
    Pt cross(Pt b) const {return {y*b.z-z*b.y,z*b.x-x*b.z,x*b.y-y*b.x};}
    Pt normalize() const {
        float length=std::sqrt(x*x+y*y+z*z);
        if(!(length>0)) throw std::runtime_error("Degenerate triangle");
        return {x/length,y/length,z/length};
    }
};
static_assert(sizeof(Pt)==12,"STL binary layout");
Pt printVertex(const RSVertex& v) {return {v.x*1000,-v.z*1000,v.y*1000};}
bool valid(RSPrint model,const char* path) {
    auto& m=model.surface;
    return path && model.closed==1 && m.owner && m.indexCount>0 && m.indexCount%3==0 &&
           m.vertices && m.vertexCount>=4 && m.indices && model.volumeCM3>0;
}

void xml(rs::StreamZip& archive,const RSSurface& m,RSPrintColors colors) {
    archive.begin("[Content_Types].xml");
    archive.text(R"(<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>
</Types>)");
    archive.end();
    archive.begin("_rels/.rels");
    archive.text(R"(<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Target="/3D/3dmodel.model" Id="r0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
</Relationships>)");
    archive.end();
    archive.begin("3D/3dmodel.model");
    std::ostringstream s;
    s.imbue(std::locale::classic());
    s<<std::setprecision(9);
    s<<R"(<?xml version="1.0" encoding="UTF-8"?>
<model unit="millimeter" xml:lang="de-DE" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">
<metadata name="Application">RaumScan</metadata>
<resources>)";
    const int objectID=colors.count?2:1;
    if(colors.count) {
        if(!colors.face || !colors.rgb || colors.count<1 || colors.count>8) throw std::runtime_error("Palette");
        s<<"<basematerials id=\"1\">\n";
        for(int i=0;i<colors.count;i++) {
            const uint8_t* p=colors.rgb+3*i;
            char hex[9];
            std::snprintf(hex,sizeof(hex),"#%02X%02X%02X",unsigned(p[0]),unsigned(p[1]),unsigned(p[2]));
            s<<"<base name=\"Farbe "<<i+1<<"\" displaycolor=\""<<hex<<"\"/>\n";
        }
        s<<"</basematerials>\n";
    }
    s<<"<object id=\""<<objectID<<"\" type=\"model\" name=\"RaumScan\"";
    if(colors.count) s<<" pid=\"1\" pindex=\"0\"";
    s<<"><mesh><vertices>\n";
    for(int i=0;i<m.vertexCount;i++) {
        const auto v=printVertex(m.vertices[i]);
        s<<"<vertex x=\""<<v.x<<"\" y=\""<<v.y<<"\" z=\""<<v.z<<"\"/>\n";
        if(i%4096==4095) archive.flush(s);
    }
    s<<"</vertices><triangles>\n";
    for(int i=0;i<m.indexCount;i+=3) {
        s<<"<triangle v1=\""<<m.indices[i]<<"\" v2=\""<<m.indices[i+1]<<"\" v3=\""<<m.indices[i+2]<<"\"";
        if(colors.count) {
            int id=colors.face[i/3];
            if(id>=colors.count) throw std::runtime_error("Material index");
            s<<" pid=\"1\" p1=\""<<id<<"\"";
        }
        s<<"/>\n";
        if(i%12288==12285) archive.flush(s);
    }
    s<<"</triangles></mesh></object></resources>\n<build><item objectid=\""<<objectID<<"\"/></build>\n</model>";
    archive.flush(s);
    archive.end();
}
}

int32_t rsWrite3MF(RSPrint model,const char *path) {
    return rsWrite3MFRGB(model,path,nullptr,0);
}

int32_t rsWrite3MFRGB(RSPrint model,const char *path,const uint8_t* palette,int32_t count) {
    if(!valid(model,path)) return 0;
    auto colors=rsPrintColors(model);
    if(palette || count) {
        if(!palette || count<1 || count!=colors.count) return 0;
        colors.rgb=palette;
    }
    try {
        rs::StreamZip package(path);
        xml(package,model.surface,colors);
        package.finish();
        return 1;
    } catch(...) { std::remove(path); return 0; }
}

int32_t rsWriteSTL(RSPrint model,const char *path) {
    if(!valid(model,path)) return 0;
    try {
        auto& m=model.surface;
        std::ofstream out(path,std::ios::binary);
        out.exceptions(std::ios::failbit|std::ios::badbit);
        char header[80]="RaumScan | millimetres | Z up";
        uint32_t count=uint32_t(m.indexCount/3);
        out.write(header,80);
        // Supported iOS and test platforms use little-endian IEEE 754.
        out.write(reinterpret_cast<const char*>(&count),4);
        for(int i=0;i<m.indexCount;i+=3) {
            Pt v[4];
            for(int j=0;j<3;j++) v[j+1]=printVertex(m.vertices[m.indices[i+j]]);
            v[0]=(v[2]-v[1]).cross(v[3]-v[1]).normalize();
            out.write(reinterpret_cast<const char*>(&v),48);
            out.put(0);out.put(0);
        }
        out.close();
        return 1;
    } catch(...) { std::remove(path); return 0; }
}
