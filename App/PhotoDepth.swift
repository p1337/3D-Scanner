import Foundation

/// Stored photos are upright. Their paired depth raster is in landscape,
/// before the clockwise rotation. Coordinates are normalized from top left.
struct PhotoDepth {
    typealias UV = SIMD2<Float>
    struct Hit {
        let point: V
        let image: UV
        let depth: Float
        let confidence: UInt8
    }
    let header: FrameHeader
    let scale: Float
    private let raw: Data

    init(_ frame: FrameItem, projectScale: Float) throws {
        let header = try frame.header()
        let raw = try FrameItem.checkedData(frame.raw,max:header.payloadSize)
        try self.init(header:header,raw:raw,projectScale:projectScale)
    }

    init(header: FrameHeader,raw: Data,projectScale: Float) throws {
        try header.validate()
        scale = header.metricScale(projectScale)
        guard raw.count==header.payloadSize, (0.01...100).contains(scale),
              abs(Double(header.imageWidth)*Double(header.width) /
                  (Double(header.imageHeight)*Double(header.height))-1)<0.02 else { throw RecordIssue.corrupt }
        self.header = header
        self.raw = raw
    }

    /// The chosen point is always the measured sample, never a point
    /// interpolated across the silhouette. Reject isolated depth spikes.
    func hit(_ uv: UV,masked: Bool = true,highConfidence: Bool = false) -> Hit? {
        guard uv.x>=0,uv.x<=1,uv.y>=0,uv.y<=1 else {return nil}
        let width = header.width,height = header.height
        let u = min(width-1,Int(uv.y*Float(width)))
        let v = min(height-1,Int((1-uv.x)*Float(height)))
        let index = v*width+u
        return raw.withUnsafeBytes { bytes -> Hit? in
            let data: UnsafeRawBufferPointer = bytes
            func depth(_ i: Int) -> Float? {
                let b = i*8,flags = data[b+7]
                guard flags & 3 >= (highConfidence ? 2:1), !masked || flags & 128 == 0 else {return nil}
                let z = Float(bitPattern:UInt32(littleEndian:data.loadUnaligned(fromByteOffset:b,as:UInt32.self)))
                return z>=0.2 && z<=5 ? z:nil
            }
            guard let z = depth(index),let p = header.point(at:index,z:z) else {return nil}
            var support = 0
            let step = max(0.018,z*0.025)
            for y in max(0,v-1)...min(height-1,v+1) {
                for x in max(0,u-1)...min(width-1,u+1) {
                    if let neighbor = depth(y*width+x),abs(neighbor-z)<=step { support+=1 }
                }
            }
            let point = p*scale
            guard support>=3,abs(point.x)<10000,abs(point.y)<10000,abs(point.z)<10000 else { return nil }
            let xy = UV(1-(Float(v)+0.5)/Float(height),(Float(u)+0.5)/Float(width))
            return Hit(point:point,image:xy,depth:z*scale,confidence:data[index*8+7] & 3)
        }
    }

    /// Only overlay older marks when still visible. A nearer surface hides the
    /// mark, even if its projection would land inside this photo.
    func projection(_ point: V,masked: Bool = true) -> UV? {
        let m = header.cameraToScan
        let d = point/scale - V(m[12],m[13],m[14])
        let z = -(d*V(m[8],m[9],m[10])).sum()
        guard z>=0.1999,z<=5.001 else {return nil}
        let k = header.intrinsics
        let x = (d*V(m[0],m[1],m[2])).sum()
        let y = (d*V(m[4],m[5],m[6])).sum()
        let uv = UV(1-k.w+y*k.y/z,k.z+x*k.x/z)
        guard let found = hit(uv,masked:masked),
              abs(found.depth/scale-z)<max(0.025,z*0.023) else {return nil}
        return uv
    }
}
