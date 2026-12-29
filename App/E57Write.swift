import Foundation

extension Project {
    func e57(_ points: [Point], to destination: URL? = nil) throws -> URL {
        var xyz = [Float](), rgb = [UInt8]()
        for point in points where crop.contains(point.p) {
            xyz.append(contentsOf: [point.p.x,-point.p.z,point.p.y])
            rgb.append(contentsOf: [point.rgb.x,point.rgb.y,point.rgb.z])
        }
        guard !xyz.isEmpty else { throw ScanError.empty }
        let url = destination ?? folder.appendingPathComponent("RaumScan.e57")
        let temporary = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard writeE57(temporary.path, xyz, rgb, Int32(xyz.count/3), UUID().uuidString, UUID().uuidString) == 1
        else { throw CocoaError(.fileWriteUnknown) }
        try Data(contentsOf: temporary, options: .mappedIfSafe).write(to: url, options: .atomic)
        return url
    }
}
