#include "Register.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <unordered_map>
#include <vector>

// Metric registration of two user-selected scans. No GPS translation is
// assumed. The reference scan and all scale factors remain unchanged.
namespace {
struct Vec {
    double x=0,y=0,z=0;
    Vec operator+(Vec p)const{return {x+p.x,y+p.y,z+p.z};}
    Vec operator-(Vec p)const{return {x-p.x,y-p.y,z-p.z};}
    Vec operator*(double s)const{return {x*s,y*s,z*s};}
    double dot(Vec p)const{return x*p.x+y*p.y+z*p.z;}
    Vec cross(Vec p)const{return {y*p.z-z*p.y,z*p.x-x*p.z,x*p.y-y*p.x};}
    double sq()const{return dot(*this);}
    bool valid()const{return std::abs(x)<10000 && std::abs(y)<10000 && std::abs(z)<10000;}
};
Vec point(const float* data,int i){return {data[i*3],data[i*3+1],data[i*3+2]};}

struct Pose {
    Vec x{1,0,0},y{0,1,0},z{0,0,1},t{};
    Vec rotate(Vec p)const {return x*p.x+y*p.y+z*p.z;}
    Vec apply(Vec p)const {return rotate(p)+t;}
    void write(float* m)const {
        int i=0;
        for(auto v:{x,y,z,t}) {
            m[i]=float(v.x);m[i+1]=float(v.y);m[i+2]=float(v.z);
            m[i+3]=i==12?1:0;
            i+=4;
        }
    }
};

struct Match {Vec src,dst;double weight;};

// Jacobi diagonalization of Horn's symmetric quaternion system. This uses the
// largest algebraic eigenvalue, including for three coplanar reference marks.
Pose solve(const std::vector<Match>& pairs,bool gravity) {
    Vec a{},b{};
    double sum=0;
    for(auto& p:pairs) {
        a=a+p.src*p.weight; b=b+p.dst*p.weight;
        sum+=p.weight;
    }
    a=a*(1/sum);b=b*(1/sum);
    double h[3][3]{};
    for(auto& p:pairs) {
        auto q=(p.src-a)*p.weight,r=p.dst-b;
        double u[]={q.x,q.y,q.z},v[]={r.x,r.y,r.z};
        for(int i=0;i<3;i++)for(int j=0;j<3;j++)h[i][j]+=u[i]*v[j];
    }
    Pose pose;
    if(gravity) {
        const double theta=std::atan2(h[2][0]-h[0][2],h[0][0]+h[2][2]);
        double c=std::cos(theta),s=std::sin(theta);
        pose.x={c,0,-s};pose.z={s,0,c};
    } else {
        const double tr=h[0][0]+h[1][1]+h[2][2];
        double d[4][4]{},v[4][4]{};
        d[0][0]=tr;
        for(int i=0;i<3;i++) {
            int j=(i+1)%3,k=(i+2)%3;
            d[i+1][0]=d[0][i+1]=h[j][k]-h[k][j];
            for(int r=0;r<3;r++)d[i+1][r+1]=h[i][r]+h[r][i]-(i==r ? tr:0);
        }
        for(int i=0;i<4;i++)v[i][i]=1;
        for(int sweep=0;sweep<18;sweep++) {
            bool tilted=false;
            for(int i=0;i<4;i++)for(int j=i+1;j<4;j++) {
                if(std::abs(d[i][j])<1e-14)continue;
                tilted=true;
                double theta=0.5*std::atan2(2*d[i][j],d[j][j]-d[i][i]);
                double c=std::cos(theta),s=std::sin(theta);
                auto turn=[&](double& u,double& w) {
                    double t=u*c-w*s;
                    w=u*s+w*c;
                    u=t;
                };
                for(int k=0;k<4;k++)turn(d[k][i],d[k][j]);
                for(int k=0;k<4;k++)turn(d[i][k],d[j][k]);
                for(int k=0;k<4;k++)turn(v[k][i],v[k][j]);
            }
            if(!tilted)break;
        }
        int j=0;
        for(int k=1;k<4;k++)if(d[k][k]>d[j][j])j=k;
        const double w=v[0][j],x=v[1][j],y=v[2][j],z=v[3][j];
        pose.x={1-2*(y*y+z*z),2*(x*y+z*w),2*(x*z-y*w)};
        pose.y={2*(x*y-z*w),1-2*(x*x+z*z),2*(y*z+x*w)};
        pose.z={2*(x*z+y*w),2*(y*z-x*w),1-2*(x*x+y*y)};
    }
    pose.t=b-pose.rotate(a);
    return pose;
}
bool spread(const float* data,int n,bool gravity) {
    double far=0,area=0,horizontal=0;
    for(int i=0;i<n;i++) {
        const Vec a=point(data,i);
        if(!a.valid())return false;
        for(int j=0;j<i;j++) {
            const Vec v=point(data,j)-a;
            if(v.sq()<.000225)return false;
            far=std::max(far,v.sq());
            horizontal=std::max(horizontal,v.x*v.x+v.z*v.z);
            for(int k=0;k<j;k++)area=std::max(area,v.cross(point(data,k)-a).sq());
        }
    }
    return far>.003 && area>.0025*far*far && (!gravity || horizontal>.0025);
}
RSRegistration stats(const std::vector<Match>& marks,const Pose& pose) {
    double sum=0,peak=0;
    for(const auto& p:marks) {
        double d=(pose.apply(p.src)-p.dst).sq();
        sum+=d;peak=std::max(peak,d);
    }
    return {1,0,float(std::sqrt(sum/marks.size())),float(std::sqrt(peak)),0,0,0};
}
bool seed(const float* fixed,const float* moving,int n,bool gravity,std::vector<Match>& marks,Pose& pose) {
    if(!fixed || !moving || n<3 || n>12 || !spread(fixed,n,gravity) || !spread(moving,n,gravity))return false;
    for(int i=0;i<n;i++)marks.push_back({point(moving,i),point(fixed,i),1});
    pose=solve(marks,gravity);
    return true;
}

struct Key {
    int x,y,z;
    bool operator==(const Key& k)const{return x==k.x && y==k.y && z==k.z;}
};
struct Hash {
    size_t operator()(const Key& k)const {
        return size_t(uint32_t(k.x)*73856093u ^ uint32_t(k.y)*19349663u ^ uint32_t(k.z)*83492791u);
    }
};
struct Bin { Vec mean{};int n=0; };
struct Evaluation {
    double loss=0,squares=0;
    int count=0,total=0;
    double rms()const {return std::sqrt(squares/std::max(1,count));}
    double ratio()const{return double(count)/std::max(1,total);}
};
struct Index {
    double cell;
    std::unordered_map<Key,Bin,Hash> table;
    Key key(Vec p)const{return {int(std::floor(p.x/cell)),int(std::floor(p.y/cell)),int(std::floor(p.z/cell))};}
    Index(const float* data,int count,double grid):cell(grid) {
        table.reserve(std::min(count,240000));
        for(int i=0;i<count;i++) {
            auto p=point(data,i);
            auto& bin=table[key(p)];
            bin.mean=bin.mean+(p-bin.mean)*(1./(++bin.n));
        }
    }
    Evaluation evaluate(const float* raw,int count,const Pose& pose,std::vector<Match>* pairs)const {
        if(pairs)pairs->clear();
        const int stride=std::max(1,(count+17999)/18000);
        const double limit=cell*cell;
        Evaluation score;
        for(int i=0;i<count;i+=stride) {
            Vec src=point(raw,i),p=pose.apply(src);
            Key k=key(p);
            double best=limit;
            Vec hit;
            for(int dx=-1;dx<=1;dx++)for(int dy=-1;dy<=1;dy++)for(int dz=-1;dz<=1;dz++) {
                auto it=table.find(Key{k.x+dx,k.y+dy,k.z+dz});
                if(it==table.end())continue;
                double d=(it->second.mean-p).sq();
                if(d<best){best=d;hit=it->second.mean;}
            }
            score.total++;
            score.loss+=best;
            if(best<limit) {
                score.squares+=best;
                score.count++;
                if(pairs) {
                    const double w=1-best/limit;
                    pairs->push_back({src,hit,w*w});
                }
            }
        }
        return score;
    }
};

double diff(const Pose& a,const Pose& b,const std::vector<Match>& marks) {
    double v=0;
    for(const auto& p:marks)v=std::max(v,(a.apply(p.src)-b.apply(p.src)).sq());
    return std::sqrt(v);
}
}

RSRegistration rsRegister(const float* fixed,const float* moving,int32_t n,int32_t gravity,float* out) {
    if(!out)return {};
    try {
        Pose pose;
        std::vector<Match> marks;
        if(!seed(fixed,moving,n,gravity,marks,pose))return {};
        pose.write(out);
        return stats(marks,pose);
    } catch(...) {return {};}
}

RSRegistration rsPolish(const float* fixed,int32_t nr,const float* moving,int32_t nm,
                        const float* targets,const float* picks,int32_t n,int32_t gravity,
                        float voxel,float* out) {
    if(!out || !fixed || !moving || nr<50 || nm<50 || nr>750000 || nm>750000 ||
       !(voxel>=.0001f && voxel<=1.f))return {};
    try {
        for(int i=0;i<nr;i++)if(!point(fixed,i).valid())return {};
        for(int i=0;i<nm;i++)if(!point(moving,i).valid())return {};
        std::vector<Match> marks,pairs;
        Pose base;
        if(!seed(targets,picks,n,gravity,marks,base))return {};
        const auto initial=stats(marks,base);
        if(initial.largest>std::max(.08f,2*voxel))return {};
        Pose guess=base;
        Evaluation start,finish;
        double fine=std::clamp(double(voxel)*1.8,.008,.075);
        for(int pass=0;pass<2;pass++) {
            double grid=pass==0 ? std::max(.035,fine*1.7):fine;
            Index ref(fixed,nr,grid);
            start=ref.evaluate(moving,nm,base,nullptr);
            for(int iteration=0;iteration<10;iteration++) {
                const auto score=ref.evaluate(moving,nm,guess,&pairs);
                if(score.count<40 || score.ratio()<.07)break;
                for(auto p:marks) {
                    p.weight=.02*score.count/double(n);
                    pairs.push_back(p);
                }
                Pose candidate=solve(pairs,gravity);
                const double change=diff(candidate,guess,marks);
                guess=candidate;
                if(change<.00003)break;
            }
            finish=ref.evaluate(moving,nm,guess,nullptr);
        }
        const double trace=guess.x.dot(base.x)+guess.y.dot(base.y)+guess.z.dot(base.z);
        const auto final=stats(marks,guess);
        // The fit must also improve coverage-adjusted error. Repeated features
        // or tiny overlapping patches may not override the human landmarks.
        const bool aligned=finish.ratio()>.35 && finish.loss<start.loss*.74;
        const double tolerance=aligned ? std::clamp(2.5*voxel,.018,.05):std::clamp(1.5*voxel,.012,.05);
        const bool improved=finish.count>=40 && finish.ratio()>=.10 &&
            finish.count>=.96*start.count && finish.loss<start.loss*.996 && trace>2.993 &&
            diff(base,guess,marks)<std::clamp(3.*voxel,.025,.08) &&
            final.largest<=initial.largest+tolerance;
        auto result=improved ? final:initial;
        const auto& score=improved ? finish:start;
        (improved ? guess:base).write(out);
        result.status=improved ? 2:1;
        result.matched=score.count;
        result.overlap=float(score.ratio());
        result.before=float(start.rms());
        result.after=float(score.rms());
        return result;
    } catch(...) {return {};}
}
