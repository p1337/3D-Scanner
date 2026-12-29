#pragma once
#include "Odometry.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>

// The depth and mapping queues share calibrated sensor geometry. The recorder
// can read the original measurements while tracking builds its own normal cache.
namespace rsdepth {
struct V {
    float x=0,y=0,z=0;
    V operator+(V a) const { return {x+a.x,y+a.y,z+a.z}; }
    V operator-(V a) const { return {x-a.x,y-a.y,z-a.z}; }
    V operator*(float s) const { return {x*s,y*s,z*s}; }
    float dot(V a) const { return x*a.x+y*a.y+z*a.z; }
    V cross(V a) const { return {y*a.z-z*a.y,z*a.x-x*a.z,x*a.y-y*a.x}; }
    float sq() const { return dot(*this); }
};

struct Frame {
    int width,height;
    float fx,fy,cx,cy;
    std::vector<V> points,normals;
    std::vector<uint8_t> gray,confidence;
    double spatialSupport=0;
    Frame(int w,int h,float f,float g,float x,float y):
        width(w),height(h),fx(f*w),fy(g*h),cx(x*w-0.5f),cy(y*h-0.5f),
        points(w*h),gray(w*h),confidence(w*h) {}
    void prepare() {
        if(!normals.empty()) return;
        normals.resize(points.size());
        for(int y=1;y<height-1;y++) for(int x=1;x<width-1;x++) {
            const int i=y*width+x;
            const auto v=points[i];
            if(v.z==0) continue;
            const V a=points[i+1], b=points[i-1], c=points[i+width], d=points[i-width];
            float gate=std::max(0.022f,-v.z*0.033f);
            if(std::max({std::abs(v.z-a.z),std::abs(v.z-b.z),std::abs(v.z-c.z),std::abs(v.z-d.z)})>gate) continue;
            V n=(a-b).cross(c-d);
            float length=n.sq();
            if(length>1e-14f) normals[i]=n*(1/std::sqrt(length));
        }
        // Depth noise on a flat wall creates random slopes at individual pixels.
        // Estimate the independent directions again over coherent surface patches.
        const int block=std::clamp(width/14,8,32);
        double a=0,b=0,c=0,d=0,e=0,f=0,weight=0;
        for(int y=0;y<height;y+=block) for(int x=0;x<width;x+=block) {
            V sum;
            int samples=0;
            for(int j=y;j<std::min(height,y+block);j++) for(int i=x;i<std::min(width,x+block);i++) {
                V n=normals[j*width+i];
                if(n.sq()<0.5f) continue;
                sum=sum+n;
                samples++;
            }
            if(samples<block*block/5 || sum.sq()<0.25f*samples*samples) continue;
            const V n=sum*(1/std::sqrt(sum.sq()));
            a+=n.x*n.x; b+=n.x*n.y; c+=n.x*n.z; d+=n.y*n.y; e+=n.y*n.z; f+=n.z*n.z;
            weight++;
        }
        if(weight>=8) spatialSupport=(a*(d*f-e*e)-b*(b*f-c*e)+c*(b*e-c*d))/(weight*weight*weight);
    }
};

struct Pose {
    V a,b,c,t;
    explicit Pose(const float *m):a{m[0],m[1],m[2]},b{m[4],m[5],m[6]},c{m[8],m[9],m[10]},t{m[12],m[13],m[14]} {}
    V apply(V v) const { return a*v.x+b*v.y+c*v.z+t; }
    V rotate(V v) const {return a*v.x+b*v.y+c*v.z;}
    V inverseRotate(V v) const {return {a.dot(v),b.dot(v),c.dot(v)};}
    V local(V v) const {return inverseRotate(v-t);}
    bool rigid() const {
        return t.sq()<3.0e8f && std::abs(a.sq()-1)<0.02f && std::abs(b.sq()-1)<0.02f &&
               std::abs(c.sq()-1)<0.02f && a.cross(b).dot(c)>0.98f;
    }
    bool sane() const {
        return t.sq()<1.0f && std::abs(a.sq()-1)<0.02f && std::abs(b.sq()-1)<0.02f &&
               std::abs(c.sq()-1)<0.02f && a.cross(b).dot(c)>0.98f;
    }
    void store(float *out) const {
        const float matrix[16]={a.x,a.y,a.z,0,b.x,b.y,b.z,0,c.x,c.y,c.z,0,t.x,t.y,t.z,1};
        std::memcpy(out,matrix,sizeof(matrix));
    }
    void step(V axis,V translation) {
        const float r=std::sqrt(axis.sq());
        const float sine=r<1.e-4f?1.f:std::sin(r)/r;
        const float cosine=r<1.e-4f?0.5f:(1-std::cos(r))/(r*r);
        auto rotate=[=](V v) {
            V cross=axis.cross(v);
            return v+cross*sine+axis.cross(cross)*cosine;
        };
        a=rotate(a); b=rotate(b); c=rotate(c); t=rotate(t)+translation;
    }
};

} // namespace rsdepth
