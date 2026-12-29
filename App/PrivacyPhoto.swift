import Foundation
import UIKit
import Vision

/// Disposable edit instructions for the current export session. Neither the
/// original image nor its RGB-D pair is modified or included in the output.
struct PrivacyPhoto: Identifiable {
    let source: FrameItem
    let aspect: CGFloat
    var automatic = [CGRect]()
    var manual = [CGRect]()
    var incomplete = [String]()
    var reviewed = false
    var id: Int {source.id}
    var regions: [CGRect] {automatic+manual}

    private static let unit = CGRect(x:0,y:0,width:1,height:1)
    private mutating func cover(_ observation: CGRect,amount: CGFloat) {
        guard let r = ImageFinding.portrait(observation) else {return}
        let x = max(0.012,r.width*amount), y = max(0.012,r.height*amount)
        let region = r.insetBy(dx:-x,dy:-y).intersection(Self.unit)
        if !region.isNull {automatic.append(region)}
    }

    static func analyze(_ frame: FrameItem,image: CGImage,faces: Bool,writing: Bool) throws -> Self {
        var result = Self(source:frame,aspect:CGFloat(image.width)/CGFloat(image.height))
        if faces {
            do {
                let found = try VisionProcessor.perform(image) {VNDetectFaceRectanglesRequest()}
                for box in found.results ?? [] {result.cover(box.boundingBox,amount:0.36)}
            } catch { result.incomplete.append("Gesichter") }
        }
        try Task.checkCancellation()
        if writing {
            do {
                let words = try VisionProcessor.perform(image) { VNDetectTextRectanglesRequest() }
                for box in words.results ?? [] {result.cover(box.boundingBox,amount:0.09)}
            } catch { result.incomplete.append("Text") }
            do {
                let codes = try VisionProcessor.perform(image) {VNDetectBarcodesRequest()}
                for box in codes.results ?? [] {result.cover(box.boundingBox,amount:0.15)}
            } catch { result.incomplete.append("Codes") }
        }
        try Task.checkCancellation()
        return result
    }

    static func area(from start: CGPoint,to end: CGPoint,size: CGSize) -> CGRect? {
        guard size.width>1,size.height>1 else {return nil}
        let box = CGRect(x:min(start.x,end.x)/size.width,y:min(start.y,end.y)/size.height,
                         width:abs(end.x-start.x)/size.width,height:abs(end.y-start.y)/size.height)
            .intersection(unit)
        guard box.width*size.width>=3 && box.height*size.height>=3 else {return nil}
        return box
    }

    mutating func removeCover(at p: CGPoint) {
        if let n = manual.lastIndex(where:{$0.contains(p)}) { manual.remove(at:n) }
        else if let n = automatic.lastIndex(where:{$0.contains(p)}) { automatic.remove(at:n) }
        else { return }
        reviewed = false
    }

    func jpeg() throws -> Data {
        guard reviewed,let source = PhotoTools.thumbnail(source.photo,max:4096)?.cgImage,
              abs(CGFloat(source.width)/CGFloat(source.height)-aspect)<0.01 else {throw RecordIssue.corrupt}
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let size = CGSize(width:source.width,height:source.height)
        let frame = CGRect(origin:.zero,size:size)
        let rects = regions
        guard rects.allSatisfy({ Self.unit.contains($0) && $0.width>0 && $0.height>0 }) else { throw RecordIssue.corrupt }
        // Render into a new opaque bitmap. Write only the raster, never the
        // original EXIF, thumbnail, live photo, portrait or location payload.
        let output = UIGraphicsImageRenderer(size:size,format:format).jpegData(withCompressionQuality:0.94) { page in
            UIColor.white.setFill()
            page.fill(frame)
            UIImage(cgImage:source).draw(in:frame)
            let gc = page.cgContext
            gc.setShouldAntialias(false)
            gc.setFillColor(UIColor.black.cgColor)
            for box in rects {
                let r = box.applying(CGAffineTransform(scaleX:size.width,y:size.height)).integral
                gc.fill(r.insetBy(dx:-2,dy:-2).intersection(frame))
            }
        }
        guard !output.isEmpty else {throw RecordIssue.encoded}
        return output
    }

    static func write(_ chosen: [PrivacyPhoto],to file: URL,progress: (Double)->Void) throws {
        guard !chosen.isEmpty,chosen.allSatisfy(\.reviewed) else {throw RecordIssue.missing}
        guard let zip = rsBeginZip(file.path) else {throw CocoaError(.fileWriteUnknown)}
        var complete = false
        defer {
            rsFreeZip(zip)
            if !complete {try? FileManager.default.removeItem(at:file)}
        }
        for (i,picture) in chosen.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                let data = try picture.jpeg()
                let path = "Fotos/"+picture.source.name+".jpg"
                let ok = data.withUnsafeBytes {rsAddBytes(zip,path,$0.baseAddress,Int32($0.count))}
                guard ok==1 else {throw CocoaError(.fileWriteUnknown)}
            }
            progress(Double(i+1)/Double(chosen.count))
        }
        try Task.checkCancellation()
        guard rsFinishZip(zip)==1 else {throw CocoaError(.fileWriteUnknown)}
        complete = true
    }
}
