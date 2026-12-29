#pragma once
#include "Printer.h"
#include <algorithm>
#include <array>
#include <cmath>
#if !defined(__EMSCRIPTEN__)
#include <future>
#include <thread>
#endif
#include <stdexcept>
#include <vector>

// Geometric processing deliberately stays independent of color. A material
// labels a complete facet in the already-verified shell, without adding seams.
namespace printcolor {
struct V {
    float x=0,y=0,z=0;
    V operator+(V v) const {return {x+v.x,y+v.y,z+v.z};}
    V operator-(V v) const {return {x-v.x,y-v.y,z-v.z};}
    V operator*(float f) const {return {x*f,y*f,z*f};}
    float component(int i) const {return i==0?x:i==1?y:z;}
    float sq() const {return x*x+y*y+z*z;}
};
struct Sample {V p; int bin;};
struct Bin {V rgb,lab; int count=0;uint8_t label=0;};
struct Palette {
    std::vector<uint8_t> rgb,face;
    int base=-1;
    RSPrintColors read() const {
        return {int32_t(rgb.size()/3),base,rgb.empty()?nullptr:rgb.data(),face.empty()?nullptr:face.data()};
    }
};

inline V oklab(V s) {
    auto linear=[](float c){c/=255;return c<=.04045f?c/12.92f:std::pow((c+.055f)/1.055f,2.4f);};
    const float r=linear(s.x),g=linear(s.y),b=linear(s.z);
    const float l=std::cbrt(.41222147f*r+.53633254f*g+.05144599f*b);
    const float m=std::cbrt(.21190350f*r+.68069955f*g+.10739696f*b);
    const float t=std::cbrt(.08830246f*r+.28171884f*g+.62997870f*b);
    return {.21045426f*l+.79361779f*m-.00407205f*t,1.97799850f*l-2.42859221f*m+.45059371f*t,
            .02590404f*l+.78277177f*m-.80867577f*t};
}

struct Samples {
    std::vector<Sample> samples;
    std::vector<Bin> bins = std::vector<Bin>(32768);
    void add(V p,const uint8_t* color) {
        const int i=((color[0]>>3)<<10)|((color[1]>>3)<<5)|(color[2]>>3);
        auto& b=bins[i];
        b.count++;
        b.rgb=b.rgb+V{float(color[0]),float(color[1]),float(color[2])};
        samples.push_back({p,i});
    }
    // A weighted, deterministically seeded Lloyd fit over occupied sRGB bins.
    // Avoid inventing near-identical spools for a single-color object.
    int fit(int limit,Palette& output) {
        if(samples.empty() || limit<2 || limit>8) throw std::invalid_argument("palette");
        std::vector<Bin*> active;
        for(auto& bin:bins) if(bin.count) {
            bin.rgb=bin.rgb*(1.f/bin.count);
            bin.lab=oklab(bin.rgb);
            active.push_back(&bin);
        }
        auto first=*std::max_element(active.begin(),active.end(),[](auto a,auto b){return a->count<b->count;});
        std::vector<V> centers{first->lab};
        while(int(centers.size())<limit) {
            float best=0;
            Bin* chosen=nullptr;
            for(auto b:active) {
                float distance=10;
                for(auto center:centers) distance=std::min(distance,(center-b->lab).sq());
                float score=distance*std::sqrt(float(b->count));
                if(distance>0.065f*0.065f && score>best) {chosen=b;best=score;}
            }
            if(!chosen) break;
            centers.push_back(chosen->lab);
        }
        std::array<V,8> rgb;
        std::array<int,8> weight;
        for(int pass=0;pass<14;pass++) {
            std::array<V,8> sum{};
            weight.fill(0);rgb.fill({});
            int changed=0;
            for(auto b:active) {
                float distance=10;
                uint8_t label=0;
                for(size_t j=0;j<centers.size();j++) {
                    const float d=(centers[j]-b->lab).sq();
                    if(d<distance) {distance=d;label=uint8_t(j);}
                }
                if(label!=b->label) changed++;
                b->label=label;
                sum[label]=sum[label]+b->lab*float(b->count);
                rgb[label]=rgb[label]+b->rgb*float(b->count);
                weight[label]+=b->count;
            }
            for(size_t j=0;j<centers.size();j++) if(weight[j]) centers[j]=sum[j]*(1.f/weight[j]);
            if(!changed && pass>0) break;
        }
        int darkest=0;
        float minimum=10;
        std::array<uint8_t,8> remap{};
        for(size_t j=0;j<centers.size();j++) if(weight[j]) {
            remap[j]=uint8_t(output.rgb.size()/3);
            V color=rgb[j]*(1.f/weight[j]);
            for(int c=0;c<3;c++)
                output.rgb.push_back(uint8_t(std::clamp(std::lround(color.component(c)),0L,255L)));
            if(centers[j].x<minimum) {minimum=centers[j].x;darkest=remap[j];}
        }
        for(auto b:active) b->label=remap[b->label];
        return darkest;
    }

    // Implicit balanced kd tree. Use distances in grid units before the final
    // centering and rescaling so off-center scans and added bases stay aligned.
    void split(int begin,int end,int dim) {
        if(end-begin<=12) return;
        int mid=(begin+end)/2;
        std::nth_element(samples.begin()+begin,samples.begin()+mid,samples.begin()+end,
                         [dim](Sample a,Sample b) {
            float x=a.p.component(dim),y=b.p.component(dim);
            if(x!=y) return x<y;
            if(a.bin!=b.bin) return a.bin<b.bin;
            int k=(dim+1)%3,l=(dim+2)%3;
            if(a.p.component(k)!=b.p.component(k)) return a.p.component(k)<b.p.component(k);
            return a.p.component(l)<b.p.component(l);
        });
        // Keep the pivot in place. Recursing into a range that includes
        // it moves the split plane and can incorrectly prune a closer point.
        split(begin,mid,(dim+1)%3);
        split(mid+1,end,(dim+1)%3);
    }
    void nearest(V p,int begin,int end,int dim,float& best,int& label) const {
        auto visit=[&](const Sample& sample) {
            const float d=(p-sample.p).sq();
            if(d<best || (d==best && int(bins[sample.bin].label)<label)) {
                best=d;label=bins[sample.bin].label;
            }
        };
        if(end-begin<=12) {
            for(int i=begin;i<end;i++)visit(samples[i]);
            return;
        }
        const int mid=(begin+end)/2,next=(dim+1)%3;
        const float delta=p.component(dim)-samples[mid].p.component(dim);
        visit(samples[mid]);
        nearest(p,delta<0?begin:mid+1,delta<0?mid:end,next,best,label);
        if(delta*delta<=best && best>0)
            nearest(p,delta<0?mid+1:begin,delta<0?end:mid,next,best,label);
    }

    Palette paint(const std::vector<RSVertex>& verts,const std::vector<uint32_t>& indices,
                  int limit,V offset,float pitch,float baseTop) {
        Palette out;
        const int dark=fit(limit,out);
        if(baseTop>0) out.base=dark;
        split(0,int(samples.size()),0);
        // Color each surface vertex once. A small majority vote suppresses
        // isolated per-triangle sensor noise without changing topology.
        std::vector<uint8_t> labels(verts.size());
#if defined(__EMSCRIPTEN__)
        // Run inside a dedicated web worker. No threads / shared buffer needed.
        constexpr int workers=1;
#else
        const int workers=std::clamp(int(std::thread::hardware_concurrency()),1,6);
#endif
        auto colors=[&](int worker) {
            for(size_t i=verts.size()*worker/workers;i<verts.size()*(worker+1)/workers;i++) {
                const auto& v=verts[i];
                if(v.y<baseTop) {labels[i]=uint8_t(dark);continue;}
                float d=100.f*pitch*pitch;
                int label=dark;
                nearest(V{v.x,v.y,v.z}-offset,0,int(samples.size()),0,d,label);
                labels[i]=uint8_t(label);
            }
        };
#if defined(__EMSCRIPTEN__)
        colors(0);
#else
        std::vector<std::future<void>> tasks;
        for(int i=1;i<workers;i++) tasks.push_back(std::async(std::launch::async,colors,i));
        colors(0);
        for(auto& t:tasks) t.get();
#endif
        out.face.resize(indices.size()/3);
        // Two passes over shared vertices remove isolated flakes. All triangles
        // on the base use a single existing material, requiring no extra spool.
        std::vector<std::array<uint16_t,8>> votes(verts.size());
        for(size_t f=0;f<out.face.size();f++) {
            const uint8_t a=labels[indices[3*f]],b=labels[indices[3*f+1]],c=labels[indices[3*f+2]];
            out.face[f]=(b==c)?b:a;
        }
        const int count=int(out.rgb.size()/3);
        for(int pass=0;pass<2;pass++) {
            std::fill(votes.begin(),votes.end(),std::array<uint16_t,8>{});
            for(size_t i=0;i<indices.size();i++) votes[indices[i]][out.face[i/3]]++;
            for(size_t f=0;f<out.face.size();f++) {
                uint32_t a=indices[3*f],b=indices[3*f+1],c=indices[3*f+2];
                if(verts[a].y+verts[b].y+verts[c].y<=baseTop*3) {
                    out.face[f]=uint8_t(dark);continue;
                }
                auto score=[&](int j){return votes[a][j]+votes[b][j]+votes[c][j];};
                int color=out.face[f],best=score(color)+1;
                for(int j=0;j<count;j++) if(score(j)>best) {color=j;best=score(j);}
                out.face[f]=uint8_t(color);
            }
        }
        // Eliminate duplicate or unreferenced materials in the XML resource.
        std::array<bool,8> active{};
        for(auto j:out.face) active[j]=true;
        std::array<uint8_t,8> compact{};
        std::vector<uint8_t> unique;
        for(int j=0;j<count;j++) if(active[j]) {
            size_t k=0;
            while(k<unique.size() && !std::equal(unique.begin()+k,unique.begin()+k+3,out.rgb.begin()+3*j)) k+=3;
            if(k==unique.size()) unique.insert(unique.end(),out.rgb.begin()+3*j,out.rgb.begin()+3*j+3);
            compact[j]=uint8_t(k/3);
        }
        out.rgb.swap(unique);
        for(auto& j:out.face) j=compact[j];
        if(out.base>=0) out.base=active[dark]?compact[dark]:-1;
        return out;
    }
};
}
