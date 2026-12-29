#if targetEnvironment(simulator) && DEBUG
import SwiftUI
import UniformTypeIdentifiers

struct ShelfExample: View {
    @StateObject private var storage=Storage()
    @State private var examples:[BackupEntry]?
    var body:some View {
        NavigationStack {
            if let examples {ShelfView(storage:storage,fixture:examples)}
            else {ProgressView("Dateien werden geprüft …")}
        }.task {
            do {
                guard let declared=Bundle.main.object(forInfoDictionaryKey:"CFBundleDocumentTypes") as? [[String:Any]],
                      let types=declared.first?["LSItemContentTypes"] as? [String],
                      types.first=="de.p1337.raumscan.project",
                      let projectType=UTType(filenameExtension:"raumscan"),
                      projectType.conforms(to:.data),projectType.identifier==types.first else {
                    Fixture.report("Missing document association",error:true)
                    return
                }
                let example=try await Practice.open(reusing:[])
                storage.destination="Testordner"
                examples=try await Task.detached(priority:.userInitiated) {try prepare(example)}.value
                Fixture.report("RaumScan document association · 4 catalog entries · full and cropped archive restore · 28 source images")
            } catch {Fixture.report(String(describing:error),error:true)}
        }
    }

    private func prepare(_ original:Project) throws -> [BackupEntry] {
        let root=Project.root.appendingPathComponent("export")
        let manager=FileManager.default
        try manager.createDirectory(at:root,withIntermediateDirectories:true)
        func save(_ p:Project,_ name:String) throws -> URL {
            let url=root.appendingPathComponent(name+".raumscan")
            try ProjectBackup.write(p,to:url)
            try ProjectBackup.readArchive(url,comparing:p)
            return url
        }
        let full=try save(original,"Orbit")
        _ = try save(PracticeRoom.create(),"Atelier")
        _ = try save(PracticeFloor.create(),"Gefaelle")
        let shared=root.appendingPathComponent("Punkte.raumscan")
        let points=try original.load().filter{$0.p.y>0}
        guard points.count>2000 && points.count<original.count else {throw RecordIssue.corrupt}
        try ProjectBackup.writeVisible(points,voxel:original.voxelSize,to:shared)
        let inventory=try BackupEntry.list(root)
        guard inventory.count==4,inventory.allSatisfy(\.canRestore) else {throw RecordIssue.corrupt}
        let a=try Storage.importFile(full)
        let b=try Storage.importFile(shared)
        let restored=try b.load()
        let frames=try a.frames()
        guard a.id != original.id,a.count==original.count,frames.count==28,
              b.frameCount==0,b.location==nil,b.labels==nil,b.count==points.count,
              Project.encode(restored)==Project.encode(points),
              !BackupEntry.separate(shared,from:root),BackupEntry.separate(full,from:original.folder) else {throw RecordIssue.corrupt}
        return inventory
    }
}
#endif
