import Foundation
import simd

enum SplatError: LocalizedError {
    case generation, output, graphics
    var errorDescription: String? {
        switch self {
        case .generation: return "Aus diesem Ausschnitt konnten keine Splats berechnet werden."
        case .output: return "Die Splat-Datei konnte nicht gespeichert werden."
        case .graphics: return "Metal-Vorschau nicht verfügbar. Der Export ist weiterhin möglich."
        }
    }
}

final class SplatAsset: Identifiable {
    let id = UUID()
    private let scene: RSSplats
    let extent: Bounds
    private(set) var viewsUsed = 0
    var count: Int { Int(scene.count) }
    var pitch: Float { scene.pitch }
    var bytes: UnsafeRawPointer { UnsafeRawPointer(scene.data!) }

    init(_ points: [Point], spacing: Float, highDetail: Bool) throws {
        var xyz = [Float](), rgb = [UInt8]()
        xyz.reserveCapacity(points.count*3)
        rgb.reserveCapacity(points.count*3)
        var bounds = Bounds()
        for value in points {
            xyz.append(value.p.x)
            xyz.append(value.p.y)
            xyz.append(value.p.z)
            rgb.append(value.rgb.x)
            rgb.append(value.rgb.y)
            rgb.append(value.rgb.z)
            bounds.add(value.p)
        }
        let maxSplats: Int32 = highDetail ? 280_000 : 115_000
        let result = rsCreateSplats(xyz,rgb,Int32(points.count),max(0.0001,spacing),maxSplats)
        guard result.owner != nil else { throw SplatError.generation }
        scene = result
        extent = bounds
    }

    deinit { rsFreeSplats(scene) }

    /// During this phase the background worker exclusively owns the scene.
    /// No rendering or file export may observe a partially updated buffer.
    private func optimize(_ project: Project, detail: Bool,progress: (Double) -> Void) throws {
        let frames = try project.frames()
        let n = min(frames.count,detail ? 56 : 24)
        guard n>0 else { return }
        var references = [(FrameItem,FrameHeader)]()
        for i in 0..<n {
            try Task.checkCancellation()
            let idx = i*(frames.count-1)/max(1,n-1)
            let header = try frames[idx].header()
            if header.hasImage && !header.gray { references.append((frames[idx],header)) }
        }
        guard !references.isEmpty else { return }
        let epochs = detail ? 3 : 2
        let scale = project.scaleFromSensor ?? 1
        for pass in 0..<epochs {
            for j in references.indices {
                try Task.checkCancellation()
                let i = pass%2==0 ? j : references.count-1-j
                let (item,h) = references[i]
                let raw = try FrameItem.checkedData(item.raw,max:h.payloadSize)
                guard raw.count==h.payloadSize else { throw RecordIssue.corrupt }
                let k = [h.intrinsics.x,h.intrinsics.y,h.intrinsics.z,h.intrinsics.w]
                let rate: Float = pass==0 ? 0.28 : 0.14
                let result = raw.withUnsafeBytes { bytes in
                    rsFitSplats(scene,bytes.bindMemory(to:UInt8.self).baseAddress,Int32(bytes.count),
                                Int32(h.width),Int32(h.height),k,h.cameraToScan,scale,rate)
                }
                if pass==0 && result.updated>0 { viewsUsed += 1 }
                progress(0.25+0.75*Double(pass*references.count+j+1)/Double(epochs*references.count))
            }
        }
    }

    static func generate(_ points: [Point],project: Project,detail: Bool,refine: Bool,progress:(Double)->Void) throws -> SplatAsset {
        try Task.checkCancellation()
        let object = try SplatAsset(points,spacing:project.voxelSize ?? 0.01,highDetail:detail)
        try Task.checkCancellation()
        progress(0.25)
        if refine { try object.optimize(project,detail:detail,progress:progress) }
        progress(1)
        return object
    }

    func order(_ axis: V,output: UnsafeMutablePointer<UInt32>) -> Bool {
        rsOrderSplats(scene,axis.x,axis.y,axis.z,output,scene.count)==1
    }
    func write(ply: Bool) throws -> URL {
        let target = try exportURL(ply ? "ply" : "splat").deletingLastPathComponent()
            .appendingPathComponent(ply ? "RaumScan-Gaussian.ply" : "RaumScan.splat")
        guard rsExportSplats(scene,target.path,ply ? 1 : 0)==1 else {
            try? FileManager.default.removeItem(at:target)
            throw SplatError.output
        }
        return target
    }
}
