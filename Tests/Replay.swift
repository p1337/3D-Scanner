import Foundation

/// Cross-platform replay of a simulator artifact, with no camera or Apple API.
@main
struct Replay {
    static func main() throws {
        let path = URL(fileURLWithPath:CommandLine.arguments[1])
        try FileManager.default.createDirectory(at:Project.root,withIntermediateDirectories:true)
        let project = try ProjectBackup.readArchive(path)
        let fm = FileManager.default
        defer { try? fm.removeItem(at:project.folder) }
        let rebuilt = try project.rebuild(RebuildSettings()) { _ in }
        defer { try? fm.removeItem(at:rebuilt.folder) }
        let data = try rebuilt.load()
        let fused = try DepthFusion.build(data,project:rebuilt) { p in precondition((0...1).contains(p)) }
        defer { freeSurface(fused.mesh) }
        precondition(fused.views==3 && fused.mesh.indexCount>6000)
        let fit = ScaleFit(markers:[.zero,V(1,0,0)],meters:[1.04])!
        let calibrated = try rebuilt.calibrated(points:data,fit:fit)
        defer { try? fm.removeItem(at:calibrated.folder) }
        let rescaled = try DepthFusion.build(calibrated.load(),project:calibrated) { _ in }
        defer { freeSurface(rescaled.mesh) }
        precondition(rescaled.views==3 && rescaled.mesh.indexCount>6000)
        precondition(abs(rescaled.mesh.pitch/fused.mesh.pitch-1.04)<0.0001)
        print("Restored \(project.frameCount ?? 0) iOS images, rebuilt \(data.count) points, TSDF \(fused.mesh.indexCount/3) triangles, pitch \(fused.mesh.pitch) m, rescaled OK")
    }
}
