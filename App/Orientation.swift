import Foundation

private func crossAxes(_ a:V,_ b:V) -> V {
    V(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x)
}
private func unitAxes(_ v:V) -> V { v/max(0.000001,sqrt((v*v).sum())) }

extension ScanAxes {
    // All calculations are in metres, using AR's +Y up, camera looking down -Z.
    // Survey and point file exporters already convert (x, y, z) -> (x, -z, y).
    static func yaw(_ a:Float) -> Self {
        let c=cos(a),s=sin(a)
        return Self(right:V(c,0,-s),back:V(s,0,c))
    }
    static func level(_ normal:V,through p:V,toward d:V) -> Self {
        let n=unitAxes(normal)
        let axis=crossAxes(n,d)
        let s=sqrt((axis*axis).sum()),c=max(-1,min(1,(n*d).sum()))
        let u=s>0.000001 ? axis/s:V(1,0,0)
        func apply(_ v:V) -> V {
            let swivel=crossAxes(u,v)*s
            return v*c+swivel+u*((u*v).sum()*(1-c))
        }
        var result=Self(right:apply(V(1,0,0)),up:apply(V(0,1,0)),back:apply(V(0,0,1)))
        result.origin.y = -result.rotate(p).y
        return result
    }
    var inverse:Self {
        var inv=Self(right:V(right.x,up.x,back.x),up:V(right.y,up.y,back.y),back:V(right.z,up.z,back.z))
        inv.origin = -inv.rotate(origin)
        return inv
    }
    func followed(by next:Self) -> Self {
        // Remove sub-ulp scale drift from repeated edits without altering scale.
        let x=unitAxes(next.rotate(right))
        let z=unitAxes(crossAxes(x,next.rotate(up)))
        return Self(right:x,up:crossAxes(z,x),back:z,origin:next.move(origin))
    }
    func applying(_ p:Point) -> Point {
        let n=rotate(p.direction)
        return Point(p:move(p.p),rgb:p.rgb,view:p.facing(n))
    }
    func update(_ h:inout FrameHeader,projectScale:Float) throws {
        let scale=h.metricScale(projectScale)
        guard (0.01...100).contains(scale),valid else {throw RecordIssue.corrupt}
        let shift=origin/scale
        var m=h.cameraToScan
        for i in [0,4,8,12] {
            var v=rotate(V(m[i],m[i+1],m[i+2]))
            if i==12 {v+=shift}
            m[i]=v.x;m[i+1]=v.y;m[i+2]=v.z
        }
        h.cameraToScan=m
        h.target=h.target.map {rotate($0)+shift}
        try h.validate()
    }

    /// Section records store only axis-aligned planes. Preserve all those that
    /// can still be represented. Arbitrarily tilted cuts remain in the source.
    func transform(_ old:SectionRecord) -> SectionRecord? {
        let along:V
        let embed:(SIMD2<Double>)->V
        switch old.axis {
        case "Z":
            along=up
            embed={V(Float($0.x),old.level,-Float($0.y))}
        case "Y":
            along = -back
            embed={V(Float($0.x),Float($0.y),-old.level)}
        default:
            along=right
            embed={V(old.level,Float($0.y),-Float($0.x))}
        }
        var record=old
        let flatten:(V)->V
        if abs(along.y)>0.999999 && abs(along.x)+abs(along.z)<0.0001 {
            record.axis="Z";flatten={V($0.x,-$0.z,$0.y)}
        } else if abs(along.z)>0.999999 && abs(along.x)+abs(along.y)<0.0001 {
            record.axis="Y";flatten={V($0.x,$0.y,-$0.z)}
        } else if abs(along.x)>0.999999 && abs(along.y)+abs(along.z)<0.0001 {
            record.axis="X";flatten={V(-$0.z,$0.y,$0.x)}
        } else {return nil}
        record.level=flatten(move(embed(.zero))).z
        record.marks=old.marks.map {
            let p=flatten(move(embed($0)))
            return SIMD2<Double>(Double(p.x),Double(p.y))
        }
        if let room=old.room {
            guard up.y>0.999999 else {return nil}
            record.room?.floor=room.floor+Double(origin.y)
        }
        return record.valid ? record:nil
    }
}

enum SurfaceRole:Int,CaseIterable {
    case base,wall,floor
    var name:String {
        switch self {case .base:return "Standfläche";case .wall:return "Wand";case .floor:return "Boden"}
    }
}
struct Alignment {
    var axes=ScanAxes()
    var ground=false
    var wall=false
    var reset=false
    var picked:V?
    var count=0
    var deviation:Float=0
    var usable:Bool {ground || wall}

    private static func buffer(_ points:[Point]) -> [RSMapPoint] {
        points.map {RSMapPoint(x:$0.p.x,y:$0.p.y,z:$0.p.z,rgb:0,view:$0.view)}
    }
    static func room(_ points:[Point],pitch:Float,eyeY:Float) -> Self {
        guard points.count<=Cloud.limit else {return Self()}
        let result=rsRoomBasis(buffer(points),Int32(points.count),pitch,eyeY)
        var a=Self(axes:.yaw(result.angle),ground:result.floorPatches>0,wall:result.wallPatches>0)
        a.axes.origin.y = -result.level
        a.count=Int(result.floorPatches+result.wallPatches)
        a.deviation=max(result.levelError,result.wallError)
        return a
    }
    static func pick(_ points:[Point],pitch:Float,hit:V,ray:V,role:SurfaceRole,extent:Bounds) -> Self? {
        guard points.count<=Cloud.limit else {return nil}
        let data=buffer(points)
        let v=extent.high-extent.low
        let diagonal=sqrt((v*v).sum())
        let size=role == .base ? max(0.028,min(0.18,diagonal*0.14)):0.32
        let radius=min(0.65,max(size,pitch*6))
        for r in [radius,radius*0.6,min(1,radius*1.6)] {
            let plane=rsLocalPlane(data,Int32(data.count),pitch,[hit.x,hit.y,hit.z],r,Int32(role.rawValue))
            guard plane.support>=12 else {continue}
            let center=V(plane.x,plane.y,plane.z)
            var normal=V(plane.nx,plane.ny,plane.nz)
            var a=Self(picked:hit,count:Int(plane.support),deviation:plane.error)
            switch role {
            case .floor:
                if normal.y<0 {normal = -normal}
                a.axes = .level(normal,through:center,toward:V(0,1,0))
                a.ground=true
            case .base:
                // The visible side of the chosen patch should face down.
                if (normal*ray).sum()>0 {normal = -normal}
                a.axes = .level(normal,through:center,toward:V(0,-1,0))
                a.ground=true
            case .wall:
                let angle=atan2(normal.z,normal.x).remainder(dividingBy:.pi/2)
                a.axes = .yaw(angle)
                a.wall=true
            }
            if a.axes.valid {return a}
        }
        return nil
    }
}

extension Project {
    /// Each new basis owns its poses. Captured depth and colour stay immutable,
    /// even if the derived tree uses hard links for the large image files.
    func oriented(_ fit:Alignment,points:[Point],automatic:Bool=false) throws -> Project {
        let axes=fit.axes
        guard axes.valid,!points.isEmpty else {throw RecordIssue.corrupt}
        var extent=Bounds()
        let data=points.map { point -> Point in
            let p=axes.applying(point)
            extent.add(p.p)
            return p
        }
        guard (0..<3).allSatisfy({abs(extent.low[$0])<10000 && abs(extent.high[$0])<10000}) else {
            throw RecordIssue.corrupt
        }
        let previous=scanAxes ?? ScanAxes()
        let combined=previous.followed(by:axes)
        guard combined.valid else {throw RecordIssue.corrupt}
        let scale=scaleFromSensor ?? 1
        let measured=measurements?.map { old in
            var item=old
            item.marks=old.marks.map(axes.move)
            return item
        }
        guard measured?.allSatisfy(\.valid) != false else {throw RecordIssue.corrupt}
        return try derived(points:data,bounds:extent,suffix:fit.reset ? "Scanstart":"Ausgerichtet",
                           transformHeader:{ h in try axes.update(&h,projectScale:scale) }) { result in
            if automatic {
                result.rootProjectID=nil
                result.parentProjectID=nil
                result.name=name
                result.date=date
                result.favorite=favorite
            }
            result.hasViewData = hasViewData==true || points.contains(where:{$0.view != 0}) ? true:nil
            result.scanAxes=fit.reset ? nil:combined
            result.groundAligned=fit.reset ? nil:(fit.ground || (groundAligned==true && abs(axes.origin.y)<0.00001 && axes.up.y>0.999999))
            result.wallAligned=fit.reset ? nil:(fit.wall || (wallAligned==true && axes.right.x>0.999999 && axes.up.y>0.999999))
            result.target=target.map(axes.move)
            result.measurements=measured
            result.flights=flights?.map { flight in flight.map { $0.followed(by:axes) } }
            result.sections=sections?.compactMap(axes.transform)
            if points.count != count {result.cleanedGeometry=true}
        }
    }

    /// Called only on a fresh, finalized camera draft before it becomes visible.
    /// The recoverable draft stays complete until its replacement has committed.
    func aligningNewRoom(_ points:[Point]) -> Project {
        guard radius==nil,personMask != true,scanAxes==nil,points.count==count else {return self}
        let fit=Alignment.room(points,pitch:voxelSize ?? 0.01,eyeY:0)
        guard fit.usable,let output=try? oriented(fit,points:points,automatic:true) else {return self}
        try? FileManager.default.removeItem(at:folder)
        return output
    }
}
