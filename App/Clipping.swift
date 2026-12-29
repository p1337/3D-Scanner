import Foundation

/// User-facing coordinates are identical to the metric point-cloud export.
/// SceneKit and the camera store Y-up coordinates.
enum ClipKind:String,CaseIterable {
    case box="Box",plane="Ebene",sphere="Kugel",brush="Pinsel"
    var shaderID:Float {
        switch self {case .box:return 0;case .plane:return 1;case .sphere:return 2;case .brush:return 3}
    }
}
enum ClipSide:Int,CaseIterable {
    case west,east,back,front,bottom,top
    var upper:Bool {rawValue%2==1}
    var axis:Int {rawValue/2}
    var name:String {["X−","X+","Y−","Y+","Z−","Z+"][rawValue]}
}

struct ClipRegion:Equatable {
    var kind:ClipKind
    var low,high,center:V
    var normal=V(0,0,1)
    var level:Float
    var radius:Float
    var inverted=false
    var ghost=true
    var side:ClipSide = .bottom

    static func local(_ p:V) -> V {V(p.x,-p.z,p.y)}
    static func scene(_ p:V) -> V {V(p.x,p.z,-p.y)}
    static func minPoint(_ b:Bounds) -> V {V(b.low.x,-b.high.z,b.low.y)}
    static func maxPoint(_ b:Bounds) -> V {V(b.high.x,-b.low.z,b.high.y)}
    init(_ bounds:Bounds,kind:ClipKind = .box) {
        self.kind=kind
        low=Self.minPoint(bounds)
        high=Self.maxPoint(bounds)
        center=Self.local(bounds.center)
        let size=high-low
        radius=max(0.001,sqrt((size*size).sum())*0.26)
        level=center.z
    }
    var direction:V {
        var n=V.zero
        n[side.axis]=1
        return n
    }
    var handle:V {
        switch kind {
        case .box:
            var a=(high+low)*0.5
            a[side.axis]=value
            return a
        case .plane:return center+normal*(level-(normal*center).sum())
        case .sphere:return center+V(radius,0,0)
        case .brush:return center
        }
    }
    var handleDirection:V {
        switch kind {
        case .box:return direction
        case .plane:return normal
        case .sphere:return V(1,0,0)
        case .brush:return .zero
        }
    }
    var value:Float {
        get {
            switch kind {
            case .box:return side.upper ? high[side.axis]:low[side.axis]
            case .plane:return level
            case .sphere:return radius
            case .brush:return 0
            }
        }
        set {
            switch kind {
            case .box:
                if side.upper {high[side.axis]=max(low[side.axis],newValue)}
                else {low[side.axis]=min(high[side.axis],newValue)}
            case .plane:level=newValue
            case .sphere:radius=max(0.0001,newValue)
            case .brush:break
            }
        }
    }
    func limits(_ bounds:Bounds) -> ClosedRange<Float> {
        let start=Self.minPoint(bounds),end=Self.maxPoint(bounds)
        switch kind {
        case .box:
            let i=side.axis
            return side.upper ? low[i]...end[i]:start[i]...high[i]
        case .plane:
            let scale=end-start
            let length=Float(0.5)*(abs(normal.x*scale.x)+abs(normal.y*scale.y)+abs(normal.z*scale.z))
            let zero=(Self.local(bounds.center)*normal).sum()
            return (zero-length)...(zero+length)
        case .sphere:
            var far=V.zero
            for i in 0..<3 {far[i]=max(abs(center[i]-start[i]),abs(center[i]-end[i]))}
            return 0.0001...max(0.001,sqrt((far*far).sum()))
        case .brush:return 0...1
        }
    }
    mutating func clamp(_ bounds:Bounds) {
        let range=limits(bounds)
        value=max(range.lowerBound,min(range.upperBound,value))
    }
    @inline(__always) func keeps(_ point:V) -> Bool {
        let p=Self.local(point)
        let inside:Bool
        switch kind {
        case .box:
            inside=p.x>=low.x && p.x<=high.x && p.y>=low.y && p.y<=high.y && p.z>=low.z && p.z<=high.z
        case .plane:inside=(p*normal).sum()>=level
        case .sphere:
            let diff=p-center
            inside=(diff*diff).sum()<=radius*radius
        case .brush:return true
        }
        return inside != inverted
    }
    func classify(_ points:[Point]) throws -> [UInt8] {
        var mask=[UInt8](repeating:0,count:points.count)
        for i in points.indices {
            if i&0x3fff==0 {try Task.checkCancellation()}
            mask[i]=keeps(points[i].p) ? 1:0
        }
        return mask
    }
    /// Plane through a selected patch. Fit in 3D without assuming horizontal
    /// floors or vertical walls. Orient its kept half-space toward the camera.
    mutating func fit(_ points:[Point],at hit:V,ray:V,pitch:Float,bounds:Bounds) throws {
        guard points.count>=12,points.count<=Cloud.limit else {throw CleaningProblem.noPlane}
        let map=points.map{RSMapPoint(x:$0.p.x,y:$0.p.y,z:$0.p.z,rgb:0,view:$0.view)}
        let dimension=bounds.high-bounds.low
        let span=sqrt((dimension*dimension).sum())
        let search=min(0.45,max(pitch*6,min(0.3,max(0.035,span*0.09))))
        for r in [search,search*0.55,min(0.7,search*1.6)] {
            let plane=rsLocalPlane(map,Int32(map.count),pitch,[hit.x,hit.y,hit.z],r,0)
            guard plane.support>=12 else {continue}
            var n=V(plane.nx,plane.ny,plane.nz)
            guard (n*n).sum()>0.99 else {continue}
            if (n*ray).sum()>0 {n = -n}
            normal=Self.local(n)
            center=Self.local(V(plane.x,plane.y,plane.z))
            level=(center*normal).sum()
            clamp(bounds)
            return
        }
        throw CleaningProblem.noPlane
    }
}

/// A frozen camera for one brush stroke. Pixel positions use the same logical
/// points as the finger, independent of screen scale or film orientation.
struct BrushCamera {
    var eye:V
    var horizontal:V
    var vertical:V
    var forward:V
    var screen:SIMD2<Float>
    var ortho:Bool
    var depthTolerance:Float
    var cull:Bool
    var offset=SIMD2<Float>.zero

    func projected(_ point:Point) -> V? {
        let rel=point.p-eye
        let z=(rel*forward).sum()
        guard z>0.00001 else {return nil}
        if cull && (point.direction*(ortho ? forward:rel)).sum()>0 {return nil}
        let scale=ortho ? Float(1):1/z
        let xy=SIMD2((rel*horizontal).sum(),(rel*vertical).sum())*scale+screen*0.5+offset
        guard xy.x>=0,xy.y>=0,xy.x<screen.x,xy.y<screen.y else {return nil}
        return V(xy.x,xy.y,z)
    }
}

struct BrushStroke {
    let camera:BrushCamera
    let centers:[SIMD2<Float>]
    let radius:Float
    let through:Bool
    let keepPainted:Bool

    /// Rasterize a round-ended polyline, then compare samples to the front
    /// depth in local screen cells. An occluded wall survives a surface brush.
    func classify(_ points:[Point]) throws -> [UInt8] {
        guard (1...4096).contains(camera.screen.x),(1...4096).contains(camera.screen.y),
              (1...200).contains(radius),!centers.isEmpty else {throw CleaningProblem.invalid}
        let w=Int(ceil(camera.screen.x)),h=Int(ceil(camera.screen.y))
        var paint=[UInt8](repeating:0,count:w*h)
        var previous=centers[0]
        for (i,p) in centers.enumerated() {
            if i&63==0 {try Task.checkCancellation()}
            guard p.x.isFinite,p.y.isFinite,abs(p.x)<10000,abs(p.y)<10000 else {throw CleaningProblem.invalid}
            let x0=max(0,Int(floor(min(p.x,previous.x)-radius)))
            let x1=min(w,Int(ceil(max(p.x,previous.x)+radius)))
            let y0=max(0,Int(floor(min(p.y,previous.y)-radius)))
            let y1=min(h,Int(ceil(max(p.y,previous.y)+radius)))
            let axis=p-previous
            let inv=1/max(0.0001,(axis*axis).sum())
            if x1>x0 && y1>y0 {
                for j in y0..<y1 {
                    for k in x0..<x1 where paint[j*w+k]==0 {
                        let v=SIMD2<Float>(Float(k)+0.5,Float(j)+0.5)-previous
                        let t=min(1,max(0,(v*axis).sum()*inv))
                        let d=v-axis*t
                        if (d*d).sum()<=radius*radius {paint[j*w+k]=1}
                    }
                }
            }
            previous=p
        }
        let stride=(w+3)/4
        var depth=[Float](repeating:.infinity,count:stride*((h+3)/4))
        if !through {
            for i in points.indices {
                if i&0x3fff==0 {try Task.checkCancellation()}
                if let p=camera.projected(points[i]) {
                    let k=Int(p.y)/4*stride+Int(p.x)/4
                    depth[k]=min(depth[k],p.z)
                }
            }
        }
        var keep=[UInt8](repeating:keepPainted ? 0:1,count:points.count)
        var any=false
        var transform=camera
        if through {transform.cull=false}
        for i in points.indices {
            if i&0x3fff==0 {try Task.checkCancellation()}
            guard let p=transform.projected(points[i]),paint[Int(p.y)*w+Int(p.x)] != 0 else {continue}
            if !through && p.z>depth[Int(p.y)/4*stride+Int(p.x)/4]+camera.depthTolerance {continue}
            keep[i]=keepPainted ? 1:0
            any=true
        }
        guard any else {throw CleaningProblem.unchanged}
        return keep
    }
}
