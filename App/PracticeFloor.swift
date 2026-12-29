import Foundation

/// Deliberately incomplete measured grid for reproducible inspection. There
/// is a 2 % ramp along +X, a 42 mm raised patch and a rectangular gap.
enum PracticeFloor {
    static let title = "Gefälle · Übungsfläche"
    static func points() -> [Point] {
        var result = [Point]()
        result.reserveCapacity(48000)
        for j in -90...90 {
            for i in -130...130 {
                if (-85 ... -60).contains(i) && (-45 ... -20).contains(j) { continue }
                let x = Float(i) / 50, y = Float(j) / 50
                let a = x - 0.8, b = y - 0.38
                let bump: Float = a*a + b*b < 0.34*0.34 ? 0.042 : 0
                let noise = Float(((i+130)*37 + (j+90)*83) % 17 - 8) * 0.00015
                let h = -1.45 + 0.02*x + bump + noise
                let rgb: SIMD3<UInt8> = (i%25==0 || j%25==0) ? SIMD3(100,114,124) : SIMD3(195,202,207)
                result.append(Point(p:V(x,h,-y),rgb:rgb))
            }
        }
        return result
    }

    static func create() throws -> Project {
        let cloud = points()
        var bounds = Bounds()
        for p in cloud { bounds.add(p.p) }
        let project = Project(name:title,extent:bounds,crop:bounds,count:cloud.count,
                              voxelSize:0.02,labels:["Simulation","Boden","Gefälle"])
        do { try project.save(cloud) }
        catch { try? FileManager.default.removeItem(at:project.folder); throw error }
        return project
    }
}
