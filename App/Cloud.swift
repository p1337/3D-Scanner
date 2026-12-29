import Foundation

typealias V = SIMD3<Float>
struct Point: Codable {
    let p: V
    let rgb: SIMD3<UInt8>
}

struct Bounds: Codable {
    var low = V(repeating: .infinity)
    var high = V(repeating: -.infinity)
    mutating func add(_ p: V) {
        for i in 0..<3 {
            low[i] = min(low[i], p[i])
            high[i] = max(high[i], p[i])
        }
    }
    func contains(_ p: V) -> Bool {
        (0..<3).allSatisfy { low[$0] <= p[$0] && p[$0] <= high[$0] }
    }
    var center: V { (low + high) / 2 }
}

struct Fix: Codable {
    let latitude, longitude, accuracy: Double
    let time: Date
}
struct Project: Identifiable, Codable {
    var id = UUID()
    var name: String
    var date = Date()
    var location: Fix?
    var magneticHeadingDegrees: Double?
    var headingAccuracyDegrees: Double?
    var relativeHeightChangeMeters: Double?
    var pressureKPa: Double?
    var extent: Bounds
    var crop: Bounds
    var count: Int
    var radius: Float?
    var voxelSize: Float?
    var folder: URL { Self.root.appendingPathComponent(id.uuidString) }
    static var root: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static func list() throws -> [Project] {
        let dirs = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        return dirs.compactMap { url -> Project? in
            guard let data = try? Data(contentsOf: url.appendingPathComponent("project.json")) else { return nil }
            return try? JSONDecoder().decode(Project.self, from: data)
        }.sorted { $0.date > $1.date }
    }
    static func encode(_ points: [Point]) -> Data {
        var data = Data(capacity: points.count * 15)
        for point in points {
            for i in 0..<3 { withUnsafeBytes(of: point.p[i].bitPattern.littleEndian) { data.append(contentsOf: $0) } }
            data.append(point.rgb.x)
            data.append(point.rgb.y)
            data.append(point.rgb.z)
        }
        return data
    }
    func save(_ points: [Point]? = nil) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let points {
            try Self.encode(points).write(to: folder.appendingPathComponent("cloud.bin"), options: .atomic)
        }
        try JSONEncoder().encode(self).write(to: folder.appendingPathComponent("project.json"), options: .atomic)
    }
    func load() throws -> [Point] {
        let data = try Data(contentsOf: folder.appendingPathComponent("cloud.bin"))
        guard data.count % 15 == 0, data.count / 15 == count else { throw CocoaError(.fileReadCorruptFile) }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Point] in
            func value(_ i: Int) -> Float {
                Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self)))
            }
            return stride(from: 0, to: data.count, by: 15).map { i in
                Point(p: V(value(i), value(i+4), value(i+8)), rgb: SIMD3(bytes[i+12], bytes[i+13], bytes[i+14]))
            }
        }
    }
    func export(_ points: [Point], ply: Bool) throws -> URL {
        let filtered = points.filter { crop.contains($0.p) }
        guard !filtered.isEmpty else { throw ScanError.empty }
        let url = folder.appendingPathComponent("RaumScan." + (ply ? "ply" : "pts"))
        var output = ply ? """
        ply
        format ascii 1.0
        comment meters Z up
        element vertex \(filtered.count)
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        end_header

        """ : "\(filtered.count)\n"
        for point in filtered {
            let p = point.p, c = point.rgb
            output += "\(p.x) \(-p.z) \(p.y) " + (ply ? "" : "0 ") + "\(c.x) \(c.y) \(c.z)\n"
        }
        try output.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
enum ScanError: LocalizedError {
    case empty
    var errorDescription: String? { "Keine Punkte im Ausschnitt." }
}
struct Cloud {
    var points = [Point]()
    var extent = Bounds()
    var cells = Set<SIMD3<Int32>>()
    var target: V?
    var radius: Float?
    static let limit = 750_000
    mutating func insert(_ p: V, color: @autoclosure () -> SIMD3<UInt8>) {
        guard points.count < Self.limit else { return }
        if let radius {
            guard let target else { return }
            let d = p - target
            guard (d*d).sum() <= radius*radius else { return }
        }
        let cell = SIMD3<Int32>((p * 100).rounded(.down))
        guard cells.insert(cell).inserted else { return }
        points.append(Point(p: p, rgb: color()))
        extent.add(p)
    }
}

func closestPoint(_ points: [Point], start: V, direction: V, tolerance: Float) -> V? {
    var best: V?
    var nearest = Float.infinity
    for point in points {
        let v = point.p - start
        let distance = (v * direction).sum()
        guard distance > 0, distance < nearest else { continue }
        let offset = v - direction * distance
        let radius = max(0.006, distance * tolerance)
        if (offset * offset).sum() <= radius * radius {
            nearest = distance
            best = point.p
        }
    }
    return best
}
