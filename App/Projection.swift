import ARKit
import Metal

struct FrameInput {
    let depth: CVPixelBuffer
    let confidence: CVPixelBuffer
    let color: CVPixelBuffer
    let width: Int
    let height: Int
    let k: SIMD4<Float>

    init?(depth: CVPixelBuffer, confidence: CVPixelBuffer, color: CVPixelBuffer, intrinsics: simd_float3x3) {
        width = CVPixelBufferGetWidth(depth)
        height = CVPixelBufferGetHeight(depth)
        let cw = Float(CVPixelBufferGetWidth(color)), ch = Float(CVPixelBufferGetHeight(color))
        guard width > 0, height > 0, cw > 0, ch > 0,
              CVPixelBufferGetWidth(confidence) == width, CVPixelBufferGetHeight(confidence) == height,
              CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPixelFormatType(confidence) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferGetPixelFormatType(color) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
              CVPixelBufferGetPlaneCount(color) == 2, intrinsics[0].x > 0, intrinsics[1].y > 0 else { return nil }
        self.depth = depth
        self.confidence = confidence
        self.color = color
        k = SIMD4<Float>(intrinsics[0].x/cw,intrinsics[1].y/ch,(intrinsics[2].x+0.5)/cw,(intrinsics[2].y+0.5)/ch)
    }

    func cameraPoint(_ x: Int,_ y: Int,_ z: Float) -> V {
        let u = (Float(x)+0.5)/Float(width), v = (Float(y)+0.5)/Float(height)
        return V((u-k.z)*z/k.x,(k.w-v)*z/k.y,-z)
    }

    func target() -> V? {
        guard CVPixelBufferLockBaseAddress(depth,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(depth,.readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(confidence,.readOnly) }
        guard let d = CVPixelBufferGetBaseAddress(depth), let q = CVPixelBufferGetBaseAddress(confidence) else { return nil }
        let x = width/2, y = height/2
        let z = d.load(fromByteOffset:y*CVPixelBufferGetBytesPerRow(depth)+4*x,as:Float.self)
        guard (0.2...5).contains(z), q.load(fromByteOffset:y*CVPixelBufferGetBytesPerRow(confidence)+x,as:UInt8.self) >= 1 else { return nil }
        let point = cameraPoint(x,y,z)
        return simd_length_squared(point) <= 25 ? point : nil
    }
}

private struct ProjectionParameters {
    var toScan: simd_float4x4
    var toMask: simd_float4x4
    var intrinsics: SIMD4<Float>
    var maskIntrinsics: SIMD4<Float>
    var targetRadius: SIMD4<Float>
    var sampling: SIMD4<UInt32>
    var limits: SIMD4<Float>
}

/// Reuse shared storage for every frame. Only the depth worker accesses this instance.
final class DepthProjector {
    private let gpu: MTLDevice
    private let commands: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let cache: CVMetalTextureCache
    private var output: MTLBuffer?
    private var labels: MTLBuffer?
    private var maskStamp = -Double.infinity

    init?() {
        guard MemoryLayout<ProjectionParameters>.stride == 208,
              MemoryLayout<ProjectedPoint>.stride == 16,
              let gpu = MTLCreateSystemDefaultDevice(),
              let commands = gpu.makeCommandQueue(),
              let kernel = gpu.makeDefaultLibrary()?.makeFunction(name:"projectDepth"),
              let pipeline = try? gpu.makeComputePipelineState(function:kernel) else { return nil }
        var textures: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil,nil,gpu,nil,&textures) == kCVReturnSuccess, let textures else { return nil }
        self.gpu = gpu
        self.commands = commands
        self.pipeline = pipeline
        self.cache = textures
    }

    func merge(_ frame: FrameInput, toScan: simd_float4x4, stride: Int,
               mask: ObjectMask?, into cloud: Cloud) -> Bool {
        project(frame,toScan:toScan,stride:stride,mask:mask,target:cloud.target,radius:cloud.radius,consume:cloud.merge)
    }
    func project(_ frame: FrameInput, toScan:simd_float4x4, stride:Int, mask:ObjectMask?,
                 target:V?,radius:Float?, maxRange:Float=5, minimum:Int=1,
                 consume:(UnsafeBufferPointer<ProjectedPoint>) throws -> Void) rethrows -> Bool {
        let w = (frame.width+stride-1)/stride, h = (frame.height+stride-1)/stride
        let capacity = w*h*MemoryLayout<ProjectedPoint>.stride
        if output == nil || output!.length < capacity {
            output = gpu.makeBuffer(length:capacity,options:.storageModeShared)
        }
        let labelCount = mask?.pixels.count ?? 1
        if labels == nil || labels!.length < labelCount {
            labels = gpu.makeBuffer(length:labelCount,options:.storageModeShared)
            maskStamp = -Double.infinity
        }
        guard let output, let labels else { return false }
        if let mask, mask.time != maskStamp {
            mask.pixels.withUnsafeBytes { bytes in
                labels.contents().copyMemory(from:bytes.baseAddress!,byteCount:bytes.count)
            }
            maskStamp = mask.time
        }
        var references = [CVMetalTexture]()
        func texture(_ buffer: CVPixelBuffer,_ format: MTLPixelFormat,_ plane: Int = 0) -> MTLTexture? {
            let planar = CVPixelBufferIsPlanar(buffer)
            let width = planar ? CVPixelBufferGetWidthOfPlane(buffer,plane) : CVPixelBufferGetWidth(buffer)
            let height = planar ? CVPixelBufferGetHeightOfPlane(buffer,plane) : CVPixelBufferGetHeight(buffer)
            var ref: CVMetalTexture?
            guard CVMetalTextureCacheCreateTextureFromImage(nil,cache,buffer,nil,format,width,height,plane,&ref) == kCVReturnSuccess, let ref else { return nil }
            references.append(ref)
            return CVMetalTextureGetTexture(ref)
        }
        guard let depth = texture(frame.depth,.r32Float), let confidence = texture(frame.confidence,.r8Uint),
              let y = texture(frame.color,.r8Unorm), let chroma = texture(frame.color,.rg8Unorm,1),
              let command = commands.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { return false }
        let r = radius ?? 0
        var uniforms = ProjectionParameters(toScan:toScan,toMask:mask?.toCamera ?? matrix_identity_float4x4,
            intrinsics:frame.k,maskIntrinsics:mask?.intrinsics ?? .zero,
            targetRadius:SIMD4<Float>(target ?? .zero,r*r),
            sampling:SIMD4<UInt32>(UInt32(stride),UInt32(w),UInt32(mask?.width ?? 0),UInt32(mask?.height ?? 0)),
            limits:SIMD4(maxRange*maxRange,Float(minimum),0,0))
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(depth,index:0)
        encoder.setTexture(confidence,index:1)
        encoder.setTexture(y,index:2)
        encoder.setTexture(chroma,index:3)
        encoder.setBytes(&uniforms,length:MemoryLayout<ProjectionParameters>.stride,index:0)
        encoder.setBuffer(output,offset:0,index:1)
        encoder.setBuffer(labels,offset:0,index:2)
        // Group dispatch also supports simulator GPUs without non-uniform
        // threadgroups. projectDepth already rejects padded coordinates.
        encoder.dispatchThreadgroups(MTLSize(width:(w+15)/16,height:(h+7)/8,depth:1),
                                     threadsPerThreadgroup:MTLSize(width:16,height:8,depth:1))
        encoder.endEncoding()
        command.commit()
        withExtendedLifetime(references) { command.waitUntilCompleted() }
        guard command.status == .completed else { return false }
        let base = output.contents().bindMemory(to:ProjectedPoint.self,capacity:w*h)
        try consume(UnsafeBufferPointer(start:base,count:w*h))
        return true
    }
}

extension FrameInput {
    /// Fallback for non-Metal-compatible CVPixelBuffers. Keep the same optical
    /// model, radial range, confidence, preview color and historical cutout.
    func mergeCPU(toScan: simd_float4x4, step: Int, mask: ObjectMask?, into cloud: Cloud) -> Bool {
        projectCPU(toScan:toScan,step:step,mask:mask,consume:cloud.merge)
    }

    func projectCPU(toScan:simd_float4x4,step:Int,mask:ObjectMask?,maxRange:Float=5,minimum:Int=1,
                    consume:(UnsafeBufferPointer<ProjectedPoint>) throws -> Void) rethrows -> Bool {
        guard CVPixelBufferLockBaseAddress(depth,.readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(depth,.readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence,.readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(confidence,.readOnly) }
        guard CVPixelBufferLockBaseAddress(color,.readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(color,.readOnly) }
        guard let d = CVPixelBufferGetBaseAddress(depth), let q = CVPixelBufferGetBaseAddress(confidence),
              let luma = CVPixelBufferGetBaseAddressOfPlane(color,0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(color,1) else { return false }
        let dw = CVPixelBufferGetBytesPerRow(depth), qw = CVPixelBufferGetBytesPerRow(confidence)
        let yw = CVPixelBufferGetBytesPerRowOfPlane(color,0), uvw = CVPixelBufferGetBytesPerRowOfPlane(color,1)
        let cw = CVPixelBufferGetWidthOfPlane(color,0), ch = CVPixelBufferGetHeightOfPlane(color,0)
        let sx = Float(cw)/Float(width), sy = Float(ch)/Float(height)
        func byte(_ f: Float) -> UInt32 { UInt32(UInt8(clamping:Int(f.rounded()))) }
        let w=(width+step-1)/step,h=(height+step-1)/step
        var result = [ProjectedPoint](repeating:.missing,count:w*h)
        for y in stride(from:0,to:height,by:step) {
            let j = min(ch-1,Int((Float(y)+0.5)*sy))
            for x in stride(from:0,to:width,by:step) {
                guard q.load(fromByteOffset:y*qw+x,as:UInt8.self) >= minimum else { continue }
                let z = d.load(fromByteOffset:y*dw+4*x,as:Float.self)
                guard (0.2...5).contains(z) else { continue }
                let local = cameraPoint(x,y,z)
                guard simd_length_squared(local) <= maxRange*maxRange else { continue }
                let p: SIMD4<Float> = simd_mul(toScan,SIMD4<Float>(local,1))
                if let mask, !mask.contains(V(p.x,p.y,p.z)) { continue }
                let i = min(cw-1,Int((Float(x)+0.5)*sx))
                let l = Float(luma.load(fromByteOffset:j*yw+i,as:UInt8.self))
                let offset = j/2*uvw+i/2*2
                let cb = Float(chroma.load(fromByteOffset:offset,as:UInt8.self))-128
                let cr = Float(chroma.load(fromByteOffset:offset+1,as:UInt8.self))-128
                let r = byte(l+1.402*cr)
                let g = byte(l-0.344136*cb-0.714136*cr)
                let b = byte(l+1.772*cb)
                let rgb: UInt32 = 0x01000000 | (b << 16) | (g << 8) | r
                result[(y/step)*w+x/step]=ProjectedPoint(x:p.x,y:p.y,z:p.z,rgb:rgb)
            }
        }
        try result.withUnsafeBufferPointer(consume)
        return true
    }
}
