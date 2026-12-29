import CoreMotion
import CoreVideo
import UIKit
import simd

/// Normalized projection parameters match the native (landscape) camera buffer.
/// A frame owns a geometry snapshot. Its source pixel buffer is released immediately.
final class DepthSnapshot {
    let value: RSDepth
    let k: SIMD4<Float>
    let center: V?
    var width: Int { Int(value.width) }
    var height: Int { Int(value.height) }

    init?(depth: CVPixelBuffer, quality: CVPixelBuffer?, intrinsics: SIMD4<Float>) {
        let w = CVPixelBufferGetWidth(depth), h = CVPixelBufferGetHeight(depth)
        guard w > 0, h > 0, CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_DepthFloat32,
              CVPixelBufferLockBaseAddress(depth,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(depth,.readOnly) }
        guard let data = CVPixelBufferGetBaseAddress(depth) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(depth)
        var q: UnsafeMutableRawPointer?
        var qRow = 0
        if let quality {
            guard CVPixelBufferGetWidth(quality) == w, CVPixelBufferGetHeight(quality) == h,
                  CVPixelBufferLockBaseAddress(quality,.readOnly) == kCVReturnSuccess else { return nil }
            q = CVPixelBufferGetBaseAddress(quality)
            qRow = CVPixelBufferGetBytesPerRow(quality)
        }
        defer { if let quality { CVPixelBufferUnlockBaseAddress(quality,.readOnly) } }
        let k = intrinsics
        let image = rsDepth(data.assumingMemoryBound(to:Float.self),Int32(row),
                            q?.assumingMemoryBound(to:UInt8.self),Int32(qRow),
                            Int32(w),Int32(h),k.x,k.y,k.z,k.w)
        guard image.owner != nil else { return nil }
        self.value = image
        self.k = k
        var probe: V?
        // The middle cell may be invalid at a LiDAR edge. Search at most two
        // neighbouring pixels but keep the actual hit position as the crop centre.
        for r in 0...2 where probe == nil {
            for dy in -r...r where probe == nil {
                for dx in -r...r {
                    let x = w/2+dx, y = h/2+dy
                    guard image.gray![y*w+x] != 0 else { continue }
                    let z = data.load(fromByteOffset:y*row+4*x,as:Float.self)
                    let u = (Float(x)+0.5)/Float(w), v = (Float(y)+0.5)/Float(h)
                    probe = V((u-k.z)*z/k.x,(k.w-v)*z/k.y,-z)
                    break
                }
            }
        }
        self.center = probe
    }

    deinit { rsFreeDepth(value) }

    func preview(shaded: Bool = false) -> UIImage? {
        var bytes = Data(count:width*height)
        if shaded {
            let success = bytes.withUnsafeMutableBytes { raw in
                rsShadedDepth(value,raw.bindMemory(to:UInt8.self).baseAddress,Int32(raw.count))
            }
            guard success==1 else { return nil }
        } else {
            bytes = Data(bytes:value.gray!,count:width*height)
        }
        guard let provider = CGDataProvider(data:bytes as CFData),
              let image = CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:8,
                bytesPerRow:width,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGBitmapInfo(rawValue:0),
                provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else { return nil }
        return UIImage(cgImage:image,scale:1,orientation:.right)
    }

    func merge(into cloud: Cloud, pose: simd_float4x4, scratch: inout [ProjectedPoint]) {
        let capacity = Int(value.count)
        guard capacity > 0 else { return }
        if scratch.count < capacity { scratch = Array(repeating:.missing,count:width*height) }
        var matrix = pose
        scratch.withUnsafeMutableBufferPointer { output in
            let count = withUnsafeBytes(of:&matrix) { bytes in
                rsGrayPoints(value,bytes.bindMemory(to:Float.self).baseAddress,output.baseAddress,Int32(output.count))
            }
            cloud.merge(UnsafeBufferPointer(start:output.baseAddress,count:Int(count)))
        }
    }

    func match(reference: DepthSnapshot, initial: simd_float4x4,
               inertial: Bool) -> (simd_float4x4,RSAlignment)? {
        var guess = initial
        var result = matrix_identity_float4x4
        let quality = withUnsafeBytes(of:&guess) { a in
            withUnsafeMutableBytes(of:&result) { b in
                rsTrack(reference.value,value,a.bindMemory(to:Float.self).baseAddress,
                        b.bindMemory(to:Float.self).baseAddress,inertial ? 1 : 0)
            }
        }
        return quality.accepted == 1 ? (result,quality) : nil
    }
}

struct MotionReading {
    let time: Double
    let orientation: simd_float4x4
    let acceleration: V
}

final class MotionFeed {
    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var samples = [MotionReading]()

    func start() {
        guard manager.isDeviceMotionAvailable else { return }
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        manager.deviceMotionUpdateInterval = 1.0/100.0
        let available = CMMotionManager.availableAttitudeReferenceFrames()
        let reference: CMAttitudeReferenceFrame = available.contains(.xArbitraryCorrectedZVertical) ? .xArbitraryCorrectedZVertical : .xArbitraryZVertical
        manager.startDeviceMotionUpdates(using:reference,to:queue) { [weak self] motion,_ in
            guard let self, let motion else { return }
            let q = motion.attitude.quaternion
            let attitude = simd_quatf(ix:Float(q.x),iy:Float(q.y),iz:Float(q.z),r:Float(q.w))
            let rotation = simd_float4x4(attitude)
            // Core Motion uses portrait (+Y towards the Dynamic Island), Z up
            // in the reference frame. Our camera uses the raw sensor axes.
            let cameraToDevice = simd_float4x4(columns:(SIMD4(0,-1,0,0),SIMD4(1,0,0,0),SIMD4(0,0,1,0),SIMD4(0,0,0,1)))
            let toYUp = simd_float4x4(columns:(SIMD4(1,0,0,0),SIMD4(0,0,-1,0),SIMD4(0,1,0,0),SIMD4(0,0,0,1)))
            let matrix = simd_mul(simd_mul(toYUp,rotation),cameraToDevice)
            let a = motion.userAcceleration
            let acc = V(-Float(a.y),Float(a.x),Float(a.z))*9.80665
            let reading = MotionReading(time:motion.timestamp,orientation:matrix,acceleration:acc)
            self.lock.lock()
            self.samples.append(reading)
            if self.samples.count > 40 { self.samples.removeFirst(10) }
            self.lock.unlock()
        }
    }

    func reading(at timestamp: Double) -> MotionReading? {
        lock.lock()
        defer { lock.unlock() }
        if let hi = samples.firstIndex(where:{ $0.time >= timestamp }),hi>0 {
            let a = samples[hi-1], b = samples[hi]
            let dt = b.time-a.time
            if dt>0 && dt<=0.04 {
                let t = Float((timestamp-a.time)/dt)
                let q = simd_slerp(simd_quatf(a.orientation),simd_quatf(b.orientation),t)
                let acceleration = a.acceleration*(1-t)+b.acceleration*t
                return MotionReading(time:timestamp,orientation:simd_float4x4(q),acceleration:acceleration)
            }
        }
        guard let closest = samples.min(by:{ abs($0.time-timestamp) < abs($1.time-timestamp) }),
              abs(closest.time-timestamp) < 0.095 else { return nil }
        return closest
    }

    func stop() { manager.stopDeviceMotionUpdates() }
}

struct ScanPose {
    let camera: simd_float4x4
    let alignment: RSAlignment?
    let viaAR: Bool
}

private func xyz(_ p: SIMD4<Float>) -> V { V(p.x,p.y,p.z) }

/// Keep the same scan origin through tracking loss. Camera tracking can resume
/// only after a geometric match has related the two coordinate systems.
final class DepthTracker {
    private var lastPose: simd_float4x4?
    private var lastTime: Double = 0
    private var velocity: V = .zero
    private var fromAR: simd_float4x4?
    private var key: DepthSnapshot?
    private var keyPose = matrix_identity_float4x4
    private var keyMotion: MotionReading?
    private var keyTime: Double = 0

    private static func leveled(_ pose: simd_float4x4) -> simd_float4x4 {
        var back = V(pose[2].x,0,pose[2].z)
        if simd_length_squared(back)<0.0025 { back = V(pose[0].x,0,pose[0].z) }
        if simd_length_squared(back)<0.0025 { back = V(0,0,1) }
        let axis = simd_normalize(back)
        return simd_float4x4(columns:(SIMD4(axis.z,0,-axis.x,0),SIMD4(0,1,0,0),SIMD4(axis,0),pose[3]))
    }

    func next(depth: DepthSnapshot, time: Double, ar: simd_float4x4?, motion: MotionReading?) -> ScanPose? {
        guard depth.value.count >= 80 else { return nil }
        let dt = Float(time-lastTime)
        var current: simd_float4x4
        var aligned: RSAlignment?
        var viaAR = false
        if let last = lastPose {
            var reliableAR: simd_float4x4?
            if let ar, let fromAR {
                let candidate: simd_float4x4 = simd_mul(fromAR,ar)
                let shift = simd_distance(xyz(candidate[3]),xyz(last[3]))
                if dt > 0, dt < 0.55, shift < 0.1+dt*2.8 { reliableAR = candidate }
            }
            if let reliableAR {
                current = reliableAR
                viaAR = true
            } else {
                fromAR = nil
                guard let key else { return nil }
                let predictedRotation: simd_float4x4
                if let keyMotion, let motion {
                    predictedRotation = simd_mul(keyMotion.orientation.inverse,motion.orientation)
                } else {
                    predictedRotation = simd_mul(keyPose.inverse,last)
                }
                var guess: simd_float4x4 = simd_mul(keyPose,predictedRotation)
                var predicted = xyz(last[3])
                if dt > 0 && dt < 0.15 {
                    predicted += velocity*dt
                    if let motion {
                        let acc: SIMD4<Float> = simd_mul(guess,SIMD4<Float>(motion.acceleration,0))
                        if simd_length_squared(xyz(acc)) < 100 { predicted += xyz(acc)*(0.5*dt*dt) }
                    }
                }
                guess[3] = SIMD4<Float>(predicted,1)
                let relative: simd_float4x4 = simd_mul(keyPose.inverse,guess)
                guard let (match,quality) = depth.match(reference:key,initial:relative,
                                                        inertial:motion != nil && keyMotion != nil) else {
                    velocity = .zero
                    return nil
                }
                let projected: simd_float4x4 = simd_mul(keyPose,match)
                let distance = simd_distance(xyz(projected[3]),xyz(last[3]))
                guard distance < min(0.5,0.07+max(0,dt)*3.2) else { velocity = .zero; return nil }
                current = projected
                aligned = quality
                if let ar { fromAR = simd_mul(current,ar.inverse) }
            }
            if dt>0.005 && dt<0.15 {
                let v = (xyz(current[3])-xyz(last[3]))/dt
                velocity = simd_length_squared(v)<6.25 ? velocity*0.4+v*0.6 : .zero
            } else { velocity = .zero }
        } else {
            // With no inertial stream use the portrait sensor orientation until
            // the next scan. Never introduce a second origin in this project.
            let upright = simd_float4x4(columns:(SIMD4(0,-1,0,0),SIMD4(1,0,0,0),SIMD4(0,0,1,0),SIMD4(0,0,0,1)))
            let first = ar ?? motion?.orientation ?? upright
            let alignment = Self.leveled(first).inverse
            if ar != nil { fromAR = alignment; viaAR = true }
            current = simd_mul(alignment,first)
            current[3] = SIMD4(0,0,0,1)
        }
        let shift = simd_distance(xyz(current[3]),xyz(keyPose[3]))
        let cosine = simd_dot(xyz(current[2]),xyz(keyPose[2]))
        if key == nil || shift > 0.12 || cosine < 0.986 || (viaAR && time-keyTime > 0.15) {
            key = depth
            keyPose = current
            keyMotion = motion
            keyTime = time
        }
        lastTime = time
        lastPose = current
        return ScanPose(camera:current,alignment:aligned,viaAR:viaAR)
    }
}
