#include "DepthGeometry.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <memory>
#include <vector>

namespace {
using namespace rsdepth;

struct ProjectedPoint { float x,y,z; uint32_t rgb; };
static_assert(sizeof(ProjectedPoint)==16,"Unexpected Metal output layout");

struct Equations {
    double m[6][7]{};
    int used=0, eligible=0;
    double sum=0, weight=0;
    void add(V p,V n,float d,float w) {
        V turn=p.cross(n);
        const double j[6]={turn.x,turn.y,turn.z,n.x,n.y,n.z};
        for(int i=0;i<6;i++) {
            const double a=w*j[i];
            for(int k=i;k<6;k++) m[i][k]+=a*j[k];
            m[i][6]-=a*d;
        }
        used++; sum+=w*d*d; weight+=w;
    }
    double structure() const {
        // Normal support across all three translation axes is necessary to
        // distinguish motion along a flat wall from a stationary phone.
        const double a=m[3][3],b=m[3][4],c=m[3][5],d=m[4][4],e=m[4][5],f=m[5][5];
        return (a*(d*f-e*e)-b*(b*f-c*e)+c*(b*e-c*d))/(weight*weight*weight+1e-12);
    }
    bool solve(V *rotation,V *shift,V turnPrior,bool inertial) {
        for(int i=0;i<6;i++) {
            for(int j=0;j<i;j++) m[i][j]=m[j][i];
            m[i][i]+=weight*(i<3?0.0002:0.00003);
        }
        if(inertial) {
            const double penalty=0.025*weight;
            for(int i=0;i<3;i++) m[i][i]+=penalty;
            m[0][6]+=penalty*turnPrior.x; m[1][6]+=penalty*turnPrior.y; m[2][6]+=penalty*turnPrior.z;
        }
        for(int i=0;i<6;i++) {
            int best=i;
            for(int j=i+1;j<6;j++) if(std::abs(m[j][i])>std::abs(m[best][i])) best=j;
            if(std::abs(m[best][i])<1e-9) return false;
            if(best!=i) for(int j=i;j<7;j++) std::swap(m[i][j],m[best][j]);
            double divisor=m[i][i];
            for(int j=i;j<7;j++) m[i][j]/=divisor;
            for(int k=0;k<6;k++) if(k!=i) {
                double d=m[k][i];
                for(int j=i;j<7;j++) m[k][j]-=d*m[i][j];
            }
        }
        *rotation={float(m[0][6]),float(m[1][6]),float(m[2][6])};
        *shift={float(m[3][6]),float(m[4][6]),float(m[5][6])};
        return rotation->sq()<0.09f && shift->sq()<0.12f;
    }
};

Equations match(const Frame& ref,const Frame& cur,const Pose& pose,int step,float gate) {
    Equations eq;
    for(int y=step/2;y<cur.height;y+=step) for(int x=step/2;x<cur.width;x+=step) {
        const V v=cur.points[y*cur.width+x];
        if(v.z==0) continue;
        eq.eligible++;
        const V p=pose.apply(v);
        if(p.z>=-0.08f) continue;
        const float iz=-1/p.z;
        const float sx=ref.fx*p.x*iz+ref.cx+0.5f, sy=-ref.fy*p.y*iz+ref.cy+0.5f;
        if(!(sx>=1 && sx<ref.width-1 && sy>=1 && sy<ref.height-1)) continue;
        const int i=int(sy)*ref.width+int(sx);
        const V n=ref.normals[i];
        if(n.sq()<0.5f) continue;
        const V diff=p-ref.points[i];
        const float cutoff=gate+0.008f*std::abs(p.z);
        if(diff.sq()>cutoff*cutoff) continue;
        const float distance=n.dot(diff);
        const float huber=0.15f*gate+0.002f;
        const float weight=std::min(1.0f,huber/(std::abs(distance)+1.e-6f));
        eq.add(p,n,distance,weight);
    }
    return eq;
}
}

RSDepth rsDepth(const float *depth,int32_t zRow,const uint8_t *quality,int32_t qRow,
                int32_t w,int32_t h,float fx,float fy,float cx,float cy) {
    return rsDepthFiltered(depth,zRow,quality,qRow,w,h,fx,fy,cx,cy,1);
}

RSDepth rsDepthFiltered(const float *depth,int32_t zRow,const uint8_t *quality,int32_t qRow,
                        int32_t w,int32_t h,float fx,float fy,float cx,float cy,int32_t minimum) {
    if(minimum<0 || minimum>2) return {};
    if(!depth || w<8 || h<8 || w>2048 || h>2048 || w*h>1500000 ||
       zRow<w*4 || (quality && qRow<w) || !(fx>0 && fy>0 && fx<12 && fy<12 &&
       cx>0 && cx<1 && cy>0 && cy<1)) return {};
    try {
        auto frame=std::make_unique<Frame>(w,h,fx,fy,cx,cy);
        int valid=0;
        for(int y=0;y<h;y++) {
            const auto *row=reinterpret_cast<const uint8_t*>(depth)+size_t(y)*zRow;
            const float ry=(frame->cy-y)/frame->fy;
            for(int x=0;x<w;x++) {
                float z;
                std::memcpy(&z,row+x*4,4);
                if(!(z>=0.2f && z<=5) || (quality && quality[size_t(y)*qRow+x]<minimum)) continue;
                V q{(x-frame->cx)*z/frame->fx,ry*z,-z};
                const float squared=q.sq();
                if(!(squared<=25)) continue;
                frame->points[y*w+x]=q;
                const int qLevel=quality?std::min<int>(quality[size_t(y)*qRow+x],2):3;
                frame->confidence[y*w+x]=qLevel==0?5:qLevel;
                const float range=std::sqrt(squared);
                frame->gray[y*w+x]=uint8_t(std::clamp(275.0f-104.5f*std::log1p(range*1.6f),35.0f,255.0f));
                valid++;
            }
        }
        auto ptr=frame.release();
        return {ptr,ptr->gray.data(),w,h,valid};
    } catch(...) {return {};}
}

void rsFreeDepth(RSDepth d) {delete static_cast<Frame*>(d.owner);}

int32_t rsSupportsTracking(RSDepth image) {
    if(!image.owner || image.count<80)return 0;
    auto& frame=*static_cast<Frame*>(image.owner);
    try {frame.prepare();} catch(...) {return 0;}
    return frame.spatialSupport>=0.00015;
}

int32_t rsShadedDepth(RSDepth image,uint8_t *output,int32_t size) {
    if(!image.owner || !output) return 0;
    const auto& f=*static_cast<const Frame*>(image.owner);
    if(size<0 || size_t(size)!=f.points.size()) return 0;
    std::memcpy(output,f.gray.data(),f.gray.size());
    const int d=std::max(2,f.width/140);
    const V lamp{-0.48f,-0.52f,0.7065f}; // from above left in portrait
    for(int y=d;y<f.height-d;y++) for(int x=d;x<f.width-d;x++) {
        const int i=y*f.width+x;
        const V p=f.points[i];
        if(p.z==0) continue;
        const V a=f.points[i+d],b=f.points[i-d],c=f.points[i+d*f.width],e=f.points[i-d*f.width];
        const float gate=0.018f-p.z*0.058f;
        const float dz=std::max({std::abs(a.z-p.z),std::abs(b.z-p.z),std::abs(c.z-p.z),std::abs(e.z-p.z)});
        // Do not infer the slope across a silhouette or a missing measurement.
        if(dz>gate) continue;
        V normal=(c-e).cross(a-b);
        const float length=std::sqrt(normal.sq());
        if(!(length>1e-8f)) continue;
        normal=normal*((normal.dot(p)<0?1.f:-1.f)/length);
        const float diffuse=std::clamp(normal.dot(lamp),0.f,1.f);
        const float brightness=f.gray[i]*(0.54f+0.65f*diffuse)+5;
        output[i]=uint8_t(std::clamp(brightness,16.f,255.f));
    }
    return 1;
}

int32_t rsFramePixels(RSDepth image,const uint8_t *luma,int32_t yRow,const uint8_t *uv,
                      int32_t uvRow,int32_t width,int32_t height,uint8_t *out,int32_t size) {
    if(!image.owner || !out) return 0;
    const auto& f=*static_cast<const Frame*>(image.owner);
    if(size<0 || size_t(size)!=f.points.size()*8) return 0;
    const bool color=luma && uv;
    if(color && (width<2 || height<2 || width>16384 || height>16384 || width%2 ||
                 height%2 || yRow<width || uvRow<width)) return 0;
    auto byte=[](float v){return uint8_t(std::clamp(std::round(v),0.f,255.f));};
    std::memset(out,0,size);
    for(int y=0;y<f.height;y++) {
        const size_t j=(2*y+1)*height/(2*f.height);
        for(int x=0;x<f.width;x++) {
            const size_t k=y*f.width+x;
            if(!f.gray[k]) continue;
            uint8_t *dst=out+8*k;
            const float depth=-f.points[k].z;
            uint32_t bits;
            std::memcpy(&bits,&depth,4);
            for(int i=0;i<4;i++) dst[i]=uint8_t(bits>>(8*i));
            if(color) {
                const size_t i=(2*x+1)*width/(2*f.width);
                const float l=luma[j*yRow+i];
                const size_t p=(j/2)*uvRow+i/2*2;
                const float cb=uv[p]-128,cr=uv[p+1]-128;
                dst[4]=byte(l+1.402f*cr);
                dst[5]=byte(l-0.344136f*cb-0.714136f*cr);
                dst[6]=byte(l+1.772f*cb);
            } else dst[4]=dst[5]=dst[6]=f.gray[k];
            dst[7]=f.confidence[k];
        }
    }
    return 1;
}

namespace {
int32_t selection(RSDepth image,float range,int32_t minimum,uint8_t *buffer,int32_t bytes,bool mask) {
    if(!(range>=0.3f && range<=5) || minimum<0 || minimum>2 || !image.owner || !buffer) return -1;
    const auto& f=*static_cast<const Frame*>(image.owner);
    if(bytes!=int(f.points.size())*(mask?1:8))return -1;
    int kept=0;
    for(int i=0;i<int(f.points.size());i++) {
        const int q=f.confidence[i];
        const bool ok=q && (q==5 ? minimum==0:q>=minimum) && f.points[i].sq()<=range*range;
        if(mask) buffer[i]=ok ? 0:154;
        else if(!ok)std::memset(buffer+8*i,0,8);
        kept+=ok;
    }
    return kept;
}
}
int32_t rsClipPixels(RSDepth image,float range,int32_t minimum,uint8_t *buffer,int32_t bytes) {
    return selection(image,range,minimum,buffer,bytes,false);
}
int32_t rsRangePreview(RSDepth image,float range,int32_t minimum,uint8_t *buffer,int32_t bytes) {
    return selection(image,range,minimum,buffer,bytes,true);
}

int32_t rsGrayPoints(RSDepth image,const float *toScan,void *output,int32_t capacity) {
    if(!image.owner || !toScan || !output || capacity<0) return 0;
    const auto& f=*static_cast<const Frame*>(image.owner);
    Pose pose(toScan);
    int count=0;
    auto *bytes=static_cast<uint8_t*>(output);
    for(size_t i=0;i<f.points.size() && count<capacity;i++) {
        if(!f.gray[i]) continue;
        V p=pose.apply(f.points[i]);
        const uint32_t gray=f.gray[i];
        ProjectedPoint value{p.x,p.y,p.z,0x01000000u|gray*0x010101u};
        std::memcpy(bytes+sizeof(value)*count,&value,sizeof(value));
        count++;
    }
    return count;
}

RSPivotCheck rsPivotCheck(RSDepth reference,RSDepth current,const float *rotation) {
    if(!rotation || !reference.owner || !current.owner) return {};
    const auto& base=*static_cast<const Frame*>(reference.owner);
    const auto& frame=*static_cast<const Frame*>(current.owner);
    Pose pose(rotation);
    if(!pose.sane() || pose.t.sq()>1.e-10f || !(std::abs(rotation[15]-1)<.0001f)) return {};
    int eligible=0,pairs=0,inliers=0;
    const int stride=std::max(1,frame.width/106);
    for(int y=stride/2;y<frame.height;y+=stride) for(int x=stride/2;x<frame.width;x+=stride) {
        V p=frame.points[y*frame.width+x];
        if(p.z==0) continue;
        eligible++;
        V r=pose.apply(p);
        if(r.z>-.08f) continue;
        const float u=base.cx-base.fx*r.x/r.z;
        const float v=base.cy+base.fy*r.y/r.z;
        if(!(u>=0 && v>=0 && u<base.width-1 && v<base.height-1)) continue;
        int i=int(u)+base.width*int(v);
        float nearest=100;
        // A ray between pixels may hit either side of a discontinuity.
        for(int offset:{0,1,base.width,base.width+1}) {
            float z=base.points[i+offset].z;
            if(z!=0) nearest=std::min(nearest,std::abs(z-r.z));
        }
        if(nearest==100) continue;
        pairs++;
        if(nearest<std::clamp(-r.z*.021f,.034f,.078f)) inliers++;
    }
    const float overlap=eligible>0?float(pairs)/eligible:0;
    const float agreement=pairs>0?float(inliers)/pairs:0;
    return {pairs>=76 && overlap>=.22f && agreement>=.66f,pairs,overlap,agreement};
}

RSAlignment rsTrack(RSDepth reference,RSDepth current,const float *estimate,float *out,int32_t inertial) {
    if(!estimate || !out || !reference.owner || !current.owner) return {};
    auto& ref=*static_cast<Frame*>(reference.owner);
    const auto& cur=*static_cast<const Frame*>(current.owner);
    const Pose prior(estimate);
    if(!prior.sane()) return {};
    Pose pose=prior;
    try { ref.prepare(); } catch(...) { return {}; }
    if(ref.spatialSupport<0.00015) return {};
    const int base=std::max(1,cur.width/256);
    for(int pass=0;pass<3;pass++) {
        const int step=base*(pass==0?6:pass==1?4:2);
        const float gate=pass==0?0.25f:pass==1?0.11f:0.055f;
        for(int iteration=0;iteration<5;iteration++) {
            auto eq=match(ref,cur,pose,step,gate);
            if(eq.used<40 || eq.used<eq.eligible*0.20 || eq.structure()<0.000030) return {};
            V shift,turn;
            const V priorTurn=(pose.a.cross(prior.a)+pose.b.cross(prior.b)+pose.c.cross(prior.c))*0.5f;
            if(!eq.solve(&turn,&shift,priorTurn,inertial!=0)) return {};
            pose.step(turn,shift);
            if(turn.sq()+shift.sq()<2e-8f) break;
        }
    }
    if(!pose.sane()) return {};
    auto eq=match(ref,cur,pose,2*base,0.045f);
    if(eq.used<80 || eq.weight<=0) return {};
    float ratio=float(eq.used)/std::max(1,eq.eligible);
    float rms=std::sqrt(eq.sum/eq.weight);
    float structure=float(eq.structure());
    const bool success=ratio>=0.38f && rms<0.022f && structure>=0.00015f &&
         (pose.t-prior.t).sq()<0.10f && (pose.c-prior.c).sq()<(inertial?0.012f:0.08f);
    if(success) pose.store(out);
    return {int32_t(success),eq.used,ratio,rms,structure};
}
