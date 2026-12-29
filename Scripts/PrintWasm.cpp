// Narrow adapter for the offline browser worker. The mesh routines, topology
// checks and both file writers are exactly those used by the iPhone app.
#include "Printer.h"
#include <cstddef>
#include <cstdint>

namespace {
RSPrint result{};
RSPrintSection plane{};
static_assert(sizeof(RSPrintSection)==28 && offsetof(RSPrintSection,areaMM2)==16);
struct Preview {
    const RSVertex* vertices;
    const uint32_t* indices;
    int32_t vertexCount, indexCount;
    const uint8_t* face;
    const uint8_t* rgb;
    int32_t count, base;
    float width,depth,height,diameter,volume,retained;
    RSStandInfo stand;
};
Preview preview{};
static_assert(sizeof(Preview)==72 && offsetof(Preview,stand)==56 && sizeof(RSVertex)==40 && offsetof(Preview,width)==32);
}

extern "C" {
const RSPrintSection* rsWebSection(float zMM) {
    rsFreePrintSection(plane);
    plane=rsPrintSection(result,zMM);
    return plane.owner ? &plane:nullptr;
}
void rsWebRelease() {
    rsFreePrintSection(plane);
    plane={};
    rsFreePrint(result);
    result={};
    preview={};
}

const Preview* rsWebBuild(const float* xyz,const uint8_t* rgb,int32_t count,float pitch,
                          float height,int32_t base,int32_t detail,int32_t bridge,int32_t colors,
                          float factor,float thickness) {
    rsWebRelease();
    RSPrintPlan plan{height,thickness,0,base?3:0,detail,bridge};
    if(base)result=rsPrintableFitted(xyz,rgb,count,pitch,plan,colors,factor);
    else result=colors ? rsPrintableRGB(xyz,rgb,count,pitch,plan,colors):rsPrintable(xyz,count,pitch,plan);
    const auto& mesh=result.surface;
    auto palette=rsPrintColors(result);
    if(!result.closed || !mesh.owner || !(result.volumeCM3>0) ||
       (colors && (!palette.count || !palette.face || !palette.rgb))) {
        rsWebRelease();
        return nullptr;
    }
    preview={mesh.vertices,mesh.indices,mesh.vertexCount,mesh.indexCount,
             palette.face,palette.rgb,palette.count,palette.base,
             result.widthMM,result.depthMM,result.heightMM,result.baseWidthMM,
             result.volumeCM3,result.retainedFraction,rsPrintStandInfo(result)};
    return &preview;
}
int32_t rsWebExport(int32_t is3mf,const uint8_t* colors,int32_t n) {
    if(!result.closed) return 0;
    if(!is3mf) return rsWriteSTL(result,"/print.stl");
    if(n) return rsWrite3MFRGB(result,"/print.3mf",colors,n);
    return rsWrite3MF(result,"/print.3mf");
}
}
