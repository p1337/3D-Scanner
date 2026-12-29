#include "Printer.h"
#include "PrintColor.hpp"
#include "Footprint.hpp"
#include "PrintSection.hpp"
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
    RSStandInfo stand{};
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
    // The top plane shares the contact contour with the object. Keep its
    // triangulation under the feet, trim the empty corners and continue the
    // one open perimeter to a circular rim. There is no interior cap, second
    // object or merely touching pair of shells for the slicer to interpret.
    float addStand(float level,float pitch,float height,float thickness,float factor) {
        using footprint::XY;
        std::vector<XY> shadow;
        float high=level;
        for(const auto& v:vertices)if(v.y>level) {
            shadow.push_back({v.x,v.z});
            high=std::max(high,v.y);
        }
        const auto disk=footprint::enclosing(std::move(shadow));
        if(!(disk.square>0 && high>level+2*pitch))throw NoSolid{};
        const auto center=disk.center;
        const double r=std::sqrt(disk.square);
        const float scale=height/(high-level);
        const float bottom=level-thickness/scale;
        // A digital disk centred on a grid corner has a single, angularly
        // monotone boundary. It can also be clipped by the grid rectangle.
        const XY anchor{std::round(center.x/pitch),std::round(center.z/pitch)};
        double cut=r*1.205/pitch;
        if(factor>0) {
            // Keep every planar cell touching the object, plus the half
            // diagonal to the centre of that cell. Unlike the entire
            // silhouette this lets wide arms overhang a small plinth.
            double support=0;
            for(size_t i=0;i<indices.size();i+=3) {
                const auto a=point(indices[i]),b=point(indices[i+1]),c=point(indices[i+2]);
                if(a.y==level && b.y==level && c.y==level)continue;
                for(auto p:{a,b,c})if(p.y==level) {
                    const XY offset=XY{p.x/pitch,p.z/pitch}-anchor;
                    support=std::max(support,offset.square());
                }
            }
            cut=std::max(2.,std::sqrt(support)+0.75);
        }
        std::vector<uint64_t> edges;
        size_t used=0;
        for(size_t i=0;i<indices.size();i+=3) {
            const auto a=point(indices[i]),b=point(indices[i+1]),c=point(indices[i+2]);
            if(a.y==level && b.y==level && c.y==level) {
                const XY mid{std::floor((a.x+b.x+c.x)/(3*pitch))+.5,std::floor((a.z+b.z+c.z)/(3*pitch))+.5};
                if((mid-anchor).square()>cut*cut)continue;
            }
            for(int j=0;j<3;j++) {
                const uint32_t u=indices[i+j],v=indices[i+(j+1)%3];
                if(vertices[u].y==level && vertices[v].y==level)
                    edges.push_back((uint64_t(std::min(u,v))<<32)|std::max(u,v));
            }
            for(int j=0;j<3;j++)indices[used++]=indices[i+j];
        }
        indices.resize(used);
        std::sort(edges.begin(),edges.end());
        struct Mark {uint32_t index;double angle;};
        std::vector<Mark> rim;
        double furthest=0;
        std::vector<bool> marked(vertices.size());
        for(size_t i=0;i<edges.size();i++) {
            if(i+1<edges.size() && edges[i+1]==edges[i]){i++;continue;}
            for(uint32_t j:{uint32_t(edges[i]>>32),uint32_t(edges[i])})if(!marked[j]) {
                marked[j]=true;
                const auto p=point(j);
                const XY off=XY{p.x,p.z}-center;
                if(!(off.square()>0))throw NoSolid{};
                furthest=std::max(furthest,off.square());
                rim.push_back({j,std::atan2(off.z,off.x)});
            }
        }
        if(rim.size()<4)throw NoSolid{};
        // A radial gap prevents zero-area triangles, even where an
        // angular sample lands exactly on a corner of the patch.
        const double minimum=std::sqrt(furthest)+std::max(0.10*pitch,0.0001*r);
        const double radius=factor>0 ? std::max(r*factor,minimum):r*1.5;
        if(!(radius*radius>furthest))throw NoSolid{};
        stand.shadowMM=float(2*r*scale);
        stand.minimumMM=float(2*minimum*scale);
        std::sort(rim.begin(),rim.end(),[](Mark a,Mark b){return a.angle<b.angle;});
        const double tau=6.2831853071795864769,unit=tau/512;
        const Pt up{0,1,0},down{0,-1,0};
        auto vertex=[&](double x,float y,double z) {
            vertices.push_back({float(x),y,float(z),0,0,0,0,0,0,1});
            return uint32_t(vertices.size()-1);
        };
        stand.fixedIndexCount=int32_t(indices.size());
        auto pole=vertex(center.x,bottom,center.z);
        struct Pair {uint32_t high,low;};
        auto ring=[&](double angle) {
            const double x=center.x+radius*std::cos(angle),z=center.z+radius*std::sin(angle);
            return Pair{vertex(x,level,z),vertex(x,bottom,z)};
        };
        Pair start=ring(rim.front().angle),left=start;
        for(size_t i=0;i<rim.size();i++) {
            const auto from=rim[i],to=rim[(i+1)%rim.size()];
            const bool last=i+1==rim.size();
            const double end=to.angle+(last?tau:0);
            if(!(end>from.angle && end-from.angle<1.6))throw NoSolid{};
            // Include the four extrema and subdivide long arcs. Avoid
            // duplicate vertices where a radial edge already hits a sample.
            auto connect=[&](Pair right) {
                const Pt out=point(left.low)+point(right.low)-point(pole)*2;
                tri(from.index,left.high,right.high,up);
                tri(left.high,left.low,right.low,out);
                tri(left.high,right.low,right.high,out);
                tri(pole,left.low,right.low,down);
                left=right;
            };
            for(int q=int(std::floor(from.angle/unit))+1;q*unit<end-1e-5;q++)
                if(q*unit>from.angle+1e-5)connect(ring(q*unit));
            connect(last?start:ring(end));
            tri(from.index,left.high,to.index,up);
        }
        // Compact unused corners of the old planar patch. Do not count
        // them as rejected islands from the original scan.
        std::vector<uint32_t> remap(vertices.size(),UINT32_MAX);
        for(auto index:indices)remap[index]=0;
        uint32_t compact=0;
        for(size_t i=0;i<vertices.size();i++)if(remap[i]==0) {
            vertices[compact]=vertices[i];
            remap[i]=compact++;
        }
        for(auto& index:indices)index=remap[index];
        vertices.resize(compact);
        stand.rimStart=int32_t(remap[pole]);
        return float(2*radius*scale);
    }

    double finalize(float objectHeight,float baseHeight,float pitch) {
        Bounds b;
        for(size_t i=0;i<vertices.size();i++) b.add(point(int(i)));
        const float total=objectHeight+baseHeight;
        if(b.size().y<pitch*2) throw NoSolid{};
        const float factor=total/b.size().y;
        // A narrow base can leave asymmetrical overhangs. Keep the centre
        // of the disk at the origin for the section and both live views.
        const Pt origin=stand.shadowMM>0 ? point(stand.rimStart):b.center();
        for(auto& v:vertices) {
            v.x=(v.x-origin.x)*factor;
            v.y=(v.y-b.lo.y)*factor;
            v.z=(v.z-origin.z)*factor;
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
            v.red=plinth?0.26f:0.77f;
            v.green=plinth?0.32f:0.81f;
            v.blue=plinth?0.44f:0.88f;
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
    // Track runs along X instead of queuing every voxel of a solid. Two
    // adjacent runs are connected only by a shared face (6-connectivity).
    // If asked to defer removal, give gaps the configured chance to seal.
    int keepMain(bool deferIslands=false) {
        struct Run {int start,end;};
        std::vector<Run> active,biggest;
        int n=0,count=0,largest=0;
        auto fill=[&](int i) {
            // Stamp and erosion margins guarantee empty boundary voxels.
            int first=i,last=i+1;
            while(vox[first-1]==1)--first;
            while(vox[last]==1)++last;
            std::fill(vox.begin()+first,vox.begin()+last,2);
            active.push_back({first,last});
            count+=last-first;
        };
        for(int start=0;start<int(vox.size());start++) {
            if(vox[start]!=1)continue;
            if(deferIslands && n) {
                for(auto& v:vox)if(v==2)v=1;
                return -1;
            }
            active.clear();count=0;fill(start);n++;
            for(size_t i=0;i<active.size();i++) {
                const auto run=active[i];
                for(int delta:{-w,w,-plane,plane}) {
                    for(int j=run.start+delta;j<run.end+delta;j++)if(vox[j]==1)fill(j);
                }
            }
            if(count>largest) {largest=count;active.swap(biggest);}
        }
        if(largest<48) throw NoSolid{};
        std::fill(vox.begin(),vox.end(),0);
        for(auto run:biggest)std::fill(vox.begin()+run.start,vox.begin()+run.end,1);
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

    // Seal gaps in the scan band before flooding the exterior. Erode by
    // exactly the dilation radius afterwards so the whole figure does
    // not grow by the size of the aperture. Keep narrow, connected parts.
    void closeOpenings(int amount) {
        if(!amount) {fillInterior();return;}
        std::vector<uint8_t> tmp(vox.size(),0);
        auto filter=[&](int count,int stride,bool grow) {
            for(int start=0;start<int(vox.size());start+=count*stride) {
                for(int offset=0;offset<stride;offset++) {
                    const int first=start+offset;
                    int sum=0;
                    for(int i=0;i<amount;i++)sum+=vox[first+i*stride];
                    for(int i=0;i<count;i++) {
                        if(i+amount<count)sum+=vox[first+(i+amount)*stride];
                        if(i-amount-1>=0)sum-=vox[first+(i-amount-1)*stride];
                        tmp[first+i*stride]=uint8_t(grow ? sum>0:sum==amount*2+1);
                    }
                }
            }
            vox.swap(tmp);
        };
        filter(w,1,true);filter(h,w,true);filter(d,plane,true);
        fillInterior();
        filter(d,plane,false);filter(h,w,false);filter(w,1,false);
    }

    // A missing patch can leave the entire inside connected to outside.
    // Flood filling alone then produces a wall enclosing a deep recess.
    // Sweep each unoriented lattice direction once. Credit a voxel only
    // when the line hits the current surface on BOTH sides. Compute all
    // votes before committing any fill, so a guess cannot support itself.
    void closeRecesses(int bridge) {
        if(bridge==0)return;
        std::vector<uint8_t> support(vox.size(),0);
        auto sweep=[&](int a,int b,int c) {
            const int stride=a+b*w+c*plane;
            auto length=[](int start,int size,int direction) {
                return direction==0?1000000:direction>0?size-start:start+1;
            };
            auto line=[&](int x,int y,int z) {
                const int start=index(x,y,z);
                int n=std::min({length(x,w,a),length(y,h,b),length(z,d,c)});
                int left=0,right=n-1;
                while(left<right && !vox[start+left*stride])left++;
                while(right>left && !vox[start+right*stride])right--;
                for(int t=left+1;t<right;t++)++support[start+t*stride];
            };
            const int x0=a>0?0:w-1,y0=b>0?0:h-1,z0=c>0?0:d-1;
            if(a)for(int z=0;z<d;z++)for(int y=0;y<h;y++)line(x0,y,z);
            if(b)for(int z=0;z<d;z++)for(int x=0;x<w;x++)if(!a || x!=x0)line(x,y0,z);
            if(c)for(int y=0;y<h;y++)for(int x=0;x<w;x++)if((!a || x!=x0) && (!b || y!=y0))line(x,y,z0);
        };
        sweep(1,0,0);
        for(int x=-1;x<=1;x++)sweep(x,1,0);
        for(int y=-1;y<=1;y++)for(int x=-1;x<=1;x++)sweep(x,y,1);
        const uint8_t required=bridge==1?12:10;
        bool changed=false;
        for(size_t i=0;i<vox.size();i++)if(!vox[i] && support[i]>=required) {
            vox[i]=1;
            changed=true;
        }
        if(changed)fillInterior();
    }

    // Two close feet can be joined accidentally when sealing holes. Search
    // the measured bottom band for a sustained, through-going gap, allowing
    // arbitrary yaw. Both sides must carry a substantial number of returns.
    // End the cut below the first observed bridge, never at the torso.
    struct Opening {
        std::vector<int> columns;
        int first=0,last=0;
    };
    Opening contactGap(const std::vector<Pt>& points,Bounds kept,
                            int cx,int cy,int cz,float spacing,int seal) const {
        const float span=kept.size().y;
        if(span<pitch*30)return {};
        const float band=kept.lo.y+span*.12f;
        std::vector<Pt> feet;
        for(auto p:points)if(kept.lo.y<=p.y && p.y<=band)feet.push_back(p);
        if(feet.size()<50)return {};
        const size_t flank=std::max<size_t>(15,feet.size()/9);
        float best=std::max({pitch*1.46f,spacing*1.2f,span*.009f});
        float middle=0;
        Pt axis{};
        std::vector<float> depths(feet.size());
        for(int i=0;i<36;i++) {
            const double yaw=i*3.141592653589793/36;
            Pt u{float(std::cos(yaw)),0,float(std::sin(yaw))};
            for(size_t j=0;j<feet.size();j++)depths[j]=feet[j].dot(u);
            std::sort(depths.begin(),depths.end());
            for(size_t j=flank;j<=feet.size()-flank;j++) {
                const float a=depths[j-1],b=depths[j];
                if(b-a<=best || a-depths.front()<pitch*3 || depths.back()-b<pitch*3)continue;
                best=b-a;middle=(a+b)*.5f;axis=u;
            }
        }
        if(axis.sq()<.5f || best>2*(seal+7)*pitch)return {};
        float top=kept.lo.y+span*.43f;
        const float clearance=best*.49f;
        for(auto p:points)if(p.y>=band && p.y<top && std::abs(axis.dot(p)-middle)<clearance)
            top=p.y;
        const int stop=std::min(h,cy+int(std::floor(top/pitch)))-1;
        const int start=std::max(0,cy+int(std::floor(kept.lo.y/pitch))-8);
        Opening result{{},start,stop};
        for(int z=2;z<d-2;z++)for(int x=2;x<w-2;x++) {
            const float across=((x-cx)*axis.x+(z-cz)*axis.z)*pitch;
            if(std::abs(across-middle)>=clearance)continue;
            result.columns.push_back(index(x,0,z));
        }
        return result;
    }
    void clearGap(const Opening& opening) {
        for(int column:opening.columns)for(int y=opening.first;y<opening.last;y++)
            vox[column+y*w]=0;
    }

    // Filter the volume before contouring so the exported STL and 3MF also
    // benefit from reduced stair steps. The half-cell isovalue stays fixed.
    void smooth(bool round,const Opening& opening) {
        // Remember the connected shape *after* removing detached samples,
        // closing gaps and separating contact patches. One bit per cell.
        std::vector<bool> support;
        if(round)support.assign(vox.begin(),vox.end());
        std::vector<uint8_t> tmp(vox.size(),0);
        for(int step:{1,w,plane}) {
            for(int i=step;i<int(vox.size())-step;i++) tmp[i]=vox[i-step]+2*vox[i]+vox[i+step];
            vox.swap(tmp);
        }
        if(round)for(int pass=0;pass<2;pass++)for(int step:{1,w,plane}) {
            for(int i=step;i<int(vox.size())-step;i++)
                tmp[i]=uint8_t((vox[i-step]+2*int(vox[i])+vox[i+step]+2)/4);
            vox.swap(tmp);
        }
        if(!round)return;
        // Don't let the filter bridge two soles. Check the body before
        // inserting the disk: its large surface can otherwise win the
        // later component selection and hide the loss of a thin handle.
        clearGap(opening);
        int count=0;
        for(size_t i=0;i<vox.size();i++) {
            tmp[i]=uint8_t(vox[i]>=32);
            count+=tmp[i];
        }
        vox.swap(tmp);
        const bool split=count<48 || keepMain(true)<0;
        vox.swap(tmp);
        if(split) {
            // Recover only occupied cells from the accepted volume. Give
            // narrow connections a small margin over the 31.5 isosurface.
            for(size_t i=0;i<vox.size();i++)if(support[i] && vox[i]<40)vox[i]=40;
        }
    }

    // A consistent tetrahedralization of every lattice cube avoids the
    // ambiguous checkerboard faces of conventional surface nets. A sub-integer
    // isovalue keeps the surface away from exact lattice corners.
    void contour(PrintMesh& mesh,int firstRow=0) const {
        constexpr float iso=31.5f;
        constexpr int tets[6][4]={{0,1,3,7},{0,3,2,7},{0,2,6,7},{0,6,4,7},{0,4,5,7},{0,5,1,7}};
        const int delta[8]={0,1,w,w+1,plane,plane+1,plane+w,plane+w+1};
        const Pt corners[8]={{0,0,0},{1,0,0},{0,1,0},{1,1,0},{0,0,1},{1,0,1},{0,1,1},{1,1,1}};
        std::vector<uint32_t> cache(size_t(plane)*2*7,UINT32_MAX);
        for(int z=0;z<d-1;z++) {
            auto next=cache.begin()+size_t((z+1)%2)*plane*7;
            std::fill(next,next+size_t(plane)*7,UINT32_MAX);
            for(int y=firstRow;y<h-1;y++) for(int x=0;x<w-1;x++) {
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
                    if(n==1 || m==1) {
                        // Explicit order makes the vertex table deterministic
                        // on both Clang and GCC as well as WebAssembly.
                        const uint32_t a=edge(0,0);
                        const uint32_t b=n==1?edge(0,1):edge(1,0);
                        const uint32_t c=n==1?edge(0,2):edge(2,0);
                        mesh.tri(a,b,c,direction);
                    } else {
                        uint32_t a=edge(0,0),b=edge(0,1),c=edge(1,1),d=edge(1,0);
                        mesh.tri(a,b,c,direction);
                        mesh.tri(a,c,d,direction);
                    }
                }
            }
        }
    }
};

struct Refit {
    int rejected=0;
    std::vector<uint32_t> samples;
};

RSPrint build(const std::vector<Pt>& points,Pt size,float sourcePitch,RSPrintPlan plan,float step,
              const uint8_t* rgb,int limit,Refit* refit,float factor) {
    auto mesh=std::make_unique<PrintMesh>();
    const bool automatic=plan.baseShape==3;
    float thickness=automatic?(factor>0 ? plan.baseHeightMM:5.f):plan.baseShape==0?0:plan.baseHeightMM;
    float requested=(plan.baseShape==0 || automatic)?0:plan.baseWidthMM;
    float radius=std::clamp(sourcePitch/step*0.8f+0.9f+0.53f*(plan.bridge-1),1.35f,4.2f);
    const int r=int(std::ceil(radius));
    const int base=thickness>0 && !automatic?std::max(2,int(std::round(thickness/step))):0;
    const int seal=(automatic || plan.baseShape==0)?std::clamp(int(std::round(size.y/step*
                       (plan.bridge==0?.0075f:plan.bridge==1?.017f:.033f))),1,6):0;
    const int bottom=4+seal;
    const int floor=bottom+base+r;
    const float maxFoot=std::hypot(size.x,size.z)+2*(r+3)*step;
    const float maxPad=base?std::max(requested,maxFoot):0;
    const int cx=int(std::ceil(std::max(size.x,maxPad)*0.5f/step))+r+5+seal;
    const int cz=int(std::ceil(std::max(size.z,maxPad)*0.5f/step))+r+5+seal;
    const int w=2*cx+1,d=2*cz+1,h=int(std::ceil(size.y/step))+floor+r+6+seal;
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
    int islands=grid.keepMain(seal>0);
    const bool joined=islands<0;
    if(joined) {
        // A missing band across a small object can split it in half. Give
        // closeOpenings a chance to join it before throwing away a half.
        grid.closeOpenings(seal);
        islands=grid.keepMain();
    }
    const bool recheck=refit && islands>0 && seal>0;
    if(recheck)refit->samples.reserve(points.size());
    int retained=0;
    Bounds kept;
    std::unique_ptr<printcolor::Samples> colors;
    if(rgb) {
        colors=std::make_unique<printcolor::Samples>();
        colors->samples.reserve(points.size());
    }
    for(size_t i=0;i<points.size();i++) {
        const auto p=points[i];
        const int x=cx+int(std::lround(p.x/step)),y=floor+int(std::lround(p.y/step)),z=cz+int(std::lround(p.z/step));
        if(grid.vox[grid.index(x,y,z)]!=0) {
            retained++;kept.add(p);
            if(recheck)refit->samples.push_back(uint32_t(i));
            if(colors) colors->add({p.x,p.y,p.z},rgb+3*i);
        }
    }
    const float fraction=float(retained)/points.size();
    if(fraction<0.20f) throw NoSolid{};
    if(recheck && retained>=24 && size_t(retained)<points.size()) {
        // A single stray return metres away can dominate the original
        // extent, step and colour search. Refit the original measurements
        // once the principal component has been identified.
        const Pt removed=size-kept.size();
        if(std::max({removed.x,removed.y,removed.z})>step*0.25f) {
            refit->rejected=islands;
            return {};
        }
    }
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
    if(!joined)grid.closeOpenings(seal);
    int level=0;
    Grid::Opening opening;
    if(automatic || plan.baseShape==0) {
        opening=grid.contactGap(points,kept,cx,floor,cz,sourcePitch,seal);
        grid.clearGap(opening);
        // The underside resting on the table is frequently invisible to
        // LiDAR. Seal each foot independently, even without a pedestal.
        // A 2D flood preserves empty space between separate contact patches.
        int minY=h,maxY=0;
        for(int i=0;i<int(grid.vox.size());i++)if(grid.vox[i]) {
            int y=(i/w)%h;
            minY=std::min(minY,y);maxY=std::max(maxY,y);
        }
        if(maxY-minY<r+2 || minY<2)throw NoSolid{};
        if(automatic)level=minY-1;
        const int contact=minY+std::max(1,int((maxY-minY)*0.016f));
        std::vector<uint8_t> support(w*d,0);
        for(int z=2;z<d-2;z++)for(int x=2;x<w-2;x++)
            for(int y=minY;y<=contact;y++)if(grid.vox[grid.index(x,y,z)]) {
                support[x+z*w]=1;break;
            }
        std::vector<int> outside{0};support[0]=2;
        for(size_t i=0;i<outside.size();i++) {
            const int pos=outside[i];
            for(int v:{pos-1,pos+1,pos-w,pos+w})if(v>=0 && v<w*d && !support[v]) {
                support[v]=2;
                outside.push_back(v);
            }
        }
        for(int z=2;z<d-2;z++)for(int x=2;x<w-2;x++)if(support[x+z*w]!=2) {
            for(int y=automatic?level:minY;y<=contact;y++) {
                const int idx=grid.index(x,y,z);
                if(grid.vox[idx])break;
                grid.vox[idx]=1;
            }
        }
        grid.fillInterior();
        grid.closeRecesses(plan.bridge);
        grid.clearGap(opening);
    }
    grid.smooth(automatic || plan.baseShape==0,opening);
    if(automatic) {
        for(int z=0;z<d;z++)for(int x=0;x<w;x++)
            grid.vox[grid.index(x,level,z)]=63; // isosurface at exactly half a cell
    }
    grid.contour(*mesh,level);
    std::vector<uint8_t>().swap(grid.vox);
    islands+=mesh->largest();
    const float topLevel=(level+.5f)*step;
    if(automatic)baseWidth=mesh->addStand(topLevel,step,size.y,thickness,factor);
    mesh->checkEdges();
    if(colors) {
        const float baseTop=automatic?topLevel+step*.001f:base?(bottom+base-0.20f)*step:0;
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
    if(automatic && (mm.x+.02f<baseWidth || mm.z+.02f<baseWidth))throw NoSolid{};
    RSSurface surface{mesh->vertices.data(),mesh->indices.data(),int32_t(mesh->vertices.size()),
                      int32_t(mesh->indices.size()),step*0.001f,mesh.release()};
    return {surface,mm.x,mm.z,mm.y,float(volume),baseWidth,fraction,islands,1};
}
} // namespace

static RSPrint printable(const float *xyz,const uint8_t *rgb,int32_t count,float sourcePitch,RSPrintPlan plan,int limit,float factor=0,int passes=2) {
    if(!xyz || count<24 || count>750000 || !(sourcePitch>=0.0001f && sourcePitch<=0.2f) ||
       !(plan.objectHeightMM>=5 && plan.objectHeightMM<=5000) ||
       plan.baseShape<0 || plan.baseShape>3 || plan.detail<0 || plan.detail>2 ||
       plan.bridge<0 || plan.bridge>2 || ((plan.baseShape==1 || plan.baseShape==2) && !(plan.baseHeightMM>=1 &&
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
        const float pad=(plan.baseShape==1 || plan.baseShape==2)?plan.baseWidthMM:0;
        float step=std::max({0.055f,std::max({size.x,size.y,size.z,pad})/cells,
                             inputPitch*(plan.detail==0?0.86f:plan.detail==1?0.61f:0.47f)});
        for(int attempt=0;attempt<5;attempt++) {
            try {
                Refit refit;
                auto result=build(points,size,inputPitch,plan,step,rgb,limit,passes>0?&refit:nullptr,factor);
                if(!refit.rejected)return result;
                std::vector<Pt>().swap(points);
                const size_t n=refit.samples.size();
                std::vector<float> subset;
                std::vector<uint8_t> colors;
                subset.reserve(n*3);
                if(rgb)colors.reserve(n*3);
                for(auto i:refit.samples) {
                    const uint32_t first=3*i;
                    for(uint32_t j=first;j<first+3;j++) {
                        subset.push_back(xyz[j]);
                        if(rgb)colors.push_back(rgb[j]);
                    }
                }
                std::vector<uint32_t>().swap(refit.samples);
                result=printable(subset.data(),rgb?colors.data():nullptr,int32_t(n),sourcePitch,plan,limit,factor,passes-1);
                if(!result.closed)return {};
                result.rejectedIslands+=refit.rejected;
                result.retainedFraction*=float(n)/count;
                if(result.retainedFraction<.20f) {rsFreePrint(result);return {};}
                return result;
            }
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
RSPrint rsPrintableFitted(const float *xyz,const uint8_t *rgb,int32_t count,float sourcePitch,
                         RSPrintPlan plan,int32_t maxMaterials,float factor) {
    if(plan.baseShape!=3 || !(factor>=0.5f && factor<=2.5f) ||
       !(plan.baseHeightMM>=1 && plan.baseHeightMM<=30) ||
       (maxMaterials!=0 && (!rgb || maxMaterials<2 || maxMaterials>8)))return {};
    return printable(xyz,maxMaterials?rgb:nullptr,count,sourcePitch,plan,maxMaterials,factor);
}
RSStandInfo rsPrintStandInfo(RSPrint model) {
    if(!model.closed || !model.surface.owner || !(model.baseWidthMM>0))return {};
    return static_cast<const PrintMesh*>(model.surface.owner)->stand;
}
RSPrintFit rsPrintFit(RSPrint model,const float *axes,int32_t editing) {
    const auto &s=model.surface;
    if(!model.closed || !s.vertices || s.vertexCount<=0 || !axes)return {};
    for(int i=0;i<9;++i)if(!std::isfinite(axes[i]))return {};
    const Pt right{axes[0],axes[1],axes[2]},up{axes[3],axes[4],axes[5]},back{axes[6],axes[7],axes[8]};
    const float low=std::numeric_limits<float>::lowest();
    RSPrintFit result{low,low,low,low,low};
    auto include=[&](Pt p) {
        const float x=p.dot(right),y=p.dot(up),z=p.dot(back);
        result.right=std::max(result.right,z+x);
        result.left=std::max(result.left,z-x);
        result.up=std::max(result.up,z+y);
        result.down=std::max(result.down,z-y);
        result.nearest=std::max(result.nearest,z);
    };
    const RSStandInfo stand=editing?rsPrintStandInfo(model):RSStandInfo{};
    const int first=stand.rimStart>0 && stand.rimStart<s.vertexCount-1 && stand.shadowMM>0
        ? stand.rimStart:s.vertexCount;
    for(int i=0;i<first;++i) {
        const auto &v=s.vertices[i];
        include({v.x,v.y,v.z});
    }
    if(first<s.vertexCount) {
        // The top surface stays put. Reserve the lowest possible underside
        // and the widest disk so neither slider can move the camera.
        const float scale=2.5f*stand.shadowMM/model.baseWidthMM;
        const float bottom=s.vertices[first+1].y-.030f;
        for(int i=first;i<s.vertexCount;++i) {
            const auto &v=s.vertices[i];
            include({v.x*scale,(i-first)%2?v.y:bottom,v.z*scale});
        }
    }
    return result;
}
RSPrintColors rsPrintColors(RSPrint model) {
    if(!model.closed || !model.surface.owner) return {0,-1,nullptr,nullptr};
    return static_cast<const PrintMesh*>(model.surface.owner)->materials.read();
}
void rsFreePrint(RSPrint model) {delete static_cast<PrintMesh*>(model.surface.owner);}

RSPrintSection rsPrintSection(RSPrint model,float zMM) {
    if(!model.closed || !model.surface.owner || !(zMM>=0 && zMM<model.heightMM)) return {};
    try {return printsection::slice(model.surface,zMM);}
    catch(...) {return {};}
}
void rsFreePrintSection(RSPrintSection section) {
    delete static_cast<printsection::Paths*>(section.owner);
}
