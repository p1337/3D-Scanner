#if targetEnvironment(simulator) && DEBUG
import UIKit

extension Fixture {
    static func checkCutout(_ original:Project,_ selection:CutoutResult,_ source:FrameItem) throws -> String {
        guard selection.points.count>500,selection.points.count<original.count,
              let view=selection.volume.views.first,let overlay=selection.overlay?.cgImage,
              overlay.width==view.height,overlay.height==view.width else {throw RecordIssue.corrupt}
        let copy=try selection.volume.save(selection.points,project:original){_ in}
        let directory=Project.root.appendingPathComponent("export")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let archive=directory.appendingPathComponent("Freigestellt.raumscan")
        try ProjectBackup.write(copy,to:archive)
        try ProjectBackup.readArchive(archive,comparing:copy)
        let archiveCopy=try ProjectBackup.readArchive(archive)
        let rebuilt=try archiveCopy.rebuild(RebuildSettings(spacing:original.voxelSize ?? 0.005)){_ in}
        guard archiveCopy.frameCount==28,rebuilt.count>300,rebuilt.id != copy.id,
              original.id != copy.id,copy.target==view.seed,archiveCopy.count==selection.points.count,
              let radius=copy.radius else {throw RecordIssue.corrupt}
        let remade=try rebuilt.load()
        for p in remade {
            let d=view.seed-p.p
            guard (d*d).sum()<=radius*radius+0.00001 else {throw RecordIssue.corrupt}
        }
        let depth=try CutoutProcessor.calculate(project:original,points:original.load(),source:source,
                       touch:SIMD2(0.5,0.22),settings:CutoutSettings(radius:0.12,thickness:0.12,vision:false)){_ in}
        guard depth.volume.recognized==0,depth.points.count>500,depth.points.count<original.count else {throw RecordIssue.corrupt}
        return "Cutout · \(selection.points.count) selected · \(selection.volume.recognized) Vision views · \(rebuilt.count) rebuilt from 28 masked frames · \(depth.points.count) depth-only"
    }
}
#endif
