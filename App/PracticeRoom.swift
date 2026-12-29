import Foundation

/// A measured-coordinate illustration for the project library. The left wall
/// has a window and the near wall has a 90 cm doorway. No camera data is used.
enum PracticeRoom {
    static let title = "Atelier · Übungsraum"

    static func points() -> [Point] {
        let wall = SIMD3<UInt8>(218,211,198)
        let end = SIMD3<UInt8>(44,142,148)
        let trim = SIMD3<UInt8>(59,72,70)
        let wood = SIMD3<UInt8>(214,143,78)
        var points = [Point]()
        points.reserveCapacity(220_000)
        // The camera started at (0,0,0), 1.45 m above the floor.
        func add(_ x: Int,_ y: Int,_ z: Int,_ c: SIMD3<UInt8>) {
            points.append(Point(p:V(Float(x-120),Float(z)-72.5,-Float(y-45))*0.02,rgb:c))
        }
        for x in 0...260 {
            for y in 0...180 { add(x,y,0, y%8==0 ? trim : wood) }
            for z in 1...135 {
                add(x,180,z,z<5 ? trim:end)
                if z>105 || x<=110 || x>=155 { add(x,0,z,z<5 ? trim:wall) }
            }
        }
        for y in 1..<180 {
            for z in 1...135 {
                if y<=42 || y>=133 || z<=45 || z>=112 { add(0,y,z,z<5 ? trim:wall) }
                add(260,y,z,z<5 ? trim:wall)
            }
        }
        for x in 95...165 {
            for y in 80...120 { add(x,y,39,wood) }
        }
        for x in [98,162] {
            for y in [83,117] {
                for z in 1..<39 {
                    for dx in 0...2 { for dy in 0...2 { add(x+dx,y+dy,z,trim) } }
                }
            }
        }
        return points
    }

    static func create() throws -> Project {
        let data = points()
        var bounds = Bounds()
        for item in data { bounds.add(item.p) }
        let project = Project(name:title,extent:bounds,crop:bounds,count:data.count,
                              voxelSize:0.02,labels:["Simulation","Atelier","Grundriss"])
        do { try project.save(data) }
        catch { try? FileManager.default.removeItem(at:project.folder); throw error }
        return project
    }
}
