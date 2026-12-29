#include "RoomAxes.h"
#include "DepthGeometry.hpp"
#include <array>
#include <limits>
#include <unordered_map>

namespace {
using rsdepth::V;
constexpr float degree=0.01745329251994329577f;
constexpr float quarter=90*degree;
V position(const RSMapPoint& p) { return {p.x,p.y,p.z}; }
bool valid(V p) {return std::abs(p.x)<10000 && std::abs(p.y)<10000 && std::abs(p.z)<10000;}
float length(V v) {return std::sqrt(v.sq());}
float wrap(float a) {return std::remainder(a,quarter);}
struct Fit {
    V p,n;
    float noise=0,minor=0,major=0;
};

// Centred online moments are stable even for a very small selected face far
// from the scan origin. Fit the normal by diagonalising the 3x3 covariance.
struct Moments {
    int count=0;
    double mean[3]={},mom[3][3]={};
    void add(V p) {
        double d[3]={p.x-mean[0],p.y-mean[1],p.z-mean[2]};
        double inv=1.0/++count;
        for(int i=0;i<3;i++) {
            mean[i]+=d[i]*inv;
            for(int j=i;j<3;j++) mom[i][j]+=d[i]*d[j]*(1-inv);
        }
    }
    Fit fit() const {
        if(count<3) return {};
        double a[3][3],v[3][3]={{1,0,0},{0,1,0},{0,0,1}};
        for(int i=0;i<3;i++) for(int j=i;j<3;j++) a[j][i]=a[i][j]=mom[i][j]/count;
        for(int step=0;step<16;step++) {
            int k=0,l=1;
            for(int i=0;i<2;i++) for(int j=i+1;j<3;j++) if(std::abs(a[i][j])>std::abs(a[k][l])) {k=i;l=j;}
            if(std::abs(a[k][l])<1e-14) break;
            const double b=a[k][l],d=(a[l][l]-a[k][k])/(2*b);
            const double t=std::copysign(1.0/(std::abs(d)+std::sqrt(1+d*d)),d);
            const double c=1/std::sqrt(1+t*t),s=c*t;
            a[k][k]-=t*b;a[l][l]+=t*b;a[k][l]=a[l][k]=0;
            for(int i=0;i<3;i++) {
                if(i!=k && i!=l) {
                    const double x=a[i][k],y=a[i][l];
                    a[i][k]=a[k][i]=c*x-s*y;
                    a[i][l]=a[l][i]=s*x+c*y;
                }
                const double x=v[i][k],y=v[i][l];
                v[i][k]=c*x-s*y;v[i][l]=s*x+c*y;
            }
        }
        int order[3]={0,1,2};
        std::sort(order,order+3,[&](int i,int j){return a[i][i]<a[j][j];});
        int k=order[0];
        auto sd=[&](int i){return float(std::sqrt(std::max(0.,a[i][i])));};
        return {{float(mean[0]),float(mean[1]),float(mean[2])},
                {float(v[0][k]),float(v[1][k]),float(v[2][k])},sd(k),sd(order[1]),sd(order[2])};
    }
};
bool suitable(V n,int kind) {
    return kind==0 || (kind==1 ? std::abs(n.y)<0.30f : std::abs(n.y)>0.88f);
}
struct Cell {
    int x,y,z;
    bool operator==(Cell b) const {return x==b.x && y==b.y && z==b.z;}
};
struct Hash {
    size_t operator()(Cell k) const {
        return uint32_t(k.x)*73856093u ^ uint32_t(k.y)*19349663u ^ uint32_t(k.z)*83492791u;
    }
};
struct Patch {V p;float a,weight;};
struct Heading {
    double x=0,y=0,weight=0;
    void vote(float a,float w) { x+=w*std::cos(a*4);y+=w*std::sin(a*4);weight+=w; }
    float result() const { return float(std::atan2(y,x))*0.25f; }
    float strength() const {return weight>0 ? float(std::hypot(x,y)/weight):0;}
};

// Each vote describes one roughly 24 cm patch, never a count of the raw
// observations. A close pass by a desk must not outvote the room itself.
void floorBand(std::vector<V>& candidates,const std::vector<V>& occupied,float eyeY,RSRoomBasis& out) {
    if(candidates.size()<12) return;
    std::sort(candidates.begin(),candidates.end(),[](V a,V b){return a.y<b.y;});
    for(size_t begin=0;begin<candidates.size();) {
        size_t end=begin+1;
        while(end<candidates.size() && candidates[end].y-candidates[begin].y<0.064f) end++;
        if(end-begin<12) {begin++;continue;}
        float mid=candidates[(begin+end)/2].y;
        Moments horizontal;
        double level=0;
        int n=0;
        for(size_t j=begin;j<end;j++) {
            V p=candidates[j];
            if(std::abs(p.y-mid)>0.028f) continue;
            horizontal.add({p.x,0,p.z});
            level+=p.y;
            n++;
        }
        const auto shape=horizontal.fit();
        if(n<12 || shape.minor<0.136f || shape.major<0.24f || shape.minor*shape.major<0.05f) {
            begin++;continue;
        }
        level/=n;
        int below=0,contact=0;
        for(V p:occupied) {
            if(p.y<level-0.09) below++;
            if(p.y>level+0.055 && p.y<level+0.32) contact++;
        }
        if(below>std::max(4,int(occupied.size()/35))) break;
        // Don't infer room height from an isolated table under the camera.
        if(eyeY-level<0.40 || (contact<4 && (n<35 || shape.minor<0.32f || eyeY-level<0.90))) {
            begin=end;continue;
        }
        double sq=0;
        for(size_t j=begin;j<end;j++) {
            double e=candidates[j].y-level;
            if(std::abs(candidates[j].y-mid)<=0.028f) sq+=e*e;
        }
        out.floorPatches=n; out.level=float(level);out.levelError=float(std::sqrt(sq/n));
        break;
    }
}
struct Stripe {Moments horizontal;float low=10000,high=-10000;};
// To confirm a Manhattan direction, measure the widths and heights of real
// coplanar runs. A cylinder has many vertical normals but no shared wall.
void walls(const std::vector<Patch>& data,RSRoomBasis& out) {
    if(data.size()<12) return;
    Heading coarse;
    for(const auto& p:data) coarse.vote(p.a,p.weight);
    if(coarse.strength()<0.45f) return;
    float a=coarse.result();
    for(float width:{13*degree,7*degree,4*degree}) {
        Heading next;
        for(const auto& p:data) {
            const float t=std::abs(wrap(p.a-a))/width;
            if(t<1) next.vote(p.a,p.weight*(1-t*t));
        }
        if(next.weight<coarse.weight*0.25) return;
        a=next.result();
    }
    for(int pass=0;pass<3;pass++) {
        const float width=pass==0 ? 0.125f:0.076f;
        const V axis[2]={{std::cos(a),0,std::sin(a)},{-std::sin(a),0,std::cos(a)}};
        std::unordered_map<Cell,Stripe,Hash> groups;
        for(const auto& p:data) {
            if(std::abs(wrap(p.a-a))>10*degree) continue;
            // Each patch votes only for its own wall direction. The nearest
            // quarter turn is tracked separately from the folded heading.
            const int d=std::abs(std::cos(p.a-a))>0.7071068f ? 0:1;
            float b=axis[d].dot(p.p)/width;
            for(int offset=0;offset<2;offset++) {
                auto& group=groups[{d,offset,int(std::floor(b+offset*0.5f))}];
                group.horizontal.add({p.p.x,0,p.p.z});
                group.low=std::min(group.low,p.p.y);
                group.high=std::max(group.high,p.p.y);
            }
        }
        Heading strong;
        int count=0;float uncertainty=0;
        for(const auto& entry:groups) {
            const auto& group=entry.second;
            int n=group.horizontal.count;
            if(n<10 || group.high-group.low<0.60f) continue;
            auto f=group.horizontal.fit();
            // The minor eigenaxis of the XZ covariance is the wall normal.
            if(f.major<0.26f || f.minor>0.027f) continue;
            double xx=group.horizontal.mom[0][0],xz=group.horizontal.mom[0][2],zz=group.horizontal.mom[2][2];
            float dir=wrap(float(std::atan2(2*xz,xx-zz)*0.5));
            if(std::abs(wrap(dir-a))>3*degree) continue;
            strong.vote(dir,n*std::min(f.major,2.f));
            count+=n;
            uncertainty+=n*f.minor;
        }
        if(!count || strong.strength()<0.98f) return;
        a=strong.result();
        if(pass==2) {
            out.wallPatches=std::min(int(data.size()),(count+1)/2);
            out.wallError=uncertainty/count;out.angle=a;
        }
    }
}
}

extern "C" RSRoomBasis rsRoomBasis(const RSMapPoint *points,int32_t count,float pitch,float eyeY) {
    RSRoomBasis result{};
    if(!points || count<150 || count>750000 || !(pitch>0 && pitch<2) || !std::isfinite(eyeY)) return result;
    try {
        float size=std::clamp(pitch*5.f,0.24f,0.40f);
        std::unordered_map<Cell,Moments,Hash> cells;
        cells.reserve(std::min(40000,count/12));
        for(int i=0;i<count;i++) {
            V p=position(points[i]);
            if(!valid(p)) return {};
            Cell c{int(std::floor(p.x/size)),int(std::floor(p.y/size)),int(std::floor(p.z/size))};
            if(cells.size()>120000) return {};
            cells[c].add(p);
        }
        std::vector<V> floors,occupied;
        std::vector<Patch> vertical;
        for(const auto& e:cells) {
            const auto& m=e.second;
            if(m.count<6) continue;
            auto f=m.fit();
            occupied.push_back(f.p);
            if(m.count<9 || f.minor<0.021f || f.major<0.037f || f.noise>std::min(0.018f,f.minor*0.36f)) continue;
            if(std::abs(f.n.y)>0.986f && f.p.y<eyeY-0.35f && f.p.y>eyeY-3.5f) floors.push_back(f.p);
            if(std::abs(f.n.y)<0.16f) {
                float w=std::min(1.f,f.minor/0.054f)/(1+f.noise*75);
                vertical.push_back({f.p,std::atan2(f.n.z,f.n.x),w});
            }
        }
        floorBand(floors,occupied,eyeY,result);
        walls(vertical,result);
    } catch(...) {return {};}
    return result;
}

extern "C" RSLocalPlane rsLocalPlane(const RSMapPoint *points,int32_t count,float pitch,
                                     const float *hit,float radius,int32_t kind) {
    if(!points || !hit || count<12 || count>750000 || !(pitch>0 && pitch<2) ||
       !(radius>=0.02f && radius<=2) || kind<0 || kind>2) return {};
    try {
        V anchor{hit[0],hit[1],hit[2]};
        if(!valid(anchor)) return {};
        std::vector<V> data;
        for(int i=0;i<count;i++) {
            V p=position(points[i]);
            if(valid(p) && (p-anchor).sq()<=radius*radius) data.push_back(p);
        }
        int countNear=int(data.size());
        if(countNear<12) return {};
        // Score a bounded deterministic set of patch hypotheses, then re-fit
        // every agreeing sample. Anchoring suppresses the other face at a corner.
        const float gate=std::min(radius*0.095f,std::clamp(pitch*1.35f,0.0045f,0.026f));
        uint32_t seed=1027;
        auto sample=[&](){seed=seed*1664525u+1013904223u;return data[(uint64_t(seed)*countNear)>>32];};
        float best=0;
        V normal{},center{};
        int stride=std::max(1,countNear/2400);
        for(int attempt=0;attempt<192;attempt++) {
            V p=attempt%4==0 ? anchor:sample(),q=sample(),r=sample();
            V n=(q-p).cross(r-p);
            if(length(n)<radius*radius*0.037f) continue;
            n=n*(1/length(n));
            float offset=std::abs(n.dot(anchor-p))/gate;
            if(offset>1.5f || !suitable(n,kind)) continue;
            float score=0;
            for(int i=0;i<countNear;i+=stride) {
                float residual=std::abs(n.dot(data[i]-p))/gate;
                if(residual<1) score+=1-residual*residual;
            }
            score/=1+0.15f*offset*offset;
            if(score>best) {best=score;normal=n;center=p;}
        }
        if(best<=0) return {};
        int support=0;
        Fit fit;
        for(float fraction:{1.25f,1.0f,0.9f}) {
            Moments inliers;
            for(V p:data) if(std::abs(normal.dot(p-center))<gate*fraction) inliers.add(p);
            support=inliers.count;
            if(support<std::max(12,countNear/4)) return {};
            fit=inliers.fit();
            if(!suitable(fit.n,kind) || fit.minor<std::max(pitch*0.70f,radius*0.075f) ||
               fit.major<radius*0.13f || fit.noise>fit.minor*0.27f || std::abs(fit.n.dot(anchor-fit.p))>gate*1.7f) return {};
            normal=fit.n;center=fit.p;
        }
        return {support,center.x,center.y,center.z,normal.x,normal.y,normal.z,fit.noise,radius};
    } catch(...) {return {};}
}
