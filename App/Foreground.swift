import CoreML
import Vision
import simd

/// A one-byte cutout in the camera sensor's coordinate system at capture time.
/// Reprojecting scan points into that pose compensates for hand movement during inference.
struct ObjectMask {
    let time: Double
    let toCamera: simd_float4x4
    let intrinsics: SIMD4<Float>
    let width: Int
    let height: Int
    let pixels: [UInt8]

    func contains(_ point: V) -> Bool {
        guard let uv = Self.project(point,toCamera:toCamera,k:intrinsics) else { return false }
        let x = min(width-1,Int(uv.x*Float(width)))
        let y = min(height-1,Int(uv.y*Float(height)))
        return pixels[y*width+x] != 0
    }

    static func project(_ point: V, toCamera: simd_float4x4, k: SIMD4<Float>) -> SIMD2<Float>? {
        let v: SIMD4<Float> = simd_mul(toCamera,SIMD4<Float>(point,1))
        guard v.z < -0.01 else { return nil }
        let x = v.x / (-v.z) * k.x + k.z
        let y = v.y / v.z * k.y + k.w
        guard x >= 0, x < 1, y >= 0, y < 1 else { return nil }
        return SIMD2<Float>(x,y)
    }
}

/// At most one Vision request in flight. A late or uncertain mask never blocks the camera.
final class Foreground {
    private let queue = DispatchQueue(label:"RaumScan.foreground",qos:.userInitiated)
    private let lock = NSLock()
    private var running = false
    private var latest: ObjectMask?
    private var lastSubmission = -Double.infinity
    private var request: VNGenerateForegroundInstanceMaskRequest?
    private var people: VNGeneratePersonInstanceMaskRequest?

    func current(image: CVPixelBuffer, time: Double, toCamera: simd_float4x4,
                 intrinsics: SIMD4<Float>, target: V, person:Bool = false) -> ObjectMask? {
        guard let uv = ObjectMask.project(target,toCamera:toCamera,k:intrinsics) else { return nil }
        lock.lock()
        let current = latest
        let shouldStart = !running && time-lastSubmission >= 0.19
        if shouldStart {
            running = true
            lastSubmission = time
        }
        lock.unlock()
        if shouldStart {
            // Retain a single image, never an ARFrame or a history of camera images.
            queue.async {
                let result = autoreleasepool {
                    self.makeMask(image:image,time:time,toCamera:toCamera,intrinsics:intrinsics,uv:uv,person:person)
                }
                self.lock.lock()
                self.latest = result
                self.running = false
                self.lock.unlock()
            }
        }
        guard let current, time-current.time < 0.65 else { return nil }
        // Reject stale viewpoints when circling the object quickly.
        let relative = simd_mul(current.toCamera,toCamera.inverse)
        let shift = V(relative[3].x,relative[3].y,relative[3].z)
        guard relative[2].z > 0.92 && simd_length_squared(shift) < 0.15 else { return nil }
        return current
    }

    private func configuredRequest() -> VNGenerateForegroundInstanceMaskRequest {
        if let request { return request }
        let v = VNGenerateForegroundInstanceMaskRequest()
        if let stages = try? v.supportedComputeStageDevices {
            for device in stages[.main] ?? [] {
                if case .neuralEngine = device {
                    v.setComputeDevice(device,for:.main)
                    break
                }
            }
        }
        request = v
        return v
    }

    private func makeMask(image: CVPixelBuffer, time: Double, toCamera: simd_float4x4,
                          intrinsics: SIMD4<Float>, uv: SIMD2<Float>,person:Bool) -> ObjectMask? {
        let handler=VNImageRequestHandler(cvPixelBuffer:image,orientation:.right,options:[:])
        let instance:VNInstanceMaskObservation?
        do {
            if person {
                let v=people ?? VNGeneratePersonInstanceMaskRequest()
                people=v
                try handler.perform([v])
                instance=v.results?.first
            } else {
                let v=configuredRequest()
                try handler.perform([v])
                instance=v.results?.first
            }
        } catch { return nil }
        guard let buffer = instance?.instanceMask,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(buffer,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
        guard let source = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetHeight(buffer), h = CVPixelBufferGetWidth(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard w > 0 && h > 0 else { return nil }
        // Vision received .right. Map upright portrait labels back to the landscape sensor.
        func label(_ x: Int,_ y: Int) -> UInt8 {
            source.load(fromByteOffset:x*stride+h-1-y,as:UInt8.self)
        }
        let cx = min(w-1,Int(uv.x*Float(w))), cy = min(h-1,Int(uv.y*Float(h)))
        let target = label(cx,cy)
        guard target != 0 else { return nil }
        var pixels = [UInt8](repeating:0,count:w*h)
        var filled = 0
        for y in 0..<h {
            for x in 0..<w where label(x,y) == target {
                pixels[y*w+x] = 1
                filled += 1
            }
        }
        guard filled >= 24 && filled < w*h*97/100 else { return nil }
        return ObjectMask(time:time,toCamera:toCamera,intrinsics:intrinsics,width:w,height:h,pixels:pixels)
    }
}
