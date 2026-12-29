#include "Fusion.h"
#include "SurfaceStorage.hpp"
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <thread>

namespace {
using namespace surface;
struct Voxel {
    float distance=0,weight=0;
    uint8_t r=0,g=0,b=0,enabled=0;
    uint16_t views=0;
    // The two per-pass changes occupy the original two padding bytes.
    // Measured distances stay immutable, even across repeated extraction.
    int8_t correction[2]={0,0};
    // Bit 0 is the dense-volume occupancy flag. In the final pass bit 1
    // indicates a repeatedly measured live surface. The other six bits
    // identify distinct tangential directions that agreed with this depth.
    bool observed(int minimum) const {
        return views>=minimum || (minimum==2 && views==1 && (enabled&2) &&
                                   __builtin_popcount(unsigned(enabled)>>2)>=2);
    }
    float field(int pass) const {
        if(pass==0)return distance;
        const int change=int(correction[0])+(pass==2 ? int(correction[1]):0);
        const float value=distance+float(change)/512.f;
        // An exactly aligned plane can have both signs of floating-point
        // roundoff. Pick one side consistently for its crossing cells.
        return std::abs(value)<.00003f?0.f:value;
    }
    Vec color() const {return {float(r),float(g),float(b)};}
};

static_assert(sizeof(Voxel)==16,"The fusion memory budget assumes 16 bytes per entry");

struct Volume {
    bool normalDistance=false,started=false,confirmed=false;
    int frames=0;
    Vec lo,hi,origin;
    float pitch=0,retry=0;
    int w,h,d,plane;
    std::vector<Voxel> voxels;
    struct Span {int offset,x,y,z,length;};
    std::vector<Span> spans;
    static constexpr int pad=4;
    int index(int x,int y,int z) const {return x+w*y+plane*z;}
    Vec position(int x,int y,int z) const {return origin+Vec{float(x),float(y),float(z)}*pitch;}

    // A room is mostly empty. Use one bit per grid location and one prefix
    // per word. Adjacent runs in a row still have contiguous Voxel storage.
    std::vector<uint64_t> occupied;
    std::vector<uint32_t> prefix;
    const Voxel& at(int id) const {
        if(occupied.empty()) return voxels[id];
        const uint64_t word=occupied[id>>6];
        const uint64_t flag=uint64_t(1)<<(id&63);
        static const Voxel missing{};
        if(!(word&flag)) return missing;
        return voxels[prefix[id>>6]+__builtin_popcountll(word&(flag-1))];
    }

    Voxel* active(int id) {
        if(occupied.empty())return voxels[id].enabled ? &voxels[id]:nullptr;
        const auto word=occupied[id>>6];
        const uint64_t bit=uint64_t(1)<<(id&63);
        if(!(word&bit))return nullptr;
        return &voxels[prefix[id>>6]+__builtin_popcountll(word&(bit-1))];
    }
    bool packed(const float *xyz,int n,float spacing,int level) {
        const Vec extent=hi-lo;
        // Limit the diameter as well as total memory. Pitch is an output,
        // never a claim about the physical precision of these measurements.
        const float side=level==2 ? 1100.f:680.f;
        const float requested=spacing*(level==2 ? .38f:.56f);
        pitch=std::max({.001f,requested,extent.x/side,extent.y/side,extent.z/side});
        constexpr int maxCells=180000000,maxActive=5400000,maxRuns=820000;
        for(int pass=0;pass<40;pass++) {
            w=int(std::ceil(extent.x/pitch))+2*pad+1;
            h=int(std::ceil(extent.y/pitch))+2*pad+1;
            d=int(std::ceil(extent.z/pitch))+2*pad+1;
            plane=w*h;
            const int64_t cells=int64_t(plane)*d;
            if(cells>maxCells) {
                pitch*=std::max(1.05f,float(std::cbrt(double(cells)/maxCells)*1.01));
                continue;
            }
            origin=lo-Vec{1,1,1}*(pad*pitch);
            occupied.assign((cells+63)/64,0);
            for(int i=0;i<n;i++) {
                const Vec p=(Vec{xyz[3*i],xyz[3*i+1],xyz[3*i+2]}-origin)*(1/pitch);
                const int a=int(std::round(p.x)),b=int(std::round(p.y)),c=int(std::round(p.z));
                if(a<2 || a>=w-2 || b<2 || b>=h-2 || c<2 || c>=d-2) return false;
                for(int z=c-2;z<=c+2;z++) for(int y=b-2;y<=b+2;y++) {
                    const int base=index(a-2,y,z),bit=base&63;
                    occupied[base>>6]|=uint64_t(31)<<bit;
                    if(bit>59) occupied[(base>>6)+1]|=uint64_t(31)>>(64-bit);
                }
            }
            int active=0;
            prefix.resize(occupied.size());
            for(size_t j=0;j<occupied.size();j++) {
                prefix[j]=active;
                active+=__builtin_popcountll(occupied[j]);
            }
            if(active>maxActive) {
                pitch*=std::clamp(std::sqrt(float(active)/maxActive)*1.01f,1.08f,1.65f);
                continue;
            }
            spans.clear();
            int last=-2,offset=0;
            for(size_t j=0;j<occupied.size() && spans.size()<=maxRuns;j++) {
                uint64_t word=occupied[j];
                while(word) {
                    const int id=int(j*64)+__builtin_ctzll(word);
                    // The padding guarantees no run can cross a row boundary.
                    if(id==last+1) ++spans.back().length;
                    else spans.push_back({offset,id%w,(id%plane)/w,id/plane,1});
                    last=id;
                    offset++;
                    word&=word-1;
                }
            }
            if(spans.size()>maxRuns) {pitch*=1.24f;continue;}
            if(spans.empty() || offset!=active) return false;
            voxels.resize(active);
            return true;
        }
        return false;
    }
    bool prepare(const float* xyz,int n,float spacing,int level=0) {
        lo=hi={xyz[0],xyz[1],xyz[2]};
        for(int i=0;i<n;i++) {
            float x=xyz[3*i],y=xyz[3*i+1],z=xyz[3*i+2];
            if(!(std::abs(x)<10000 && std::abs(y)<10000 && std::abs(z)<10000)) return false;
            lo={std::min(lo.x,x),std::min(lo.y,y),std::min(lo.z,z)};
            hi={std::max(hi.x,x),std::max(hi.y,y),std::max(hi.z,z)};
        }
        if(level>0) return packed(xyz,n,spacing,level);
        const Vec extent=hi-lo;
        pitch=std::max({0.001f,spacing*0.8f,extent.x/254,extent.y/254,extent.z/254});
        do {
            w=int(std::ceil(extent.x/pitch))+2*pad+1;
            h=int(std::ceil(extent.y/pitch))+2*pad+1;
            d=int(std::ceil(extent.z/pitch))+2*pad+1;
            if(w*h*d<=8500000) break;
            pitch*=1.08f;
        } while(true);
        plane=w*h;
        origin=lo-Vec{1,1,1}*(pad*pitch);
        voxels.resize(size_t(plane)*d);
        // Activate only voxels close to actual marks. Removing a wall or
        // cropping the object in the editor must not bring that wall back.
        for(int i=0;i<n;i++) {
            const Vec p=(Vec{xyz[3*i],xyz[3*i+1],xyz[3*i+2]}-origin)*(1/pitch);
            const int xc=int(std::round(p.x)),yc=int(std::round(p.y)),zc=int(std::round(p.z));
            if(xc<2 || xc>=w-2 || yc<2 || yc>=h-2 || zc<2 || zc>=d-2) return false;
            for(int z=zc-2;z<=zc+2;z++) for(int y=yc-2;y<=yc+2;y++) {
                const int start=index(xc-2,y,z);
                for(int u=0;u<5;u++) voxels[start+u].enabled=1;
            }
        }
        // Sparse row spans keep integration proportional to the observed
        // surface area. Threads write to disjoint voxels without atomics.
        for(int z=0;z<d;z++) for(int y=0;y<h;y++) {
            int x=0;
            while(x<w) {
                if(!voxels[index(x,y,z)].enabled) {x++;continue;}
                const int start=x;
                while(x<w && voxels[index(x,y,z)].enabled) x++;
                spans.push_back({index(start,y,z),start,y,z,x-start});
            }
        }
        return !spans.empty();
    }
};

struct Image {
    const uint8_t *data;
    int width,height;
    Vec right,up,back,eye;
    float scale,fx,fy,cx,cy;
    bool useMask,normalDistance;
    bool sample(int x,int y,float& depth,Vec& color,float& confidence) const {
        const auto *p=data+8*(x+y*width);
        int q=p[7]&3;
        if(!q || (useMask && (p[7]&128))) return false;
        float z;
        std::memcpy(&z,p,4);
        if(!(z>=0.2f && z<=5)) return false;
        const float ax=(x+0.5f-cx)/fx,ay=(y+0.5f-cy)/fy;
        if(z*z*(1+ax*ax+ay*ay)>25.f) return false;
        depth=z*scale;
        color={float(p[4]),float(p[5]),float(p[6])};
        confidence=(q==1?0.48f:1.f)/(1.f+0.18f*z*z);
        return true;
    }
    bool integrate(Vec q,float pitch,Voxel& node) const {
        const float z=q.z;
        if(!(z>0.1f*scale && z<5.4f*scale)) return false;
        const float u=fx*q.x/z+cx, v=cy-fy*q.y/z;
        if(!(u>=0 && v>=0 && u<width && v<height)) return false;
        float depth,weight;
        Vec color;
        const int x=int(u), y=int(v);
        if(!sample(x,y,depth,color,weight)) return false;
        const float truncation=std::max(2.6f*pitch,0.008f*scale);
        float distance=depth-z;
        // The extra search band is only used on a contiguous sloping patch.
        // Cap its physical increase even for coarse room grids.
        const float slack=normalDistance ? std::min(2.4f*truncation,.048f*scale):0.f;
        if(std::abs(distance)>truncation+slack) return false;
        // Bilateral interpolation improves slanted surfaces without averaging
        // depths on opposite sides of a depth discontinuity.
        const int x1=u-x>0.5f?x+1:x-1, y1=v-y>0.5f?y+1:y-1;
        if(x1>=0 && x1<width && y1>=0 && y1<height) {
            float da=0,db=0,dc=0,wt=0;
            Vec a{},b{},c{};
            if(sample(x1,y,da,a,wt) && sample(x,y1,db,b,wt) && sample(x1,y1,dc,c,wt) &&
               std::max({std::abs(da-depth),std::abs(db-depth),std::abs(dc-depth)})<std::max(0.022f*z,2*pitch)) {
                const float s=std::abs(u-x-0.5f), t=std::abs(v-y-0.5f);
                const float d0=(1-s)*(1-t),d1=s*(1-t),d2=t*(1-s),d3=s*t;
                distance=d0*depth+d1*da+d2*db+d3*dc-z;
                color=color*d0+a*d1+b*d2+c*d3;
                if(normalDistance) {
                    // For a local patch z(u,v), a normal is proportional to
                    // (fx*du, fy*dv, z-du*(u-cx)-dv*(v-cy)). Its normalized
                    // dot product with the pixel ray converts the axial
                    // residual into distance along the surface normal.
                    const float du=((da-depth)*(1-t)+(dc-db)*t)*(x1-x);
                    const float dv=((db-depth)*(1-s)+(dc-da)*s)*(y1-y);
                    const float local=z+distance;
                    const float ax=du*fx,ay=dv*fy,az=local-du*(u-cx)-dv*(v-cy);
                    const float factor=std::clamp(local/std::sqrt(ax*ax+ay*ay+az*az),.295f,1.f);
                    distance*=factor;
                    weight*=.55f+factor*.45f;
                }
            }
        }
        if(normalDistance && std::abs(distance)>truncation) return false;
        const float value=std::clamp(distance/truncation,-1.f,1.f);
        weight*=1-0.57f*std::abs(value);
        const float total=weight+node.weight;
        node.distance+=(value-node.distance)*(weight/total);
        const Vec estimate=node.color()+(color-node.color())*(weight/total);
        auto byte=[](float f){return uint8_t(std::clamp(int(f+0.5f),0,255));};
        node.r=byte(estimate.x);node.g=byte(estimate.y);node.b=byte(estimate.z);
        node.weight=std::min(40.f,total);
        if(node.views<65535) node.views++;
        return true;
    }
};

// Use pairs of opposing, independently observed neighbours. A single
// observed side, an excluded mask and a missing sample cannot grow a wall.
// All reads are from the previous pass. No smoothing across missing cells.
void refine(Volume& volume,int views) {
    const int delta[3]={1,volume.w,volume.plane};
    for(int pass=0;pass<2;pass++) {
        for(const auto& span:volume.spans) {
            const int base=volume.index(span.x,span.y,span.z);
            for(int i=0;i<span.length;i++) {
                auto& v=volume.voxels[span.offset+i];
                v.correction[pass]=0;
                if(!v.observed(views))continue;
                const float value=v.field(pass);
                if(std::abs(value)>.61f)continue;
                float sum=0,wt=0;
                for(int step:delta) {
                    const auto &a=volume.at(base+i-step),&b=volume.at(base+i+step);
                    if(!a.observed(views) || !b.observed(views))continue;
                    const float mean=(a.field(pass)+b.field(pass))*.5f;
                    const float w=std::min(1.f,(a.weight+b.weight)*.8f/std::max(v.weight,.001f));
                    sum+=w*(mean-value);
                    wt+=w;
                }
                const float shift=std::clamp(sum/(.6f+wt),-.21f,.21f);
                v.correction[pass]=int8_t(std::round(shift*512.f));
            }
        }
    }
}

RSSurface extract(Volume& volume,int views) {
    const int pass=volume.normalDistance ? 2:0;
    if(pass)refine(volume,views);
    auto mesh=std::make_unique<Mesh>();
    const int w=volume.w,h=volume.h,plane=w*h;
    const int corner[8]={0,1,w,w+1,plane,plane+1,plane+w,plane+w+1};
    const int steps[3]={1,w,plane},bits[3]={1,2,4};
    const Vec axes[3]={{1,0,0},{0,1,0},{0,0,1}};
    std::vector<uint32_t> indices(plane*2,UINT32_MAX);
    const auto cell=[&](int i)->uint32_t& {return indices[i%(2*plane)];};
    int previous=-2;
    int crossingCount=0;
    volume.retry=0;
    for(const auto& span:volume.spans) {
        const int z=span.z,y=span.y;
        if(z!=previous) {
            if(z>previous+1) std::fill(indices.begin(),indices.end(),UINT32_MAX);
            else std::fill_n(indices.begin()+(z%2)*plane,plane,UINT32_MAX);
            previous=z;
        }
        for(int x=span.x;x<span.x+span.length;x++) {
            const int base=volume.index(x,y,z);
            const Voxel *samples[8];
            float field[8];
            if(!volume.voxels[span.offset+x-span.x].observed(views)) continue;
            int inside=0;
            bool observed=true;
            for(int k=0;k<8;k++) {
                const auto& node=volume.at(base+corner[k]);
                samples[k]=&node;
                if(!node.observed(views)) {observed=false;break;}
                field[k]=node.field(pass);
                if(field[k]<0) inside|=1<<k;
            }
            if(!observed || !inside || inside==255) continue;
            crossingCount++;
            if(mesh->vertices.size()>=410000 || mesh->indices.size()>2900000) continue;
            Vec sum{},rgb{};
            int crossings=0;
            for(int a=0;a<3;a++) for(int i=0;i<8;i++) {
                if(i&bits[a]) continue;
                const int j=i|bits[a];
                const Voxel& p=*samples[i],&q=*samples[j];
                if((field[i]<0)==(field[j]<0)) continue;
                const float t=field[i]/(field[i]-field[j]);
                const Vec start{float(i&1),float((i>>1)&1),float((i>>2)&1)};
                sum=sum+start+axes[a]*t;
                rgb=rgb+p.color()*(1-t)+q.color()*t;
                crossings++;
            }
            const Vec p=volume.position(x,y,z)+sum*(volume.pitch/crossings);
            const float pad=volume.pitch*0.52f;
            if(p.x<volume.lo.x-pad || p.y<volume.lo.y-pad || p.z<volume.lo.z-pad ||
               p.x>volume.hi.x+pad || p.y>volume.hi.y+pad || p.z>volume.hi.z+pad) continue;
            const Vec c=rgb*(1.f/(255*crossings));
            const auto id=uint32_t(mesh->vertices.size());
            cell(base)=id;
            mesh->vertices.push_back({p.x,p.y,p.z,0,0,0,std::clamp(c.x,0.f,1.f),
                                      std::clamp(c.y,0.f,1.f),std::clamp(c.z,0.f,1.f),1});
            for(int a=0;a<3;a++) {
                if(((inside>>bits[a])&1)==(inside&1)) continue;
                const int u=steps[(a+1)%3],v=steps[(a+2)%3];
                const auto b=cell(base-u),c0=cell(base-u-v),d0=cell(base-v);
                if(b!=UINT32_MAX && c0!=UINT32_MAX && d0!=UINT32_MAX) mesh->quad(id,b,c0,d0,!(inside&1));
            }
        }
    }
    if(mesh->vertices.size()>=410000 || mesh->indices.size()>2900000) {
        // Surface area scales approximately with the inverse squared pitch.
        // Leave headroom for extra coverage after filling gaps at this pitch.
        volume.retry=volume.pitch*std::max(1.08f,std::sqrt(float(crossingCount)/342000.f));
        return {};
    }
    if(mesh->indices.empty()) return {};
    for(auto& v:mesh->vertices) {
        const float norm=std::sqrt(v.nx*v.nx+v.ny*v.ny+v.nz*v.nz);
        if(norm>1.e-12f) {v.nx/=norm;v.ny/=norm;v.nz/=norm;}
        else {v.nx=0;v.ny=1;v.nz=0;}
    }
    auto *result=mesh.release();
    return {result->vertices.data(),result->indices.data(),int32_t(result->vertices.size()),
            int32_t(result->indices.size()),volume.pitch,result};
}
}

void *rsBeginFusion(const float *xyz,int32_t n,float spacing) {
    if(!xyz || n<3 || n>750000 || !(spacing>=0.00001f && spacing<=10)) return nullptr;
    try {
        auto volume=std::make_unique<Volume>();
        if(!volume->prepare(xyz,n,spacing)) return nullptr;
        return volume.release();
    } catch(...) {return nullptr;}
}
void *rsBeginFineFusion(const float *xyz,int32_t n,float spacing,int32_t level) {
    if(!xyz || n<3 || n>750000 || !(spacing>=.00001f && spacing<=10) || level<1 || level>2) return nullptr;
    try {
        auto volume=std::make_unique<Volume>();
        if(!volume->prepare(xyz,n,spacing,level)) return nullptr;
        return volume.release();
    } catch(...) {return nullptr;}
}
int32_t rsUseNormalDistance(void *owner) {
    if(!owner)return 0;
    auto& volume=*static_cast<Volume*>(owner);
    if(volume.started)return 0;
    volume.normalDistance=true;
    return 1;
}
float rsRecommendedPitch(const void *owner) {
    return owner ? static_cast<const Volume*>(owner)->retry:0;
}
void rsFreeFusion(void *owner) {delete static_cast<Volume*>(owner);}

int32_t rsIntegrate(void *owner,const uint8_t *rgbd,int32_t count,int32_t width,int32_t height,
                    const float *k,const float *m,float scale,int32_t useMask) {
    using namespace surface;
    if(!owner || !rgbd || !k || !m || width<8 || width>2048 || height<8 || height>2048 ||
       width*height>1500000 || count!=width*height*8 || !(scale>=0.01f && scale<=100.f) ||
       !(k[0]>0 && k[0]<=12 && k[1]>0 && k[1]<=12 &&
         k[2]>=0 && k[2]<=1 && k[3]>=0 && k[3]<=1)) return -1;
    auto& volume=*static_cast<Volume*>(owner);
    if(volume.confirmed)return -1;
    volume.started=true;
    const Image image{rgbd,width,height,{m[0],m[1],m[2]},{m[4],m[5],m[6]},{m[8],m[9],m[10]},
                      {m[12]*scale,m[13]*scale,m[14]*scale},scale,k[0]*width,k[1]*height,
                      k[2]*width,k[3]*height,useMask!=0,volume.normalDistance};
    try {
        const auto workers=std::clamp(int(std::thread::hardware_concurrency()),1,6);
        std::atomic<int> total{0};
        const Vec step=Vec{image.right.x,image.up.x,-image.back.x}*volume.pitch;
        auto work=[&](int lane) {
            int updated=0;
            for(size_t i=lane;i<volume.spans.size();i+=workers) {
                const auto& span=volume.spans[i];
                const Vec v=volume.position(span.x,span.y,span.z)-image.eye;
                const Vec base{image.right.dot(v),image.up.dot(v),-image.back.dot(v)};
                for(int x=0;x<span.length;x++)
                    if(image.integrate(base+step*float(x),volume.pitch,volume.voxels[span.offset+x])) updated++;
            }
            total.fetch_add(updated,std::memory_order_relaxed);
        };
        std::vector<std::thread> threads;
        threads.reserve(workers-1);
        try {
            for(int i=1;i<workers;i++) threads.emplace_back(work,i);
        } catch(...) {
            for(auto& t:threads) t.join();
            throw;
        }
        work(0);
        for(auto& t:threads) t.join();
        if(total.load()>0)volume.frames++;
        return total.load();
    } catch(...) {return -1;}
}

// A pan can leave a well-observed wall in the live map with just one
// archived RGB-D frame. Require agreement with distinct nearby surfels,
// including a grade-3 observation (at least three live frames). Do not
// change any depth value, colour or view count. No depth means no face.
int32_t rsConfirmDepth(void *owner,const float *xyz,const uint32_t *normals,
                       int32_t count,float spacing,float scale) {
    using namespace surface;
    if(!owner || !xyz || !normals || count<3 || count>750000 ||
       !(spacing>=.00001f && spacing<=10.f && scale>=.01f && scale<=100.f))return -1;
    auto& volume=*static_cast<Volume*>(owner);
    if(!volume.normalDistance || volume.frames<2 || volume.confirmed)return -1;
    for(int i=0;i<3*count;i++)if(!(std::abs(xyz[i])<10000))return -1;
    volume.confirmed=true;
    const float h=volume.pitch,truncation=std::max(2.6f*h,0.008f*scale);
    const float gate=std::max(.0025f*scale,std::min(.55f*h,.011f*scale));
    const float radius=std::clamp(spacing*1.52f,1.7f*h,3.8f*h);
    const float r2=radius*radius,tiny=.03f*std::min(h*h,spacing*spacing);
    const int reach=std::min(5,int(std::ceil(radius/h)));
    int added=0;
    for(int i=0;i<count;i++) {
        const auto code=normals[i],grade=code>>24;
        if(grade!=2 && grade!=3)continue;
        auto component=[&](int shift) {return float(int8_t(code>>shift))/127.f;};
        Vec n{component(0),component(8),component(16)};
        const float sq=n.sq();
        if(!(sq>.96f && sq<1.04f))continue;
        n=n*(1.f/std::sqrt(sq));
        const Vec p{xyz[3*i],xyz[3*i+1],xyz[3*i+2]};
        const Vec c=(p-volume.origin)*(1/h);
        if(!(c.x>=0 && c.x<volume.w && c.y>=0 && c.y<volume.h && c.z>=0 && c.z<volume.d))continue;
        const int ax=int(std::round(c.x)),ay=int(std::round(c.y)),az=int(std::round(c.z));
        for(int z=std::max(0,az-reach);z<=std::min(az+reach,volume.d-1);z++)
        for(int y=std::max(0,ay-reach);y<=std::min(ay+reach,volume.h-1);y++)
        for(int x=std::max(0,ax-reach);x<=std::min(ax+reach,volume.w-1);x++) {
            auto* v=volume.active(volume.index(x,y,z));
            if(!v || v->views!=1 || v->observed(2))continue;
            const Vec d=volume.position(x,y,z)-p;
            const float distance=d.dot(n);
            if(std::abs(distance)>1.85f*h ||
               std::abs(distance-v->distance*truncation)>gate)continue;
            const Vec t=d-n*distance;
            if(t.sq()>r2 || t.sq()<tiny)continue;
            // The point's plane must also agree with the orientation of
            // the measured field. Near a corner a perpendicular plane
            // could otherwise pass the distance test along a shared edge.
            // Active voxels have at least two cells of padding on all sides.
            const int id=volume.index(x,y,z);
            auto slope=[&](int step) {
                const auto &a=volume.at(id-step),&b=volume.at(id+step);
                if(a.views && b.views)return .5f*(b.distance-a.distance);
                if(a.views)return v->distance-a.distance;
                if(b.views)return b.distance-v->distance;
                return 0.f;
            };
            const Vec gradient=Vec{slope(1),slope(volume.w),slope(volume.plane)}*(truncation/h);
            const float dot=gradient.dot(n);
            if(dot<.46f || dot>1.65f || dot*dot<.76f*gradient.sq())continue;
            int side=std::abs(t.y)>std::abs(t.x)?1:0;
            if(std::abs(t.z)>std::max(std::abs(t.x),std::abs(t.y)))side=2;
            const float sign=side==0?t.x:side==1?t.y:t.z;
            v->enabled|=uint8_t(1u<<(2+2*side+(sign>0)));
            if(grade==3)v->enabled|=2;
            if(v->observed(2))added++;
        }
    }
    return added;
}

RSSurface rsExtractFusion(void *owner,int32_t minimumViews) {
    if(!owner || minimumViews<1 || minimumViews>10000) return {};
    try {return extract(*static_cast<Volume*>(owner),minimumViews);}
    catch(...) {return {};}
}
