import Foundation

/// Survey axes X, Y, Z expressed in ARKit's right-handed, Y-up coordinates.
/// The scale is uniform: preserving angles keeps image projection meaningful.
struct Placement: Equatable {
    var pivot=V.zero
    var turns=V.zero   // degrees, fixed survey axes X then Y then Z
    var shift=V.zero   // metres, survey axes
    var factor:Float=1

    static func survey(_ p:V) -> V {V(p.x,-p.z,p.y)}
    static func scene(_ p:V) -> V {V(p.x,p.z,-p.y)}
    var axes:ScanAxes {
        let a=turns*(Float.pi/180)
        let x=ScanAxes(up:V(0,cos(a.x),sin(a.x)),back:V(0,-sin(a.x),cos(a.x)))
        let y=ScanAxes(right:V(cos(a.y),-sin(a.y),0),up:V(sin(a.y),cos(a.y),0))
        var rigid=x.followed(by:y).followed(by:.yaw(a.z))
        rigid.origin=pivot-rigid.rotate(pivot*factor)+Self.scene(shift)
        return rigid
    }
    var changed:Bool {
        shift != .zero || turns != .zero || factor != 1
    }
    var valid:Bool {
        (0.01...100).contains(factor) && (0..<3).allSatisfy{abs(turns[$0])<=360 && abs(shift[$0])<=9999} && axes.valid
    }
    func image(_ p:V) -> V {axes.move(p*factor)}
    func envelope(_ region:Bounds) -> Bounds {
        let rigid=axes
        var output=Bounds()
        for i in 0..<8 {
            let p=V((i&1)==0 ? region.low.x:region.high.x,
                    (i&2)==0 ? region.low.y:region.high.y,
                    (i&4)==0 ? region.low.z:region.high.z)
            output.add(rigid.move(p*factor))
        }
        return output
    }
    /// Run once on the selected points. An axis-aligned box corner can be
    /// far below the lowest actual point after a tilt.
    func aligned(_ points:[Point],center:Bool,ground:Bool) throws -> Self {
        guard !points.isEmpty,valid else {throw RecordIssue.corrupt}
        let rigid=axes
        var extent=Bounds()
        for (i,p) in points.enumerated() {
            if i&0x3fff==0 {try Task.checkCancellation()}
            extent.add(rigid.move(p.p*factor))
        }
        var result=self
        if center {
            result.shift.x-=extent.center.x
            result.shift.y+=extent.center.z
        }
        if ground {result.shift.z-=extent.low.y}
        guard result.valid else {throw RecordIssue.corrupt}
        return result
    }
    func sections(_ items:[SectionRecord]) -> [SectionRecord] {
        let rigid=axes
        return items.compactMap {rigid.transform($0.rescaled(factor))}
    }
}

extension Project {
    func placed(_ change:Placement,points:[Point]) throws -> Project {
        let f=change.factor
        let scale=(scaleFromSensor ?? 1)*f
        let voxel=(voxelSize ?? 0.01)*f
        let requested=requestedVoxel.map{$0*f}
        guard change.valid,!points.isEmpty,(0.01...100).contains(scale),
              (0.00001...10).contains(voxel),(0.00001...10).contains(requested ?? voxel)
        else {throw RecordIssue.corrupt}
        let rigid=change.axes
        let combined=(scanAxes ?? ScanAxes()).rescaled(f).followed(by:rigid)
        guard combined.valid else {throw RecordIssue.corrupt}
        var extent=Bounds()
        var data=[Point]()
        data.reserveCapacity(points.count)
        for (i,p) in points.enumerated() {
            if i&0x3fff==0 {try Task.checkCancellation()}
            let position=rigid.move(p.p*f)
            extent.add(position)
            data.append(Point(p:position,rgb:p.rgb,view:p.facing(rigid.rotate(p.direction))))
        }
        guard (0..<3).allSatisfy({abs(extent.low[$0])<10000 && abs(extent.high[$0])<10000}) else {
            throw RecordIssue.corrupt
        }
        let measured=measurements?.map {old in
            var item=old
            item.marks=old.marks.map {rigid.move($0*f)}
            return item
        }
        let views=flights?.map {flight in flight.map {$0.rescaled(f).followed(by:rigid)}}
        let aim=target.map {rigid.move($0*f)}
        guard measured?.allSatisfy(\.valid) != false,views?.allSatisfy(\.valid) != false,
              aim.map({v in (0..<3).allSatisfy {abs(v[$0])<10000}}) != false else {throw RecordIssue.corrupt}
        let cuts=sections.map(change.sections)
        let rawWasKept=points.count==count
        let standing=rigid.up.y>0.999999
        let straight=abs(rigid.right.x)>0.999999 || abs(rigid.right.z)>0.999999
        return try derived(points:data,bounds:extent,suffix:"Transformiert",
                           transformHeader:{ h in try rigid.update(&h,projectScale:scale) }) { result in
            result.scaleFromSensor=scale
            result.voxelSize=voxel
            result.requestedVoxel=requested
            result.radius=radius.map {$0*f}
            result.target=aim
            result.hasViewData=hasViewData==true || points.contains(where:{$0.view != 0}) ? true:nil
            result.scanAxes=combined
            result.groundAligned=abs(extent.low.y)<0.00001 ||
                (groundAligned==true && standing && abs(rigid.origin.y)<0.00001)
            result.wallAligned=wallAligned==true && standing && straight
            result.measurements=measured
            result.sections=cuts
            result.flights=views
            if !rawWasKept {result.cleanedGeometry=true}
            if rawWasKept {result.meshRecipe=meshRecipe}
        }
    }
}
