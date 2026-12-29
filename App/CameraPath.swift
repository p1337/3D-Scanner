import Foundation

private func pathLength(_ v:V) -> Float {sqrt((v*v).sum())}
private func pathCross(_ a:V,_ b:V) -> V {V(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x)}

/// Shortest-arc interpolation with a stable branch for half turns.
struct FilmRotation {
    var q:SIMD4<Float>

    init(_ raw:SIMD4<Float>) {q=raw/max(1e-8,sqrt((raw*raw).sum()))}

    init(x:V,y:V,z:V) {
        let trace=x.x+y.y+z.z
        if trace>0 {
            self.init(SIMD4<Float>(y.z-z.y,z.x-x.z,x.y-y.x,1+trace))
        } else if x.x>y.y && x.x>z.z {
            self.init(SIMD4<Float>(1+x.x-y.y-z.z,y.x+x.y,z.x+x.z,y.z-z.y))
        } else if y.y>z.z {
            self.init(SIMD4<Float>(y.x+x.y,1+y.y-x.x-z.z,z.y+y.z,z.x-x.z))
        } else {
            self.init(SIMD4<Float>(z.x+x.z,z.y+y.z,1+z.z-x.x-y.y,x.y-y.x))
        }
    }

    func angle(_ other:Self) -> Float {2*acos(min(1,abs((q*other.q).sum())))}
    func turn(_ other:Self,_ amount:Float) -> Self {
        let cosine=(q*other.q).sum()
        let b=cosine<0 ? -other.q:other.q
        if abs(cosine)>0.9995 {return Self(q+(b-q)*amount)}
        let angle=acos(abs(cosine))
        return Self(q*sin((1-amount)*angle)+b*sin(amount*angle))
    }

    func rotate(_ p:V) -> V {
        let axis=V(q.x,q.y,q.z)
        let cr=pathCross(axis,p)*2
        return p+cr*q.w+pathCross(axis,cr)
    }
}

enum PathError:LocalizedError {
    case needImages, stationary
    var errorDescription:String? {
        switch self {
        case .needImages:return "Für eine Kamerafahrt brauchst du mindestens zwei gespeicherte Ansichten. Alternativ ein 360°-Video wählen."
        case .stationary:return "Die Kameraposition hat sich zu wenig verändert. Probiere stattdessen ein 360°-Video."
        }
    }
}

struct CameraPath {
    private struct Key {
        let time:Double
        let focal:SIMD2<Float>
        let scale:Float
        var position:V
        var rotation:FilmRotation
        var cut:Bool

        init(_ h:FrameHeader,scale:Float,cut:Bool) throws {
            try h.validate()
            let m=h.cameraToScan
            let factor=h.metricScale(scale)
            let eye=V(m[12],m[13],m[14])*factor
            guard (0.000001...1e6).contains(factor),pathLength(eye)<20000 else {throw RecordIssue.corrupt}
            self.scale=factor
            self.time=h.seconds
            self.position=eye
            // The camera is captured in native landscape coordinates but the
            // phone and saved image are upright. Right = +Y, up = -X.
            self.rotation=FilmRotation(x:V(m[4],m[5],m[6]),y:V(-m[0],-m[1],-m[2]),z:V(m[8],m[9],m[10]))
            self.focal=SIMD2<Float>(2*h.intrinsics.y,2*h.intrinsics.x)
            self.cut=cut
        }
    }

    private let keys:[Key]
    private let original:[Key]
    private let progress:[Double]
    let distance:Float
    let cuts:Int
    var count:Int {keys.count}

    static func load(_ project:Project) throws -> CameraPath {
        let skip=Set(project.excludedFrames ?? [])
        let boundaries=Set(project.cameraCuts ?? [])
        var poses=[FrameHeader]()
        var cuts=Set<Int>()
        var crossed=false
        for item in try project.frames() {
            try Task.checkCancellation()
            if boundaries.contains(item.id) {crossed=true}
            guard !skip.contains(item.id) else {continue}
            if crossed && !poses.isEmpty {cuts.insert(poses.count)}
            crossed=false
            poses.append(try item.header())
        }
        return try CameraPath(poses,scale:project.scaleFromSensor ?? 1,starts:cuts)
    }

    /// 'starts' contains zero-based indices into the included input. A
    /// break, long acquisition gap or an implausible jump is a hard cut.
    init(_ frames:[FrameHeader],scale:Float=1,starts:Set<Int>=[]) throws {
        guard frames.count>=2 else {throw PathError.needImages}
        guard (0.01...100).contains(scale),frames.count<=FrameItem.maxCount else {throw RecordIssue.corrupt}
        var raw=[Key]()
        var traveled:Float=0,turned:Float=0
        var boundaries=0
        for (i,h) in frames.enumerated() {
            var next=try Key(h,scale:scale,cut:i>0 && starts.contains(i))
            if let prev=raw.last {
                let dt=next.time-prev.time
                let move=pathLength(next.position-prev.position)
                let radians=prev.rotation.angle(next.rotation)
                if dt<=0 || dt>5 || move>max(0.7,1.9*Float(dt))*max(next.scale,prev.scale) || radians>2.2 {
                    next.cut=true
                }
                if next.cut {boundaries+=1}
                else {traveled+=move;turned+=radians}
            }
            raw.append(next)
        }
        guard traveled>0.008*scale || turned>0.025 || boundaries>0 else {throw PathError.stationary}
        // One symmetric pass over adjacent measured poses removes high
        // frequency jitter. Displacement is capped at 2 cm in sensor units.
        var filtered=raw
        for i in 1..<(raw.count-1) where !raw[i].cut && !raw[i+1].cut {
            let a=raw[i-1],m=raw[i],b=raw[i+1]
            let f=Float((m.time-a.time)/(b.time-a.time))
            let correction=a.position+(b.position-a.position)*f-m.position
            let amount=min(0.22,0.02*m.scale/max(1e-8,pathLength(correction)))
            filtered[i].position=m.position+correction*amount
            let smooth=a.rotation.turn(b.rotation,f)
            let t=min(0.22,Float(0.035)/max(1e-7,m.rotation.angle(smooth)))
            filtered[i].rotation=m.rotation.turn(smooth,t)
        }
        var weights=[Double](repeating:0,count:filtered.count)
        for i in 1..<filtered.count {
            let a=filtered[i-1],b=filtered[i]
            let d=pathLength(b.position-a.position)/max(1e-6,max(a.scale,b.scale))
            let r=0.36*a.rotation.angle(b.rotation)
            // Progress approximates constant speed under translation and pan,
            // independent of measurement frequency. Do not travel through cuts.
            let step=b.cut ? Float(0.06):max(0.001,sqrt(d*d+r*r))
            weights[i]=weights[i-1]+Double(step)
        }
        let total=weights[weights.count-1]
        original=raw
        keys=filtered
        progress=weights.map{$0/total}
        distance=traveled
        cuts=boundaries
    }

    func camera(fraction:Double,aspect:Float,zoom:Float=1,textured:Bool=false,smooth:Bool=true) -> Orbit.Camera {
        let t=fraction.isFinite ? min(1,max(0,fraction)):0
        var lo=0,hi=keys.count-1
        while hi-lo>1 {
            let mid=(lo+hi)/2
            if progress[mid]<=t {lo=mid} else {hi=mid}
        }
        let frames=smooth ? keys:original
        let a=frames[lo],b=frames[hi]
        let u=Float((t-progress[lo])/(progress[hi]-progress[lo]))
        let f=b.cut ? (u<0.5 ? Float(0):Float(1)):min(1,max(0,u))
        let rotation=a.rotation.turn(b.rotation,f)
        let p=a.position+(b.position-a.position)*f
        let k=a.focal+(b.focal-a.focal)*f
        let ratio=min(4,max(0.25,aspect))
        let lens=min(k.x,k.y/ratio)*max(0.6,min(1.7,zoom))
        let near=max(0.0001,0.012*(a.scale+(b.scale-a.scale)*f))
        return Orbit.Camera(right:SIMD4(rotation.rotate(V(1,0,0)),lens),
                            up:SIMD4(rotation.rotate(V(0,1,0)),textured ? 1:0),
                            forward:SIMD4(rotation.rotate(V(0,0,-1)),near),eye:SIMD4(p,ratio))
    }
}

struct FilmRange {
    var start=0.0
    var end=1.0
    var reverse=false
    var zoom:Float=1

    func position(_ t:Double) -> Double {
        let f=max(0,min(1,t))
        return start+(end-start)*(reverse ? 1-f:f)
    }
}

enum FilmShape:String,CaseIterable {
    case wide="16∶9",square="1∶1",portrait="9∶16",upright="3∶4"
    var width:Int {self == .wide ? 1920:1080}
    var height:Int {self == .upright ? 1440:self == .portrait ? 1920:1080}
    var aspect:Float {Float(width)/Float(height)}
}
