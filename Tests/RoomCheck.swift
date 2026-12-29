import Foundation

@main
struct RoomCheck {
    static func main() throws {
        let path = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        try FileManager.default.createDirectory(at:path,withIntermediateDirectories:true)
        var room = try PracticeRoom.create()
        defer { try? FileManager.default.removeItem(at:room.folder) }
        let points = try room.load()
        let settings = CutSettings(room.crop,voxel:0.02)
        let slice = try PlanSection(points,settings:settings)
        var trace = PlanTrace()
        let corners = [XY(-2.4,-0.9),XY(2.8,-0.9),XY(2.8,2.7),XY(-2.4,2.7)]
        for p in corners {
            guard let hit = slice.snap(p,radius:0.12,edges:true), trace.add(hit) else { throw BIMIssue.outline }
        }
        guard trace.close(), let area = trace.area, abs(area-18.72)<0.01 else { throw BIMIssue.outline }
        var config = RoomShape.profile(room.crop)
        let empty = try RoomShape(trace,config)
        let found = try OpeningFinder.find(empty,points:points,spacing:0.02)
        for hole in found {
            print(hole.kind.rawValue,hole.edge,hole.start,hole.width,hole.sill,hole.height)
        }
        guard found.count==2,let door = found.first(where:{$0.kind == .door}),
              let window = found.first(where:{$0.kind == .window}),
              door.edge==0, window.edge==3, abs(door.start-2.2)<0.01,
              abs(door.width-0.90)<0.01, abs(door.height-2.12)<0.03,
              abs(window.width-1.82)<0.01, abs(window.sill-0.9)<0.01,
              abs(window.height-1.34)<0.01 else { print("Opening check failed");exit(2) }
        config.holes = found
        let model = try RoomShape(trace,config)
        guard model.blocks.count==9,abs(model.volume-50.544)<0.01 else { throw BIMIssue.size }
        try model.writeIFC(to:path.appendingPathComponent("Atelier-BIM.ifc"),name:room.name)
        let noDuplicates = try OpeningFinder.find(model,points:points,spacing:0.02)
        precondition(noDuplicates.isEmpty)
        let record = SectionRecord(name:"Grundriss inklusive Wände",axis:"Z",level:settings.level,width:settings.width,
                                     minLength:settings.minLength,marks:trace.marks,closed:true,lines:true,room:config)
        room.sections = [record]
        try room.save()
        let archive = path.appendingPathComponent("Atelier-BIM.raumscan")
        try ProjectBackup.write(room,to:archive)
        let restored = try ProjectBackup.readArchive(archive)
        defer { try? FileManager.default.removeItem(at:restored.folder) }
        precondition(restored.sections?.first?.room==config)
        let larger = record.rescaled(1.05)
        precondition(larger.valid && abs(larger.room!.holes[0].width/door.width-1.05)<0.0001)
        var invalid = config
        var repeatDoor = door
        repeatDoor.id = UUID()
        invalid.holes.append(repeatDoor)
        precondition((try? RoomShape(trace,invalid)) == nil)
        invalid = config
        invalid.holes[1].height = 8
        precondition((try? RoomShape(trace,invalid)) == nil)
        invalid = config
        invalid.holes[1].edge = 99
        precondition((try? RoomShape(trace,invalid)) == nil)
        var reverse = RoomShape.profile(room.crop)
        let opposite = PlanTrace(marks:corners.reversed(),closed:true)
        reverse.holes = try OpeningFinder.find(RoomShape(opposite,reverse),points:points,spacing:0.02)
        precondition(reverse.holes.count==2)
        try RoomShape(opposite,reverse).writeIFC(to:path.appendingPathComponent("Reverse.ifc"),name:"Atelier rückwärts")
        let ell = PlanTrace(marks:[XY(0,0),XY(5,0),XY(5,2),XY(3,2),XY(3,4),XY(0,4)],closed:true)
        var base = RoomShape.profile(room.crop)
        let concave = try RoomShape(ell,base)
        precondition(concave.area==16 && concave.blocks.count==6)
        try concave.writeIFC(to:path.appendingPathComponent("L.ifc"),name:"L-förmig")
        base.includeSpace = false
        try RoomShape(ell,base).writeIFC(to:path.appendingPathComponent("Walls.ifc"),name:"Ohne Raumkörper")
        base.includeSpace = true
        base.includeWalls = false
        try RoomShape(ell,base).writeIFC(to:path.appendingPathComponent("Space.ifc"),name:"Innenvolumen")
        let crossings = PlanTrace(marks:[XY(0,0),XY(4,4),XY(0,4),XY(4,0)],closed:true)
        precondition((try? RoomShape(crossings,base))==nil)
        print("Profiles, scan coordinates, reversed wall order, floor, concavity, overlap and rescaling OK")
    }
}
