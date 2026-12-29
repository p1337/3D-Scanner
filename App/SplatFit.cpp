#include "SplatMath.hpp"
#include <cstring>

namespace {
using namespace gaussian;
struct Pixel {
    V goal{},rgb{};
    float z=0,transmission=1;
};
struct Ellipse {
    int index=0;
    float depth=0, x=0, y=0, xx=0, xy=0, yy=0;
    int x0=0,x1=0,y0=0,y1=0;
};
struct Camera {
    V right,up,back,position;
    float fx,fy,cx,cy,scale;
    int width,height;
    bool project(const RSGaussian& s,Ellipse& e) const {
        const V v=point(s)-position;
        const float z=-v.dot(back);
        if(!(z>=0.15f*scale && z<=5.2f*scale)) return false;
        const float u=v.dot(right)/z, t=v.dot(up)/z;
        const float x=fx*u+cx,y=cy-fy*t;
        if(!(x>=-20 && x<width+20 && y>=-20 && y<height+20)) return false;
        // J * R * diag(sigma^2) * R' * J' plus a subpixel low-pass term.
        const V jx=(right+back*u)*(fx/z), jy=(up+back*t)*(-fy/z);
        const Quaternion q=rotation(s);
        const V a=q.rotate({s.sx,0,0}),b=q.rotate({0,s.sy,0}),c=q.rotate({0,0,s.sz});
        const V ax{a.dot(jx),b.dot(jx),c.dot(jx)},ay{a.dot(jy),b.dot(jy),c.dot(jy)};
        const float xx=ax.sq()+0.24f,yy=ay.sq()+0.24f,xy=ax.dot(ay);
        const float determinant=xx*yy-xy*xy;
        if(!(determinant>1.e-5f)) return false;
        const float rx=std::min(20.f,3*std::sqrt(xx)), ry=std::min(20.f,3*std::sqrt(yy));
        e.x=x;e.y=y;
        e.x0=std::max(0,int(std::ceil(x-rx)));
        e.x1=std::min(width-1,int(std::floor(x+rx)));
        e.y0=std::max(0,int(std::ceil(y-ry)));
        e.y1=std::min(height-1,int(std::floor(y+ry)));
        e.depth=z;
        e.xx=yy/determinant;
        e.yy=xx/determinant;
        e.xy=-2*xy/determinant;
        return e.x1>=e.x0 && e.y1>=e.y0;
    }
};
template<typename Apply>
void draw(const Ellipse& e,int width,float pitch,Pixel *pixels,Apply apply) {
    for(int y=e.y0;y<=e.y1;y++) {
        const float dy=y-e.y, y2=e.yy*dy*dy;
        for(int x=e.x0;x<=e.x1;x++) {
            const int i=y*width+x;
            const auto& p=pixels[i];
            if(p.z<=0 || p.transmission<0.002f ||
               std::abs(e.depth-p.z)>std::max(2.4f*pitch,p.z*0.036f)) continue;
            const float dx=x-e.x;
            const float q=e.xx*dx*dx+e.xy*dy*dx+y2;
            if(q>9) continue;
            apply(i,std::exp(-0.5f*std::max(0.f,q)));
        }
    }
}
}

// Differentiable front-to-back compositing of projected ellipses, gated by
// measured depth. One bounded stochastic update per camera. A second pass
// reproduces transmission, so no per-pixel lists of splats are retained.
RSFitResult rsFitSplats(RSSplats scene,const uint8_t *rgbd,int32_t size,int32_t w,int32_t h,
                         const float *k,const float *m,float scale,float learningRate) {
    using namespace gaussian;
    if(!scene.owner || !scene.data || !rgbd || !k || !m || !(scale>=0.01f && scale<=100) ||
       !(learningRate>=0 && learningRate<=1) || w<8 || h<8 || w>2048 || h>2048 ||
       w*h>1500000 || size!=w*h*8 || !(k[0]>0 && k[0]<=12 && k[1]>0 && k[1]<=12 &&
       k[2]>=0 && k[2]<=1 && k[3]>=0 && k[3]<=1)) return {};
    try {
        auto& data=static_cast<Scene*>(scene.owner)->gaussians;
        const Camera camera{{m[0],m[1],m[2]},{m[4],m[5],m[6]},{m[8],m[9],m[10]},
                            {m[12]*scale,m[13]*scale,m[14]*scale},k[0]*w,k[1]*h,
                            k[2]*w-0.5f,k[3]*h-0.5f,scale,w,h};
        std::vector<Pixel> pixels(w*h);
        for(int i=0;i<w*h;i++) {
            const uint8_t *p=rgbd+i*8;
            if(!p[7] || p[7]>3) continue;
            float z;
            std::memcpy(&z,p,4);
            if(!(z>=0.2f && z<=5)) continue;
            pixels[i].z=z*scale;
            pixels[i].goal={p[4]/255.f,p[5]/255.f,p[6]/255.f};
        }
        std::vector<Ellipse> visible;
        visible.reserve(data.size());
        for(int i=0;i<int(data.size());i++) {
            Ellipse e;
            e.index=i;
            if(camera.project(data[i],e)) visible.push_back(e);
        }
        std::sort(visible.begin(),visible.end(),[](const auto& a,const auto& b){return a.depth<b.depth;});
        for(const auto& e:visible) {
            const auto& value=data[e.index];
            const V c=color(value);
            draw(e,w,scene.pitch,pixels.data(),[&](int i,float g) {
                auto& p=pixels[i];
                const float a=value.alpha*g;
                p.rgb=p.rgb+c*(a*p.transmission);
                p.transmission*=1-a;
            });
        }
        RSFitResult result{};
        double loss=0;
        std::vector<V> tail(w*h),residual(w*h);
        for(int i=0;i<w*h;i++) {
            auto& p=pixels[i];
            if(p.z<0.01f || p.transmission>0.85f) {p.z=0;continue;}
            // Neutral background. Its contribution is differentiated together
            // with that of all the gaussians behind the current sample.
            tail[i]=p.rgb+V{0.04f,0.06f,0.08f}*p.transmission;
            residual[i]=tail[i]-p.goal;
            loss+=residual[i].sq();
            result.pixels++;
            p.transmission=1;
        }
        if(!result.pixels) return {};
        result.meanSquaredError=float(loss/(result.pixels*3));
        if(!learningRate) return result;
        for(const auto& e:visible) {
            auto& value=data[e.index];
            const V c=color(value);
            V gradient{};
            float da=0,support=0;
            draw(e,w,scene.pitch,pixels.data(),[&](int i,float g) {
                auto& p=pixels[i];
                const float a=value.alpha*g;
                const float weight=p.transmission*a;
                tail[i]=tail[i]-c*weight;
                const V dAlpha=(c*p.transmission-tail[i]*(1/std::max(0.001f,1-a)))*g;
                // Robust loss limits the effect of colour misregistration.
                const V error=residual[i];
                const float confidence=1/std::sqrt(1+error.sq()*4);
                gradient=gradient+error*(weight*confidence);
                da+=error.dot(dAlpha)*confidence;
                support+=weight;
                p.transmission*=1-a;
            });
            if(support<0.008f) continue;
            const float step=learningRate/(0.08f+support);
            auto changed=[](float channel,float delta){return std::clamp(channel-std::clamp(delta,-0.13f,0.13f),0.f,1.f);};
            value.red=changed(c.x,gradient.x*step);
            value.green=changed(c.y,gradient.y*step);
            value.blue=changed(c.z,gradient.z*step);
            value.alpha=std::clamp(value.alpha-std::clamp(da*step*0.3f,-0.045f,0.045f),0.10f,0.985f);
            result.updated++;
        }
        return result;
    } catch(...) {return {};}
}
