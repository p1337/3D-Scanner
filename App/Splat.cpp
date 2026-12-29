#include "SplatMath.hpp"
#include <cstdint>
#include <memory>
#include <numeric>
#include <thread>
#include <unordered_map>

namespace {
using namespace gaussian;
struct Key {
    int x,y,z;
    bool operator==(const Key& k) const {return x==k.x && y==k.y && z==k.z;}
};
struct Hash {
    size_t operator()(const Key& k) const {
        return (uint32_t(k.x)*73856093u) ^ (uint32_t(k.y)*19349663u) ^ (uint32_t(k.z)*83492791u);
    }
};
struct Bin { Key key; V p,c; int n; };
using Grid=std::unordered_map<Key,int,Hash>;

/// Symmetric 3x3 covariance, diagonalized with cyclic Jacobi sweeps. The
/// eigenvectors are columns of an orthonormal local frame.
struct PCA {
    float A[3][3]{};
    V axis[3]={{1,0,0},{0,1,0},{0,0,1}};
    void add(V p,float weight) {
        for(int i=0;i<3;i++) for(int j=i;j<3;j++)
            A[i][j]+=p[i]*p[j]*weight;
    }
    void rotate(int i,int j) {
        const float a=A[i][j];
        if(std::abs(a)<1.e-7f) return;
        const float u=(A[j][j]-A[i][i])/(2*a);
        const float t=std::copysign(1.f,u)/(std::abs(u)+std::sqrt(1+u*u));
        const float c=1/std::sqrt(1+t*t),s=c*t;
        A[i][i]-=t*a;
        A[j][j]+=t*a;
        A[i][j]=A[j][i]=0;
        const int k=3-i-j;
        const float p=A[k][i],q=A[k][j];
        A[k][i]=A[i][k]=p*c-q*s;
        A[k][j]=A[j][k]=p*s+q*c;
        const V left=axis[i],right=axis[j];
        axis[i]=left*c-right*s;
        axis[j]=left*s+right*c;
    }
    void solve() {
        for(int i=0;i<3;i++) for(int j=i+1;j<3;j++) A[j][i]=A[i][j];
        for(int pass=0;pass<4;pass++) {
            rotate(0,1); rotate(0,2); rotate(1,2);
        }
    }
};

RSGaussian estimate(int index,float pitch,const Grid& lookup,const std::vector<Bin>& bins) {
    const auto& sample=bins[index];
    const V origin=sample.p;
    const Key key=sample.key;
    // The sample itself is included at unit weight. Preserve a data-derived
    // normal even at a boundary without fitting unobserved background points.
    float total=1;
    int count=1;
    PCA cov;
    float nearest=9;
    V sum{};
    for(int z=-2;z<=2;z++) for(int y=-2;y<=2;y++) for(int x=-2;x<=2;x++) {
        const auto it=lookup.find(Key{key.x+x,key.y+y,key.z+z});
        if(it==lookup.end() || it->second==index) continue;
        const V d=(bins[it->second].p-origin)*(1/pitch);
        const float r=d.sq();
        if(!(r<=6.25f)) continue;
        const float w=1/(1+0.65f*r);
        cov.add(d,w);
        sum=sum+d*w;
        total+=w;
        nearest=std::min(nearest,r);
        count++;
    }
    const V mean=sum*(1/total);
    cov.add(mean,-total);
    cov.solve();
    std::array<int,3> order={0,1,2};
    std::sort(order.begin(),order.end(),[&](int i,int j){return cov.A[i][i]>cov.A[j][j];});
    V a=cov.axis[order[0]].unit(), b=cov.axis[order[1]].unit();
    const V n=a.cross(b).unit();
    b=n.cross(a).unit();
    const Quaternion q=Quaternion::basis(a,b,n);
    auto sigma=[&](int i){int j=order[i];return std::sqrt(std::max(0.f,cov.A[j][j]/total));};
    const float minimum=std::clamp(std::sqrt(nearest)*0.55f,0.44f,0.96f);
    const float sx=std::clamp(sigma(0)*0.79f,minimum,1.42f)*pitch;
    const float sy=std::clamp(sigma(1)*0.79f,minimum,1.42f)*pitch;
    const float sz=count>=5?std::clamp(sigma(2)*0.70f,0.105f,0.50f)*pitch:sy*0.68f;
    const float support=std::clamp((count-1)/10.f,0.f,1.f);
    const float alpha=0.46f+support*0.46f;
    const V p=origin+n*(n.dot(mean)*0.25f*pitch);
    const V rgb=sample.c;
    return {p.x,p.y,p.z,alpha,sx,sy,sz,support,q.v.x,q.v.y,q.v.z,q.w,rgb.x,rgb.y,rgb.z,0};
}
}

RSSplats rsCreateSplats(const float *xyz,const uint8_t *rgb,int32_t count,float pitch,int32_t limit) {
    using namespace gaussian;
    if(!xyz || !rgb || count<3 || count>750000 || !(pitch>=0.00001f && pitch<=10.f) ||
       limit<512 || limit>400000) return {};
    try {
        std::vector<Bin> bins;
        Grid lookup;
        bins.reserve(std::min(count,limit)+1);
        lookup.reserve(std::min(count,limit)+1);
        for(int iteration=0;iteration<40;iteration++) {
            bins.clear();
            lookup.clear();
            for(int i=0;i<count;i++) {
                V p{xyz[3*i],xyz[3*i+1],xyz[3*i+2]};
                if(!(std::abs(p.x)<10000 && std::abs(p.y)<10000 && std::abs(p.z)<10000)) return {};
                Key key{int(std::floor(p.x/pitch)),int(std::floor(p.y/pitch)),int(std::floor(p.z/pitch))};
                auto entry=lookup.emplace(key,int(bins.size()));
                if(entry.second) bins.push_back({key,{},{},0});
                if(int(bins.size())>limit) break;
                auto& cell=bins[entry.first->second];
                V c{float(rgb[3*i]),float(rgb[3*i+1]),float(rgb[3*i+2])};
                cell.p=cell.p+p;
                cell.c=cell.c+c;
                cell.n++;
            }
            if(int(bins.size())<=limit) break;
            pitch*=1.22f;
        }
        if(bins.empty() || int(bins.size())>limit) return {};
        for(auto& bin:bins) {
            bin.p=bin.p*(1.f/bin.n);
            bin.c=bin.c*(1.f/(255*bin.n));
        }
        auto scene=std::make_unique<Scene>();
        scene->gaussians.resize(bins.size());
        const int workers=std::clamp(int(std::thread::hardware_concurrency()),1,6);
        auto work=[&](int lane) {
            const int start=int(bins.size())*lane/workers,end=int(bins.size())*(lane+1)/workers;
            for(int i=start;i<end;i++) scene->gaussians[i]=estimate(i,pitch,lookup,bins);
        };
        std::vector<std::thread> threads;
        threads.reserve(workers-1);
        try {
            for(int k=1;k<workers;k++) threads.emplace_back(work,k);
        } catch(...) {
            for(auto& t:threads) t.join();
            throw;
        }
        work(0);
        for(auto& t:threads) t.join();
        auto *owner=scene.release();
        return {owner,owner->gaussians.data(),int32_t(bins.size()),pitch};
    } catch(...) {return {};}
}
void rsFreeSplats(RSSplats scene) {delete static_cast<gaussian::Scene*>(scene.owner);}

int32_t rsOrderSplats(RSSplats scene,float dx,float dy,float dz,uint32_t *order,int32_t capacity) {
    using namespace gaussian;
    const V axis{dx,dy,dz};
    if(!scene.owner || !scene.data || !order || scene.count<1 || scene.count>capacity ||
       !(axis.sq()>0.98f && axis.sq()<1.02f)) return 0;
    // Back-to-front counting sort, camera translation cancels out in the keys.
    // Avoid a full N log N sort on every orbit gesture.
    try {
        const size_t count=scene.count;
        constexpr int levels=32768;
        std::vector<int> next(levels);
        std::vector<uint16_t> bins(count);
        float lo=1e20f,hi=-1e20f;
        for(size_t i=0;i<count;i++) {
            const float depth=point(scene.data[i]).dot(axis);
            lo=std::min(lo,depth);
            hi=std::max(hi,depth);
        }
        const float scale=(levels-1)/std::max(1.e-8f,hi-lo);
        for(size_t i=0;i<count;i++) {
            const float depth=point(scene.data[i]).dot(axis);
            int k=std::clamp(int((hi-depth)*scale),0,levels-1);
            next[k]++;
            bins[i]=uint16_t(k);
        }
        int base=0;
        for(int& value:next) {int n=value;value=base;base+=n;}
        for(size_t i=0;i<count;i++) order[next[bins[i]]++]=uint32_t(i);
        return 1;
    } catch(...) {return 0;}
}
