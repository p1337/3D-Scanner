#pragma once
#include "Splat.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

namespace gaussian {
static_assert(sizeof(RSGaussian)==64,"Metal expects four float4 values");
struct V {
    float x=0,y=0,z=0;
    float operator[](int i) const {return i==0?x:i==1?y:z;}
    V operator+(V v) const {return {x+v.x,y+v.y,z+v.z};}
    V operator-(V v) const {return {x-v.x,y-v.y,z-v.z};}
    V operator*(float s) const {return {x*s,y*s,z*s};}
    V cross(V v) const {return {y*v.z-z*v.y,z*v.x-x*v.z,x*v.y-y*v.x};}
    float dot(V v) const {return x*v.x+y*v.y+z*v.z;}
    float sq() const {return dot(*this);}
    V unit() const {return (*this)*(1/std::sqrt(std::max(sq(),1.e-25f)));}
};
struct Quaternion {
    V v;
    float w;
    Quaternion normalized() const {
        const float k=1/std::sqrt(std::max(1.e-25f,v.sq()+w*w));
        return {v*k,w*k};
    }
    Quaternion operator*(Quaternion q) const {
        return {v*q.w+q.v*w+v.cross(q.v),w*q.w-v.dot(q.v)};
    }
    V rotate(V p) const {
        const V t=v.cross(p)*2;
        return p+t*w+v.cross(t);
    }
    static Quaternion basis(V a,V b,V c) {
        const float trace=a.x+b.y+c.z;
        if(trace>0) return Quaternion{{b.z-c.y,c.x-a.z,a.y-b.x},1+trace}.normalized();
        if(a.x>=b.y && a.x>=c.z)
            return Quaternion{{1+a.x-b.y-c.z,b.x+a.y,c.x+a.z},b.z-c.y}.normalized();
        if(b.y>=c.z)
            return Quaternion{{b.x+a.y,1+b.y-a.x-c.z,c.y+b.z},c.x-a.z}.normalized();
        return Quaternion{{c.x+a.z,c.y+b.z,1+c.z-a.x-b.y},a.y-b.x}.normalized();
    }
};
inline V point(const RSGaussian& g) {return {g.x,g.y,g.z};}
inline V color(const RSGaussian& g) {return {g.red,g.green,g.blue};}
inline Quaternion rotation(const RSGaussian& g) {return {{g.qx,g.qy,g.qz},g.qw};}
struct Scene {std::vector<RSGaussian> gaussians;};
}
