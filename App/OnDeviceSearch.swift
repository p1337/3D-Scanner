import Foundation
import CoreML
import Vision
import UIKit

enum VisionIssue: LocalizedError {
    case unavailable,noPhoto
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Die gewählten Bildanalysen sind auf diesem Gerät nicht verfügbar."
        case .noPhoto: return "Keine geeigneten Farbfotos in der Auswahl. Reine Tiefenbilder enthalten keinen lesbaren Text."
        }
    }
}

/// Vision chooses the final compute path. Prefer the Neural Engine when a
/// request supports it, then retry with Apple's defaults on model load errors.
enum VisionProcessor {
    static func perform<Request:VNRequest>(_ image: CGImage,make: () -> Request) throws -> Request {
        try Task.checkCancellation()
        let request = make()
        var preferred = false
        if let stages = try? request.supportedComputeStageDevices {
            for device in stages[.main] ?? [] {
                if case .neuralEngine = device {
                    request.setComputeDevice(device,for:.main)
                    preferred = true
                    break
                }
            }
        }
        let handler = VNImageRequestHandler(cgImage:image,orientation:.up,options:[:])
        do { try handler.perform([request]);return request }
        catch {
            guard preferred else { throw error }
            try Task.checkCancellation()
            let fallback = make()
            try VNImageRequestHandler(cgImage:image,orientation:.up,options:[:]).perform([fallback])
            return fallback
        }
    }

    static func map(_ buffer: CVPixelBuffer) -> InstanceMap? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(buffer,.readOnly)==kCVReturnSuccess else {return nil}
        defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
        guard let source = CVPixelBufferGetBaseAddress(buffer) else {return nil}
        return InstanceMap(source,width:CVPixelBufferGetWidth(buffer),height:CVPixelBufferGetHeight(buffer),
                           pitch:CVPixelBufferGetBytesPerRow(buffer))
    }
}

enum OnDeviceSearch {
    struct Result {
        var findings = [ImageFinding]()
        var skipped = Set<String>()
        var executed = 0
    }
    struct Series {
        var images = [PhotoMatch]()
        var examined = 0
        var failed = 0
        var unavailable = Set<String>()
    }

    static func examine(_ image: CGImage,reading: Bool,objects: Bool,
                        depth: PhotoDepth? = nil,project: Project? = nil) throws -> Result {
        var output = Result()
        do {
            let classes = try VisionProcessor.perform(image) { VNClassifyImageRequest() }
            output.executed+=1
            for hit in (classes.results ?? []).filter({$0.confidence>=0.60}).prefix(8) {
                let name = ImageAnalysis.name(hit.identifier)
                if output.findings.contains(where:{$0.content==name}) {continue}
                output.findings.append(ImageFinding(kind:.scene,content:name,box:nil,confidence:hit.confidence))
            }
        } catch { output.skipped.insert("Kategorien") }
        try Task.checkCancellation()
        if objects {
            do {
                let request = try VisionProcessor.perform(image) { VNGenerateForegroundInstanceMaskRequest() }
                output.executed+=1
                if let mask = request.results?.first?.instanceMask,let map = VisionProcessor.map(mask) {
                    let bounds = CGRect(x:0,y:0,width:image.width,height:image.height)
                    for region in map.regions(limit:4) {
                        try Task.checkCancellation()
                        let frame = region.box.applying(CGAffineTransform(scaleX:bounds.width,y:bounds.height))
                        let padding = min(frame.width,frame.height)*0.07
                        let rect = frame.insetBy(dx:-padding,dy:-padding).integral.intersection(bounds)
                        guard rect.width>=24,rect.height>=24,let part = image.cropping(to:rect) else {continue}
                        guard let classified = try? VisionProcessor.perform(part,make:{ VNClassifyImageRequest() }),
                              let item = classified.results?.first,item.confidence>=0.56 else { continue }
                        var finding = ImageFinding(kind:.subject,content:ImageAnalysis.name(item.identifier),
                                                   box:region.box,confidence:item.confidence)
                        if let project,let depth { finding.locate(in:depth,project:project,region:map,instance:region.number) }
                        output.findings.append(finding)
                    }
                }
            } catch { output.skipped.insert("Objektrahmen") }
        }
        if reading {
            try Task.checkCancellation()
            do {
                let text: VNRecognizeTextRequest = try VisionProcessor.perform(image) { () -> VNRecognizeTextRequest in
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.recognitionLanguages = ["de-DE","en-US"]
                    request.usesLanguageCorrection = true
                    return request
                }
                output.executed+=1
                for box in (text.results ?? []).prefix(40) {
                    guard let best = box.topCandidates(1).first,best.confidence>=0.40 else {continue}
                    var finding = ImageFinding(kind:.text,content:String(best.string.prefix(300)),
                                              box:ImageFinding.portrait(box.boundingBox),confidence:best.confidence)
                    if let project,let depth { finding.locate(in:depth,project:project) }
                    output.findings.append(finding)
                }
            } catch { output.skipped.insert("Text") }
            try Task.checkCancellation()
            do {
                let codes = try VisionProcessor.perform(image) { VNDetectBarcodesRequest() }
                output.executed+=1
                for box in (codes.results ?? []).prefix(20) {
                    guard let text = box.payloadStringValue,!text.isEmpty else { continue }
                    var finding = ImageFinding(kind:.code,content:String(text.prefix(1024)),
                                              box:ImageFinding.portrait(box.boundingBox),confidence:box.confidence)
                    if let project,let depth { finding.locate(in:depth,project:project) }
                    output.findings.append(finding)
                }
            } catch { output.skipped.insert("Codes") }
        }
        try Task.checkCancellation()
        guard output.executed>0 else { throw VisionIssue.unavailable }
        // Keep localizable findings ahead of broad scene guesses. Within a
        // group preserve Vision's reading order, including multi-line signs.
        output.findings.sort { a,b in
            if (a.mark != nil) != (b.mark != nil) { return a.mark != nil }
            if (a.box != nil) != (b.box != nil) { return a.box != nil }
            return false
        }
        return output
    }

    static func run(_ files: [FrameItem],project: Project,limit: Int,reading: Bool,objects: Bool,
                    progress: (Int,Int) -> Void) throws -> Series {
        let options = try project.frameChoices(files).filter(\.color)
        let candidates = FrameChoice.limited(options,limit:limit)
        guard !candidates.isEmpty else {throw VisionIssue.noPhoto}
        var collection = Series()
        progress(0,candidates.count)
        for (i,file) in candidates.enumerated() {
            try Task.checkCancellation()
            do {
                try autoreleasepool {
                    guard let photo = PhotoTools.thumbnail(file.photo,max:reading ? 1920:1024)?.cgImage else { throw RecordIssue.corrupt }
                    let data = try? PhotoDepth(file,projectScale:project.scaleFromSensor ?? 1)
                    let result = try examine(photo,reading:reading,objects:objects,depth:data,project:project)
                    if !result.findings.isEmpty {collection.images.append(PhotoMatch(file:file,findings:result.findings))}
                    collection.unavailable.formUnion(result.skipped)
                    collection.examined += 1
                }
            } catch is CancellationError { throw CancellationError() }
            catch {collection.failed+=1}
            progress(i+1,candidates.count)
        }
        try Task.checkCancellation()
        guard collection.examined>0 else {throw VisionIssue.unavailable}
        return collection
    }
}
