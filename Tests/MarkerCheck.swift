import Foundation

func testMarkers() throws {
    let markers = [V(-1,0,-1),V(1,0,-1),V(-1,0,-3)]
    let known: [Float] = [2.04,2.04,2.04*sqrt(2)]
    guard let fit = ScaleFit(markers:markers,meters:known) else { preconditionFailure("three targets") }
    precondition(abs(fit.factor-1.02)<0.00001 && fit.largestResidual<0.00001)
    precondition(ScaleFit(markers:Array(markers.prefix(2)),meters:[2.04]) != nil)
    precondition(ScaleFit(markers:[.zero,V(1,0,0),V(2,0,0)],meters:[1,2,1]) == nil)
    precondition(ScaleFit(markers:markers,meters:[2,2,5]) == nil)
    let target = V(0.13,0.07,-0.75)
    let r: Float = 0.06
    var samples = [Point]()
    let color = SIMD3<UInt8>(255,255,255)
    for i in 0..<290 {
        let t = Float(i)/290, a = Float(i)*2.399963
        let z = 1-1.24*t
        let lateral = sqrt(1-z*z)
        let unit = V(lateral*cos(a),lateral*sin(a),z)
        let position = target+unit*(r+0.0014*cos(a*3.1))
        samples.append(Point(p:position,rgb:color))
    }
    var plane = [Point]()
    for x in -18...18 {
        for y in -18...18 {
            let pos = target+V(Float(x)*0.007,Float(y)*0.007,-0.065)
            plane.append(Point(p:pos,rgb:color))
        }
    }
    let seed = target+V(0.008,0,0.059)
    let ray = V(0,0,-1)
    guard let fitted = SphereMarker.fit(points:samples+plane,surface:seed,ray:ray,radius:r,voxel:0.005) else {
        preconditionFailure("sphere on background")
    }
    let d = fitted.center-target
    precondition((d*d).sum().squareRoot() < 0.002)
    precondition(SphereMarker.fit(points:plane,surface:target+V(0,0,-0.065),ray:ray,radius:r,voxel:0.005)==nil)
    precondition(SphereMarker.fit(points:samples,surface:seed,ray:ray,radius:0.01,voxel:0.01)==nil)
    var bounds = Bounds()
    let pts = ([V.zero]+markers).map { point -> Point in
        bounds.add(point)
        return Point(p:point,rgb:color)
    }
    var p = Project(name:"References",extent:bounds,crop:bounds,count:pts.count,radius:1,voxelSize:0.01)
    p.target = V(0,0,-1)
    p.crop.high.z = -1
    try p.save(pts)
    defer { try? FileManager.default.removeItem(at:p.folder) }
    let copy = try p.calibrated(points:pts,fit:fit)
    defer { try? FileManager.default.removeItem(at:copy.folder) }
    let new = try copy.load(), original = try p.load()
    precondition(new.first?.p == .zero && new[1].p == markers[0]*fit.factor)
    precondition(original[1].p == markers[0] && copy.id != p.id)
    precondition(copy.target?.z == -fit.factor && copy.crop.high.z == -fit.factor)
    print("Three targets, fitted sphere, plane rejection, scale, crop and origin OK")
}
