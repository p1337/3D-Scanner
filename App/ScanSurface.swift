import Foundation

/// A display/recovery snapshot owns no sensor buffer and cannot hold the
/// mutable map alive. A complete copy recalculates bounds after retirements.
struct SurfaceSample {
    let points:[Point]
    let extent:Bounds
    let voxel:Float
    let target:V?
}

final class ScanSurface {
    private let map:UnsafeMutableRawPointer
    let maxRange:Float
    let minimum:Int
    let radius:Float?
    private(set) var target:V?
    private(set) var count=0
    private(set) var pitch:Float
    private(set) var corrected=0
    private(set) var retired=0
    private(set) var latest=RSMapStats()

    init?(pitch:Float,maxRange:Float=5,minimum:Int=1,adaptive:Bool=false,radius:Float?=nil) {
        guard (0...2).contains(minimum),
              let ptr=rsMapCreate(pitch,maxRange,adaptive ? 1:0,Int32(Cloud.limit)) else {return nil}
        map=ptr
        self.pitch=pitch
        self.maxRange=maxRange
        self.minimum=minimum
        self.radius=radius
        rsMapConfidence(ptr,Int32(minimum))
    }
    deinit {rsMapFree(map)}

    func setAppearance(_ mode:Int) {rsMapPaintMode(map,Int32(clamping:mode))}

    /// Geometry is copied out while this map still owns the current depth
    /// raster. The renderer never holds a camera buffer or a mutable C pointer.
    func coverMesh(_ image:Data) -> (Data,Data)? {
        let n=image.count/4
        guard n>0,n<=350_000,image.count==n*4 else {return nil}
        var vertices=Data(count:n*28)
        var triangles=Data(count:n*24)
        let count=image.withUnsafeBytes { (rgba:UnsafeRawBufferPointer) in
            vertices.withUnsafeMutableBytes { (v:UnsafeMutableRawBufferPointer) in
                triangles.withUnsafeMutableBytes { (t:UnsafeMutableRawBufferPointer) in
                    rsMapTriangles(map,rgba.bindMemory(to:UInt8.self).baseAddress,Int32(n),
                                   v.bindMemory(to:Float.self).baseAddress,Int32(n*7),
                                   t.bindMemory(to:UInt32.self).baseAddress,Int32(n*6))
                }
            }
        }
        guard count>=3 else {return nil}
        triangles.count=Int(count)*4
        return (vertices,triangles)
    }

    @discardableResult
    func clip(target:V?,bounds:Bounds?=nil) -> Bool {
        let sphere:[Float]? = radius.flatMap { r in target.map { [$0.x,$0.y,$0.z,r] } }
        let box:[Float]? = bounds.map { [$0.low.x,$0.low.y,$0.low.z,$0.high.x,$0.high.y,$0.high.z] }
        guard rsMapClip(map,sphere,box) != 0 else {return false}
        self.target=target
        return true
    }

    private func record(_ stats:RSMapStats) throws {
        guard stats.count>=0 else {throw RecordIssue.corrupt}
        count=Int(stats.count)
        pitch=stats.pitch
        latest=stats
        retired+=Int(stats.retired)
    }

    func replay(_ h:FrameHeader,pixels:Data,scale:Float,align:Bool) throws -> [Float]? {
        let k=h.intrinsics
        var pose=h.cameraToScan
        let stats=pixels.withUnsafeBytes { bytes in
            rsMapReplay(map,bytes.bindMemory(to:UInt8.self).baseAddress,Int32(bytes.count),
                        Int32(h.width),Int32(h.height),[k.x,k.y,k.z,k.w],scale,h.cameraToScan,
                        &pose,align ? 1:0,h.gray ? 1:0)
        }
        try record(stats)
        if stats.full != 0 {throw RecordIssue.tooManyPoints}
        // Tiny round-off from sensor scaling does not constitute a correction.
        guard align,zip(pose,h.cameraToScan).contains(where:{abs($0.0-$0.1)>0.00001}) else {return nil}
        corrected+=1
        return pose
    }

    func sample(limit:Int=Cloud.limit) -> SurfaceSample {
        var packed=[RSMapPoint](repeating:RSMapPoint(),count:min(max(limit,0),count))
        let capacity=Int32(packed.count)
        let n=Int(rsMapCopy(map,&packed,capacity))
        var bounds=Bounds()
        let points=packed.prefix(n).map { raw -> Point in
            let p=V(raw.x,raw.y,raw.z)
            bounds.add(p)
            let rgb=SIMD3<UInt8>(UInt8(truncatingIfNeeded:raw.rgb),UInt8(truncatingIfNeeded:raw.rgb>>8),
                                 UInt8(truncatingIfNeeded:raw.rgb>>16))
            return Point(p:p,rgb:rgb,view:raw.view)
        }
        return SurfaceSample(points:points,extent:bounds,voxel:pitch,target:target)
    }

    func checkpoint(_ draft:Draft) throws {
        guard count>0 else {return}
        var bytes=Data(count:count*15)
        guard bytes.withUnsafeMutableBytes({ (b:UnsafeMutableRawBufferPointer) in
            rsMapJournal(map,b.baseAddress,Int32(b.count))
        })==1 else {throw RecordIssue.corrupt}
        try draft.snapshot(bytes,voxel:pitch,target:target)
        try draft.checkpoint()
    }

    #if os(iOS)
    func align(depth:DepthSnapshot,camera:simd_float4x4) -> (simd_float4x4,RSMapFit) {
        var pose=camera
        let fit=withUnsafeBytes(of:camera) { a in
            withUnsafeMutableBytes(of:&pose) { b in
                rsMapAlign(map,depth.value,a.bindMemory(to:Float.self).baseAddress,b.bindMemory(to:Float.self).baseAddress)
            }
        }
        if fit.applied != 0 {corrected+=1}
        return (pose,fit)
    }

    func stabilize(_ pixels:inout Data,pose:simd_float4x4,time:Double) {
        _=withUnsafeBytes(of:pose) { p in
            pixels.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer) in
                rsMapStabilize(map,p.bindMemory(to:Float.self).baseAddress,time,
                               bytes.bindMemory(to:UInt8.self).baseAddress,Int32(bytes.count))
            }
        }
    }

    func inspect(_ depth:DepthSnapshot,pose:simd_float4x4,step:Int) -> Data? {
        let w=(depth.width+step-1)/step,h=(depth.height+step-1)/step
        var buffer=Data(count:w*h*4)
        let n=withUnsafeBytes(of:pose) { p in
            buffer.withUnsafeMutableBytes { (out:UnsafeMutableRawBufferPointer) in
                rsMapReproject(map,depth.value,p.bindMemory(to:Float.self).baseAddress,Int32(step),
                               out.bindMemory(to:UInt8.self).baseAddress,Int32(out.count))
            }
        }
        return n>0 ? buffer:nil
    }

    func integrate(depth:DepthSnapshot,pose:simd_float4x4,colors:UnsafeBufferPointer<ProjectedPoint>?,
                   step:Int,overlay:Bool) throws -> Data? {
        let w=(depth.width+step-1)/step,h=(depth.height+step-1)/step
        var buffer=Data(count:overlay ? w*h*4:0)
        let stats=withUnsafeBytes(of:pose) { p in
            buffer.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer) in
                rsMapIntegrate(map,depth.value,p.bindMemory(to:Float.self).baseAddress,
                    colors?.baseAddress,Int32(colors?.count ?? 0),Int32(step),
                    overlay ? bytes.bindMemory(to:UInt8.self).baseAddress:nil,Int32(bytes.count))
            }
        }
        try record(stats)
        return overlay ? buffer:nil
    }
    #endif
}

#if os(iOS)
import simd
#endif

extension Project {
    /// A legacy file contains XYZ + RGB but no observing direction. Estimate
    /// coherent planes once on load, on the same worker as the file read.
    func displayPoints() throws -> [Point] {
        var points=try load()
        guard radius==nil,points.contains(where:{ $0.view & 0x00ffffff == 0 }) else {return points}
        var buffer=points.map { RSMapPoint(x:$0.p.x,y:$0.p.y,z:$0.p.z,rgb:0,view:$0.view) }
        let n=Int32(buffer.count)
        let origin=extent.contains(.zero) ? V.zero:extent.center
        if rsEstimateFaces(&buffer,n,voxelSize ?? 0.01,[origin.x,origin.y,origin.z])>0 {
            for i in points.indices {points[i].view=buffer[i].view}
        }
        return points
    }
}
