#include "SplatMath.hpp"
#include <fstream>

int32_t rsExportSplats(RSSplats scene,const char *path,int32_t ply) {
    using namespace gaussian;
    if(!scene.owner || !scene.data || scene.count<=0 || !path) return 0;
    try {
        std::ofstream out(path,std::ios::binary);
        out.exceptions(std::ios::badbit|std::ios::failbit);
        if(ply) {
            out<<"ply\nformat binary_little_endian 1.0\n"
               <<"comment RaumScan Gaussian splats, meters, Z up, SH DC with zero higher orders\n"
               <<"element vertex "<<scene.count<<"\n";
            for(const auto key:{"x","y","z","nx","ny","nz","f_dc_0","f_dc_1","f_dc_2"})
                out<<"property float "<<key<<"\n";
            for(int i=0;i<45;i++) out<<"property float f_rest_"<<i<<"\n";
            for(const auto key:{"opacity","scale_0","scale_1","scale_2","rot_0","rot_1","rot_2","rot_3"})
                out<<"property float "<<key<<"\n";
            out<<"end_header\n";
        }
        constexpr float k=0.70710678118f;
        const Quaternion align=ply?Quaternion{{k,0,0},k}:Quaternion{{1,0,0},0};
        const auto channel=[](float x){return uint8_t(std::clamp(int(std::round(x*255)),0,255));};
        const auto quat=[](float x){return uint8_t(std::clamp(int(std::round(x*128+128)),0,255));};
        for(int i=0;i<scene.count;i++) {
            const auto& g=scene.data[i];
            const V p=ply?V{g.x,-g.z,g.y}:V{g.x,-g.y,-g.z};
            const auto q=(align*rotation(g)).normalized();
            if(ply) {
                constexpr float sh=0.28209479177f;
                const V normal=q.rotate({0,0,1});
                float row[62]={p.x,p.y,p.z,normal.x,normal.y,normal.z,
                              (g.red-0.5f)/sh,(g.green-0.5f)/sh,(g.blue-0.5f)/sh};
                row[54]=std::log(g.alpha/(1-g.alpha));
                row[55]=std::log(g.sx);
                row[56]=std::log(g.sy);
                row[57]=std::log(g.sz);
                row[58]=q.w;
                row[59]=q.v.x;
                row[60]=q.v.y;
                row[61]=q.v.z;
                out.write(reinterpret_cast<const char*>(row),sizeof(row));
            } else {
                const float row[6]={p.x,p.y,p.z,g.sx,g.sy,g.sz};
                const uint8_t tail[8]={channel(g.red),channel(g.green),channel(g.blue),channel(g.alpha),
                                       quat(q.w),quat(q.v.x),quat(q.v.y),quat(q.v.z)};
                out.write(reinterpret_cast<const char*>(row),sizeof(row));
                out.write(reinterpret_cast<const char*>(tail),sizeof(tail));
            }
        }
        out.close();
        return 1;
    } catch(...) {return 0;}
}
