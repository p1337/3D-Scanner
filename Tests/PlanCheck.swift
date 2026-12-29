import Foundation

func testPlan(_ directory: URL) throws {
    let source = try PracticeRoom.create()
    defer { try? FileManager.default.removeItem(at:source.folder) }
    let points = try source.load()
    let measure = [XY(-2.4,-0.9),XY(2.8,-0.9),XY(2.8,2.7),XY(-2.4,2.7)]
    var trace = PlanTrace()
    for p in measure { precondition(trace.add(p)) }
    precondition(trace.close() && abs((trace.area ?? 0)-18.72)<0.0001 && abs(trace.length-17.6)<0.0001)
    trace.undo()
    precondition(trace.area == nil && trace.close())
    var bad = PlanTrace()
    precondition(bad.add(measure[0]) && bad.add(measure[2]) && bad.add(measure[1]) && !bad.add(measure[3]))
    for axis in CutAxis.allCases {
        let options = CutSettings(source.crop,voxel:0.02,axis:axis)
        let slice = try PlanSection(points,settings:options)
        precondition(slice.observations>=slice.points.count && !slice.lines.isEmpty)
        if axis == .level {
            precondition(slice.lines.count==6)
            for point in measure {
                let p = slice.snap(point+XY(0.021,0.008),radius:0.12,edges:true)
                precondition(p != nil && norm2(p!-point)<0.012)
            }
        }
        let marks = axis == .level ? trace : PlanTrace()
        let world = directory.appendingPathComponent(axis.axisName+"-world.dxf")
        try CADSection.write(slice,trace:marks,showLines:true,spatial:true,to:world)
        let flat = directory.appendingPathComponent(axis.axisName+"-2D.dxf")
        try CADSection.write(slice,trace:marks,showLines:false,spatial:false,to:flat)
        print(axis.axisName,options.level,slice.observations,slice.points.count,slice.lines.count)
    }
    print("3 sections, corner snap, 18.72 m², closed trace, self-intersection rejection and export OK")
}
