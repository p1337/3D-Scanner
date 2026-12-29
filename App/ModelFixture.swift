#if targetEnvironment(simulator) && DEBUG
import Foundation

extension Fixture {
    static func process(_ doc:Project,_ data:[Point]) throws -> (ScanModel,ProcessedMesh,String) {
        let baseline=MeshRecipe(fusion:true,photos:16)
        let base=try baseline.calculate(points:data,project:doc){_,_ in}.model
        let config=MeshSettings(source:.current,step:MeshEdit(smooth:2,keep:45),paint:true,images:24)
        let plan=try config.recipe(startingWith:baseline)
        var fractions=[Double]()
        let output=try plan.calculate(points:data,project:doc,startingWith:base) {_,v in fractions.append(v)}
        let edited=output.model
        let backup=Project.root.appendingPathComponent("export")
        let manager=FileManager.default
        try manager.createDirectory(at:backup,withIntermediateDirectories:true)
        let archive=backup.appendingPathComponent("Bearbeitet.raumscan")
        var saved=doc
        saved.meshRecipe=output.recipe
        let keep=Double(edited.triangles)/Double(base.triangles)
        let metrics="\(base.triangles) → \(edited.triangles) faces · \(edited.photoCount) photos · \(edited.photoCoverage) % · \(fractions.count) updates"
        guard plan==output.recipe,output.notice==nil,base.photoCount>0,keep>=0.45,keep<0.7,
              edited.photoCount>0,edited.photoCount<=24,edited.photoCoverage>70,
              fractions==fractions.sorted(),fractions.last==1,edited.remember(saved),
              let recalled=ScanModel.restore(saved,points:data),recalled.triangles==edited.triangles,
              recalled.photoCount==edited.photoCount else {
            throw NSError(domain:"Test",code:42,userInfo:[NSLocalizedDescriptionKey:"Editing or texture failed · "+metrics])
        }
        try ProjectBackup.write(saved,to:archive)
        let copy=try ProjectBackup.readArchive(archive)
        defer {try? manager.removeItem(at:copy.folder)}
        guard let replay=copy.meshRecipe,replay==plan else {throw RecordIssue.corrupt}
        let rebuilt=try replay.calculate(points:copy.load(),project:copy){_,_ in}.model
        guard rebuilt.triangles==edited.triangles,rebuilt.photoCount==edited.photoCount,
              rebuilt.photoCoverage==edited.photoCoverage else {
            throw NSError(domain:"Test",code:43,userInfo:[NSLocalizedDescriptionKey:"Restored \(rebuilt.triangles) faces, \(rebuilt.photoCount) photos · "+metrics])
        }
        for file in try [rebuilt.usdz(),rebuilt.glb(),rebuilt.obj()] {
            try manager.moveItem(at:file,to:backup.appendingPathComponent("Bearbeitet-"+file.lastPathComponent))
        }
        return (base,output,metrics+" · cache, archived replay and USDZ/GLB/OBJ")
    }
}
#endif
