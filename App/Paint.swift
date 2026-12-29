import Foundation
import UIKit
import SceneKit
import ImageIO

enum PhotoPaintError: LocalizedError {
    case noRGB, noCoverage, failed
    var errorDescription: String? {
        switch self {
        case .noRGB: return "Für eine Fototextur werden farbige Einzelbilder benötigt."
        case .noCoverage: return "Keine passende Kamerasicht für diese Fläche. Die gemessenen Punktfarben bleiben erhalten."
        case .failed: return "Fototextur konnte nicht berechnet werden. Versuche einen kleineren Ausschnitt."
        }
    }
}

struct PhotoBake {
    let mesh: RSSurface
    let used: Int
    let covered: Int

    private static func pixels(_ item: FrameItem, _ header: FrameHeader,
                               use: (UnsafePointer<UInt8>,Int32,Int32,Int32) throws -> Int32) throws -> Int32 {
        guard let source = CGImageSourceCreateWithURL(item.photo as CFURL,nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              props[kCGImagePropertyPixelWidth] as? Int == header.imageWidth,
              props[kCGImagePropertyPixelHeight] as? Int == header.imageHeight else { throw RecordIssue.corrupt }
        let options: [CFString:Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:false,
            kCGImageSourceThumbnailMaxPixelSize:min(2560,max(header.imageWidth,header.imageHeight)),
            kCGImageSourceShouldCacheImmediately:true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary),
              let space = CGColorSpace(name:CGColorSpace.sRGB),
              image.width>7, image.height>7, image.width<=2560, image.height<=2560 else {
            throw RecordIssue.corrupt
        }
        let w = image.width, h = image.height
        let bitmap = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                  space:space,bitmapInfo:bitmap), let raw = ctx.data else { throw PhotoPaintError.failed }
        ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        return try withExtendedLifetime(ctx) {
            try use(raw.assumingMemoryBound(to:UInt8.self),Int32(w*h*4),Int32(w),Int32(h))
        }
    }

    static func build(source: RSSurface, project: Project, limit:Int=64, progress: (Double) -> Void) throws -> PhotoBake {
        let items = try project.selectedFrames(limit:max(1,min(64,limit)),colorsOnly:true)
        var inputs = [(FrameItem,FrameHeader)]()
        for item in items {
            try Task.checkCancellation()
            let h = try item.header()
            if h.hasImage && !h.gray { inputs.append((item,h)) }
        }
        guard !inputs.isEmpty else { throw PhotoPaintError.noRGB }
        guard let handle = rsBeginPaint(source,Int32(inputs.count),project.scaleFromSensor ?? 1)
        else { throw PhotoPaintError.failed }
        defer { rsFreePaint(handle) }
        for (i,pair) in inputs.enumerated() {
            try Task.checkCancellation()
            let (item,h) = pair
            let raw = try project.fittingPixels(item,h)
            let k = [h.intrinsics.x,h.intrinsics.y,h.intrinsics.z,h.intrinsics.w]
            let n = raw.withUnsafeBytes { bytes in
                rsRankScaledPhoto(handle,Int32(i),bytes.bindMemory(to:UInt8.self).baseAddress,Int32(bytes.count),
                            Int32(h.width),Int32(h.height),k,h.cameraToScan,h.metricScale(project.scaleFromSensor ?? 1))
            }
            guard n>=0 else { throw RecordIssue.corrupt }
            progress(0.45*Double(i+1)/Double(inputs.count))
        }
        try Task.checkCancellation()
        let count = rsPlanPaint(handle)
        if count<=0 { throw count==0 ? PhotoPaintError.noCoverage : PhotoPaintError.failed }
        let selected = inputs.indices.filter { rsNeedsPhoto(handle,Int32($0)) != 0 }
        var covered = 0
        for (j,i) in selected.enumerated() {
            try Task.checkCancellation()
            let (item,h) = inputs[i]
            let n = try autoreleasepool {
                let raw = try project.fittingPixels(item,h)
                return try pixels(item,h) { photo,length,w,height in
                    raw.withUnsafeBytes { bytes in
                        rsApplyPhoto(handle,Int32(i),bytes.bindMemory(to:UInt8.self).baseAddress,
                                     Int32(bytes.count),photo,length,w,height)
                    }
                }
            }
            guard n>=0 else { throw PhotoPaintError.failed }
            covered += Int(n)
            progress(0.54+0.46*Double(j+1)/Double(selected.count))
        }
        try Task.checkCancellation()
        let result = rsEndPaint(handle)
        guard result.owner != nil else { throw PhotoPaintError.failed }
        return PhotoBake(mesh:result,used:selected.count,covered:covered)
    }

    static func geometry(_ mesh: RSSurface) -> SCNGeometry? {
        let photo = rsPhotoTexture(mesh)
        let side = Int(photo.side), count = Int(mesh.indexCount)
        guard let pixels = photo.rgb, side>0, count>0 else { return nil }
        let copy = Data(bytes:pixels,count:side*side*3)
        guard let provider = CGDataProvider(data:copy as CFData),
              let space = CGColorSpace(name:CGColorSpace.sRGB),
              let image = CGImage(width:side,height:side,bitsPerComponent:8,bitsPerPixel:24,
                   bytesPerRow:side*3,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.none.rawValue),
                   provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
        else { return nil }
        var raw = Data(count:count*32)
        let ok = raw.withUnsafeMutableBytes { bytes -> Bool in
            let values = bytes.bindMemory(to: Float.self)
            guard rsExpandUV(mesh, values.baseAddress, Int32(count*8)) == 1 else { return false }
            // The common OBJ/USD atlas is bottom-up. SceneKit samples UIImage
            // from its top left, just like our separate Metal turntable pass.
            for vertex in 0..<count {
                let v = vertex*8+7
                values[v] = 1 - values[v]
            }
            return true
        }
        guard ok else { return nil }
        func source(_ semantic: SCNGeometrySource.Semantic,_ offset: Int,_ components: Int) -> SCNGeometrySource {
            SCNGeometrySource(data:raw,semantic:semantic,vectorCount:count,usesFloatComponents:true,
                              componentsPerVector:components,bytesPerComponent:4,dataOffset:offset,dataStride:32)
        }
        let element = SCNGeometryElement(data:nil,primitiveType:.triangles,primitiveCount:count/3,bytesPerIndex:4)
        let result = SCNGeometry(sources:[source(.vertex,0,3),source(.normal,12,3),source(.texcoord,24,2)],elements:[element])
        let material = SCNMaterial()
        material.isDoubleSided = true
        material.lightingModel = .constant
        material.diffuse.contents = UIImage(cgImage:image)
        material.diffuse.mipFilter = .none
        material.diffuse.minificationFilter = .linear
        material.diffuse.magnificationFilter = .linear
        result.materials = [material]
        return result
    }
}
