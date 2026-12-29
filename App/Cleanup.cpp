#include "Cleanup.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <vector>
#include <numeric>
#include <unordered_map>
#include <random>

namespace {
struct Point {
    double x,y,z;
    explicit Point(const float* p):x(p[0]),y(p[1]),z(p[2]){}
    bool valid()const {return std::abs(x)<10000 && std::abs(y)<10000 && std::abs(z)<10000;}
};
double sq(double x) {return x*x;}
double distanceSq(const Point& a,const Point& b) {return sq(a.x-b.x)+sq(a.y-b.y)+sq(a.z-b.z);}
struct Cell {
    int x,y,z;
    bool operator==(const Cell& other)const {return x==other.x && y==other.y && z==other.z;}
};
struct Hash {
    size_t operator()(const Cell& c)const {
        return size_t(uint32_t(c.x)*73856093u ^ uint32_t(c.y)*19349663u ^ uint32_t(c.z)*83492791u);
    }
};

// One set per occupied voxel. Bounded neighbours guarantee similar cost even
// for scans in which many observations lie in the same tiny region.
struct Components {
    std::unordered_map<Cell,int,Hash> table;
    std::vector<int> parent,size;
    std::vector<int> assignments;
    int total=0;
    int root(int i) {
        while(i!=parent[i]) {parent[i]=parent[parent[i]];i=parent[i];}
        return i;
    }
    void join(int i,int j) {
        i=root(i);j=root(j);
        if(i==j) return;
        if(size[i]<size[j]) std::swap(i,j);
        parent[j]=i;
        size[i]+=size[j];size[j]=0;total--;
    }
    Components(const float* xyz,int n,double pitch) {
        table.reserve(n);
        assignments.reserve(n);
        for(int i=0;i<n;i++) {
            Point p(xyz+i*3);
            Cell cell{int(std::floor(p.x/pitch)),int(std::floor(p.y/pitch)),int(std::floor(p.z/pitch))};
            auto [it,received]=table.emplace(cell,int(parent.size()));
            if(received) {
                parent.push_back(it->second);
                size.push_back(0);
                total++;
            }
            assignments.push_back(it->second);
            size[it->second]++;
        }
        for(const auto& item:table) {
            const Cell& c=item.first;
            for(int z=-1;z<=0;z++) for(int y=-1;y<2;y++) for(int x=-1;x<2;x++) {
                if(z==0 && (y>0 || (y==0 && x>=0))) continue;
                auto found=table.find(Cell{c.x+x,c.y+y,c.z+z});
                if(found!=table.end()) join(item.second,found->second);
            }
        }
        for(int& id:assignments)id=root(id);
    }
};

struct Plane {
    // y = a*x + b*z + c
    double a=0,b=0,c=0;
    double height(Point p)const { return p.y-(a*p.x+b*p.z+c); }
    bool horizontal()const {return a*a+b*b<0.043; } // within about 11.7 degrees
    bool through(const Point& u,const Point& v,const Point& w) {
        const double x=v.x-u.x,z=v.z-u.z,y=v.y-u.y;
        const double X=w.x-u.x,Z=w.z-u.z,Y=w.y-u.y;
        const double det=x*Z-z*X;
        if(std::abs(det)<0.00005) return false;
        a=(y*Z-z*Y)/det;
        b=(x*Y-y*X)/det;
        c=u.y-a*u.x-b*u.z;
        return horizontal();
    }
    bool improve(const std::vector<Point>& points,double band) {
        // Weighted covariance about a local mean avoids precision loss when
        // working well away from the zero point of the project.
        double sw=0,cx=0,cy=0,cz=0,xx=0,zz=0,xz=0,xy=0,zy=0;
        for(auto p:points) {
            const double r=height(p)/band;
            if(std::abs(r)>=1) continue;
            const double w=sq(1-r*r);
            const double dx=p.x-cx,dz=p.z-cz,dy=p.y-cy;
            sw+=w;
            cx+=dx*w/sw;cy+=dy*w/sw;cz+=dz*w/sw;
            xx+=w*dx*(p.x-cx);zz+=w*dz*(p.z-cz);xz+=w*dx*(p.z-cz);
            xy+=w*dx*(p.y-cy);zy+=w*dz*(p.y-cy);
        }
        const double det=xx*zz-xz*xz;
        if(sw<10 || det<1.e-12 || std::min(xx,zz)/sw<0.0001 ||
           det<0.003*sq(xx+zz)) return false;
        a=(xy*zz-zy*xz)/det; b=(zy*xx-xy*xz)/det; c=cy-a*cx-b*cz;
        return horizontal();
    }
};

RSSelection floorCut(const float* xyz,int n,const float* selected,double pitch,double margin,uint8_t* keep) {
    std::vector<Point> sample;
    std::vector<double> levels;
    const int stride=std::max(1,(n+17999)/18000);
    for(int i=0;i<n;i+=stride) {
        sample.emplace_back(xyz+3*i);
        levels.push_back(sample.back().y);
    }
    const RSSelection missing{-2,0,0,0,0,0,0};
    if(sample.size()<36)return missing;
    std::sort(levels.begin(),levels.end());
    const double lo=levels[levels.size()/100],hi=levels[(levels.size()-1)*99/100];
    const double band=std::clamp(pitch*1.35,0.004,0.025);
    if(hi-lo<band*2 && !selected)return missing;
    const double cap=std::min(lo+(hi-lo)*.49,levels[levels.size()*58/100]+band);
    std::vector<Point> candidates;
    for(const auto& p:sample)
        if(selected?std::abs(p.y-double(selected[1]))<std::max(0.18,band*12):p.y<=cap+band)
            candidates.push_back(p);
    if(candidates.size()<26)return missing;
    std::mt19937 rng(37);
    std::uniform_int_distribution<size_t> pick(0,candidates.size()-1);
    Plane best;
    double bestScore=0;
    const Point anchor(selected?selected:xyz);
    for(int i=0;i<320;i++) {
        const Point& a=selected?anchor:candidates[pick(rng)];
        Plane hypothesis;
        if(i%7==0)hypothesis.c=a.y;
        else if(!hypothesis.through(a,candidates[pick(rng)],candidates[pick(rng)]))continue;
        int inliers=0,below=0;
        double score=0;
        for(const auto& p:sample) {
            const double r=hypothesis.height(p)/band;
            if(std::abs(r)<1) {score+=1.0-0.65*r*r;inliers++;}
            if(r < -1.5) below++;
        }
        if(!selected && below>int(sample.size()/4))continue;
        if(inliers<24)continue;
        score-=selected?0:below*.16;
        if(score>bestScore) {bestScore=score;best=hypothesis;}
    }
    if(bestScore<std::max(20.,sample.size()*(selected?.008:.055))) return missing;
    for(int i=0;i<3;i++) if(!best.improve(sample,band*(1.45-0.18*i)))return missing;
    if(selected && std::abs(best.height(anchor))>band*1.2) return missing;
    // A continuous vertical surface also supplies a thin ring of inliers.
    // Require a genuine concentration near the fitted support, not a random
    // slice through an object. Compare equal-width adjacent elevation bands.
    int core=0,nearby=0;
    for(const auto& p:sample) {
        const double d=std::abs(best.height(p));
        if(d<band)core++;
        else if(d<3*band)nearby++;
    }
    if(core<24 || core*5<nearby*6) return missing;
    int kept=0,inliers=0;
    for(int i=0;i<n;i++) {
        const double r=best.height(Point(xyz+3*i));
        if(std::abs(r)<band) inliers++;
        keep[i]=uint8_t(r>margin);
        kept+=keep[i];
    }
    if(!selected && (kept<32 || double(kept)/n<.01))return missing;
    return {1,kept,0,float(best.a),float(best.b),float(best.c),float(inliers)/n};
}
}

RSSelection rsSelect(const float *xyz,int32_t n,int32_t op,const float *seed,
                     float cell,float radius,int32_t minimum,float margin,uint8_t *keep) {
    if(!xyz || !keep || n<1 || n>750000 || op<0 || op>5 || !(cell>=0.0005 && cell<=5) ||
       !(radius>=0 && radius<=1000) || minimum<1 || !(margin>=0 && margin<1) ||
       ((op==0 || op==1 || op==5) && (!seed || !Point(seed).valid()))) return {};
    try {
        for(int i=0;i<n;i++) if(!Point(xyz+i*3).valid())return {};
        if(op>=4) return floorCut(xyz,n,op==5?seed:nullptr,cell,margin,keep);
        int kept=0;
        if(op==0) {
            const Point p(seed);
            for(int i=0;i<n;i++) {
                keep[i]=uint8_t(distanceSq(p,Point(xyz+3*i))>sq(radius));
                kept+=keep[i];
            }
            return {1,kept,0,0,0,0,0};
        }
        Components cc(xyz,n,cell);
        int id=int(std::max_element(cc.size.begin(),cc.size.end())-cc.size.begin());
        if(op==1) {
            const Point p(seed);
            double best=1.e30;
            for(int i=0;i<n;i++) {
                const double d=distanceSq(p,Point(xyz+3*i));
                if(d<best) {best=d;id=cc.assignments[i];}
            }
        }
        for(int i=0;i<n;i++) {
            const int root=cc.assignments[i];
            keep[i]=uint8_t(op==3 ? cc.size[root]>=minimum : root==id);
            kept+=keep[i];
        }
        return {1,kept,cc.total,0,0,0,0};
    } catch(...) {return {};}
}
