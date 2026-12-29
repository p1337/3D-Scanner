import Foundation

/// An opened copy of this project can be compared with the section and the
/// independent Z-up E57 side by side. There are no photos or location fields.
@main
struct Atelier {
    static func main() throws {
        let out = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
        var room = try PracticeRoom.create()
        defer { try? FileManager.default.removeItem(at:room.folder) }
        let points = try room.load()
        let settings = CutSettings(room.crop,voxel:0.02)
        let slice = try PlanSection(points,settings:settings)
        var trace = PlanTrace()
        let corners = [XY(-2.4,-0.9),XY(2.8,-0.9),XY(2.8,2.7),XY(-2.4,2.7)]
        for p in corners {
            guard let hit = slice.snap(p,radius:0.12,edges:true), trace.add(hit) else { throw RecordIssue.corrupt }
        }
        guard trace.close(), let area = trace.area, abs(area-18.72)<0.01 else { throw RecordIssue.corrupt }
        room.sections = [SectionRecord(name:"Tür und Fenster",axis:"Z",level:settings.level,width:settings.width,
                                     minLength:settings.minLength,marks:trace.marks,closed:true,lines:true)]
        let floor = corners.map { V(Float($0.x),-1.45,-Float($0.y)) }
        let measures = [MeasureRecord(name:"Boden",marks:floor,closed:true),
                        MeasureRecord(name:"Türbreite",marks:[V(-0.2,-1.45,0.9),V(0.7,-1.45,0.9)],closed:false)]
        room.measurements = measures
        try room.save()
        let archive = out.appendingPathComponent("Atelier.raumscan")
        try ProjectBackup.write(room,to:archive)
        try ProjectBackup.readArchive(archive,comparing:room)
        let restored = try ProjectBackup.readArchive(archive)
        defer { try? FileManager.default.removeItem(at:restored.folder) }
        guard restored.sections?.first?.marks == trace.marks,restored.measurements?.count==2 else {
            throw RecordIssue.corrupt
        }
        let e57 = try restored.e57(restored.load())
        try FileManager.default.copyItem(at:e57,to:out.appendingPathComponent("Atelier.e57"))
        try Survey.csv(measures).write(to:out.appendingPathComponent("Atelier-Masse.csv"))
        try Survey.dxf(measures).write(to:out.appendingPathComponent("Atelier-Masse.dxf"))
        print(points.count,"colored points, section",area,"square metres and two measurements restored")
    }
}
