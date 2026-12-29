#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

// The shadow is the projection of the retained print body onto the XZ
// plane. A few isolated LiDAR returns must not move or enlarge the stand.
namespace footprint {
struct XY {
    double x,z;
    XY operator+(XY p) const {return {x+p.x,z+p.z};}
    XY operator-(XY p) const {return {x-p.x,z-p.z};}
    XY operator*(double s) const {return {x*s,z*s};}
    double square() const {return x*x+z*z;}
    double cross(XY p) const {return x*p.z-z*p.x;}
};
struct Circle {
    XY center{0,0};
    double square=-1;
    bool contains(XY p) const {return square>=0 && (p-center).square()<=square*(1+1e-11)+1e-15;}
};
inline Circle pair(XY a,XY b) {
    XY mid=(a+b)*.5;
    return {mid,(mid-a).square()};
}
inline Circle through(XY a,XY b,XY c) {
    const XY u=b-a,v=c-a;
    const double det=2*u.cross(v);
    if(std::abs(det)<1e-14*std::max(u.square(),v.square())) {
        Circle widest=pair(a,b);
        for(auto candidate:{pair(a,c),pair(b,c)})if(candidate.square>widest.square)widest=candidate;
        return widest;
    }
    const XY offset{(v.z*u.square()-u.z*v.square())/det,(u.x*v.square()-v.x*u.square())/det};
    return {a+offset,offset.square()};
}

// Randomized incremental minimum enclosing circle, fixed permutation for
// repeatable saves. Only support points on the convex hull can contribute.
inline Circle enclosing(std::vector<XY> samples) {
    if(samples.empty())return {};
    std::sort(samples.begin(),samples.end(),[](XY a,XY b){return a.x<b.x || (a.x==b.x && a.z<b.z);});
    samples.erase(std::unique(samples.begin(),samples.end(),[](XY a,XY b){return a.x==b.x&&a.z==b.z;}),samples.end());
    if(samples.size()==1)return {samples.front(),0};
    std::vector<XY> hull;
    auto append=[&](XY p,size_t floor) {
        while(hull.size()>floor && (hull.back()-hull[hull.size()-2]).cross(p-hull.back())<=0)hull.pop_back();
        hull.push_back(p);
    };
    for(XY p:samples)append(p,1);
    const auto floor=hull.size();
    for(auto i=samples.rbegin()+1;i!=samples.rend();i++)append(*i,floor);
    hull.pop_back();
    uint32_t state=467917;
    for(size_t n=hull.size();n>1;n--) {
        state=state*1664525u+1013904223u;
        std::swap(hull[n-1],hull[state%n]);
    }
    Circle circle;
    for(size_t i=0;i<hull.size();i++)if(!circle.contains(hull[i])) {
        circle={hull[i],0};
        for(size_t j=0;j<i;j++)if(!circle.contains(hull[j])) {
            circle=pair(hull[i],hull[j]);
            for(size_t k=0;k<j;k++)if(!circle.contains(hull[k]))
                circle=through(hull[i],hull[j],hull[k]);
        }
    }
    // Allow only rounding error at the two or three supporting samples.
    for(auto p:hull)if(!circle.contains(p))return {};
    return circle;
}
} // namespace footprint
