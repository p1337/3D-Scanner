#include "Refinement.h"
#include "DepthGeometry.hpp"
#include <array>
#include <limits>
#include <memory>
#include <unordered_map>

namespace {
using namespace rsdepth;
constexpr int pointLimit=750000;
constexpr float maxDistance=5;
constexpr float deg=0.01745329252f;
inline float length(V v) { return std::sqrt(v.sq()); }
inline V unit(V v) { return v*(1/std::sqrt(std::max(1.e-16f,v.sq()))); }
inline float sq(float a) { return a*a; }
inline bool bounded(V p) {
    return std::abs(p.x)<10000 && std::abs(p.y)<10000 && std::abs(p.z)<10000;
}
inline uint32_t pack(V n,int grade) {
    auto part=[](float v) {return uint32_t(int(std::round(v*127)))&255u;};
    return part(n.x)|(part(n.y)<<8)|(part(n.z)<<16)|(uint32_t(grade)<<24);
}
inline uint32_t mixRGB(uint32_t old,uint32_t now,float t) {
    uint32_t out=0;
    for(int i=0;i<24;i+=8) {
        const float a=(old>>i)&255,b=(now>>i)&255;
        out|=uint32_t(a+(b-a)*t+0.5f)<<i;
    }
    return out;
}
struct Cell {
    int x,y,z;
    Cell(V p,float inv): x(int(std::floor(p.x*inv))), y(int(std::floor(p.y*inv))), z(int(std::floor(p.z*inv))) {}
    Cell(int x,int y,int z):x(x),y(y),z(z){}
    bool operator==(const Cell& other) const {return x==other.x && y==other.y && z==other.z;}
};
struct Hash {
    size_t operator()(const Cell& k) const {
        uint32_t v=uint32_t(k.x)*73856093u ^ uint32_t(k.y)*19349663u ^ uint32_t(k.z)*83492791u;
        return v^(v>>16);
    }
};
struct Sample {V p;uint32_t rgb;};
static_assert(sizeof(Sample)==16 && sizeof(RSMapPoint)==20,"Unexpected scan buffer layout");
struct Surfel {
    V p,n;
    float range,weight,quality;
    uint32_t rgb,stamp;
    uint8_t seen,bad;
    bool surface,color;
    float disagreement,mean;
    int grade() const {
        if(range>3.1f || !surface) return 1;
        return seen>=3 && range<=2.6f && quality>=0.105f ? 3:2;
    }
};

// Retain the organized image, including holes. Never infer a surface across
// a missing measurement, a sharp depth step or the edge of a subject mask.
struct Obs {
    V p,n;
    float range=0,quality=0;
    uint32_t rgb=0;
    bool surface=false;
    int ref=-1;
    float separation=0;
};
struct Raster {
    int w,h;
    float fx,fy,cx,cy,scale;
    std::vector<Obs> data;
    void reset(const Frame& f,int step,float s) {
        w=(f.width+step-1)/step; h=(f.height+step-1)/step;
        fx=f.fx/step;fy=f.fy/step;cx=f.cx/step+0.5f;cy=f.cy/step+0.5f;
        scale=s;
        data.assign(size_t(w)*h,Obs{});
    }
    int project(V p) const {
        if(p.z>=-0.1f*scale) return -1;
        const float iz=-1/p.z;
        const float x=fx*p.x*iz+cx,y=cy-fy*p.y*iz;
        if(!(x>=0 && y>=0 && x<w && y<h)) return -1;
        return int(y)*w+int(x);
    }
    void prepare() {
        const int radius=std::clamp(w/90,1,5);
        for(int y=0;y<h;y++) for(int x=0;x<w;x++) {
            const int i=y*w+x;
            auto& o=data[i];
            if(o.range==0) continue;
            const V ray=o.p*(-1/(o.range*scale));
            // A longer baseline reduces the angular noise of far measurements.
            // If that fails, fall back to a strictly local five-pixel stencil.
            for(int r=radius;r>0;r=r>1?1:0) {
                if(x<r || x+r>=w || y<r || y+r>=h) continue;
                V a=data[i+r].p,b=data[i-r].p,c=data[i+r*w].p,d=data[i-r*w].p;
                const float jump=std::max({std::abs(a.z-o.p.z),std::abs(b.z-o.p.z),
                                             std::abs(c.z-o.p.z),std::abs(d.z-o.p.z)});
                const float gate=scale*std::min(0.18f,(0.009f+0.017f*o.range)*(1+0.5f*r));
                if(jump>gate) continue;
                V n=(d-c).cross(a-b);
                if(n.sq()<=1.e-16f) continue;
                n=unit(n);
                if(n.dot(ray)<0) n=n*(-1);
                const float incidence=n.dot(ray);
                if(incidence<0.20f) continue;
                o.n=n;
                o.surface=true;
                o.quality*=0.22f+0.78f*incidence*incidence;
                break;
            }
            if(!o.surface) {o.n=ray;o.quality*=0.22f;}
        }
    }
};

// Robust, damped, local point-to-plane ICP. The regularizer is relative to
// support so that a single plane can only correct observable directions. A
// trial must also improve the ORIGINAL correspondences, not just lose outliers.
struct Pair {V p,n;float d,weight;};
struct Fit {
    std::vector<Pair> pairs;
    int possible=0;
    uint64_t tiles=0;
    double m[6][7]{},weight=0,sum=0;
    void add(V p,V n,float d,float q,int tile) {
        const float w=q*std::min(1.0f,0.011f/(std::abs(d)+1.e-8f));
        V turn=p.cross(n);
        double j[6]={turn.x,turn.y,turn.z,n.x,n.y,n.z};
        for(int i=0;i<6;i++) {
            const double a=w*j[i];
            for(int k=i;k<6;k++) m[i][k]+=a*j[k];
            m[i][6]-=a*d;
        }
        pairs.push_back({p,n,d,w});
        tiles|=uint64_t(1)<<tile;
        weight+=w;sum+=w*d*d;
    }
    bool supported() const {
        return pairs.size()>=80 && double(pairs.size())>0.42*possible && weight>2 &&
            __builtin_popcountll(tiles)>=9;
    }
    float residual() const { return float(std::sqrt(sum/std::max(1.e-10,weight))); }
    bool solve(V& rotation,V& translation) {
        for(int i=0;i<6;i++) {
            for(int j=0;j<i;j++) m[i][j]=m[j][i];
            // ARKit/IMU is an independent orientation prior. Avoid unconstrained
            // translation along a wall, even in the presence of noisy normals.
            m[i][i]+=weight*(i<3?0.032:0.012);
        }
        for(int i=0;i<6;i++) {
            const double divisor=m[i][i];
            if(!(divisor>1.e-12)) return false;
            for(int j=i;j<7;j++) m[i][j]/=divisor;
            for(int k=0;k<6;k++) if(k!=i) {
                const double a=m[k][i];
                for(int j=i;j<7;j++)m[k][j]-=a*m[i][j];
            }
        }
        rotation={float(m[0][6]),float(m[1][6]),float(m[2][6])};
        translation={float(m[3][6]),float(m[4][6]),float(m[5][6])};
        return translation.sq()<sq(0.08f) && rotation.sq()<sq(2.4f*deg);
    }
    float cost(const Pose& initial,const Pose& trial,float scale) const {
        double next=0;
        for(auto& q:pairs) {
            const V shifted=initial.local(trial.apply(q.p*scale))*(1/scale);
            const float d=q.d+q.n.dot(shifted-q.p);
            next+=q.weight*d*d;
        }
        return float(std::sqrt(next/std::max(1.e-10,weight)));
    }
};

// A single lilac hue family. The fresh sample's distinct alpha identifies
// the measured grade. History carries that grade separately from the tint.
constexpr uint8_t roughA=83, mappedA=119, stableA=123;
const V roughRGB{212,199,227},mappedRGB{181,153,235},stableRGB{140,105,217};
// Display-only temporal filter. Sampling the last screen at the same pixel
// causes trails on pans. Instead reproject each measured point into the
// previous camera and accept history only when both depths agree. Never
// generate alpha for invalid or masked pixels, even for one frame.
struct ColourHistory {
    struct Pixel {
        float z,confirmedAge;
        V normal;
        std::array<uint8_t,4> rgba;
        bool rough;
    };
    int width=0,height=0,mode=-1;
    float fx=0,fy=0,cx=0,cy=0;
    double last=0;
    std::array<float,16> previous{};
    std::vector<Pixel> front,back;

    int apply(const Raster& raster,const Pose& pose,int style,double time,uint8_t *rgba) {
        const double dt=time-last;
        const Pose old(previous.data());
        const bool available=dt>0 && dt<=0.24 && mode==style &&
            front.size()==size_t(width)*height && old.rigid() &&
            old.c.dot(pose.c)>0.88f && (old.t-pose.t).sq()<0.25f;
        const float amount=available ? std::min(.82f,float(std::exp(-dt/(style==0 ? .19:.145)))):0.f;
        back.resize(raster.data.size());
        int mixed=0;
        // A rigid change of camera needs one basis per frame.
        const V a=old.inverseRotate(pose.a),b=old.inverseRotate(pose.b),c=old.inverseRotate(pose.c);
        const V shift=old.local(pose.t);
        for(size_t i=0;i<raster.data.size();i++) {
            const Obs& sample=raster.data[i];
            uint8_t* dst=rgba+i*4;
            if(!dst[3] || sample.range<=0){back[i]=Pixel{};continue;}
            // Classify the fresh quality before blending. A blended frame
            // can never renew itself, only a new confirmed return can.
            const bool stable=style==0 && dst[3]==stableA;
            const bool mapped=style==0 && dst[3]==mappedA;
            const bool rough=style==0 && dst[3]==roughA;
            float age=stable ? 0.f:1.f;
            if(available) {
                const V q=sample.p;
                const V p=a*q.x+b*q.y+c*q.z+shift;
                if(p.z<-.08f) {
                    const float u=fx*p.x/(-p.z)+cx-.5f;
                    const float v=cy-fy*p.y/(-p.z)-.5f;
                    if(u>=0 && v>=0 && u<width-1 && v<height-1) {
                        const int x=int(u),y=int(v),j=y*width+x;
                        const float du=u-x,dv=v-y;
                        const float tolerance=std::min(.062f,.009f+.012f*(-p.z));
                        const V n=sample.n;
                        const V direction=a*n.x+b*n.y+c*n.z;
                        std::array<float,4> sum{};
                        float weight=0,confirmed=0,totalAge=0;
                        auto consider=[&](int k,float w) {
                            const Pixel& s=front[k];
                            if(w<=0 || !s.rgba[3] || std::abs(s.z-p.z)>tolerance ||
                               s.normal.dot(direction)<.60f)return;
                            if(rough!=s.rough)return;
                            if(mapped && s.confirmedAge<.42f && std::abs(s.z-p.z)<tolerance*.74f) {
                                confirmed+=w;
                                totalAge+=w*s.confirmedAge;
                            }
                            weight+=w;
                            for(int l=0;l<4;l++)sum[l]+=w*s.rgba[l];
                        };
                        consider(j,(1-du)*(1-dv));
                        consider(j+1,du*(1-dv));
                        consider(j+width,(1-du)*dv);
                        consider(j+width+1,du*dv);
                        if(weight>=0.48f) {
                            // Motion across a silhouette should converge faster
                            // than noise on a flat, repeatedly observed wall.
                            // A neighbouring voxel may still be unconfirmed on
                            // an already confirmed wall. Suppress brief
                            // downgrades only at the same measured surface.
                            if(mapped && confirmed>=.68f) {
                                age=totalAge/confirmed+float(dt);
                                const float keep=std::clamp((.42f-age)/.17f,0.f,1.f);
                                const float brightness=dst[2]/mappedRGB.z;
                                const float target[3]={stableRGB.x,stableRGB.y,stableRGB.z};
                                dst[3]=uint8_t(dst[3]*(1-keep)+stableA*keep+.5f);
                                for(int l=0;l<3;l++)dst[l]=uint8_t(dst[l]*(1-keep)+brightness*target[l]*keep+.5f);
                            }
                            const float mix=amount*weight;
                            for(int l=0;l<4;l++) {
                                const float value=(1-mix)*dst[l]+amount*sum[l];
                                dst[l]=uint8_t(std::clamp(value+.5f,0.f,255.f));
                            }
                            mixed++;
                        }
                    }
                }
            }
            back[i]=Pixel{sample.p.z,age,sample.n,{dst[0],dst[1],dst[2],dst[3]},rough};
        }
        width=raster.w;height=raster.h;
        fx=raster.fx;fy=raster.fy;cx=raster.cx;cy=raster.cy;
        mode=style;last=time;
        pose.store(previous.data());
        front.swap(back);
        return mixed;
    }
};

struct Map {
    float pitch,inverse,range;
    bool adaptive;
    int limit;
    int minimum=1;
    int displayMode=0;
    V center,low,high;
    float radius=0;
    bool box=false;
    std::unordered_map<Cell,int,Hash> index;
    std::vector<Surfel> records;
    std::vector<int> freeList;
    Raster image;
    ColourHistory history;
    uint32_t tick=0;
    Map(float pitch,float range,bool adaptive,int capacity):
        pitch(pitch),inverse(1/pitch),range(range),adaptive(adaptive),limit(capacity) {
        index.reserve(std::min(capacity,65536));records.reserve(std::min(capacity,65536));
    }
    bool accepts(V p) const {
        if(!bounded(p) || (radius>0 && (p-center).sq()>sq(radius))) return false;
        return !box || (p.x>=low.x && p.x<=high.x && p.y>=low.y && p.y<=high.y && p.z>=low.z && p.z<=high.z);
    }
    void raster(const Frame& f,const Pose& pose,float scale,const Sample *samples,int step,
                const uint8_t *pixels=nullptr) {
        image.reset(f,step,scale);
        for(int y=0;y<image.h;y++) for(int x=0;x<image.w;x++) {
            const int i=y*image.w+x,j=(y*f.width+x)*step;
            const int q=f.confidence[j];
            if((samples && !samples[i].rgb) || !q || (q==5?minimum>0:q<minimum)) continue;
            const V local=f.points[j];
            const float r2=local.sq();
            if(!(r2<=range*range && local.z<0)) continue;
            V p=local*scale;
            if(!accepts(pose.apply(p))) continue;
            Obs& o=image.data[i];
            o.p=p;
            o.range=std::sqrt(r2);
            o.quality=(q==5 ? 0.13f : q==1 ? 0.56f:1.0f)/(0.28f+r2);
            if(samples) o.rgb=samples[i].rgb&0xffffff;
            else if(pixels) {
                auto c=pixels+8*j+4;
                o.rgb=uint32_t(c[0])|(uint32_t(c[1])<<8)|(uint32_t(c[2])<<16);
            } else o.rgb=f.gray[j]*0x010101u;
        }
        image.prepare();
    }

    Fit correspond(const Pose& pose,float gate) const {
        Fit eq;
        const float inv=1/image.scale;
        const int step=std::max(1,int(records.size())/21000);
        const int start=int(tick%step);
        eq.pairs.reserve(6000);
        for(int i=start;i<int(records.size());i+=step) {
            const auto& s=records[i];
            // A distant wall must never be the anchor that drags a later,
            // detailed observation back to the less precise far surface.
            if(!s.seen || s.bad || !s.surface || s.range>3.20f || (s.seen<2 && s.range>2.65f)) continue;
            const V v=pose.local(s.p);
            const int j=image.project(v);
            if(j<0)continue;
            const auto& o=image.data[j];
            if(!o.surface || o.range>3.35f || o.range+0.40f<s.range*0.84f) continue;
            const V n=pose.inverseRotate(s.n);
            if(n.dot(o.n)<0.70f) continue;
            eq.possible++;
            const V diff=(o.p-v)*inv;
            if(std::abs(diff.z)>gate*1.6f || diff.sq()>sq(gate*1.8f)) continue;
            // Blend normals to reduce sensitivity to either individual map.
            const V normal=unit(n+o.n);
            const float d=normal.dot(diff);
            if(std::abs(d)>gate) continue;
            float quality=std::min({1.0f,s.quality,o.quality})*(s.seen>1?1.0f:0.66f);
            const int tile=(j%image.w)*8/image.w+8*((j/image.w)*8/image.h);
            eq.add(o.p*inv,normal,d,quality,tile);
        }
        return eq;
    }
    RSMapFit align(Pose& pose) const {
        RSMapFit report{};
        const Pose initial=pose;
        Pose trial=pose;
        Fit first=correspond(initial,0.080f);
        report.pairs=int32_t(first.pairs.size());
        report.overlap=float(report.pairs)/std::max(1,first.possible);
        report.before=report.after=first.residual();
        if(!first.supported() || report.before<0.00135f || report.before>0.063f) return report;
        Fit next;
        Fit* eq=&first;
        for(int iteration=0;iteration<4;iteration++) {
            V a,t;
            if(!eq->solve(a,t)) return report;
            // Apply this increment about the camera, not about the scan origin.
            auto rotate=[a](V v) {
                const float angle=length(a);
                const float u=angle<0.0005f?1.f:std::sin(angle)/angle;
                const float v2=angle<0.0005f?0.5f:(1-std::cos(angle))/(angle*angle);
                V c=a.cross(v);
                return v+c*u+a.cross(c)*v2;
            };
            Pose old=trial;
            trial.a=old.rotate(rotate({1,0,0}));
            trial.b=old.rotate(rotate({0,1,0}));
            trial.c=old.rotate(rotate({0,0,1}));
            trial.t=old.apply(t*image.scale);
            if(!trial.rigid() || (trial.t-initial.t).sq()>sq(0.065f*image.scale))return report;
            if(t.sq()<sq(0.00030f) && a.sq()<sq(0.00028f)) break;
            next=correspond(trial,iteration==0 ? 0.052f:0.036f);
            if(!next.supported() || next.pairs.size()*10<first.pairs.size()*7) return report;
            eq=&next;
        }
        const float cost=first.cost(initial,trial,image.scale);
        const float shift=length(trial.t-initial.t)/image.scale;
        const float turn=0.5f*length(initial.a.cross(trial.a)+initial.b.cross(trial.b)+initial.c.cross(trial.c));
        if(turn>1.65f*deg || (shift<0.00085f && turn<0.0007f) ||
           !(cost<report.before*0.84f && report.before-cost>0.00060f && cost<0.018f)) return report;
        report.shift=shift;report.turn=turn;report.after=cost;report.applied=1;
        pose=trial;
        return report;
    }

    void coarsen() {
        pitch=std::min(0.08f,pitch*2);
        inverse=1/pitch;
        index.clear();freeList.clear();
        int n=0;
        for(const auto& item:records) {
            if(!item.seen) continue;
            const auto result=index.emplace(Cell(item.p,inverse),n);
            if(result.second) records[n++]=item;
            else {
                auto& s=records[result.first->second];
                if(s.quality<item.quality || (s.quality==item.quality && s.seen<item.seen))s=item;
            }
        }
        records.resize(n);
    }
    void retire(int i,RSMapStats& stats) {
        auto& s=records[i];
        index.erase(Cell(s.p,inverse));
        s.seen=0;freeList.push_back(i);stats.retired++;
    }
    // Project every old sample (not only the nearest z-buffer hit) into
    // valid, smooth, co-visible depth. This removes old layers on both sides
    // of a newly measured wall. A foreground object may hide a real wall:
    // behind it we discard only the old, less certain, almost parallel skin.
    void checkHistory(const Pose& pose,RSMapStats& stats) {
        const float inv=1/image.scale;
        for(int i=0;i<int(records.size());i++) {
            auto& s=records[i];
            if(!s.seen)continue;
            const V v=pose.local(s.p);
            const int j=image.project(v);
            if(j<0)continue;
            auto& o=image.data[j];
            if(!o.surface)continue;
            const V n=pose.inverseRotate(s.n);
            const float cosine=n.dot(o.n);
            if(cosine<0.44f)continue;
            const V delta=(v-o.p)*inv;
            const float difference=o.n.dot(delta);
            const float magnitude=std::abs(difference);
            const bool better=o.range+0.12f<s.range*0.84f && o.quality>s.quality*1.14f;
            const bool worse=o.range>s.range*1.20f+0.12f || o.quality<s.quality*0.36f;
            const float skin=0.010f+0.0078f*sq(s.range);
            const float tolerance=0.0030f+0.00155f*sq(o.range);
            // At a silhouette a new occluder is more likely than a false
            // wall. Free space admits a wider error than occluded space.
            const bool front=difference>0 && delta.z>0 &&
                (better || (!worse && (s.seen<=2 || o.quality>=0.65f*s.quality)));
            const bool behind=difference<0 && delta.z<0 && cosine>0.76f && better &&
                magnitude<skin && -delta.z<skin*1.42f;
            const float eraseAt=better ? tolerance : std::max(0.014f,tolerance*2.7f);
            if((front || behind) && magnitude>eraseAt) {
                // A single bad depth sample can never delete a point. Demand
                // repeated discrepancies with matching direction and size.
                if(!s.bad || difference*s.disagreement<0 ||
                   std::abs(difference-s.disagreement)>std::max(0.018f,0.22f*magnitude)) {
                    s.disagreement=difference;s.bad=1;
                } else {
                    s.bad++;
                    s.disagreement+=(difference-s.disagreement)*0.35f;
                }
                const int votes=better ? (s.seen>6 ? 3:2) : (s.seen>4 ? 5:3);
                if(s.bad>=votes) retire(i,stats);
                continue;
            }
            if(magnitude<=eraseAt) s.bad=0;
            // Keep the most precise local reference in this pixel, including
            // near geometry seen from farther away on a later pass.
            const float band=std::min(0.17f,0.008f+0.0065f*sq(std::max(o.range,s.range)));
            if(!s.surface || cosine<0.78f || magnitude>band || std::abs(delta.z)>1.65f*band) continue;
            if(o.ref<0 || (s.quality/(0.008f+magnitude)>
                            records[o.ref].quality/(0.008f+std::abs(o.separation)))) {
                o.ref=i; o.separation=difference;
            }
        }
    }

    // Conserve independent measurements. Repeating the same LiDAR pixel in
    // a voxel within ONE frame cannot create fake confidence or overwhelm a
    // later, closer observation. Never paint grayscale over real RGB.
    void update(Surfel& s,const Obs& o,V p,V n,bool color,RSMapStats& stats) {
        if(s.stamp==tick)return;
        if(!s.surface && o.surface && o.quality>s.quality) {
            s.n=n;s.surface=true;
        }
        const float dot=n.dot(s.n);
        if(dot<0.4f && s.quality>o.quality*0.7f)return;
        const bool closer=o.quality>s.quality*1.6f || o.range<s.range*0.72f;
        const bool poorer=o.range>s.range*1.28f+0.08f || o.quality<s.quality*0.36f;
        const float prior=closer ? 0.12f*o.quality : std::min(s.weight,s.quality*6);
        const float blend=o.quality/(prior+o.quality);
        if(!poorer) {
            if(closer || dot<0.8f) {
                s.p=p;s.n=n;s.surface=o.surface;s.mean=0;
            } else if(s.surface && o.surface) {
                // Track a robust depth average but retain the actual measured
                // point closest to it. Moving a voxel centre blindly along a
                // fitted normal rounds corners and creates off-surface points.
                const float d=s.n.dot(p-s.p);
                s.mean+=(d-s.mean)*blend;
                if(std::abs(d-s.mean)<std::abs(s.mean)) {
                    s.p=p;s.mean-=d;
                }
                s.n=unit(s.n*(1-blend)+n*blend);
            }
            s.range=std::min(s.range,o.range);
            s.weight=prior+o.quality;s.quality=std::max(s.quality,o.quality);
            s.bad=0;
        }
        if(color && !s.color) {s.rgb=o.rgb;s.color=true;}
        else if(!poorer && color==s.color) s.rgb=closer?o.rgb:mixRGB(s.rgb,o.rgb,blend);
        s.stamp=tick;
        if(s.seen<255)s.seen++;
        stats.updated++;
    }
    void paint(uint8_t *dst,const Obs& o,int grade) const {
        // Preserve the camera image through the unmeasured part of the frame.
        // RGB here is display-only, entirely independent of the stored point.
        const V n=o.n;
        const float illumination=std::clamp(0.58f+n.dot({-0.44f,0.33f,0.835f})*0.52f,0.39f,1.08f);
        V color;
        if(displayMode==1) {
            // Metric distance stays comparable on subsequent passes. Moving
            // towards a subject gradually reveals the light end.
            float t=std::clamp((o.range-0.22f)/std::max(0.16f,range-0.22f),0.f,1.f);
            const V palette[]={{240,227,252},{199,178,237},{163,122,214},{119,83,180},{82,54,130}};
            float u=(t*0.55f+std::sqrt(t)*0.45f)*4;
            int k=std::min(3,int(u));
            color=palette[k]+(palette[k+1]-palette[k])*(u-k);
            dst[3]=o.surface ? (grade==3 ? 174:153):98;
        } else if(displayMode==2) {
            // Cool lilac on the unlit side, pearlescent mauve on the lit side.
            const float light=std::clamp(.5f+.34f*n.y-.38f*n.x,0.f,1.f);
            color={163+79*light,133+103*light,192+61*light};
            dst[3]=o.surface ? 173:65;
        } else {
            if(grade==1) {color=roughRGB;dst[3]=roughA;}
            else if(grade==2) {color=mappedRGB;dst[3]=mappedA;}
            else {color=stableRGB;dst[3]=stableA;}
        }
        // Modulate colour rather than alpha so the colour/camera balance
        // does not change as the phone sweeps across a wall.
        const auto lit=[&](float x) {return uint8_t(std::clamp(x*illumination+0.5f,0.f,255.f));};
        dst[0]=lit(color.x);dst[1]=lit(color.y);dst[2]=lit(color.z);
    }
    int inspect(const Pose& pose,uint8_t *rgba) const {
        // During pause, cast the already integrated samples onto the current
        // depth map. A foreground occluder, hole or turned back never lights up.
        // Weight only co-visible pixels, not the rectangular sample footprint.
        std::vector<uint8_t> grades(image.data.size(),0);
        const int w=image.w,h=image.h;
        for(const auto& s:records) {
            if(!s.seen || s.bad) continue;
            const V p=pose.local(s.p);
            const int j=image.project(p);
            if(j<0)continue;
            const V n=pose.inverseRotate(s.n);
            if(n.dot(p)>=-0.012f)continue;
            const int cx=j%w,cy=j/w;
            const int radius=std::clamp(int(0.5f+0.55f*pitch*image.fx/(-p.z)),0,3);
            int grade=s.grade();
            for(int y=std::max(0,cy-radius);y<=std::min(h-1,cy+radius);y++)
            for(int x=std::max(0,cx-radius);x<=std::min(w-1,cx+radius);x++) {
                int i=y*w+x;
                const auto& o=image.data[i];
                if(grades[i]>=grade || !o.range || (o.surface && n.dot(o.n)<0.48f)) continue;
                float band=std::min(0.075f,0.010f+0.0040f*sq(o.range));
                V delta=p-o.p;
                if(std::abs(delta.z)>band+pitch || std::abs(n.dot(delta))>band)continue;
                grades[i]=uint8_t(grade);
            }
        }
        int used=0;
        for(int i=0;i<int(grades.size());i++) if(grades[i]) {paint(rgba+4*i,image.data[i],grades[i]);used++;}
        return used;
    }
    RSMapStats integrate(const Pose& pose,bool color,uint8_t *rgba) {
        RSMapStats stats{};
        tick++;
        const int room=std::min(limit/3,std::max(limit/10,std::min(200000,int(image.data.size()))));
        while(adaptive && int(index.size())>=limit-room && pitch<0.0799f) coarsen();
        checkHistory(pose,stats);
        for(int j=0;j<int(image.data.size());j++) {
            const Obs& o=image.data[j];
            if(!o.range)continue;
            V p=pose.apply(o.p),n=pose.rotate(o.n);
            int k=-1;
            if(o.ref>=0) {
                const auto& ref=records[o.ref];
                const bool farther=o.range>ref.range*1.18f+0.12f || o.quality<ref.quality*0.40f;
                const float gap=std::abs(o.separation);
                // A long-range return from the same viewed patch must not
                // reintroduce a layer we just removed in a near pass.
                if(farther && gap>0.0020f) k=o.ref;
                else if(gap>0.0006f && o.range+0.12f>=ref.range &&
                        gap<0.0030f+0.0016f*sq(o.range) && ref.n.dot(n)>0.96f) {
                    // Ignore a second nearly coincident layer across a voxel
                    // boundary. Do not lose independent lateral samples.
                    const V delta=p-ref.p;
                    const float lateral=delta.sq()-sq(delta.dot(n));
                    if(lateral<sq(0.35f*pitch) && !(Cell(p,inverse)==Cell(ref.p,inverse)))k=o.ref;
                }
            }
            if(k<0) {
                Cell key(p,inverse);
                auto it=index.find(key);
                if(it!=index.end()) k=it->second;
                else if(int(index.size())<limit) {
                    Surfel s{p,n,o.range,o.quality,o.quality,o.rgb,tick,1,0,o.surface,color,0,0};
                    if(freeList.empty()) {k=int(records.size());records.push_back(s);}
                    else { k=freeList.back();freeList.pop_back();records[k]=s; }
                    index.emplace(key,k);
                    stats.added++;
                } else { stats.full=1; continue; }
                if(records[k].stamp!=tick) update(records[k],o,p,n,color,stats);
            }
            const auto& saved=records[k];
            int grade=saved.grade();
            // The mapping pass projected the most precise matching observation
            // into this pixel. Preserve its quality when approaching at a new
            // angle, even if the current return fell into an adjacent voxel.
            if(o.ref>=0 && std::abs(o.separation)<0.009f+0.002f*sq(o.range)) {
                const auto& old=records[o.ref];
                if(old.seen && !old.bad) grade=std::max(grade,old.grade());
            }
            stats.used++;
            if(grade==3)stats.confirmed++;
            if(rgba) paint(rgba+j*4,o,grade);
        }
        stats.count=int32_t(index.size());stats.pitch=pitch;
        return stats;
    }
};
RSMapStats failure() { RSMapStats s{};s.count=-1;return s; }
} // namespace

void *rsMapCreate(float pitch,float range,int32_t adaptive,int32_t capacity) {
    if(!(pitch>=0.002f && pitch<=0.1f && range>=0.3f && range<=maxDistance &&
         capacity>=100 && capacity<=pointLimit)) return nullptr;
    try{return new Map(pitch,range,adaptive!=0,capacity);}catch(...){return nullptr;}
}
void rsMapFree(void *map) { delete static_cast<Map*>(map); }
void rsMapConfidence(void *map,int32_t minimum) {
    if(map && minimum>=0 && minimum<=2)static_cast<Map*>(map)->minimum=minimum;
}
int32_t rsMapClip(void *map,const float *sphere,const float *box) {
    if(!map)return 0;
    Map& m=*static_cast<Map*>(map);
    if(sphere) {
        V p{sphere[0],sphere[1],sphere[2]};
        if(!bounded(p) || !(sphere[3]>0 && sphere[3]<10000))return 0;
        m.center=p;m.radius=sphere[3];
    } else m.radius=0;
    if(box) {
        V a{box[0],box[1],box[2]},b{box[3],box[4],box[5]};
        if(!bounded(a) || !bounded(b) || a.x>b.x || a.y>b.y || a.z>b.z)return 0;
        m.low=a;m.high=b;
    }
    m.box=box!=nullptr;
    m.history.mode=-1;
    return 1;
}
RSMapFit rsMapAlign(void *map,RSDepth depth,const float *pose,float *corrected) {
    if(!map || !pose || !corrected || !depth.owner)return {};
    Map& m=*static_cast<Map*>(map);
    Pose current(pose);
    current.store(corrected);
    if(!current.rigid() || m.index.size()<80)return {};
    try {
        const auto& f=*static_cast<const Frame*>(depth.owner);
        m.raster(f,current,1,nullptr,1);
        auto fit=m.align(current);
        current.store(corrected);
        return fit;
    } catch(...) {return {};}
}
RSMapStats rsMapIntegrate(void *map,RSDepth depth,const float *pose,const void *projected,
                          int32_t count,int32_t step,uint8_t *rgba,int32_t bytes) {
    if(!map || !depth.owner || !pose || step<1 || step>4)return failure();
    Map& m=*static_cast<Map*>(map);
    Pose current(pose);
    const auto& f=*static_cast<const Frame*>(depth.owner);
    const int size=((f.width+step-1)/step)*((f.height+step-1)/step);
    if(!current.rigid() || (projected && count!=size) || (rgba && bytes!=size*4))return failure();
    if(rgba)std::memset(rgba,0,size*4);
    try {
        m.raster(f,current,1,static_cast<const Sample*>(projected),step);
        return m.integrate(current,projected!=nullptr,rgba);
    } catch(...) {return failure();}
}
int32_t rsMapStabilize(void *map,const float *pose,double time,uint8_t *rgba,int32_t bytes) {
    if(!map || !pose || !rgba || bytes<4 || !std::isfinite(time))return -1;
    Map& m=*static_cast<Map*>(map);
    const Pose camera(pose);
    if(!camera.rigid() || size_t(bytes)!=m.image.data.size()*4 || bytes>350000*4)return -1;
    try{return m.history.apply(m.image,camera,m.displayMode,time,rgba);}
    catch(...){m.history.mode=-1;return -1;}
}
void rsMapPaintMode(void *map,int32_t mode) {
    if(map) static_cast<Map*>(map)->displayMode=std::clamp(int(mode),0,2);
}
int32_t rsMapReproject(void *map,RSDepth depth,const float *pose,int32_t step,uint8_t *rgba,int32_t bytes) {
    if(!map || !depth.owner || !pose || step<1 || step>4 || !rgba)return -1;
    auto& m=*static_cast<Map*>(map);
    Pose current(pose);
    const auto& f=*static_cast<const Frame*>(depth.owner);
    int size=((f.width+step-1)/step)*((f.height+step-1)/step);
    if(bytes!=size*4 || !current.rigid()) return -1;
    std::memset(rgba,0,bytes);
    try {
        m.raster(f,current,1,nullptr,step);
        return m.inspect(current,rgba);
    } catch(...) {return -1;}
}
int32_t rsMapTriangles(const void *map,const uint8_t *rgba,int32_t pixels,
                       float *vertices,int32_t floats,uint32_t *indices,int32_t capacity) {
    if(!map || !vertices || !indices || !rgba || pixels<=0 || pixels>1500000 ||
       floats!=pixels*7 || capacity<0) return -1;
    const auto& image=static_cast<const Map*>(map)->image;
    if(pixels!=int(image.data.size())) return -1;
    static const std::array<float,256> linear=[](){
        std::array<float,256> lut{};
        for(int i=0;i<256;i++) {
            float s=i/255.f;
            lut[i]=s<=0.04045f ? s/12.92f:std::pow((s+0.055f)/1.055f,2.4f);
        }
        return lut;
    }();
    for(int i=0;i<pixels;i++) {
        const auto& p=image.data[i].p;
        const auto c=rgba+i*4;
        auto v=vertices+i*7;
        v[0]=p.x;v[1]=p.y;v[2]=p.z;
        v[3]=linear[c[0]];v[4]=linear[c[1]];v[5]=linear[c[2]];v[6]=c[3]/255.f;
    }
    int n=0;
    auto triangle=[&](int a,int b,int c) {
        if(!(rgba[4*a+3] && rgba[4*b+3] && rgba[4*c+3])) return;
        const V u=image.data[a].p,v=image.data[b].p,w=image.data[c].p;
        const float far=std::min({u.z,v.z,w.z}),near=std::max({u.z,v.z,w.z});
        if(near>=-0.04f || near-far>std::min(0.115f,0.012f-0.028f*near)) return;
        if(n+3<=capacity) {
            indices[n]=uint32_t(a);indices[n+1]=uint32_t(b);indices[n+2]=uint32_t(c);
        }
        n+=3;
    };
    int w=image.w;
    for(int y=0;y<image.h-1;y++) for(int x=0;x<w-1;x++) {
        int a=y*w+x,b=a+1,c=a+w,d=c+1;
        if(rgba[a*4+3] && rgba[d*4+3] &&
           (!rgba[b*4+3] || !rgba[c*4+3] ||
            std::abs(image.data[a].p.z-image.data[d].p.z)<
            std::abs(image.data[b].p.z-image.data[c].p.z))) {
            triangle(a,c,d);triangle(a,d,b);
        } else {triangle(a,c,b);triangle(c,d,b);}
    }
    return n<=capacity?n:-1;
}

RSMapStats rsMapReplay(void *map,const uint8_t *pixels,int32_t bytes,int32_t w,int32_t h,
                       const float *k,float scale,const float *pose,float *corrected,int32_t align,int32_t gray) {
    if(!map || !pixels || !pose || !k || !corrected || w<8 || h<8 || w>2048 || h>2048 ||
       w*h>1500000 || bytes!=w*h*8 || !(scale>=0.01f && scale<=100 && k[0]>=0.01f && k[0]<=12 &&
       k[1]>=0.01f && k[1]<=12 && k[2]>=0 && k[2]<=1 && k[3]>=0 && k[3]<=1)) return failure();
    Pose current(pose);
    current.t=current.t*scale;
    if(!current.rigid())return failure();
    Map& m=*static_cast<Map*>(map);
    try {
        Frame f(w,h,k[0],k[1],k[2],k[3]);
        for(int i=0;i<w*h;i++) {
            const auto *c=pixels+8*i;
            float z;
            std::memcpy(&z,c,4);
            if(!(c[7]&3) || c[7]&128 || !(z>=0.2f && z<=m.range))continue;
            V v{(i%w-f.cx)*z/f.fx,(f.cy-i/w)*z/f.fy,-z};
            if(v.sq()>sq(m.range))continue;
            f.points[i]=v; f.confidence[i]=(c[7]&7)==5 ? 5:(c[7]&3);
        }
        m.raster(f,current,scale,nullptr,1,pixels);
        if(align && m.index.size()>=80 && m.align(current).applied)
            m.raster(f,current,scale,nullptr,1,pixels);
        const auto stats=m.integrate(current,gray==0,nullptr);
        current.t=current.t*(1/scale);
        current.store(corrected);
        return stats;
    } catch(...) {return failure();}
}
int32_t rsMapCopy(void *map,RSMapPoint *out,int32_t capacity) {
    if(!map || !out || capacity<=0)return 0;
    const auto& m=*static_cast<Map*>(map);
    const int total=int(m.index.size());
    const int limit=std::min(total,capacity);
    int index=0,count=0;
    uint32_t random=0x638d5a91;
    // Jitter one selection inside every bucket to avoid regular LiDAR stripes.
    auto sample=[&](int i) {
        const int lower=int(int64_t(total)*i/limit),upper=int(int64_t(total)*(i+1)/limit);
        random=1664525u*random+1013904223u;
        return lower+int((random>>8)%uint32_t(upper-lower));
    };
    if(!limit)return 0;
    int next=sample(0);
    for(const auto& s:m.records) if(s.seen) {
        if(index++!=next)continue;
        out[count++]={s.p.x,s.p.y,s.p.z,s.rgb,pack(s.n,s.grade())};
        if(count==limit)break;
        next=limit==total ? count:sample(count);
    }
    return count;
}
int32_t rsMapJournal(void *map,void *out,int32_t bytes) {
    if(!map || !out)return 0;
    const auto& m=*static_cast<Map*>(map);
    if(bytes!=int(m.index.size())*15)return 0;
    auto dst=static_cast<uint8_t*>(out);
    for(const auto& s:m.records) if(s.seen) {
        std::memcpy(dst,&s.p,12);
        std::memcpy(dst+12,&s.rgb,3);
        dst+=15;
    }
    return 1;
}

int32_t rsEstimateFaces(RSMapPoint *points,int32_t count,float pitch,const float *eye) {
    if(!points || count<=0 || count>pointLimit || !(pitch>0 && pitch<=10) || !eye)return 0;
    const V camera{eye[0],eye[1],eye[2]};
    if(!bounded(camera))return 0;
    // A small covariance fit per occupied patch, amortized over many points.
    // In a plane, the largest principal minor gives a stable least-squares
    // normal. Leave isolated points and non-planar patches double-sided.
    struct Patch {V p,n;int count=0;};
    const float inv=1/std::clamp(pitch*3.1f,0.042f,0.32f);
    try {
        std::unordered_map<Cell,Patch,Hash> patches;
        for(int i=0;i<count;i++) {
            const auto& s=points[i];
            V p{s.x,s.y,s.z};
            if(!bounded(p))return 0;
            if((s.view&0xffffff)!=0)continue;
            auto& bin=patches[Cell(p,inv)];
            bin.p=bin.p+p;bin.count++;
        }
        for(auto& e:patches)e.second.p=e.second.p*(1.f/e.second.count);
        for(auto& e:patches) {
            const auto k=e.first;
            const V origin=e.second.p;
            float xx=0,yy=0,zz=0,xy=0,xz=0,yz=0,total=0;
            V mean{};
            for(int z=-1;z<=1;z++)for(int y=-1;y<=1;y++)for(int x=-1;x<=1;x++){
                const auto it=patches.find(Cell(k.x+x,k.y+y,k.z+z));
                if(it==patches.end())continue;
                V q=(it->second.p-origin)*inv;
                mean=mean+q; total++;
                xx+=q.x*q.x;xy+=q.x*q.y;xz+=q.x*q.z;
                yy+=q.y*q.y;yz+=q.y*q.z;zz+=q.z*q.z;
            }
            if(total<4)continue;
            xx-=mean.x*mean.x/total; xy-=mean.x*mean.y/total; xz-=mean.x*mean.z/total;
            yy-=mean.y*mean.y/total; yz-=mean.y*mean.z/total; zz-=mean.z*mean.z/total;
            const V a{xx,xy,xz},b{xy,yy,yz},c{xz,yz,zz};
            V n=b.cross(c);
            if(a.cross(b).sq()>n.sq())n=a.cross(b);
            if(c.cross(a).sq()>n.sq())n=c.cross(a);
            if(n.sq()<0.016f)continue;
            n=unit(n);
            const float variance=n.dot({a.dot(n),b.dot(n),c.dot(n)});
            if(variance>(xx+yy+zz)*0.065f)continue;
            if(n.dot(camera-origin)<0)n=n*(-1);
            e.second.n=n;
        }
        int estimated=0;
        for(int i=0;i<count;i++) {
            auto& s=points[i];
            if(s.view&0xffffff)continue;
            const auto& patch=patches.at(Cell(V{s.x,s.y,s.z},inv));
            if(patch.n.sq()<0.5f)continue;
            s.view=pack(patch.n,0);estimated++;
        }
        return estimated;
    } catch(...) {return 0;}
}
