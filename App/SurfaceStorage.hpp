#pragma once
#include "Surface.h"
#include <vector>
#include <algorithm>

namespace surface {
struct Vec {
    float x,y,z;
    Vec operator+(Vec v) const { return {x+v.x,y+v.y,z+v.z}; }
    Vec operator-(Vec v) const { return {x-v.x,y-v.y,z-v.z}; }
    Vec operator*(float s) const { return {x*s,y*s,z*s}; }
    Vec cross(Vec v) const { return {y*v.z-z*v.y, z*v.x-x*v.z, x*v.y-y*v.x}; }
    float dot(Vec v) const {return x*v.x+y*v.y+z*v.z;}
    float sq() const { return x*x+y*y+z*z; }
};
inline Vec point(const RSVertex &v) { return {v.x,v.y,v.z}; }
struct Mesh {
    std::vector<RSVertex> vertices;
    std::vector<uint32_t> indices;
    // Filled only on an explicit photo bake. RGB rows are stored top first.
    std::vector<uint8_t> photo;
    int side=0;
    int tile=4;
    void triangle(uint32_t a, uint32_t b, uint32_t c) {
        auto n=(point(vertices[b])-point(vertices[a])).cross(point(vertices[c])-point(vertices[a]));
        if(n.sq() < 1e-22f) return;
        for(auto index:{a,b,c}) {
            auto &v=vertices[index];
            v.nx+=n.x; v.ny+=n.y; v.nz+=n.z;
            indices.push_back(index);
        }
    }
    void quad(uint32_t a, uint32_t b, uint32_t c, uint32_t d, bool reverse) {
        if(reverse) std::swap(b,d);
        triangle(a,b,c);
        triangle(a,c,d);
    }
};
}
