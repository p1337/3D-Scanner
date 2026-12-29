#include "Plan.h"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <memory>
#include <random>
#include <unordered_map>
#include <vector>

// Sections retain measured points. Fitted segments are an independent optional
// overlay. In particular, do not draw an inferred box across missing walls.
namespace {
struct Pt {
    double x,y;
    Pt operator+(Pt b)const{return {x+b.x,y+b.y};}
    Pt operator-(Pt b)const{return {x-b.x,y-b.y};}
    Pt operator*(double s)const{return {x*s,y*s};}
    double dot(Pt b)const{return x*b.x+y*b.y;}
    double cross(Pt b)const{return x*b.y-y*b.x;}
    double length()const{return std::sqrt(dot(*this));}
};
struct Sample {Pt p; double weight;};
struct Bin {
    Pt sum{0,0};
    double lo=1e6,hi=-1e6;
    int n=0;
    void add(const float* p) {
        sum=sum+Pt{p[0],p[1]};
        lo=std::min(lo,double(p[2]));
        hi=std::max(hi,double(p[2]));
        n++;
    }
};
struct Fit {
    Pt origin{0,0},dir{1,0};
    double dist(Pt p)const{return dir.cross(p-origin);}
    double projection(Pt p)const{return (p-origin).dot(dir);}
    Pt position(double t)const{return origin+dir*t;}
    bool refine(const std::vector<Sample>& data,double tol) {
        double xx=0,xy=0,yy=0,total=0;
        Pt mean{0,0};
        for(auto& s:data) {
            double e=dist(s.p)/tol;
            if(std::abs(e)>=1)continue;
            double w=(1-e*e)*s.weight;
            Pt a=s.p-mean;
            total+=w;
            mean=mean+a*(w/total);
            Pt b=s.p-mean;
            xx+=w*a.x*b.x;
            xy+=w*a.x*b.y;
            yy+=w*a.y*b.y;
        }
        if(total<4 || xx+yy<1.e-6)return false;
        double angle=.5*std::atan2(2*xy,xx-yy);
        origin=mean;
        dir={std::cos(angle),std::sin(angle)};
        return true;
    }
};
struct Projection {
    double t,error;
    bool operator<(const Projection& b)const{return t<b.t;}
};

struct Section {
    std::vector<float> points;
    std::vector<Sample> data;
    std::vector<RSPlanEdge> edges;
    int observed=0;
    double grid=0,tol=0,length=0;

    void collect(const float *xyz,int n,float lo,float hi,double requested) {
        grid=requested;
        std::unordered_map<uint64_t,int> ids;
        std::vector<Bin> bins;
        for(;;) {
            bins.clear();
            ids.clear();
            observed=0;
            for(int i=0;i<n;i++) {
                const auto* p=xyz+3*i;
                if(!(p[2]>=lo && p[2]<=hi && std::abs(p[0])<10000 && std::abs(p[1])<10000))continue;
                observed++;
                int x=int(std::floor(p[0]/grid)),y=int(std::floor(p[1]/grid));
                uint64_t key=uint64_t(uint32_t(x))<<32|uint32_t(y);
                auto [it,inserted]=ids.emplace(key,int(bins.size()));
                if(inserted)bins.emplace_back();
                bins[it->second].add(p);
                if(bins.size()>120000 && grid<.15)break;
            }
            if(bins.size()<=120000 || grid>=.15)break;
            grid*=1.75;
        }
        points.reserve(bins.size()*2);
        data.reserve(bins.size());
        for(auto& b:bins) {
            Pt p=b.sum*(1./b.n);
            points.push_back(float(p.x));
            points.push_back(float(p.y));
            // A vertical feature tends to occupy more than one height
            // inside a horizontal band. Retain thin observations as well.
            double spread=(b.hi-b.lo)/std::max(.001,double(hi-lo));
            data.push_back({p,1.0+std::min(1.0,spread*1.5)});
        }
        tol=std::clamp(grid*1.55,.006,.055);
    }

    void addRuns(const Fit& fit) {
        std::vector<Projection> inliers,near;
        for(auto& s:data) {
            double d=fit.dist(s.p);
            if(std::abs(d)<tol)inliers.push_back({fit.projection(s.p),d});
            else if(std::abs(d)<tol*3.0)near.push_back({fit.projection(s.p),d});
        }
        std::sort(inliers.begin(),inliers.end());
        std::sort(near.begin(),near.end());
        const double gap=std::clamp(grid*8.,std::min(.15,length*.35),.24);
        for(size_t i=0;i<inliers.size();) {
            size_t end=i+1;
            double sum=inliers[i].error*inliers[i].error;
            while(end<inliers.size() && inliers[end].t-inliers[end-1].t<gap) {
                sum+=inliers[end].error*inliers[end].error;
                end++;
            }
            double a=inliers[i].t,b=inliers[end-1].t;
            int n=int(end-i);
            int side=int(std::upper_bound(near.begin(),near.end(),Projection{b,0})-
                         std::lower_bound(near.begin(),near.end(),Projection{a,0}));
            if(n>=8 && b-a>=length && n*grid>=(b-a)*.22 && side*3<n*4 && edges.size()<128) {
                Pt p=fit.position(a),q=fit.position(b);
                edges.push_back({float(p.x),float(p.y),float(q.x),float(q.y),n,float(std::sqrt(sum/n))});
            }
            i=end;
        }
    }

    void detect() {
        std::mt19937 gen(37);
        int failed=0;
        for(int iter=0;iter<36 && failed<4 && data.size()>=10 && edges.size()<128;iter++) {
            const size_t stride=std::max<size_t>(1,(data.size()+7499)/7500);
            std::uniform_int_distribution<size_t> pick(0,data.size()-1);
            Fit best;
            double top=0;
            for(int attempt=0;attempt<220;attempt++) {
                Pt a=data[pick(gen)].p,b=data[pick(gen)].p;
                double n=(b-a).length();
                if(n<length*.33)continue;
                Fit trial{a,(b-a)*(1./n)};
                double score=0;
                for(size_t j=0;j<data.size();j+=stride) {
                    const auto& sample=data[j];
                    double d=std::abs(trial.dist(sample.p))/tol;
                    if(d<1)score+=sample.weight*(1-.5*d*d);
                    else if(d<3)score-=.23*sample.weight;
                }
                if(score>top){top=score;best=trial;}
            }
            if(top*stride<6)break;
            bool valid=true;
            for(int j=0;j<3;j++)if(!best.refine(data,tol*(1.4-.2*j))){valid=false;break;}
            if(!valid)break;
            const size_t before=edges.size();
            addRuns(best);
            if(before==edges.size())failed++;
            else failed=0;
            const size_t n=data.size();
            data.erase(std::remove_if(data.begin(),data.end(),[&](const Sample& s) {
                return std::abs(best.dist(s.p))<tol;
            }),data.end());
            if(data.size()==n)break;
        }
    }
};
}

RSPlan rsSection(const float* xyz,int32_t n,float low,float high,float cell,float minEdge) {
    if(!xyz || n<1 || n>750000 || !(low<=high && std::abs(low)<20000 && std::abs(high)<20000 &&
       cell>=.0005f && cell<1 && minEdge>=.02f && minEdge<=50))return {};
    try {
        auto result=std::make_unique<Section>();
        auto& s=*result;
        s.length=minEdge;
        s.collect(xyz,n,low,high,cell);
        if(s.points.empty())return {};
        s.detect();
        s.data.clear();
        s.data.shrink_to_fit();
        return {s.points.data(),s.edges.data(),int32_t(s.points.size()/2),int32_t(s.edges.size()),
                s.observed,float(s.grid),result.release()};
    } catch(...) {return {};}
}
void rsFreeSection(RSPlan slice) {delete static_cast<Section*>(slice.owner);}
