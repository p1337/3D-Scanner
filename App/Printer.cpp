#include "Printer.h"
#include "PrintColor.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <limits>
#include <memory>
#include <numeric>
#include <vector>

namespace {
struct Pt {
    float x=0,y=0,z=0;
    Pt operator+(Pt b) const {return {x+b.x,y+b.y,z+b.z};}
    Pt operator-(Pt b) const {return {x-b.x,y-b.y,z-b.z};}
    Pt operator*(float s) const {return {x*s,y*s,z*s};}
    float dot(Pt b) const {return x*b.x+y*b.y+z*b.z;}
    Pt cross(Pt b) const {return {y*b.z-z*b.y,z*b.x-x*b.z,x*b.y-y*b.x};}
    float sq() const {return dot(*this);}
};
struct Bounds {
    Pt lo{1e20f,1e20f,1e20f},hi{-1e20f,-1e20f,-1e20f};
    void add(Pt p) {
        lo={std::min(lo.x,p.x),std::min(lo.y,p.y),std::min(lo.z,p.z)};
        hi={std::max(hi.x,p.x),std::max(hi.y,p.y),std::max(hi.z,p.z)};
    }
    Pt size() const {return hi-lo;}
    Pt center() const {return (lo+hi)*0.5f;}
};
struct TooLarge {};
struct NoSolid {};
constexpr int maxTriangles=1050000;

struct PrintMesh {
    printcolor::Palette materials;
    std::vector<RSVertex> vertices;
    std::vector<uint32_t> indices;
    Pt point(int i) const {
        const auto& p=vertices[i];return {p.x,p.y,p.z};
    }
    void tri(uint32_t a,uint32_t b,uint32_t c,Pt direction) {
        if(indices.size()>=maxTriangles*3) throw TooLarge{};
        Pt n=(point(b)-point(a)).cross(point(c)-point(a));
        if(n.sq()<1.e-14f) throw NoSolid{};
        if(n.dot(direction)<0) std::swap(b,c);
        indices.push_back(a);indices.push_back(b);indices.push_back(c);
    }
    // Remove small detached shells, including internal bubbles created by
    // sampling, before checking the topology of the surviving connected solid.
    int largest() {
        int n=int(vertices.size());
        if(n<8 || indices.empty()) throw NoSolid{};
        std::vector<uint32_t> parent(n),sizes(n,1);
        std::iota(parent.begin(),parent.end(),0);
        auto root=[&](uint32_t a) {
            while(parent[a]!=a) {
                parent[a]=parent[parent[a]];
                a=parent[a];
            }
            return a;
        };
        auto connect=[&](uint32_t a,uint32_t b) {
            a=root(a);b=root(b);if(a==b) return;
            if(sizes[a]<sizes[b]) std::swap(a,b);
            parent[b]=a;sizes[a]+=sizes[b];sizes[b]=0;
        };
        for(size_t i=0;i<indices.size();i+=3) {
            connect(indices[i],indices[i+1]);
            connect(indices[i+1],indices[i+2]);
        }
        auto best=uint32_t(std::max_element(sizes.begin(),sizes.end())-sizes.begin());
        const int eliminated=int(std::count_if(sizes.begin(),sizes.end(),[](int c){return c>0;}))-1;
        if(!eliminated) return 0;
        uint32_t next=0;
        for(int i=0;i<n;i++) {
            if(root(i)==best) {
                sizes[i]=next;
                vertices[next++]=vertices[i];
            } else sizes[i]=UINT32_MAX;
        }
        vertices.resize(next);
        size_t k=0;
        for(uint32_t old:indices) if(sizes[old]!=UINT32_MAX) indices[k++]=sizes[old];
        indices.resize(k);
        return eliminated;
    }
    void checkEdges() const {
        if(indices.size()<12 || indices.size()%6) throw NoSolid{};
        std::vector<uint64_t> pairs;
        pairs.reserve(indices.size());
        for(size_t i=0;i<indices.size();i+=3) for(int j=0;j<3;j++) {
            uint32_t a=indices[i+j],b=indices[i+(j+1)%3];
            if(a==b) throw NoSolid{};
            pairs.push_back((uint64_t(std::min(a,b))<<32)|(uint64_t(std::max(a,b))<<1)|(a>b));
        }
        std::sort(pairs.begin(),pairs.end());
        for(size_t i=0;i<pairs.size();i+=2)
            if((pairs[i]&1u) || pairs[i+1]!=pairs[i]+1) throw NoSolid{};
    }
    double finalize(float objectHeight,float baseHeight,float pitch) {
        Bounds b;
        for(size_t i=0;i<vertices.size();i++) b.add(point(int(i)));
        const float total=objectHeight+baseHeight;
        if(b.size().y<pitch*2) throw NoSolid{};
        const float factor=total/b.size().y;
        for(auto& v:vertices) {
            v.x=(v.x-b.center().x)*factor;
            v.y=(v.y-b.lo.y)*factor;
            v.z=(v.z-b.center().z)*factor;
        }
        double volume6=0;
        for(size_t i=0;i<indices.size();i+=3) {
            Pt a=point(indices[i]),b=point(indices[i+1]),c=point(indices[i+2]);
            Pt n=(b-a).cross(c-a);
            if(!(n.sq()>1e-18f)) throw NoSolid{};
            volume6+=a.dot(n);
            for(size_t j=0;j<3;j++) {
                auto& v=vertices[indices[i+j]];
                v.nx+=n.x;v.ny+=n.y;v.nz+=n.z;
            }
        }
        if(!(volume6>0)) throw NoSolid{};
        for(auto& v:vertices) {
            Pt n{v.nx,v.ny,v.nz};
            if(n.sq()>1e-20f) n=n*(1/std::sqrt(n.sq()));
            v.nx=n.x;v.ny=n.y;v.nz=n.z;
            const bool plinth=baseHeight>0 && v.y<baseHeight+pitch*0.25f;
            v.red=plinth?0.12f:0.74f;
            v.green=plinth?0.65f:0.84f;
            v.blue=plinth?0.55f:0.87f;
            v.alpha=1;
            v.x*=0.001f;v.y*=0.001f;v.z*=0.001f;
        }
        return volume6/6000; // cubic centimetres
    }
};

struct Grid {
    int w,h,d,plane;
    float pitch;
    std::vector<uint8_t> vox;
    Grid(int x,int y,int z,float step):w(x),h(y),d(z),plane(w*h),pitch(step),vox(size_t(plane)*d) {}
    int index(int x,int y,int z) const {return x+y*w+z*plane;}
    // Group occupied samples with 6-connectivity, discarding detached returns.
    int keepMain() {
        std::vector<int> active,biggest;
        int n=0;
        const int dirs[6]={1,-1,w,-w,plane,-plane};
        for(int start=0;start<int(vox.size());start++) {
            if(vox[start]!=1) continue;
            active.clear();active.push_back(start);vox[start]=2;n++;
            for(size_t i=0;i<active.size();i++) {
                for(int delta:dirs) {
                    const int next=active[i]+delta;
                    // Stamp padding guarantees that occupied samples are interior.
                    if(vox[next]==1) {vox[next]=2;active.push_back(next);}
                }
            }
            if(active.size()>biggest.size()) active.swap(biggest);
        }
        if(biggest.size()<48) throw NoSolid{};
        std::fill(vox.begin(),vox.end(),0);
        for(int i:biggest) vox[i]=1;
        return n-1;
    }

    // Fill only sealed cavities. The outside flood uses bounded queues of
    // consecutive X-runs, keeping peak working memory low for empty space.
    void fillInterior() {
        std::vector<int> queue;
        auto fill=[&](int i) {
            int x=i%w;
            while(x>0 && !vox[i-1]) {--i;--x;}
            queue.push_back(i);
            while(x<w && !vox[i]) {vox[i]=2;++i;++x;}
        };
        fill(0);
        for(size_t k=0;k<queue.size();k++) {
            const int pos=queue[k], y=(pos/w)%h,z=pos/plane;
            const int dirs[4]={y>0?-w:0,y<h-1?w:0,z>0?-plane:0,z<d-1?plane:0};
            for(int j=pos,lim=pos-pos%w+w;j<lim && vox[j]==2;j++) {
                for(int delta:dirs) if(delta && !vox[j+delta]) fill(j+delta);
            }
        }
        for(auto& v:vox) v=(v==2)?0:1;
    }

    // Separable 1-2-1 kernel. The scalar field stays in 0...64.
    void smooth() {
        std::vector<uint8_t> tmp(vox.size(),0);
        for(int step:{1,w,plane}) {
            for(int i=step;i<int(vox.size())-step;i++) tmp[i]=vox[i-step]+2*vox[i]+vox[i+step];
            vox.swap(tmp);
        }
    }

    // A consistent tetrahedralization of every lattice cube avoids the
    // ambiguous checkerboard faces of conventional surface nets. A sub-integer
    // isovalue keeps the surface away from exact lattice corners.
    void contour(PrintMesh& mesh) const {
        constexpr float iso=31.5f;
        constexpr int tets[6][4]={{0,1,3,7},{0,3,2,7},{0,2,6,7},{0,6,4,7},{0,4,5,7},{0,5,1,7}};
        const int delta[8]={0,1,w,w+1,plane,plane+1,plane+w,plane+w+1};
        const Pt corners[8]={{0,0,0},{1,0,0},{0,1,0},{1,1,0},{0,0,1},{1,0,1},{0,1,1},{1,1,1}};
        std::vector<uint32_t> cache(size_t(plane)*2*7,UINT32_MAX);
        for(int z=0;z<d-1;z++) {
            auto next=cache.begin()+size_t((z+1)%2)*plane*7;
            std::fill(next,next+size_t(plane)*7,UINT32_MAX);
            for(int y=0;y<h-1;y++) for(int x=0;x<w-1;x++) {
                int i=index(x,y,z);
                int bits=0;
                for(int j=0;j<8;j++) if(vox[i+delta[j]]>iso) bits|=1<<j;
                if(!bits || bits==255) continue;
                auto intersection=[&](int a,int b) {
                    if(a>b) std::swap(a,b);
                    const int start=i+delta[a];
                    auto& id=cache[size_t(start%(plane*2))*7+(b-a-1)];
                    if(id!=UINT32_MAX) return id;
                    float left=vox[start],right=vox[i+delta[b]];
                    float t=std::clamp((iso-left)/(right-left),0.05f,0.95f);
                    Pt v=(Pt{float(x),float(y),float(z)}+corners[a]+(corners[b]-corners[a])*t)*pitch;
                    id=uint32_t(mesh.vertices.size());
                    mesh.vertices.push_back({v.x,v.y,v.z,0,0,0,0,0,0,1});
                    return id;
                };
                for(const auto& tetra:tets) {
                    int in[4],out[4],n=0,m=0;
                    for(int j:tetra) {
                        if(bits&(1<<j)) in[n++]=j;else out[m++]=j;
                    }
                    if(n==0||m==0) continue;
                    Pt direction=corners[out[0]]-corners[in[0]];
                    auto edge=[&](int a,int b){return intersection(in[a],out[b]);};
                    if(n==1) mesh.tri(edge(0,0),edge(0,1),edge(0,2),direction);
                    else if(m==1) mesh.tri(edge(0,0),edge(1,0),edge(2,0),direction);
                    else {
                        uint32_t a=edge(0,0),b=edge(0,1),c=edge(1,1),d=edge(1,0);
                        mesh.tri(a,b,c,direction);
                        mesh.tri(a,c,d,direction);
                    }
                }
            }
        }
    }
};

RSPrint build(const std::vector<Pt>& points,Pt size,float sourcePitch,RSPrintPlan plan,float step,const uint8_t* rgb,int limit) {
    auto mesh=std::make_unique<PrintMesh>();
    float thickness=plan.baseShape==0?0:plan.baseHeightMM;
    float requested=plan.baseShape==0?0:plan.baseWidthMM;
    float radius=std::clamp(sourcePitch/step*0.8f+0.9f+0.53f*(plan.bridge-1),1.35f,4.2f);
    const int r=int(std::ceil(radius));
    const int base=thickness>0?std::max(2,int(std::round(thickness/step))):0;
    const int bottom=4;
    const int floor=bottom+base+r;
    const float maxFoot=std::hypot(size.x,size.z)+2*(r+3)*step;
    const float maxPad=base?std::max(requested,maxFoot):0;
    const int cx=int(std::ceil(std::max(size.x,maxPad)*0.5f/step))+r+5;
    const int cz=int(std::ceil(std::max(size.z,maxPad)*0.5f/step))+r+5;
    const int w=2*cx+1,d=2*cz+1,h=int(std::ceil(size.y/step))+floor+r+6;
    if(double(w)*h*d>12.5e6 || std::max({w,d,h})>650) throw TooLarge{};
    Grid grid(w,h,d,step);
    std::vector<int> ball;
    for(int z=-r;z<=r;z++) for(int y=-r;y<=r;y++) for(int x=-r;x<=r;x++)
        if(x*x+y*y+z*z<=radius*radius) ball.push_back(grid.index(x,y,z));
    std::vector<uint8_t> occupied(grid.vox.size(),0);
    for(Pt p:points) {
        const int x=cx+int(std::lround(p.x/step)),y=floor+int(std::lround(p.y/step)),z=cz+int(std::lround(p.z/step));
        if(x<=r || y<=r || z<=r || x+r>=w-1 || y+r>=h-1 || z+r>=d-1) throw NoSolid{};
        const int i=grid.index(x,y,z);
        if(occupied[i]) continue;
        occupied[i]=1;
        for(int off:ball) grid.vox[i+off]=1;
    }
    std::vector<uint8_t>().swap(occupied);
    int islands=grid.keepMain();
    int retained=0;
    std::unique_ptr<printcolor::Samples> colors;
    if(rgb) {
        colors=std::make_unique<printcolor::Samples>();
        colors->samples.reserve(points.size());
    }
    for(size_t i=0;i<points.size();i++) {
        const auto p=points[i];
        const int x=cx+int(std::lround(p.x/step)),y=floor+int(std::lround(p.y/step)),z=cz+int(std::lround(p.z/step));
        if(grid.vox[grid.index(x,y,z)]!=0) {
            retained++;
            if(colors) colors->add({p.x,p.y,p.z},rgb+3*i);
        }
    }
    const float fraction=float(retained)/points.size();
    if(fraction<0.20f) throw NoSolid{};
    float baseWidth=0;
    if(base) {
        // Find where the real feet touch. Include those contact patches even
        // when they are off-centre, and extend them into the base as one field.
        int minY=h,maxY=0;
        for(int i=0;i<int(grid.vox.size());i++) if(grid.vox[i]) {
            int y=(i/w)%h;
            minY=std::min(minY,y);maxY=std::max(maxY,y);
        }
        if(maxY-minY<r+2) throw NoSolid{};
        int top=bottom+base-1;
        const int contact=minY+std::max(1,int((maxY-minY)*0.016f));
        float radial=std::max(requested/(2*step),2.0f);
        for(int z=2;z<d-2;z++) for(int x=2;x<w-2;x++) {
            for(int y=minY;y<=contact;y++) if(grid.vox[grid.index(x,y,z)]) {
                float dx=std::abs(x-cx), dz=std::abs(z-cz);
                float support=plan.baseShape==1?std::hypot(dx,dz):std::max(dx,dz);
                radial=std::max(radial,support+1.5f);
                for(int yy=top;yy<y;yy++) grid.vox[grid.index(x,yy,z)]=1;
                break;
            }
        }
        if(radial>std::min(cx,cz)-3) throw NoSolid{};
        baseWidth=2*step*radial;
        for(int z=2;z<d-2;z++) for(int x=2;x<w-2;x++) {
            float dx=std::abs(x-cx), dz=std::abs(z-cz);
            bool inside=plan.baseShape==1 ? dx*dx+dz*dz<=radial*radial : std::max(dx,dz)<=radial;
            if(inside) for(int y=bottom;y<=top;y++) grid.vox[grid.index(x,y,z)]=1;
        }
    }
    grid.fillInterior();
    grid.smooth();
    grid.contour(*mesh);
    std::vector<uint8_t>().swap(grid.vox);
    islands+=mesh->largest();
    mesh->checkEdges();
    if(colors) {
        const float baseTop=base?(bottom+base-0.20f)*step:0;
        mesh->materials=colors->paint(mesh->vertices,mesh->indices,limit,
                                      {cx*step,floor*step,cz*step},step,baseTop);
        colors.reset();
    }
    const float total=size.y+thickness;
    const double volume=mesh->finalize(size.y,thickness,step);
    Bounds actual;
    for(size_t i=0;i<mesh->vertices.size();i++) actual.add(mesh->point(int(i)));
    auto mm=actual.size()*1000;
    if(std::abs(mm.y-total)>0.05f || !(mm.x>0 && mm.z>0)) throw NoSolid{};
    RSSurface surface{mesh->vertices.data(),mesh->indices.data(),int32_t(mesh->vertices.size()),
                      int32_t(mesh->indices.size()),step*0.001f,mesh.release()};
    return {surface,mm.x,mm.z,mm.y,float(volume),baseWidth,fraction,islands,1};
}
} // namespace

static RSPrint printable(const float *xyz,const uint8_t *rgb,int32_t count,float sourcePitch,RSPrintPlan plan,int limit) {
    if(!xyz || count<24 || count>750000 || !(sourcePitch>=0.0001f && sourcePitch<=0.2f) ||
       !(plan.objectHeightMM>=5 && plan.objectHeightMM<=5000) ||
       plan.baseShape<0 || plan.baseShape>2 || plan.detail<0 || plan.detail>2 ||
       plan.bridge<0 || plan.bridge>2 || (plan.baseShape && !(plan.baseHeightMM>=1 &&
       plan.baseHeightMM<=80 && plan.baseWidthMM>=2 && plan.baseWidthMM<=5000))) return {};
    try {
        std::vector<Pt> points;
        points.reserve(count);
        Bounds bounds;
        for(int i=0;i<count;i++) {
            Pt p{xyz[3*i],xyz[3*i+1],xyz[3*i+2]};
            if(!(std::abs(p.x)<10000 && std::abs(p.y)<10000 && std::abs(p.z)<10000)) return {};
            points.push_back(p);bounds.add(p);
        }
        Pt size=bounds.size();
        if(std::min({size.x,size.y,size.z})<0.0001f) return {};
        const float scale=plan.objectHeightMM/size.y;
        size=size*scale;
        if(std::max({size.x,size.y,size.z})>10000) return {};
        Pt center=bounds.center();center.y=bounds.lo.y;
        for(Pt& p:points) p=(p-center)*scale;
        const float inputPitch=std::clamp(sourcePitch*scale,0.01f,std::max({size.x,size.y,size.z})/12);
        const float cells=plan.detail==0?94.f:plan.detail==1?146.f:208.f;
        const float pad=plan.baseShape?plan.baseWidthMM:0;
        float step=std::max({0.055f,std::max({size.x,size.y,size.z,pad})/cells,
                             inputPitch*(plan.detail==0?0.86f:plan.detail==1?0.61f:0.47f)});
        for(int attempt=0;attempt<5;attempt++) {
            try {return build(points,size,inputPitch,plan,step,rgb,limit);}
            catch(TooLarge&) {step*=1.32f;}
        }
    } catch(...) {}
    return {};
}
RSPrint rsPrintable(const float *xyz,int32_t count,float sourcePitch,RSPrintPlan plan) {
    return printable(xyz,nullptr,count,sourcePitch,plan,0);
}
RSPrint rsPrintableRGB(const float *xyz,const uint8_t *rgb,int32_t count,float sourcePitch,RSPrintPlan plan,int32_t maxMaterials) {
    if(!rgb || maxMaterials<2 || maxMaterials>8) return {};
    return printable(xyz,rgb,count,sourcePitch,plan,maxMaterials);
}
RSPrintColors rsPrintColors(RSPrint model) {
    if(!model.closed || !model.surface.owner) return {0,-1,nullptr,nullptr};
    return static_cast<const PrintMesh*>(model.surface.owner)->materials.read();
}
void rsFreePrint(RSPrint model) {delete static_cast<PrintMesh*>(model.surface.owner);}
