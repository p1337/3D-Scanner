#include "MeshEditing.h"
#include "SurfaceStorage.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <memory>
#include <numeric>
#include <thread>
#include <vector>

namespace {
using namespace surface;
using Vertices=std::vector<RSVertex>;
using Faces=std::vector<uint32_t>;
constexpr uint32_t none=std::numeric_limits<uint32_t>::max();

template<typename Body>
void distribute(size_t n,const Body &body) {
    unsigned lanes=std::min({6u,std::max(1u,std::thread::hardware_concurrency()),
                             unsigned(std::max<size_t>(1,n/18000))});
    auto run=[&](unsigned i) {
        size_t end=n*(i+1)/lanes;
        for(size_t j=n*i/lanes;j<end;++j) body(uint32_t(j));
    };
    std::vector<std::thread> team;
    team.reserve(lanes-1);
    try {
        for(unsigned i=1;i<lanes;++i)team.emplace_back(run,i);
    } catch(...) {
        for(auto &t:team)t.join();
        throw;
    }
    run(0);
    for(auto &t:team)t.join();
}

Vec normal(Vec u) {
    float q=u.sq();
    return q>1.e-28f?u*(1/std::sqrt(q)):Vec{0,1,0};
}
uint32_t next(uint32_t i) {return i%3==2 ? i-2:i+1;}
uint32_t prev(uint32_t i) {return i%3==0 ? i+2:i-1;}
void place(RSVertex &v,Vec p) {v.x=p.x;v.y=p.y;v.z=p.z;}
bool safeTriangle(Vec old,Vec face) {
    const float dot=old.dot(face);
    const float u=old.sq(),v=face.sq();
    return v>=u*.012f && dot>0 && dot*dot>=.10f*u*v;
}

struct Rings {
    std::vector<uint32_t> row,corner;
    std::vector<uint8_t> pinned;
    const Faces &faces;
    // Keep borders, disconnected fans and non-manifold vertices untouched.
    // The usual closed fan has a unique reverse for each outgoing half-edge.
    Rings(const Mesh& mesh):row(mesh.vertices.size()+1),corner(mesh.indices.size()),
        pinned(mesh.vertices.size(),0),faces(mesh.indices) {
        for(auto a:faces)++row[a+1];
        std::partial_sum(row.begin(),row.end(),row.begin());
        {
            auto fill=row;
            for(uint32_t i=0;i<faces.size();++i)corner[fill[faces[i]]++]=i;
        }
        distribute(pinned.size(),[&](uint32_t a) {
            uint32_t k=degree(a);
            if(k<3 || k>40){pinned[a]=1;return;}
            std::array<uint32_t,40> out{},in{};
            for(uint32_t j=0;j<k;j++){
                uint32_t c=corner[row[a]+j];
                out[j]=faces[next(c)];
                in[j]=faces[prev(c)];
            }
            uint32_t start=out[0],current=start;
            for(uint32_t m=0;m<k;m++) {
                uint32_t index=none;
                for(uint32_t j=0;j<k;j++)if(out[j]==current){
                    if(index!=none){pinned[a]=1;return;}
                    index=j;
                }
                if(index==none){pinned[a]=1;return;}
                out[index]=none;
                current=in[index];
                if((current==start)!=(m+1==k)){pinned[a]=1;return;}
            }
        });
    }
    uint32_t degree(uint32_t a)const {return row[a+1]-row[a];}
    template<typename Body>
    void each(uint32_t a,const Body& body) const {
        for(uint32_t j=row[a];j<row[a+1];++j) {
            uint32_t c=corner[j];
            body(faces[next(c)],faces[prev(c)]);
        }
    }
    bool adjacent(uint32_t a,uint32_t b) const {
        for(uint32_t j=row[a];j<row[a+1];++j)if(faces[next(corner[j])]==b)return true;
        return false;
    }
    bool link(uint32_t a,uint32_t b) const {
        // The intersection of the two links must be exactly the two vertices
        // opposite this edge. Reject the extra common edge of a tetrahedron.
        uint32_t v=none,w=none,shared=0;
        each(a,[&](auto x,auto y){
            if(x==b)v=y;
            if(y==b)w=x;
            if(adjacent(b,x))++shared;
        });
        if(v==none || w==none || v==w || shared!=2)return false;
        return !(degree(a)==3 && degree(b)==3);
    }
    bool canMove(const Vertices& vs,uint32_t a,uint32_t b,Vec p)const {
        bool ok=true;
        const Vec u=point(vs[a]);
        each(a,[&](uint32_t x,uint32_t y){
            if(x==b || y==b || !ok)return;
            Vec v=point(vs[x]),w=point(vs[y]);
            ok=safeTriangle((v-u).cross(w-u),(v-p).cross(w-p));
        });
        return ok;
    }
};

void normals(Mesh& m) {
    for(auto &v:m.vertices)v.nx=v.ny=v.nz=0;
    for(uint32_t i=0;i<m.indices.size();i+=3) {
        auto a=m.indices[i],b=m.indices[i+1],c=m.indices[i+2];
        auto u=point(m.vertices[a]);
        auto n=(point(m.vertices[b])-u).cross(point(m.vertices[c])-u);
        for(auto j:{a,b,c}) {
            auto &v=m.vertices[j];
            v.nx+=n.x;v.ny+=n.y;v.nz+=n.z;
        }
    }
    distribute(m.vertices.size(),[&](uint32_t i){
        auto &v=m.vertices[i];
        Vec n=normal({v.nx,v.ny,v.nz});
        v.nx=n.x;v.ny=n.y;v.nz=n.z;
    });
}
struct Cancelled {};
struct Progress {
    RSEditProgress call;
    void *context;
    void operator()(float ratio) const {
        if(call && !call(context,ratio))throw Cancelled{};
    }
};

void smooth(Mesh &mesh,int pairs,float pitch,const Progress& report,float share) {
    if(pairs==0)return;
    const Rings rings(mesh);
    auto& vs=mesh.vertices;
    std::vector<Vec> step(vs.size());
    const auto& triangles=mesh.indices;
    for(int pass=0;pass<pairs*2;pass++) {
        const float lambda=(pass&1) ? -.508f:.485f;
        distribute(vs.size(),[&](uint32_t i) {
            step[i]=Vec{};
            if(rings.pinned[i])return;
            const auto &v=vs[i];
            const Vec p=point(v),n={v.nx,v.ny,v.nz};
            float weights=0,shortest=pitch*pitch*2,coherence=1;
            Vec mean{};
            rings.each(i,[&](uint32_t j,uint32_t){
                const auto &q=vs[j];
                Vec d=point(q)-p;
                const float similarity=std::clamp(n.dot({q.nx,q.ny,q.nz}),0.f,1.f);
                float w=.08f+.92f*similarity*similarity;
                mean=mean+d*w;
                weights+=w;
                coherence=std::min(similarity,coherence);
                shortest=std::min(shortest,d.sq());
            });
            if(weights<=0 || shortest<1e-20f)return;
            const float edge=std::clamp((coherence-.20f)*1.6f,.06f,1.f);
            Vec delta=mean*(lambda*edge/weights);
            const float limit=.26f*std::sqrt(shortest);
            if(delta.sq()>limit*limit)delta=normal(delta)*limit;
            step[i]=delta;
        });
        // Freeze the vertices of any face that would fold or lose most of
        // its area. Recheck the affected neighbours before committing.
        bool stable=false;
        for(int iter=0;iter<5;iter++) {
            stable=true;
            for(uint32_t i=0;i<triangles.size();i+=3) {
                uint32_t a=triangles[i],b=triangles[i+1],c=triangles[i+2];
                if(step[a].sq()+step[b].sq()+step[c].sq()==0)continue;
                Vec x=point(vs[a]),y=point(vs[b]),z=point(vs[c]);
                auto ab=y-x,ac=z-x;
                if(!safeTriangle(ab.cross(ac),(ab+step[b]-step[a]).cross(ac+step[c]-step[a]))) {
                    step[a]=step[b]=step[c]=Vec{};
                    stable=false;
                }
            }
            if(stable)break;
        }
        if(stable) {
            for(uint32_t i=0;i<vs.size();i++)place(vs[i],point(vs[i])+step[i]);
            normals(mesh);
        }
        report(share*float(pass+1)/float(2*pairs));
    }
}

// Compact segment quadrics. Both end rings pass through their respective
// vertices, so only six coefficients are needed for a point on the edge.
struct Metric {
    float xx=0,yy=0,zz=0,xy=0,xz=0,yz=0;
    void add(Vec n) {
        xx+=n.x*n.x; yy+=n.y*n.y; zz+=n.z*n.z;
        xy+=n.x*n.y; xz+=n.x*n.z; yz+=n.y*n.z;
    }
    float energy(Vec p)const {
        return std::max(0.f,p.x*p.x*xx+p.y*p.y*yy+p.z*p.z*zz+
                        2*(p.x*p.y*xy+p.x*p.z*xz+p.y*p.z*yz));
    }
};
struct Collapse {
    uint32_t a=none,b=none;
    float t=.5f,cost=std::numeric_limits<float>::max();
};

uint32_t reduce(Mesh& mesh,uint32_t goal) {
    auto& vs=mesh.vertices;
    auto& faces=mesh.indices;
    Rings rings(mesh);
    std::vector<Metric> quality(vs.size());
    distribute(vs.size(),[&](uint32_t a) {
        if(rings.pinned[a])return;
        Vec x=point(vs[a]);
        Metric q;
        rings.each(a,[&](uint32_t b,uint32_t c) {
            q.add(normal((point(vs[b])-x).cross(point(vs[c])-x)));
        });
        quality[a]=q;
    });
    std::vector<Collapse> batch(vs.size());
    distribute(vs.size(),[&](uint32_t a) {
        if(rings.pinned[a])return;
        Collapse best;
        const auto &p=vs[a];
        rings.each(a,[&](uint32_t b,uint32_t) {
            if(rings.pinned[b] || rings.degree(a)+rings.degree(b)>34)return;
            const auto &q=vs[b];
            Vec edge=point(q)-point(p);
            const float length2=edge.sq();
            if(length2<1.e-19f)return;
            float x=quality[a].energy(edge),y=quality[b].energy(edge);
            const float stabilizer=.002f*length2;
            const float t=std::clamp((y+stabilizer)/(x+y+2*stabilizer),0.015f,0.985f);
            const Vec color{p.red-q.red,p.green-q.green,p.blue-q.blue};
            float cost=x*t*t+y*(1-t)*(1-t)+length2*(.009f+.15f*color.sq());
            if(cost<best.cost)best={a,b,t,cost};
        });
        batch[a]=best;
    });
    batch.erase(std::remove_if(batch.begin(),batch.end(),[](auto c){return c.b==none;}),batch.end());
    std::sort(batch.begin(),batch.end(),[](auto a,auto b){
        return a.cost==b.cost?a.a<b.a:a.cost<b.cost;
    });
    std::vector<uint8_t> blocked(vs.size());
    std::vector<uint32_t> remap(vs.size());
    std::iota(remap.begin(),remap.end(),0);
    uint32_t removed=0;
    auto avoid=[&](uint32_t x,uint32_t){blocked[x]=1;};
    for(auto proposal:batch) {
        if(removed+2>goal)break;
        const uint32_t a=proposal.a,b=proposal.b;
        if(blocked[a] || blocked[b] || !rings.link(a,b))continue;
        float t=proposal.t;
        auto& p=vs[a];
        const auto& q=vs[b];
        const Vec loc=point(p)+(point(q)-point(p))*t;
        if(!rings.canMove(vs,a,b,loc) || !rings.canMove(vs,b,a,loc))continue;
        place(p,loc);
        p.red+=(q.red-p.red)*t;
        p.green+=(q.green-p.green)*t;
        p.blue+=(q.blue-p.blue)*t;
        blocked[a]=blocked[b]=1;
        rings.each(a,avoid);rings.each(b,avoid);
        remap[b]=a;
        removed+=2;
    }
    if(!removed)return 0;
    uint32_t out=0;
    for(uint32_t i=0;i<faces.size();i+=3) {
        const auto a=remap[faces[i]],b=remap[faces[i+1]],c=remap[faces[i+2]];
        if(a==b || b==c || c==a)continue;
        faces[out++]=a;faces[out++]=b;faces[out++]=c;
    }
    if(faces.size()!=out+3*removed)throw Cancelled{};
    faces.resize(out);
    uint32_t count=0;
    for(uint32_t i=0;i<vs.size();i++)if(remap[i]==i){
        remap[i]=count;
        if(i!=count)vs[count]=vs[i];
        count++;
    }
    for(auto& i:faces)i=remap[i];
    vs.resize(count);
    return removed;
}
}

RSSurface rsEditSurface(RSSurface source,int32_t pairs,int32_t keep,RSEditProgress callback,void *context) {
    if(source.vertexCount<3 || source.vertexCount>450000 || !source.vertices ||
       source.indexCount<3 || source.indexCount>3000000 || !source.indices || source.indexCount%3 ||
       !(source.pitch>0 && source.pitch<1000) || pairs<0 || pairs>10 || keep<5 || keep>100)return {};
    try {
        const Progress report{callback,context};
        report(0);
        auto m=std::make_unique<Mesh>();
        m->vertices.assign(source.vertices,source.vertices+source.vertexCount);
        m->indices.assign(source.indices,source.indices+source.indexCount);
        for(auto i:m->indices)if(i>=m->vertices.size())return {};
        for(const auto& v:m->vertices) {
            for(float q:{v.x,v.y,v.z})if(!(std::abs(q)<=1.e6f))return {};
            for(float q:{v.red,v.green,v.blue,v.alpha})if(!(q>=-.0001f && q<=1.0001f))return {};
        }
        normals(*m);
        float first=pairs?(keep<100?.27f:.98f):0.f;
        smooth(*m,pairs,source.pitch,report,first);
        const uint32_t original=uint32_t(m->indices.size()/3);
        const uint32_t target=std::max(4u,uint32_t((original*uint32_t(keep)+99)/100));
        uint32_t count=original;
        for(int pass=0;count>target+1 && pass<36;pass++) {
            auto erased=reduce(*m,count-target);
            if(!erased)break;
            count-=erased;
            report(first+(.985f-first)*float(original-count)/float(original-target));
        }
        if(original!=count)normals(*m);
        report(1);
        auto mesh=m.release();
        return {mesh->vertices.data(),mesh->indices.data(),int32_t(mesh->vertices.size()),
                int32_t(mesh->indices.size()),source.pitch,mesh};
    } catch(...) {return {};}
}
