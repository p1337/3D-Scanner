import Foundation

@main
struct DeviationCheck {
    static func fail(_ cloud:[Point],_ settings:DeviationOptions,_ expected:DeviationFailure) throws {
        do {
            _ = try DeviationMap.build(cloud,options:settings)
            fatalError("Expected failure for \(expected)")
        } catch let problem as DeviationFailure { precondition(expected == problem,"Received \(problem) instead of \(expected)") }
    }
    static func main() throws {
        let path = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        try FileManager.default.createDirectory(at:path,withIntermediateDirectories:true)
        let example = try PracticeFloor.create()
        defer { try? FileManager.default.removeItem(at:example.folder) }
        let points = try example.load()
        let level = try DeviationMap.build(points,options:DeviationOptions())
        let gradient = tan(level.measured.slope * Double.pi / 180)
        print("Level",level.width,level.height,level.cells.count,level.included,gradient,level.low,level.high)
        precondition(abs(gradient-0.02)<0.00015)
        precondition(level.included == points.count && level.cells.count < level.width*level.height)
        precondition(abs(level.low+0.052)<0.003 && level.high>0.06)
        precondition(level.plane.normal == SIMD3<Double>(0,1,0) && abs(level.median)<0.002)
        precondition(level.nearest(x:0.22,y:0.68)==nil && level.nearest(x:-1,y:0)==nil)
        for cell in level.cells {
            let x=(Double(cell.key%level.width)+0.5)/Double(level.width)
            let y=1-(Double(cell.key/level.width)+0.5)/Double(level.height)
            precondition(level.nearest(x:x,y:y)?.p==cell.p)
        }
        let fit = try DeviationMap.build(points,options:DeviationOptions(reference:.fit))
        let bump = fit.nearest(x:0.65,y:0.39)!
        print("Fit",fit.rms,fit.p05,fit.p95,fit.low,fit.high,"bump",bump.p,bump.d)
        precondition(fit.p05 > -0.002 && fit.p95<0.002 && abs(bump.d-0.042)<0.002)
        precondition(fit.cells.reduce(0){$0+$1.count}==points.count)
        precondition(DeviationMap.color(-1,scale:0.02)==SIMD3<UInt8>(58,111,250))
        precondition(DeviationMap.color(1,scale:0.02)==SIMD3<UInt8>(255,86,62))
        for (map,name,scale) in [(fit,"Ausgleich",0.05),(level,"Gefaelle",0.05)] {
            try map.csv().write(to:path.appendingPathComponent(name+".csv"))
            _ = try example.e57(map.points(scale:scale),to:path.appendingPathComponent(name+".e57"))
        }
        let room = PracticeRoom.points()
        let floor = try DeviationMap.build(room,options:DeviationOptions())
        precondition(abs(floor.plane.anchor.y+1.45)<0.001)
        precondition(floor.included < room.count-50000)
        let ceiling = points.map {Point(p:$0.p+V(0,2.7,0),rgb:$0.rgb)}
        let roof = try DeviationMap.build(room+ceiling,options:DeviationOptions(source:.ceiling,reference:.fit))
        print("Floor & ceiling",floor.plane.anchor,roof.plane.anchor,roof.plane.slope)
        precondition(abs(roof.plane.anchor.y-1.25)<0.01)
        let wall = points.map {Point(p:V($0.p.x,-$0.p.z,$0.p.y),rgb:$0.rgb)}
        let marks = [V(-2,-1,-1.49),V(2,-1,-1.41),V(0,1,-1.45)]
        var options = DeviationOptions(source:.marks,reference:.vertical,marks:marks)
        let vertical = try DeviationMap.build(wall,options:options)
        precondition(vertical.plane.normal.z>0.99 && vertical.plane.normal.y==0 && vertical.high>0.04)
        options.reference = .manual
        options.marks.reverse()
        let manual = try DeviationMap.build(wall,options:options)
        precondition(manual.plane.normal.z>0.99 && abs(manual.high-0.042)<0.002)
        precondition(manual.plane.v.y>0.99 && manual.plane.u.x>0.99)
        for m in marks {precondition(abs(manual.plane.project(m).z)<0.00001)}
        options.reference = .level
        try fail(wall,options,.tilt)
        options.marks[2] = options.marks[0]
        try fail(wall,options,.markers)
        try fail([],DeviationOptions(),.sample)
        try fail(points,DeviationOptions(reference:.manual),.markers)
        try fail(points,DeviationOptions(grid:0),.sample)
        try fail(points+[Point(p:V(repeating:.nan),rgb:.zero)],DeviationOptions(),.sample)
        let line = (0...100).map {Point(p:V(Float($0)/10,-1,0),rgb:.zero)}
        try fail(line,DeviationOptions(),.thin)
        let enlarged = points.map {Point(p:V($0.p.x*91,0,$0.p.z*94),rgb:$0.rgb)}
        let large = try DeviationMap.build(enlarged,options:DeviationOptions(grid:0.005))
        precondition(large.grid>0.005 && large.width*large.height<=450000)
        if CommandLine.arguments.contains("--full") {
            let start=Date()
            let data=(0..<750000).map {Point(p:V(Float($0%1000)/100,0,Float($0/1000)/100),rgb:.zero)}
            let dense=try DeviationMap.build(data,options:DeviationOptions(grid:0.01))
            precondition(dense.cells.count>180000 && dense.included==750000 && dense.rms==0)
            print("750k points",dense.cells.count,"cells",Date().timeIntervalSince(start),"s")
        }
        print("Deviation fitting, picking, masks, borders, Z-up CSV and E57 completed")
    }
}
