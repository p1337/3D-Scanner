import Foundation

/// Fit the observed support, rather than a box with eight mostly empty
/// corners. A long room gets a high oblique view down its long axis.
/// The last pass tests every point, including small disconnected features.
struct ProjectFit {
    let target:V
    let eye:V
    let right:V
    let up:V
    let back:V
    let distance:Float
    let tanX:Float
    let tanY:Float

    private struct Basis {
        let r:V
        let u:V
        let b:V
        init(_ yaw:Float,_ pitch:Float) {
            let ct=cos(pitch),st=sin(pitch),cy=cos(yaw),sy=sin(yaw)
            r=V(cy,0,-sy)
            u=V(-sy*st,ct,-cy*st)
            b=V(sy*ct,st,cy*ct)
        }
        func project(_ p:V)->V {V((p*r).sum(),(p*u).sum(),(p*b).sum())}
    }

    private struct Support {
        var a=SIMD4<Float>(repeating:-.infinity)
        var nearest = -Float.infinity
        mutating func add(_ p:V,_ tx:Float,_ ty:Float) {
            let x=p.x/tx,y=p.y/ty
            a.x=max(a.x,p.z+x)
            a.y=max(a.y,p.z-x)
            a.z=max(a.z,p.z+y)
            a.w=max(a.w,p.z-y)
            nearest=max(nearest,p.z)
        }
        func fit(_ tx:Float,_ ty:Float,_ pad:Float)->V {
            let d=max((a.x+a.y)*0.5,(a.z+a.w)*0.5,nearest)
            return V((a.x-a.y)*0.5*tx,(a.z-a.w)*0.5*ty,max(0.05,d+pad))
        }
    }

    static func choose(points:[Point],bounds:Bounds,width:Float,height:Float)->Self? {
        guard width>1,height>1,!points.isEmpty else {return nil}
        let center=bounds.center
        let size=bounds.high-bounds.low
        let span=max(size.x,size.y,size.z)
        guard span.isFinite,span>0.0001 else {return nil}
        let tanHalf=tan(Float.pi*53/360)
        let tx=tanHalf*width/height*0.94
        let ty=tanHalf*max(0.39,min(0.75,(height-356)/height))
        let pad=max(0.002,span*0.025)
        let long=max(size.x,size.z),short=min(size.x,size.z)
        let flat=long>size.y*1.35 && short>max(0.08*long,size.y*0.24)
        var winner=Basis(0,0.168)
        if flat {
            // Compare occupied projected area. This favors a legible floor
            // plan over a tiny strip and avoids an edge-on view of one wall.
            let step=max(1,points.count/3500)
            let sample=stride(from:0,to:points.count,by:step).map {points[$0].p-center}
            var best = -Float.infinity
            let axis:Float=size.x>size.z ? .pi/2:0
            for pitch:Float in [0.83,1.12,1.33] {
                for yaw:Float in [axis,axis-0.18,axis+0.18,axis-0.50,axis+0.50,axis+Float.pi/2] {
                    let orientation=Basis(yaw,pitch)
                    var limits=Support()
                    for value in sample {limits.add(orientation.project(value),tx,ty)}
                    let fit=limits.fit(tx,ty,pad)
                    var xx:Float=0,yy:Float=0,xy:Float=0,sx:Float=0,sy:Float=0
                    for value in sample {
                        let p=orientation.project(value)
                        let x=(p.x-fit.x)/(fit.z-p.z),y=(p.y-fit.y)/(fit.z-p.z)
                        xx+=x*x
                        yy+=y*y
                        xy+=x*y
                        sx+=x
                        sy+=y
                    }
                    let n=Float(sample.count)
                    let vx=xx-sx*sx/n,vy=yy-sy*sy/n,c=xy-sx*sy/n
                    let area=max(0,vx*vy-c*c)
                    let heightUse=min(1,sqrt(max(0,vy)/n)*3/ty)
                    let score=area*(0.15+0.85*heightUse*heightUse)
                    if score>best {best=score;winner=orientation}
                }
            }
        }
        var support=Support()
        for point in points {support.add(winner.project(point.p-center),tx,ty)}
        let fit=support.fit(tx,ty,pad)
        let target=center+winner.r*fit.x+winner.u*fit.y
        return ProjectFit(target:target,eye:target+winner.b*fit.z,right:winner.r,up:winner.u,back:winner.b,
                          distance:fit.z,tanX:tx,tanY:ty)
    }
}
