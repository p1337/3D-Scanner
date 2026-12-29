#pragma once
#include "Printer.h"
#include <algorithm>
#include <cmath>
#include <memory>
#include <unordered_map>
#include <vector>

// The plane is evaluated in exported millimetres. Connectivity is defined
// by shared source edges, not by a tolerance that could join two soles.
namespace printsection {
struct Paths {
    std::vector<float> xy;
    std::vector<uint32_t> offsets{0};
};
struct Segment {
    uint64_t next;
    double x,y;
    bool visited;
};
inline RSPrintSection slice(const RSSurface& mesh,float zMM) {
    if(!mesh.vertices || !mesh.indices || mesh.vertexCount<4 || mesh.indexCount<12 ||
       mesh.indexCount%3!=0 || !std::isfinite(zMM))return {};
    const auto* v=mesh.vertices;
    const auto* indices=mesh.indices;
    const auto n=uint32_t(mesh.vertexCount);
    auto edge=[](uint32_t a,uint32_t b)->uint64_t{
        return (uint64_t(std::min(a,b))<<32) | std::max(a,b);
    };
    auto height=[v](uint32_t i){return v[i].y*1000.f;};
    std::unordered_map<uint64_t,Segment> segments;
    segments.reserve(2048);
    for(int i=0;i<mesh.indexCount;i+=3) {
        const uint32_t a=indices[i],b=indices[i+1],c=indices[i+2];
        if(a>=n || b>=n || c>=n)return {};
        // Half-open rule gives a unique contour just above a horizontal face.
        const bool aboveA=height(a)>zMM,aboveB=height(b)>zMM,aboveC=height(c)>zMM;
        if(aboveA==aboveB && aboveB==aboveC)continue;
        const uint32_t t[]={a,b,c,a,b};
        const int j=(!aboveA && aboveB) ? 0 : (!aboveB && aboveC) ? 1:2;
        uint32_t lo=t[j],hi=t[j+1],other=t[j+2];
        const uint64_t start=edge(lo,hi);
        const uint64_t next=height(other)>zMM ? edge(other,lo):edge(hi,other);
        const double weight=(double(zMM)-height(lo))/(double(height(hi))-height(lo));
        const double x=double(v[lo].x*1000.f)*(1-weight)+double(v[hi].x*1000.f)*weight;
        const double y=double(-v[lo].z*1000.f)*(1-weight)+double(-v[hi].z*1000.f)*weight;
        if(segments.size()>=250000 || !segments.emplace(start,Segment{next,x,y,false}).second)return {};
    }
    auto paths=std::make_unique<Paths>();
    paths->xy.reserve(2*segments.size());
    double area=0,perimeter=0;
    for(auto& first:segments) {
        if(first.second.visited)continue;
        auto* current=&first.second;
        double twiceArea=0,length=0;
        const size_t initial=paths->xy.size();
        do {
            if(current->visited)return {};
            current->visited=true;
            const auto next=segments.find(current->next);
            if(next==segments.end())return {};
            const auto& to=next->second;
            // Keep the winding to subtract through-holes from the area.
            twiceArea+=current->x*to.y-current->y*to.x;
            const double dx=to.x-current->x,dy=to.y-current->y;
            if(dx!=0 || dy!=0) {
                length+=std::sqrt(dx*dx+dy*dy);
                paths->xy.push_back(float(current->x));
                paths->xy.push_back(float(current->y));
            }
            current=&next->second;
        } while(current!=&first.second);
        // Ignore zero-area tangencies at a vertex or along a single edge.
        if(paths->xy.size()-initial<6 || std::abs(twiceArea)<1e-10) {
            paths->xy.resize(initial);
            continue;
        }
        paths->offsets.push_back(uint32_t(paths->xy.size()/2));
        area+=twiceArea*.5;
        perimeter+=length;
    }
    if(paths->xy.empty() || !(std::abs(area)>0 && std::isfinite(area) && std::isfinite(perimeter)))return {};
    return {paths->xy.data(),paths->offsets.data(),int32_t(paths->xy.size()/2),
            int32_t(paths->offsets.size()-1),float(std::abs(area)),float(perimeter),paths.release()};
}
}
