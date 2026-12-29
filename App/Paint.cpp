#include "Paint.h"
#include "Atlas.hpp"
#include <cmath>
#include <cstring>
#include <memory>
#include <array>
#include <algorithm>
#include <vector>

// The camera is chosen per face with a metric visibility test. A second,
// selective pass samples the original photograph in portrait coordinates.
// Do not use any observed colour beyond the measured depth discontinuities.
namespace {
using namespace surface;
struct Projection { float u,v,z; };
struct View {
    Vec right,up,back,eye;
    float fx=0,fy=0,cx=0,cy=0,invScale=0,pitch=0;
    int w=0,h=0;
    bool ranked=false,done=false;
    std::vector<int> targets;

    Projection project(Vec point)const {
        Vec d=point*invScale-eye;
        float z=-d.dot(back);
        if(!(z>=0.18f && z<=5.08f && d.sq()<25.6f))return {};
        return {cx+fx*d.dot(right)/z,cy-fy*d.dot(up)/z,z};
    }

    float visible(const Projection& p,const uint8_t* pixels)const {
        if(!(p.z>0 && p.u>0 && p.v>0 && p.u<1 && p.v<1))return 0;
        const int x=std::min(w-1,int(p.u*w)),y=std::min(h-1,int(p.v*h));
        const auto* d=pixels+8*(x+w*y);
        if((d[7]&3)==0 || (d[7]&128)!=0)return 0;
        float z;
        std::memcpy(&z,d,sizeof(float));
        if(!(z>=.2f && z<=5))return 0;
        const float band=std::clamp(std::max(2.1f*pitch,p.z*.015f),.009f,.095f);
        const float e=std::abs(z-p.z)/band;
        if(!(e<1))return 0;
        return (1.f-.8f*e*e)*((d[7]&3)>1 ? 1.f : .8f);
    }

    float score(Vec p,Vec normal,const uint8_t* pixels)const {
        const auto q=project(p);
        const float confidence=visible(q,pixels);
        if(confidence<=0)return 0;
        const Vec toCamera=eye-p*invScale;
        const float cosine=std::abs(normal.dot(toCamera))/std::sqrt(std::max(1.e-24f,normal.sq()*toCamera.sq()));
        const float border=std::min({q.u,1-q.u,q.v,1-q.v});
        const float edge=std::clamp(border*15.f,.15f,1.f);
        return (0.08f+.92f*cosine*cosine)*edge*confidence/(q.z*q.z+.03f);
    }
};
struct Choice {
    float best=0;
    int id=-1;
};
struct Painter {
    float pitch=0,scale=0;
    bool planned=false;
    std::unique_ptr<Mesh> output;
    std::vector<View> views;
    std::vector<Choice> choices;

    RSSurface result() const {
        auto& m=*output;
        return {m.vertices.data(),m.indices.data(),int32_t(m.vertices.size()),int32_t(m.indices.size()),pitch,&m};
    }

    int rank(int id,const uint8_t* d) {
        const auto& v=views[id];
        const auto& m=*output;
        int changed=0;
        for(int i=0;i<int(choices.size());i++) {
            const Vec a=point(m.vertices[m.indices[3*i]]),b=point(m.vertices[m.indices[3*i+1]]),
                      c=point(m.vertices[m.indices[3*i+2]]);
            auto& current=choices[i];
            const float s=v.score((a+b+c)*(1.f/3.f),(b-a).cross(c-a),d);
            if(!(s>current.best))continue;
            const float corners=std::min({v.visible(v.project(a),d),v.visible(v.project(b),d),v.visible(v.project(c),d)});
            const float score=s*corners;
            if(score>current.best) {
                current={score,id};
                changed++;
            }
        }
        return changed;
    }

    int plan() {
        int count=0;
        for(int i=0;i<int(choices.size());i++) {
            int id=choices[i].id;
            if(id<0)continue;
            views[id].targets.push_back(i);
            count++;
        }
        if(!count)return 0;
        // Bound the atlas to 4096² RGB texels. Spend the spare resolution of
        // small models on denser photographic detail instead of empty padding.
        auto& m=*output;
        const int across=int(std::ceil(std::sqrt(double(choices.size()))));
        m.tile=std::clamp(4096/across,4,24);
        m.side=64;
        while(m.side<across*m.tile)m.side*=2;
        if(m.side>4096)return -1;
        m.photo.resize(m.side*m.side*3);
        atlas::base(result(),m.side,m.tile,m.photo.data(),m.side*3);
        choices.clear();
        choices.shrink_to_fit();
        planned=true;
        return count;
    }

    int apply(int id,const uint8_t* d,const uint8_t* rgba,int w,int h) {
        auto& v=views[id];
        auto& m=*output;
        const int tile=m.tile,side=m.side,across=side/tile;
        int done=0;
        for(int t:v.targets) {
            const Vec a=point(m.vertices[m.indices[3*t]]),b=point(m.vertices[m.indices[3*t+1]]),
                      c=point(m.vertices[m.indices[3*t+2]]);
            const int startX=(t%across)*tile,startY=(t/across)*tile;
            bool touched=false;
            for(int y=0;y<tile;y++) for(int x=0;x<tile;x++) {
                float u,s,r;
                atlas::weights(x,y,tile,u,s,r);
                // Project the 3D sample, not the interpolated 2D coordinates.
                const auto p=v.project(a*u+b*s+c*r);
                float support=v.visible(p,d);
                if(support<=0)continue;
                // The raw camera frame was rotated right once before JPEG encoding.
                const float fx=std::clamp((1.f-p.v)*w-.5f,0.f,float(w-1));
                const float fy=std::clamp(p.u*h-.5f,0.f,float(h-1));
                const int ix=std::min(w-2,int(fx)),iy=std::min(h-2,int(fy));
                const float dx=fx-ix,dy=fy-iy;
                const auto* pixel=rgba+4*(ix+w*iy);
                auto* out=m.photo.data()+3*(startX+x+side*(startY+y));
                const float border=std::min({u,s,r})*(tile-3);
                const float alpha=(.6f+.4f*std::clamp(border,0.f,1.f))*std::min(1.f,support*1.35f);
                for(int channel=0;channel<3;channel++) {
                    const auto *col=pixel+channel;
                    const float above=col[0]*(1-dx)+col[4]*dx;
                    const float below=col[w*4]*(1-dx)+col[w*4+4]*dx;
                    out[channel]=atlas::byte((1-alpha)*out[channel]+alpha*(above*(1-dy)+below*dy));
                }
                touched=true;
            }
            if(touched)done++;
        }
        v.done=true;
        return done;
    }
};
}

void* rsBeginPaint(RSSurface source,int32_t frames,float scale) {
    if(!source.vertices || !source.indices || !source.owner || frames<1 || frames>160 ||
       source.indexCount<3 || source.indexCount>3145728 || source.indexCount%3 ||
       source.vertexCount<3 || source.vertexCount>1500000 ||
       !(source.pitch>0 && source.pitch<10 && scale>=.01f && scale<=100.f))return nullptr;
    try {
        for(int i=0;i<source.indexCount;i++)if(source.indices[i]>=unsigned(source.vertexCount))return nullptr;
        auto p=std::make_unique<Painter>();
        p->output=std::make_unique<Mesh>();
        p->output->vertices.assign(source.vertices,source.vertices+source.vertexCount);
        p->output->indices.assign(source.indices,source.indices+source.indexCount);
        p->pitch=source.pitch;
        p->scale=scale;
        p->views.resize(frames);
        p->choices.resize(source.indexCount/3);
        return p.release();
    } catch(...) {return nullptr;}
}

int32_t rsRankPhoto(void *handle,int32_t id,const uint8_t *depth,int32_t bytes,
                    int32_t w,int32_t h,const float *k,const float *m) {
    auto* p=static_cast<Painter*>(handle);
    if(!p)return -1;
    return rsRankScaledPhoto(handle,id,depth,bytes,w,h,k,m,p->scale);
}
int32_t rsRankScaledPhoto(void *handle,int32_t id,const uint8_t *depth,int32_t bytes,
                          int32_t w,int32_t h,const float *k,const float *m,float scale) {
    auto* p=static_cast<Painter*>(handle);
    if(!p || !(scale>=.01f && scale<=100.f) || !depth || !m || !k || id<0 || id>=int(p->views.size()) || p->planned || p->views[id].ranked ||
       w<8 || w>2048 || h<8 || h>2048 || w*h>1500000 || bytes!=w*h*8 ||
       !(k[0]>=.01f && k[0]<=12 && k[1]>=.01f && k[1]<=12 &&
         k[2]>=0 && k[2]<=1 && k[3]>=0 && k[3]<=1)) return -1;
    for(int i=0;i<16;i++)if(!(std::abs(m[i])<10000))return -1;
    auto& v=p->views[id];
    v.right={m[0],m[1],m[2]};v.up={m[4],m[5],m[6]};v.back={m[8],m[9],m[10]};
    v.eye={m[12],m[13],m[14]};
    v.invScale=1.f/scale; v.pitch=p->pitch*v.invScale;
    v.w=w;v.h=h;
    v.fx=k[0];v.fy=k[1];v.cx=k[2];v.cy=k[3];v.ranked=true;
    return p->rank(id,depth);
}
int32_t rsPlanPaint(void* handle) {
    auto* p=static_cast<Painter*>(handle);
    if(!p || p->planned || !p->output)return -1;
    try {return p->plan();} catch(...) {return -1;}
}
int32_t rsNeedsPhoto(void* handle,int32_t id) {
    auto* p=static_cast<Painter*>(handle);
    if(!p || !p->planned || id<0 || id>=int(p->views.size()))return 0;
    return !p->views[id].targets.empty() && !p->views[id].done;
}
int32_t rsApplyPhoto(void *handle,int32_t id,const uint8_t *depth,int32_t bytes,
                     const uint8_t *rgba,int32_t length,int32_t width,int32_t height) {
    auto* p=static_cast<Painter*>(handle);
    if(!rsNeedsPhoto(handle,id) || !depth || !rgba || !p->output ||
       width<8 || height<8 || width>8192 || height>8192 || width*height>50000000 ||
       length!=4*width*height || bytes!=p->views[id].w*p->views[id].h*8)return -1;
    return p->apply(id,depth,rgba,width,height);
}
RSSurface rsEndPaint(void *handle) {
    auto* p=static_cast<Painter*>(handle);
    if(!p || !p->planned || !p->output)return {};
    for(const auto& v:p->views)if(!v.targets.empty() && !v.done)return {};
    auto result=p->result();
    p->output.release();
    return result;
}
void rsFreePaint(void *handle) {delete static_cast<Painter*>(handle);}
RSTexture rsPhotoTexture(RSSurface mesh) {
    if(!mesh.owner)return {};
    const auto& m=atlas::storage(mesh);
    if(m.photo.empty())return {};
    return {m.side,m.tile,m.photo.data()};
}
int32_t rsExpandUV(RSSurface mesh,float *out,int32_t floats) {
    if(!mesh.owner || !out || !mesh.indices || !mesh.vertices ||
       mesh.indexCount<=0 || mesh.indexCount>3145728 || floats!=mesh.indexCount*8)return 0;
    const auto data=rsPhotoTexture(mesh);
    if(!data.rgb)return 0;
    for(int i=0;i<mesh.indexCount;i++) {
        const auto& p=mesh.vertices[mesh.indices[i]];
        const auto uv=atlas::corner(i/3,i%3,data.side,data.tile);
        float record[8]={p.x,p.y,p.z,p.nx,p.ny,p.nz,uv.u,uv.v};
        std::copy_n(record,8,out+i*8);
    }
    return 1;
}
int32_t rsPhotoRows(RSSurface mesh,int32_t start,int32_t count,uint8_t *out,int32_t bytes) {
    auto t=rsPhotoTexture(mesh);
    if(!t.rgb || !out || start<0 || start>=t.side || count<1 || count>t.side-start ||
       bytes<t.side*count*4)return 0;
    const auto* src=t.rgb+start*t.side*3;
    for(int i=0;i<t.side*count;i++) {
        out[i*4]=src[i*3];
        out[i*4+1]=src[i*3+1];
        out[i*4+2]=src[i*3+2];
        out[i*4+3]=255;
    }
    return 1;
}
