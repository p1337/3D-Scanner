// Exercise a closed print at the native point cap, including the two
// writable file formats and an actual horizontal slice through the pedestal.
#include "Printer.h"
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <string>
#include <vector>
#include <sys/resource.h>

int main(int argc, char **argv) {
    constexpr int n=750000;
    constexpr double pi=3.141592653589793;
    std::vector<float> xyz(3*n);
    std::vector<uint8_t> rgb(3*n);
    for(int i=0;i<n;++i) {
        const double y=1.-(2.*i+1.)/n;
        const double r=std::sqrt(1.-y*y);
        const double a=i*(pi*(3.-std::sqrt(5.)));
        const double x=std::cos(a)*r,z=std::sin(a)*r;
        xyz[3*i]=float(x*.72);
        xyz[3*i+1]=float(y*.95);
        xyz[3*i+2]=float(z*.53);
        rgb[3*i]=x<0?35:210;
        rgb[3*i+1]=y<0?50:165;
        rgb[3*i+2]=z<0?60:180;
    }
    const auto t=std::chrono::steady_clock::now();
    const RSPrintPlan plan{125,5,0,3,2,1};
    assert(!rsPrintableRGB(xyz.data(),rgb.data(),n+1,.005f,plan,8).closed);
    const auto m=rsPrintableRGB(xyz.data(),rgb.data(),n,.005f,plan,8);
    assert(m.closed && m.surface.indexCount>30000 && m.retainedFraction>.999);
    assert(std::abs(m.heightMM-130)<.01f);
    assert(m.baseWidthMM>139 && m.baseWidthMM<150);
    const auto colors=rsPrintColors(m);
    assert(colors.count==8 && colors.face && colors.rgb);
    const auto disk=rsPrintSection(m,2.5);
    assert(disk.loopCount==1 && std::abs(disk.areaMM2/(pi*.25*m.baseWidthMM*m.baseWidthMM)-1.)<.0002);
    rsFreePrintSection(disk);
    if(argc==2) {
        const std::string prefix=argv[1];
        assert(rsWrite3MF(m,(prefix+".3mf").c_str()));
        assert(rsWriteSTL(m,(prefix+".stl").c_str()));
    }
    struct rusage usage{};
    getrusage(RUSAGE_SELF,&usage);
    const std::chrono::duration<double> elapsed=std::chrono::steady_clock::now()-t;
    std::printf("%d points, %d colors, %d triangles, base %.2f mm, height %.2f mm, %.1f s, maxrss %ld\n",
        n,colors.count,m.surface.indexCount/3,m.baseWidthMM,m.heightMM,elapsed.count(),long(usage.ru_maxrss));
    rsFreePrint(m);
}
