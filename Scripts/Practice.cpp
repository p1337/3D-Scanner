// Virtual, calibrated RGB-D rig for reproducing the offline training project.
// No camera, no user files and no bundled stock model. Positions are metres.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

namespace {
struct V {
    double x,y,z;
    V operator+(V v)const {return {x+v.x,y+v.y,z+v.z};}
    V operator-(V v)const {return {x-v.x,y-v.y,z-v.z};}
    V operator*(double s)const {return {x*s,y*s,z*s};}
    V operator/(V v)const {return {x/v.x,y/v.y,z/v.z};}
    double dot(V v)const {return x*v.x+y*v.y+z*v.z;}
    V cross(V v)const {return {y*v.z-z*v.y,z*v.x-x*v.z,x*v.y-y*v.x};}
    V unit()const {return *this*(1/std::sqrt(dot(*this)));}
};

const V white{210,221,224},ice{164,192,199},orange{245,99,29},ink{22,40,58},gold{251,172,40},
        mint{42,224,193},silver{97,121,135},glass{14,77,94};
struct Part {
    V mid,half,color;
    bool box;
    int type;
    double c,s;
    V local(V p)const {return {p.x*c+p.y*s,p.y*c-p.x*s,p.z};}
};

struct Figure {
    std::vector<Part> body;
    void add(double x,double y,double z,double rx,double ry,double rz,V color,bool box=false,int type=0,double rot=0) {
        body.push_back({{x*.001,y*.001,z*.001},{rx*.001,ry*.001,rz*.001},color,box,type,std::cos(rot),std::sin(rot)});
    }
    Figure() {
        // Original rounded toy with a life support pack. Geometry overlaps at
        // joints so the same data exercises printing and connected components.
        add(0,177,-42,49,58,27,ice,true,3);
        add(0,177,-69,40,48,3,ink,true,4);
        add(0,171,0,66,79,49,orange,false,1);
        add(0,120,0,65,21,49,ink);
        for(int i:{-1,1}) {
            add(i*34,74,0,29,60,35,orange);
            add(i*34,55,0,30,16,36,white);
            add(i*34,39,0,30,20,36,silver);
            add(i*34,23,10,31,23,48,ink);
            add(i*34,12,10,29,12,44,ink,true);
            add(i*34,24,29,28,16,30,ice);
            add(i*67,201,0,27,31,33,white);
            add(i*80,168,0,22,47,28,orange,false,0,i*.25);
            add(i*87,143,1,23,13,28,ink);
            add(i*87,134,2,23,9,28,mint);
            add(i*88,117,6,22,23,26,white);
            add(i*78,118,22,12,16,12,ice);
        }
        add(0,224,0,60,15,51,ink);
        add(0,236,0,60,12,51,white);
        add(0,188,46,34,25,7,ink,true,2);
        add(0,183,52,29,15,3,silver,true,2);
        for(int i:{-1,0,1}) add(i*17,182,56,5.5,5.5,3,i==0?mint:gold);
        add(0,200,53,24,3,3,mint,true);
        add(0,295,0,81,69,71,white,false,5);
        for(int i:{-1,1}) {
            add(i*78,291,-4,12,30,26,ink);
            add(i*85,291,-4,10,23,20,orange);
        }
        add(0,291,31,74,57,51,ink);
        add(0,291,37,71,52,49,gold);
        add(0,291,43,69,48,47,glass,false,6);
    }
    bool trace(V o,V d,double& best,V& color)const {
        best=10;
        int idx=-1;
        V normal{};
        for(int j=0;j<int(body.size());j++) {
            const auto& p=body[j];
            const V q=p.local(o-p.mid)/p.half, r=p.local(d)/p.half;
            double t;
            V n{};
            if(p.box) {
                double far=10;
                t=0;
                auto slab=[&](double a,double b,V axis) {
                    if(std::abs(b)<1e-8) return std::abs(a)<1;
                    const double u=(-1-a)/b,v=(1-a)/b;
                    const double lo=std::min(u,v);
                    if(lo>t) {t=lo;n=axis*(b>0?-1:1);}
                    far=std::min(far,std::max(u,v));
                    return t<far && t<best;
                };
                if(!slab(q.x,r.x,{1,0,0}) || !slab(q.y,r.y,{0,1,0}) || !slab(q.z,r.z,{0,0,1})) continue;
            } else {
                const double a=r.dot(r),b=q.dot(r),c=q.dot(q)-1,det=b*b-a*c;
                if(det<0 || b>=0)continue;
                t=(-b-std::sqrt(det))/a;
                if(t>=best || t<.2)continue;
                n=((q+r*t)/p.half).unit();
            }
            if(t<.2 || t>=best)continue;
            best=t;
            normal={p.c*n.x-p.s*n.y,p.c*n.y+p.s*n.x,n.z};
            idx=j;
        }
        if(idx<0) return false;
        const Part& part=body[idx];
        const V p=o+d*best;
        color=part.color;
        if(part.type==1 && std::abs(p.y-.143)<.004) color=ice;
        if(part.type==4 && std::abs(p.x)<.027 && std::abs(p.y-.172)<.032) {
            color=(int(p.y*700)%9)<4 ? silver : ink;
        }
        if(part.type==5 && std::abs(p.x)<.010) color=orange;
        const V sun=V{-.62,.85,.58}.unit();
        if(part.type==6) {
            color=glass*(.83+.41*normal.y)+V{30,102,115}*std::pow(1-std::abs(normal.z),2);
            if(normal.y>.21 && normal.y<.34 && normal.x<.18 && normal.x>-.72)
                color=color*.45+V{133,234,232}*.55;
            if(normal.y>.41 && normal.y<.5 && normal.x<-.14 && normal.x>-.47)color={219,253,248};
        }
        color=color*(.74+.17*normal.y+.25*std::max(0.,normal.dot(sun)));
        return true;
    }
};
}

extern "C" int sampleRig(int view,int count,int w,int h,float *pose,uint8_t *raw,uint8_t *portrait) {
    const double theta=view*2*M_PI/count, tilt=.43*std::sin(theta*4);
    const V back{std::sin(theta)*std::cos(tilt),std::sin(tilt),std::cos(theta)*std::cos(tilt)};
    const V up{std::cos(theta),0,-std::sin(theta)}, right=up.cross(back);
    const V eye=back*.46+V{0,.182,0};
    const V position=eye-V{0,.182,.46};
    const V axes[4]={right,up,back,position};
    for(int j=0;j<4;j++) {
        pose[4*j]=float(axes[j].x);
        pose[4*j+1]=float(axes[j].y);
        pose[4*j+2]=float(axes[j].z);
        pose[4*j+3]=j==3;
    }
    const Figure figure;
    int hits=0;
    for(int y=0;y<h;y++)for(int x=0;x<w;x++){
        const V ray=right*((x+.5-w*.5)/(w*1.04))+up*((h*.5-y-.5)/(w*1.04))-back;
        double depth;
        V c;
        auto* pixel=raw+8*(x+y*w);
        const bool seen=figure.trace(eye,ray,depth,c);
        if(!seen) {
            depth=0;
            c=V{13,22,33}*(.85+.9*x/w);
        } else hits++;
        const float z=float(depth);
        std::memcpy(pixel,&z,4);
        pixel[7]=seen?2:0;
        const int out=3*(h-1-y+x*h);
        auto byte=[](double v){return uint8_t(std::clamp(int(v+.5),0,255));};
        pixel[4]=portrait[out]=byte(c.x);
        pixel[5]=portrait[out+1]=byte(c.y);
        pixel[6]=portrait[out+2]=byte(c.z);
    }
    return hits;
}
