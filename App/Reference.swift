import Foundation

private func norm(_ a: V) -> Float { (a*a).sum().squareRoot() }
private func crossProduct(_ a: V, _ b: V) -> V {
    V(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x)
}

/// Fit one uniform scale. Translation and rotation remain anchored to scan start.
/// Three non-collinear references give two redundant distances for a residual.
struct ScaleFit {
    let factor: Float
    let measured: [Float]
    let reference: [Float]
    let errors: [Float]
    var largestResidual: Float { errors.map { abs($0) }.max() ?? 0 }
    var maxRelativeError: Float { zip(errors,reference).map { abs($0)/$1 }.max() ?? 0 }

    static func lengths(_ markers: [V]) -> [Float] {
        guard markers.count >= 2 else { return [] }
        var result = [norm(markers[1]-markers[0])]
        if markers.count >= 3 {
            result.append(norm(markers[2]-markers[0]))
            result.append(norm(markers[2]-markers[1]))
        }
        return result
    }

    init?(markers: [V], meters: [Float]) {
        guard markers.count==2 || markers.count==3 else { return nil }
        let lengths = Self.lengths(markers)
        guard lengths.count == meters.count, lengths.allSatisfy({ (0.03...1000).contains($0) }),
              meters.allSatisfy({ (0.03...1000).contains($0) }) else { return nil }
        if markers.count==3 {
            let sorted = meters.sorted()
            guard sorted[0]+sorted[1] > sorted[2] else { return nil }
            let area2 = norm(crossProduct(markers[1]-markers[0],markers[2]-markers[0]))
            guard area2 > lengths[0]*lengths[1]*0.04 else { return nil }
        }
        let numerator = zip(lengths,meters).reduce(Float.zero) { $0 + $1.0*$1.1 }
        let denominator = lengths.reduce(Float.zero) { $0+$1*$1 }
        let scale = numerator/denominator
        guard (0.5...2).contains(scale) else { return nil }
        measured = lengths
        reference = meters
        factor = scale
        errors = zip(lengths,meters).map { $0*scale-$1 }
    }
}

struct SphereMarker {
    let center: V
    let inliers: Int
    let rms: Float

    /// Robust known-radius Gauss-Newton refinement. The user taps the visible
    /// front of a sphere. Reject planar patches and poorly supported guesses.
    static func fit(points: [Point], surface: V, ray: V, radius: Float, voxel: Float) -> SphereMarker? {
        guard (0.01...1).contains(radius), radius >= voxel*2.7, (0.99...1.01).contains(norm(ray)) else { return nil }
        let near2 = (2.25*radius)*(2.25*radius)
        var region = [V]()
        for point in points {
            let delta = point.p-surface
            if (delta*delta).sum()<near2 { region.append(point.p) }
        }
        guard region.count >= 16 else { return nil }
        let threshold = min(0.20*radius,max(0.07*radius,0.8*voxel))
        var center = surface+ray*radius
        for pass in 0..<12 {
            var a = V.zero, b = V.zero, c = V.zero, gradient = V.zero
            let gate = pass<4 ? radius*0.44 : 2*threshold
            var n = 0
            for point in region {
                let v = center-point
                let l = norm(v)
                let e = l-radius
                guard l>1e-5, abs(e)<gate else { continue }
                let normal = v/l
                let t = e/gate
                let weight = (1-t*t)*(1-t*t)
                let wn = normal*weight
                a += wn*normal.x
                b += wn*normal.y
                c += wn*normal.z
                gradient -= wn*e
                n += 1
            }
            guard n >= 16 else { return nil }
            let det = (a*crossProduct(b,c)).sum()
            let trace = a.x+b.y+c.z
            guard det > 0.0007*trace*trace*trace else { return nil }
            let d = V((gradient*crossProduct(b,c)).sum(),
                      (gradient*crossProduct(c,a)).sum(),
                      (gradient*crossProduct(a,b)).sum())/det
            guard norm(d)<radius*0.55 else { return nil }
            center += d
            if norm(d) < 0.00001 && pass>=4 { break }
        }
        let delta = center-surface
        guard abs(norm(delta)-radius) < threshold, (delta*ray).sum() > 0.55*radius else { return nil }
        var n = 0, error: Float = 0
        var spread = V.zero
        var near = 0
        for point in region {
            let length = norm(point-center)
            if length<1.38*radius { near += 1 }
            if abs(length-radius) <= threshold {
                error += (length-radius)*(length-radius)
                spread += (point-center)/max(length,0.001)
                n += 1
            }
        }
        guard n >= 16, n*10 >= near*6, norm(spread)/Float(n)<0.80 else { return nil }
        return SphereMarker(center:center,inliers:n,rms:(error/Float(n)).squareRoot())
    }
}

extension Project {
    func calibrated(points: [Point],fit: ScaleFit) throws -> Project {
        let factor = fit.factor
        let scale = (scaleFromSensor ?? 1)*factor
        guard fit.maxRelativeError < 0.05, (0.01...100).contains(scale) else { throw RecordIssue.corrupt }
        var bounds = Bounds()
        let updated = points.map { point -> Point in
            let position = point.p*factor
            bounds.add(position)
            return Point(p:position,rgb:point.rgb,view:point.view)
        }
        guard (0..<3).allSatisfy({ abs(bounds.low[$0])<10000 && abs(bounds.high[$0])<10000 }) else { throw RecordIssue.corrupt }
        return try derived(points:updated,bounds:bounds,suffix:"Kalibriert") { result in
            result.scaleFromSensor = scale
            result.scanAxes = scanAxes?.rescaled(factor)
            result.flights = flights?.map { flight in flight.map { $0.rescaled(factor) } }
            result.target = target.map { $0*factor }
            result.radius = radius.map { $0*factor }
            result.voxelSize = (voxelSize ?? 0.01)*factor
            result.requestedVoxel = requestedVoxel.map { $0*factor }
            result.sections = sections?.map { $0.rescaled(factor) }
            result.measurements = measurements?.map { $0.rescaled(factor) }
            result.crop = Bounds(low:crop.low*factor,high:crop.high*factor)
        }
    }
}
