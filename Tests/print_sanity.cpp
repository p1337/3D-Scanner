// Standalone sanitizer regression. Compile with Printer.cpp and PrintFiles.cpp.
#include "Printer.h"
#include "PrintColor.hpp"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <limits>
#include <random>
#include <vector>

int main() {
    constexpr double pi=3.141592653589793;
    std::mt19937 rng(31);
    // A linear oracle catches displaced kd-tree pivots and wrong colour
    // assignments even when the point count is not a power of two.
    printcolor::Samples cloud;
    auto random=[&](){return float(rng()%1048576)/1048576;};
    for(int i=0;i<3053;i++) {
        const int id=int(rng()%8);
        cloud.bins[id].label=uint8_t(id);
        cloud.samples.push_back({{random(),random(),random()},id});
    }
    cloud.split(0,int(cloud.samples.size()),0);
    for(int i=0;i<2000;i++) {
        printcolor::V target{random(),random(),random()};
        float best=10,oracle=10;
        int label=-1,expected=-1;
        cloud.nearest(target,0,int(cloud.samples.size()),0,best,label);
        for(auto& q:cloud.samples) {
            const float d=(target-q.p).sq();
            if(d<oracle || (d==oracle && q.bin<expected)) {oracle=d;expected=q.bin;}
        }
        assert(best==oracle && label==expected);
    }
    std::vector<float> xyz;
    std::vector<uint8_t> rgb;
    for(int trial=0;trial<14;trial++) {
        xyz.clear();rgb.clear();
        // Nonuniform curved surface, occasional noise, missing top and bottom,
        // varying aspect ratio and a centre outside the coordinate origin.
        const float ax=.040f+.009f*(trial%7),ay=.097f,az=.073f+.004f*(trial%3);
        for(int i=trial%5;i<98-trial%3;i++)for(int j=0;j<170;j++) {
            const double a=i*pi/98.,b=j*2*pi/170.;
            if(rng()%8==0)continue;
            const double q=1+(int(rng()%7)-3)*.0004;
            xyz.push_back(float(0.39+q*ax*std::sin(a)*std::cos(b)));
            xyz.push_back(float(-.17+q*ay*std::cos(a)));
            xyz.push_back(float(.46+q*az*std::sin(a)*std::sin(b)));
            rgb.insert(rgb.end(),{uint8_t(i*2),uint8_t(j),90});
        }
        const int n=int(xyz.size()/3);
        const float height[]={5,12,110,215,500,1300,5000};
        const RSPrintPlan plan{height[trial%7],5,0,trial%2?3:0,trial%3==0?1:0,trial%3};
        RSPrint out=rsPrintableRGB(xyz.data(),rgb.data(),n,.004f,plan,4);
        assert(out.closed==1 && out.surface.owner && out.volumeCM3>0);
        const auto m=out.surface;
        assert(std::abs(out.heightMM-plan.objectHeightMM-(plan.baseShape?5:0))<.051f);
        assert(m.indexCount>0 && m.indexCount%6==0);
        const auto materials=rsPrintColors(out);
        assert(materials.count>0 && materials.count<=4 && materials.face && materials.rgb);
        for(int j=0;j<m.indexCount;j++) {
            assert(m.indices[j]<uint32_t(m.vertexCount));
            assert(materials.face[j/3]<materials.count);
        }
        if(plan.baseShape) {
            assert(std::abs(out.widthMM-out.depthMM)<.02f);
            assert(std::abs(out.baseWidthMM-out.depthMM)<.02f);
        } else assert(out.baseWidthMM==0);
        for(float fraction:{.08f,.50f,.85f}) {
            const auto cut=rsPrintSection(out,out.heightMM*fraction);
            assert(cut.owner && cut.xy && cut.offsets && cut.pointCount>=3 && cut.loopCount>=1);
            assert(cut.offsets[0]==0 && cut.offsets[cut.loopCount]==uint32_t(cut.pointCount));
            assert(cut.areaMM2>0 && cut.perimeterMM>0);
            rsFreePrintSection(cut);
        }
        rsFreePrintSection(rsPrintSection(out,-1));
        rsFreePrint(out);
        if(trial==2 || trial==3) {
            xyz.insert(xyz.begin()+15,{.45f,2.4f,1.3f});
            rgb.insert(rgb.begin()+15,{255,127,0});
            auto noisy=rsPrintableRGB(xyz.data(),rgb.data(),n+1,.004f,plan,4);
            assert(noisy.closed && noisy.rejectedIslands>0 && noisy.retainedFraction<1);
            assert(noisy.surface.indexCount==m.indexCount && noisy.baseWidthMM==out.baseWidthMM);
            rsFreePrint(noisy);
        }
        assert(!rsPrintable(xyz.data(),23,.004f,plan).closed);
        assert(!rsPrintable(nullptr,n,.004f,plan).closed);
        xyz[3]=std::numeric_limits<float>::quiet_NaN();
        assert(!rsPrintable(xyz.data(),n,.004f,plan).closed);
    }
    std::puts("14 noisy print fixtures, open caps, 5 to 5000 mm, with and without round base OK");
}
