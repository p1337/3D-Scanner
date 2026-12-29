import CoreImage
import CoreVideo
import ImageIO
import UIKit
import simd

/// A slow encoder drops a sampling opportunity, never a tracking frame.
/// A single extra camera buffer at most, with no ARFrame references.
final class Recorder {
    private let queue = DispatchQueue(label:"RaumScan.images",qos:.utility)
    private let slot = DispatchSemaphore(value:1)
    private let project: Project
    private let interval: Double
    private var start: Double?
    private var last = -Double.infinity
    private var failed = false
    private var count = 0
    private lazy var context = CIContext(options:[.cacheIntermediates:false])
    private let report: (Int,String?) -> Void

    init?(project: Project, frequency: Int, report: @escaping (Int,String?) -> Void) {
        guard frequency >= 0 else { return nil }
        self.project = project
        self.interval = frequency == 0 ? .infinity : 1/Double(min(frequency,4))
        self.report = report
    }

    var automatic: Bool { interval.isFinite }

    @discardableResult
    func capture(snapshot: DepthSnapshot, image: CVPixelBuffer?, gray: Bool,
                 pose: ScanPose, time: Double, target: V?, mask: ObjectMask?, hot: Bool,
                 manual: Bool = false) -> Bool {
        guard manual || (automatic && time-last >= (hot ? max(interval,1) : interval)),
              slot.wait(timeout:.now()) == .success else { return false }
        guard !failed else { slot.signal(); return false }
        if start == nil { start = time }
        let seconds = time-(start ?? time)
        last = time
        queue.async {
            defer { self.slot.signal() }
            do {
                try autoreleasepool {
                    guard self.count < FrameItem.maxCount else { throw RecordIssue.limit }
                    if self.count.isMultiple(of:12) {
                        let volume = try self.project.folder.resourceValues(forKeys:[.volumeAvailableCapacityKey])
                        if let available = volume.volumeAvailableCapacity, available < 250*1024*1024 { throw RecordIssue.space }
                    }
                    var transform = pose.camera
                    let columns = withUnsafeBytes(of:&transform) { Array($0.bindMemory(to:Float.self)) }
                    let width = image.map { CVPixelBufferGetHeight($0) } ?? snapshot.height
                    let height = image.map { CVPixelBufferGetWidth($0) } ?? snapshot.width
                    var header = FrameHeader(width:snapshot.width,height:snapshot.height,
                        imageWidth:width,imageHeight:height,intrinsics:snapshot.k,cameraToScan:columns,
                        seconds:seconds,viaAR:pose.viaAR,hasImage:image != nil,gray:gray,
                        masked:mask != nil,overlap:pose.alignment?.overlap,target:target,manual:manual,
                        detailScore:gray ? nil:self.detail(image),
                        depthFraction:Float(snapshot.value.count)/Float(snapshot.width*snapshot.height))
                    try header.validate()
                    var packed = try self.pack(snapshot, color:gray ? nil : image)
                    let kept=packed.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer) in
                        rsClipPixels(snapshot.value,self.project.maxRange ?? 5,Int32(self.project.minimumConfidence ?? 1),
                                     bytes.bindMemory(to:UInt8.self).baseAddress,Int32(bytes.count))
                    }
                    guard kept>=0 else {throw RecordIssue.encoded}
                    header.depthFraction=Float(kept)/Float(snapshot.width*snapshot.height)
                    if let mask { header.applyMask(to:&packed,visible:mask.contains) }
                    let photo = try self.encode(snapshot,image:image)
                    let item = self.project.frame(self.count+1)
                    try item.save(header:header,pixels:packed,image:photo)
                    self.count += 1
                    self.report(self.count,nil)
                }
            } catch {
                self.failed = true
                self.report(self.count,error.localizedDescription)
            }
        }
        return true
    }

    private func detail(_ image: CVPixelBuffer?) -> Float? {
        guard let image,CVPixelBufferGetPlaneCount(image)>0,
              CVPixelBufferLockBaseAddress(image,.readOnly)==kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
        guard let first = CVPixelBufferGetBaseAddressOfPlane(image,0) else { return nil }
        return DetailProbe.score(first.assumingMemoryBound(to:UInt8.self),
                                 width:CVPixelBufferGetWidthOfPlane(image,0),
                                 height:CVPixelBufferGetHeightOfPlane(image,0),
                                 stride:CVPixelBufferGetBytesPerRowOfPlane(image,0))
    }

    func finish() -> Int { queue.sync { count } }

    private func pack(_ depth: DepthSnapshot, color: CVPixelBuffer?) throws -> Data {
        var pixels = Data(count:depth.width*depth.height*8)
        let result = pixels.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) -> Int32 in
            let bytes = out.bindMemory(to:UInt8.self).baseAddress
            guard let color else {
                return rsFramePixels(depth.value,nil,0,nil,0,0,0,bytes,Int32(out.count))
            }
            guard CVPixelBufferGetPixelFormatType(color) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                  CVPixelBufferGetPlaneCount(color) == 2,
                  CVPixelBufferLockBaseAddress(color,.readOnly) == kCVReturnSuccess else { return 0 }
            defer { CVPixelBufferUnlockBaseAddress(color,.readOnly) }
            guard let y = CVPixelBufferGetBaseAddressOfPlane(color,0),
                  let uv = CVPixelBufferGetBaseAddressOfPlane(color,1) else { return 0 }
            return rsFramePixels(depth.value,y.assumingMemoryBound(to:UInt8.self),Int32(CVPixelBufferGetBytesPerRowOfPlane(color,0)),
                uv.assumingMemoryBound(to:UInt8.self),Int32(CVPixelBufferGetBytesPerRowOfPlane(color,1)),
                Int32(CVPixelBufferGetWidth(color)),Int32(CVPixelBufferGetHeight(color)),bytes,Int32(out.count))
        }
        guard result == 1 else { throw RecordIssue.encoded }
        return pixels
    }

    /// Store true portrait pixels. Do not copy GPS or camera EXIF to exported pictures.
    private func encode(_ depth: DepthSnapshot,image: CVPixelBuffer?) throws -> Data {
        let ci: CIImage
        if let image { ci = CIImage(cvPixelBuffer:image) }
        else if let cg = depth.preview()?.cgImage { ci = CIImage(cgImage:cg) }
        else { throw RecordIssue.encoded }
        let rotated = ci.oriented(.right)
        let space = CGColorSpace(name:CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let cg = context.createCGImage(rotated,from:rotated.extent,format:.RGBA8,colorSpace:space)
            else { throw RecordIssue.encoded }
        let data = NSMutableData()
        let type = image == nil ? "public.png" : "public.jpeg"
        guard let destination = CGImageDestinationCreateWithData(data,type as CFString,1,nil) else {
            throw RecordIssue.encoded
        }
        CGImageDestinationAddImage(destination,cg,[kCGImageDestinationLossyCompressionQuality:0.94] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw RecordIssue.encoded }
        return data as Data
    }
}
