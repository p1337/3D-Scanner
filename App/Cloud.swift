import Foundation

typealias V = SIMD3<Float>
struct Point: Codable {
    let p: V
    let rgb: SIMD3<UInt8>
    // The disk XYZRGB payload stays byte-compatible. Direction and acquisition
    // grade live in an optional, checked sidecar, never in the export colour.
    var view: UInt32 = 0
    var grade: Int { Int(view>>24) }
    var direction: V {
        V(Float(Int8(truncatingIfNeeded:view)),Float(Int8(truncatingIfNeeded:view>>8)),
          Float(Int8(truncatingIfNeeded:view>>16)))/127
    }
    func facing(_ n: V) -> UInt32 {
        func byte(_ f:Float) -> UInt32 {
            UInt32(UInt8(bitPattern:Int8(clamping:Int((f*127).rounded()))))
        }
        return byte(n.x) | byte(n.y)<<8 | byte(n.z)<<16 | (view & 0xff000000)
    }
}

struct Bounds: Codable, Equatable {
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
/// Dimensions in survey metres. Openings are measured from the first end
/// of the corresponding edge in the saved floor outline.
struct WallOpening: Identifiable, Codable, Equatable {
    var id = UUID()
    enum Kind: String,Codable,CaseIterable {
        case door = "Tür", window = "Fenster", gap = "Durchbruch"
    }
    var kind: Kind
    var edge: Int
    var start,width,sill,height: Double
    var end: Double { start+width }
    var top: Double { sill+height }
    func rescaled(_ f: Double) -> Self {
        var result = self
        result.start *= f
        result.width *= f
        result.sill *= f
        result.height *= f
        return result
    }
}
struct RoomProfile: Codable, Equatable {
    var floor: Double
    var height: Double
    var thickness = 0.15
    var holes = [WallOpening]()
    var includeSpace = true
    var includeWalls = true

    var bounded: Bool {
        guard abs(floor)<20000,height>0,height<1000,thickness>0,thickness<100,
              holes.count<=24, Set(holes.map(\.id)).count == holes.count else { return false }
        return holes.allSatisfy {
            (0..<200).contains($0.edge) && (0...20000).contains($0.start) && (0...20000).contains($0.width)
            && (0...1000).contains($0.sill) && (0...1000).contains($0.height)
        }
    }
    func rescaled(_ f: Double) -> Self {
        var result = self
        result.floor *= f
        result.height *= f
        result.thickness *= f
        result.holes = holes.map { $0.rescaled(f) }
        return result
    }
}
struct SectionRecord: Identifiable, Codable {
    var id = UUID()
    var name: String
    var axis: String
    var level,width,minLength: Float
    var marks: [SIMD2<Double>]
    var closed: Bool
    var lines: Bool
    var room: RoomProfile?
    var valid: Bool {
        (room == nil || (closed && axis == "Z" && room?.bounded == true && marks.count>=3 && room!.holes.allSatisfy{ $0.edge < marks.count })) &&
        name.utf8.count<=1024 && ["X","Y","Z"].contains(axis) &&
        abs(level)<20000 && width>0 && width<1000 && minLength>0 && minLength<1000 &&
        marks.count<=200 && marks.allSatisfy{ abs($0.x)<20000 && abs($0.y)<20000 }
    }
    func rescaled(_ factor: Float) -> SectionRecord {
        var copy = self
        copy.room = room?.rescaled(Double(factor))
        copy.level *= factor
        copy.width *= factor
        copy.minLength *= factor
        copy.marks = marks.map { $0*Double(factor) }
        return copy
    }
}
struct MeasureRecord: Identifiable, Codable {
    var id = UUID()
    var name: String
    var marks: [V]
    var closed: Bool

    var valid: Bool {
        !name.isEmpty && name.utf8.count<=1024 && marks.count >= (closed ? 3:1) && marks.count<=100 &&
        marks.allSatisfy { abs($0.x)<10000 && abs($0.y)<10000 && abs($0.z)<10000 }
    }
    func rescaled(_ f: Float) -> MeasureRecord {
        var result = self
        result.marks = marks.map { $0*f }
        return result
    }
}
/// Original capture space to this project's metric coordinates. Keeping the
/// rigid basis permits a reversible ground/wall alignment after export/import.
struct ScanAxes: Codable, Equatable {
    var right=V(1,0,0), up=V(0,1,0), back=V(0,0,1), origin=V.zero
    var valid:Bool {
        let n=V(right.y*up.z-right.z*up.y,right.z*up.x-right.x*up.z,right.x*up.y-right.y*up.x)
        return abs((right*right).sum()-1)<0.0002 && abs((up*up).sum()-1)<0.0002 &&
            abs((back*back).sum()-1)<0.0002 && abs((right*up).sum())<0.0002 &&
            ((n-back)*(n-back)).sum()<0.00000004 &&
            abs(origin.x)<10000 && abs(origin.y)<10000 && abs(origin.z)<10000
    }
    func rotate(_ p:V) -> V {right*p.x+up*p.y+back*p.z}
    func move(_ p:V) -> V {rotate(p)+origin}
    func rescaled(_ f:Float) -> Self {
        var axes=self
        axes.origin *= f
        return axes
    }
}

/// A user-authored camera path is not a depth capture. Keep it separate
/// from the measured poses and preserve it in complete project backups.
struct SavedFlight:Identifiable,Codable,Equatable {
    var id=UUID()
    var name:String
    var samples:[ScanAxes]
    var lens:[Float]?
    var valid:Bool {
        if let lens,!(lens.count==samples.count && lens.allSatisfy({(0.35...5).contains($0)})) {return false}
        return !name.isEmpty && name.utf8.count<=128 && (2...480).contains(samples.count) && samples.allSatisfy(\.valid)
    }
    func map(_ transform:(ScanAxes)->ScanAxes) -> Self {
        var path=self
        path.samples=samples.map(transform)
        return path
    }
}

/// The editable model is a recipe, not an extra copy of the source photos.
/// A complete backup or an evicted cache can reproduce the same operations.
struct MeshEdit: Codable, Equatable {
    var smooth: Int = 0
    var keep: Int = 100
    var active: Bool {smooth != 0 || keep != 100}
    var valid: Bool {(0...8).contains(smooth) && (10...100).contains(keep)}
}

enum ModelQuality:Int,Codable,CaseIterable {
    case standard,fine,maximum
    var name:String {
        switch self {case .standard:return "HD";case .fine:return "Fein";case .maximum:return "Max"}
    }
    var next:Self {self == .standard ? .fine:.maximum}
    /// Reprocessing can start with smaller cells than live acquisition.
    /// Keep scans already below the 5 mm live slider limit at least as fine.
    func replaySpacing(_ initial:Float)->Float {
        let factor:Float
        switch self {case .standard:factor=1;case .fine:factor=0.65;case .maximum:factor=0.40}
        return max(0.002,min(0.05,initial*factor))
    }
    var depthLimit:Int {
        switch self {case .standard:return 160;case .fine:return 240;case .maximum:return 320}
    }
}

struct MeshRecipe: Codable, Equatable {
    var fusion = false
    var steps = [MeshEdit]()
    var photos = 0
    var quality:ModelQuality?
    var adjustedSpacing:Float?
    // Nil preserves the exact original model when replaying an older project.
    var normalDistance:Bool?
    // Only new reconstructions may use separately confirmed live measurements.
    var liveSupport:Bool?
    var valid: Bool {
        (normalDistance==nil || fusion) &&
        (liveSupport==nil || (fusion && normalDistance==true)) &&
        (adjustedSpacing==nil || (fusion && quality != nil && quality != .standard && (0.00001...10).contains(adjustedSpacing ?? 0))) &&
        (0...64).contains(photos) && steps.count<=8 && steps.allSatisfy{$0.active && $0.valid}
    }
}

/// Snapshot metadata is part of the backup. The immutable capture is
/// shared by every recipe. Only the currently visible surface is cached.
struct ModelVersion:Identifiable,Codable,Equatable {
    enum Stage:String,Codable {
        case points,preview,depth,geometry,texture,edited,earlier
        var name:String {
            switch self {
            case .points:return "Originalpunkte"
            case .preview:return "Vorschau"
            case .depth:return "Tiefenfusion"
            case .geometry:return "Oberfläche"
            case .texture:return "Fototextur"
            case .edited:return "Bearbeitung"
            case .earlier:return "Bisheriges Modell"
            }
        }
        var symbol:String {
            switch self {
            case .points:return "circle.grid.3x3"
            case .preview:return "cube"
            case .depth:return "square.3.layers.3d"
            case .geometry:return "cube.fill"
            case .texture:return "photo.on.rectangle"
            case .edited:return "slider.horizontal.3"
            case .earlier:return "archivebox"
            }
        }
    }
    var id=UUID()
    var parent:UUID?
    var date:Date
    var stage:Stage
    var crop:Bounds
    var recipe:MeshRecipe?
    var pitch:Float?
    var triangles:Int?
    var photos:Int?
    var coverage:Int?
    var quality:ModelQuality {recipe?.quality ?? .standard}
    var detail:String {
        var labels=[String]()
        if recipe != nil {labels.append(quality.name)}
        if let pitch {labels.append(String(format:"%.1f mm",pitch*1000).replacingOccurrences(of:".0 mm",with:" mm").replacingOccurrences(of:".",with:","))}
        if let triangles {labels.append("\(triangles.formatted()) Dreiecke")}
        if let photos,photos>0 {labels.append("\(photos) Fotos")}
        if let coverage,coverage>0 {labels.append("\(coverage) %")}
        return labels.joined(separator:" · ")
    }
    func valid(_ extent:Bounds)->Bool {
        guard abs(date.timeIntervalSinceReferenceDate)<10_000_000_000,recipe?.valid != false,
              (recipe == nil) == (stage == .points || stage == .preview),
              (0.000001...1000).contains(pitch ?? 0.01),(1...3_000_000).contains(triangles ?? 1),
              (0...64).contains(photos ?? 0),(0...100).contains(coverage ?? 0),
              extent.contains(crop.low),extent.contains(crop.high),
              (0..<3).allSatisfy({crop.low[$0]<=crop.high[$0]}) else {return false}
        switch stage {
        case .texture:return (recipe?.photos ?? 0)>0
        case .geometry,.depth:return recipe?.photos==0
        case .points:return crop==extent
        default:return true
        }
    }
}

/// A print is derived from the source points and a particular crop. It never
/// replaces the metric room surface or changes the scale of measurements.
struct PrintSettings: Codable, Equatable {
    var height: Double
    var stand = false
    var detail = 1
    var bridge = 1
    var colors = 4
    var factor = 1.5
    var thickness = 5.0
    var valid: Bool {
        (5...5000).contains(height) && (0...2).contains(detail) && (0...2).contains(bridge)
            && [0,2,3,4,5,6,8].contains(colors)
            && (0.5...2.5).contains(factor) && (1...30).contains(thickness)
    }
    var baseHeight: Double {stand ? thickness:0}
    var totalHeight: Double {height+baseHeight}
    static func suggested(for height: Double) -> Self {
        Self(height:min(180,max(5,height.rounded())))
    }
}

// Existing projects predate adjustable stands. Preserve the original
// dimensions and the user's choice of printing without a pedestal.
extension PrintSettings {
    init(from decoder:Decoder) throws {
        let c=try decoder.container(keyedBy:CodingKeys.self)
        height=try c.decode(Double.self,forKey:.height)
        stand=try c.decode(Bool.self,forKey:.stand)
        detail=try c.decode(Int.self,forKey:.detail)
        bridge=try c.decode(Int.self,forKey:.bridge)
        colors=try c.decode(Int.self,forKey:.colors)
        factor=try c.decodeIfPresent(Double.self,forKey:.factor) ?? 1.5
        thickness=try c.decodeIfPresent(Double.self,forKey:.thickness) ?? 5
    }
}

struct PrintRecord: Identifiable, Codable, Equatable {
    var id=UUID()
    var date=Date()
    var crop: Bounds
    var settings: PrintSettings
    var diameter: Float
    var triangles: Int
    var palette: [UInt8]?
    func valid(_ extent: Bounds) -> Bool {
        guard settings.valid,abs(date.timeIntervalSinceReferenceDate)<10_000_000_000,
              (1...3_000_000).contains(triangles),diameter.isFinite,
              settings.stand ? diameter>0 : diameter==0,
              extent.contains(crop.low),extent.contains(crop.high),
              (0..<3).allSatisfy({crop.low[$0]<=crop.high[$0]}) else {return false}
        if let palette {
            return !palette.isEmpty && palette.count%3==0 && palette.count<=settings.colors*3
        }
        return true
    }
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
    var requestedVoxel: Float?
    var maxRange: Float?
    var minimumConfidence: Int?
    var hasViewData: Bool?
    var correctedFrames: Int?
    var retiredPoints: Int?
    var captureLog:CaptureLog?
    var personMask: Bool?
    var fixedStation: Bool?
    var frameCount: Int?
    var target: V?
    var scaleFromSensor: Float?
    var scanAxes: ScanAxes?
    var groundAligned: Bool?
    var wallAligned: Bool?
    // Applied to a reprocessed copy only. Its complete source images are kept
    // for recovery, but later mesh and splat fitting respect this selection.
    var excludedFrames: [Int]?
    // One-based first frame of a new scan after registration.
    var cameraCuts: [Int]?
    var flights: [SavedFlight]?
    var meshRecipe: MeshRecipe?
    var versions:[ModelVersion]?
    var prints:[PrintRecord]?
    var selectedVersion:UUID?
    var rootProjectID:UUID?
    var parentProjectID:UUID?
    var useFrameMasks: Bool?
    var highConfidenceOnly: Bool?
    var filterDepthEdges: Bool?
    var cleanedGeometry: Bool?
    var sections: [SectionRecord]?
    var measurements: [MeasureRecord]?
    var favorite: Bool?
    var labels: [String]?
    var folder: URL { Self.root.appendingPathComponent(id.uuidString) }
    static var root: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static func list() throws -> [Project] {
        let dirs = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        return dirs.compactMap { url -> Project? in
            guard let data = try? Data(contentsOf:url.appendingPathComponent("project.json")),
                  let item = try? JSONDecoder().decode(Project.self,from:data),
                  item.id.uuidString == url.lastPathComponent, (1...Cloud.limit).contains(item.count) else { return nil }
            return item
        }.sorted { $0.date > $1.date }
    }
    static func encode(_ points: [Point]) -> Data {
        var data = Data(count: points.count * 15)
        data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            var i = 0
            for point in points {
                bytes.storeBytes(of: point.p.x.bitPattern.littleEndian, toByteOffset:i, as:UInt32.self)
                bytes.storeBytes(of: point.p.y.bitPattern.littleEndian, toByteOffset:i+4, as:UInt32.self)
                bytes.storeBytes(of: point.p.z.bitPattern.littleEndian, toByteOffset:i+8, as:UInt32.self)
                bytes[i+12] = point.rgb.x
                bytes[i+13] = point.rgb.y
                bytes[i+14] = point.rgb.z
                i += 15
            }
        }
        return data
    }
    var viewURL: URL { folder.appendingPathComponent("view.bin") }
    static func encodeViews(_ points:[Point]) -> Data {
        points.map { $0.view.littleEndian }.withUnsafeBytes { Data($0) }
    }
    func save(_ points: [Point]? = nil) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let points {
            if hasViewData==true {
                guard points.count==count else {throw CocoaError(.fileWriteUnknown)}
                try Self.encodeViews(points).write(to:viewURL,options:.atomic)
            }
            try Self.encode(points).write(to: folder.appendingPathComponent("cloud.bin"), options: .atomic)
        }
        let metadata=try JSONEncoder().encode(self)
        guard metadata.count<=1_048_576 else {throw VersionError.full}
        if (versions != nil || prints != nil) && !validVersions {throw VersionError.invalid}
        try metadata.write(to: folder.appendingPathComponent("project.json"), options: .atomic)
    }
    func load(includingView:Bool = true) throws -> [Point] {
        let data = try Data(contentsOf: folder.appendingPathComponent("cloud.bin"))
        guard data.count % 15 == 0, data.count / 15 == count else { throw CocoaError(.fileReadCorruptFile) }
        var points = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Point] in
            func value(_ i: Int) -> Float {
                Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self)))
            }
            return stride(from: 0, to: data.count, by: 15).map { i in
                Point(p: V(value(i), value(i+4), value(i+8)), rgb: SIMD3(bytes[i+12], bytes[i+13], bytes[i+14]))
            }
        }
        if includingView && hasViewData==true {
            let buffer = try Data(contentsOf:viewURL,options:.mappedIfSafe)
            guard buffer.count==count*4 else {throw CocoaError(.fileReadCorruptFile)}
            buffer.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
                for i in points.indices {
                    points[i].view=UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:i*4,as:UInt32.self))
                }
            }
        }
        return points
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
/// Matches the 16-byte Metal Sample layout. A separate validity bit preserves black points.
struct ProjectedPoint {
    var x, y, z: Float
    var rgb: UInt32
    var position: V { V(x,y,z) }
    var color: SIMD3<UInt8> {
        SIMD3(UInt8(truncatingIfNeeded: rgb), UInt8(truncatingIfNeeded: rgb >> 8), UInt8(truncatingIfNeeded: rgb >> 16))
    }
    static let missing = ProjectedPoint(x:0,y:0,z:0,rgb:0)
}

/// One serial owner submits frames. Each voxel always belongs to the same worker,
/// so concurrent workers have disjoint hash sets and never lock each other.
final class Cloud {
    private final class Shard: @unchecked Sendable {
        var seen = Set<SIMD3<Int32>>()
        var pending: [(SIMD3<Int32>, ProjectedPoint)] = []
        var added = [Point]()
        func resolve() {
            added.removeAll(keepingCapacity:true)
            for (key,value) in pending where seen.insert(key).inserted {
                added.append(Point(p:value.position,rgb:value.color))
            }
            pending.removeAll(keepingCapacity:true)
        }
    }
    private let workers = (0..<4).map { _ in Shard() }
    private(set) var points = [Point]()
    private(set) var extent = Bounds()
    var target: V?
    var radius: Float?
    let voxel: Float
    private let inverseVoxel: Float
    static let limit = 750_000

    init(voxel: Float = 0.01) {
        self.voxel = (0.002...0.10).contains(voxel) ? voxel : 0.01
        inverseVoxel = 1/self.voxel
        points.reserveCapacity(32_768)
    }

    private func cell(_ p: V) -> SIMD3<Int32>? {
        guard abs(p.x) < 10_000 && abs(p.y) < 10_000 && abs(p.z) < 10_000 else { return nil }
        if let radius {
            guard let target else { return nil }
            let d = p - target
            guard (d*d).sum() <= radius*radius else { return nil }
        }
        return SIMD3<Int32>((p * inverseVoxel).rounded(.down))
    }

    private func worker(_ key: SIMD3<Int32>) -> Shard {
        workers[Int((key.x ^ key.y ^ key.z) & 3)]
    }

    func insert(_ p: V, color: @autoclosure () -> SIMD3<UInt8>, view: UInt32 = 0) {
        guard points.count < Self.limit, let key = cell(p),
              worker(key).seen.insert(key).inserted else { return }
        points.append(Point(p:p,rgb:color(),view:view))
        extent.add(p)
    }

    /// One repeatable selection per power-of-two bucket. Varying the
    /// offset avoids stripes on regular depth maps. A growing cloud does
    /// not reshuffle earlier selections until the sample pitch changes.
    func displaySample(limit:Int = 24576) -> [Point] {
        let n=points.count
        guard limit>1,n>0 else {return []}
        if n<=limit {return Array(points[0..<n])}
        var stride=1
        while (n+stride-1)/stride>limit {stride*=2}
        var result=[Point]()
        result.reserveCapacity((n+stride-1)/stride)
        var base=0,state:UInt32=0x638d5a91
        while base<n {
            state = state &* 1664525 &+ 1013904223
            let sample = base + (Int(state>>8) & (stride-1))
            result.append(points[base+stride>=n ? n-1 : sample])
            base+=stride
        }
        return result
    }

    /// Leave space for the next depth map. Rounding down onto an aligned
    /// coarser grid keeps one original measurement in each cell. It must not
    /// move points toward the middle of a wall or change the scan's origin.
    func needsSpace(for candidates: Int) -> Bool {
        voxel < 0.0799 && points.count >= Self.limit - min(200_000,max(75_000,candidates))
    }

    func coarsened() -> Cloud {
        let compact = Cloud(voxel:min(voxel*2,0.08))
        compact.target = target
        compact.radius = radius
        compact.points.reserveCapacity(points.count/2)
        for p in points { compact.insert(p.p,color:p.rgb,view:p.view) }
        return compact
    }

    func merge(_ samples: UnsafeBufferPointer<ProjectedPoint>) {
        guard points.count < Self.limit else { return }
        for item in samples where item.rgb != 0 {
            guard let key = cell(item.position) else { continue }
            worker(key).pending.append((key,item))
        }
        let shards = workers
        if samples.count > 4096 {
            DispatchQueue.concurrentPerform(iterations:shards.count) { i in shards[i].resolve() }
        } else {
            for shard in shards { shard.resolve() }
        }
        for shard in workers {
            let room = Self.limit - points.count
            let batch = shard.added.prefix(room)
            points.append(contentsOf:batch)
            for item in batch { extent.add(item.p) }
        }
    }
}

func closestPoint(_ points: [Point], start: V, direction: V, tolerance: Float,
                  minimumRadius: Float = 0.006, hideBacks: Bool = false, eye: V? = nil) -> V? {
    var best: V?
    var nearest = Float.infinity
    for point in points {
        // The pick ray must pass through the same walls as the renderer.
        if hideBacks && point.view & 0xffffff != 0 {
            let look = eye.map { $0-point.p } ?? -direction
            if (point.direction*look).sum()<0 {continue}
        }
        let v = point.p - start
        let distance = (v * direction).sum()
        guard distance > 0, distance < nearest else { continue }
        let offset = v - direction * distance
        let radius = max(minimumRadius, distance * tolerance)
        if (offset * offset).sum() <= radius * radius {
            nearest = distance
            best = point.p
        }
    }
    return best
}


enum VersionError:LocalizedError {
    case invalid,full
    var errorDescription:String? {
        switch self {
        case .invalid:return "Dieser Stand lässt sich nicht vollständig wiederherstellen. Der bisherige Stand bleibt erhalten."
        case .full:return "Für weitere Stände reicht der Platz in diesem Projekt nicht aus. Bitte mit einer Punktkopie weiterarbeiten."
        }
    }
}

extension Project {
    var familyID:UUID {rootProjectID ?? id}
    var currentVersion:ModelVersion? {
        guard let selectedVersion else {return nil}
        return versions?.first {$0.id==selectedVersion}
    }
    var validVersions:Bool {
        guard rootProjectID != id,parentProjectID != id else {return false}
        if let prints {
            guard prints.count<=256,Set(prints.map(\.id)).count==prints.count,
                  prints.allSatisfy({$0.valid(extent)}) else {return false}
        }
        guard let versions else {return selectedVersion==nil}
        guard !versions.isEmpty,versions.count<=2048,versions.first?.stage == .points,
              let currentVersion,currentVersion.crop==crop,currentVersion.recipe==meshRecipe else {return false}
        var seen=Set<UUID>()
        for item in versions {
            guard item.valid(extent),item.parent.map({seen.contains($0)}) ?? seen.isEmpty,seen.insert(item.id).inserted else {return false}
        }
        return true
    }
    /// Reopening a saved print does not create duplicates in the timeline.
    @discardableResult mutating func rememberPrint(_ item:PrintRecord) throws -> Bool {
        guard item.valid(extent) else {throw VersionError.invalid}
        var history=prints ?? []
        guard !history.contains(where: {
            $0.crop==item.crop && $0.settings==item.settings && $0.palette==item.palette
                && $0.diameter==item.diameter && $0.triangles==item.triangles
        }) else {return false}
        guard history.count<256 else {throw VersionError.full}
        history.append(item)
        prints=history
        return true
    }
    mutating func forkHistory(from original:Project) {
        versions=nil
        prints=nil
        selectedVersion=nil
        rootProjectID=original.familyID
        parentProjectID=original.id
        meshRecipe=nil
    }
    private mutating func appendVersion(_ stage:ModelVersion.Stage,_ recipe:MeshRecipe?,date:Date,
                                        pitch:Float?=nil,faces:Int?=nil,photos:Int?=nil,coverage:Int?=nil) {
        let version=ModelVersion(parent:selectedVersion,date:date,stage:stage,
            crop:stage == .points ? extent:crop,recipe:recipe,pitch:pitch,triangles:faces,photos:photos,coverage:coverage)
        if versions==nil {versions=[]}
        versions?.append(version)
        selectedVersion=version.id
    }

    /// Build a compatible history the first time an older scan is opened.
    /// No scan is rewritten merely because the user looked at it.
    mutating func prepareVersions(pitch:Float?=nil,faces:Int?=nil,photos:Int?=nil,coverage:Int?=nil,
                                  fused:Bool=false) {
        guard versions==nil else {return}
        let existing=meshRecipe ?? (fused || (photos ?? 0)>0 ? MeshRecipe(fusion:fused,photos:(photos ?? 0)>0 ? 64:0):nil)
        appendVersion(.points,nil,date:date,pitch:voxelSize)
        appendVersion(.preview,nil,date:date,pitch:existing==nil ? pitch:nil,faces:existing==nil ? faces:nil)
        if let existing {
            meshRecipe=existing
            appendVersion(.earlier,existing,date:date,pitch:pitch,faces:faces,photos:photos,coverage:coverage)
        }
    }
    mutating func describeVersion(pitch:Float,faces:Int,photos:Int,coverage:Int) {
        guard let i=versions?.firstIndex(where:{$0.id==selectedVersion}),versions?[i].stage != .points else {return}
        versions?[i].pitch=pitch
        versions?[i].triangles=faces
        versions?[i].photos=photos
        versions?[i].coverage=coverage
    }
    /// Append to the selected parent. Selecting a past state never drops its
    /// existing children, even if a different quality is used next.
    mutating func addResult(_ recipe:MeshRecipe,pitch:Float,faces:Int,photos:Int,coverage:Int,
                            before:Int,edited:Bool=false,at time:Date=Date()) {
        prepareVersions()
        var plain=recipe
        plain.photos=0
        if !edited && recipe.fusion && !recipe.steps.isEmpty {
            var raw=plain
            raw.steps=[]
            appendVersion(.depth,raw,date:time,pitch:pitch,faces:before)
        }
        let sameGeometry=currentVersion?.recipe==plain && currentVersion?.crop==crop
        if !sameGeometry || recipe.photos==0 {
            appendVersion(edited ? .edited:.geometry,plain,date:time,pitch:pitch,faces:faces)
        }
        if recipe.photos>0 {
            appendVersion(.texture,recipe,date:time,pitch:pitch,faces:faces,photos:photos,coverage:coverage)
        }
        meshRecipe=recipe
    }
    func selecting(_ id:UUID) throws -> Project {
        guard validVersions,let item=versions?.first(where:{$0.id==id}) else {throw VersionError.invalid}
        var changed=self
        changed.crop=item.crop
        changed.meshRecipe=item.recipe
        changed.selectedVersion=id
        return changed
    }
}


/// Local, bounded counters for a completed scan. No coordinates, raw
/// images, wall clock, names, error strings or hardware identifiers.
struct CaptureLog:Codable,Equatable {
    /// Distances summed in micrometres, angles in millidegrees. Counts
    /// describe the input to registration, never absolute accuracy.
    struct Alignment:Codable,Equatable {
        var samples=0,confirmed=0,retired=0
        var matchedFrames=0,overlapPermilleSum=0,adjustments=0
        var residualBeforeMicrons=0,residualAfterMicrons=0
        var maxShiftMicrons=0,maxRotationMillidegrees=0
        var valid:Bool {
            guard (0...10_000_000).contains(matchedFrames),
                  (0...matchedFrames).contains(adjustments),
                  (0...matchedFrames*1000).contains(overlapPermilleSum),
                  (0...10_000_000_000_000).contains(samples),
                  (0...samples).contains(confirmed),
                  (0...10_000_000_000_000).contains(retired),
                  (0...adjustments*100_000).contains(residualBeforeMicrons),
                  (0...residualBeforeMicrons).contains(residualAfterMicrons) else {return false}
            return (0...100_000).contains(maxShiftMicrons) && (0...3000).contains(maxRotationMillidegrees)
        }
        mutating func combine(_ b:Self) {
            samples+=b.samples
            confirmed+=b.confirmed
            retired+=b.retired
            matchedFrames+=b.matchedFrames
            overlapPermilleSum+=b.overlapPermilleSum
            adjustments+=b.adjustments
            residualBeforeMicrons+=b.residualBeforeMicrons
            residualAfterMicrons+=b.residualAfterMicrons
            maxShiftMicrons=max(maxShiftMicrons,b.maxShiftMicrons)
            maxRotationMillidegrees=max(maxRotationMillidegrees,b.maxRotationMillidegrees)
        }
    }
    struct Window:Codable,Equatable {
        var second:Int
        var tracked=0,untracked=0,dim=0,gray=0,losses=0
        var fused=0,empty=0,ar=0,warm=0,atCapacity=0
        var points=0
        var alignment:Alignment?
        var valid:Bool {
            alignment?.valid != false && (0...86400).contains(second) && (0...Cloud.limit).contains(points) &&
            [tracked,untracked,dim,gray,losses,fused,empty,ar,warm,atCapacity].allSatisfy{(0...10_000_000).contains($0)}
        }
        mutating func absorb(_ b:Self) {
            tracked+=b.tracked
            untracked+=b.untracked
            dim+=b.dim
            gray+=b.gray
            losses+=b.losses
            fused+=b.fused
            empty+=b.empty
            ar+=b.ar
            warm+=b.warm
            atCapacity+=b.atCapacity
            points=b.points
            if let value=b.alignment {
                if alignment==nil {alignment=value}
                else {alignment?.combine(value)}
            }
        }
    }
    var build:Int
    var direct:Bool
    var elapsed=0
    var interval=2
    var interrupted=0
    var writeIssue=false
    var windows=[Window]()
    var valid:Bool {
        guard (0...Int(Int32.max)).contains(build),(0...86400).contains(elapsed),
              (2...4096).contains(interval),(0...1_000_000).contains(interrupted),windows.count<=120 else {return false}
        var prior = -1
        for item in windows {
            guard item.valid,item.second>prior,item.second<=elapsed else {return false}
            prior=item.second
        }
        return true
    }
    mutating func observe(seconds:Double,tracked:Bool,dark:Bool,gray:Bool,lost:Bool) {
        guard seconds.isFinite else {return}
        elapsed=max(elapsed,Int(min(86400,max(0,seconds))))
        while elapsed/interval>=120 {
            interval*=2
            var smaller=[Window]()
            for var item in windows {
                item.second=item.second/interval*interval
                if item.second==smaller.last?.second {smaller[smaller.count-1].absorb(item)}
                else {smaller.append(item)}
            }
            windows=smaller
        }
        let start=elapsed/interval*interval
        if windows.last?.second != start {windows.append(Window(second:start))}
        let i=windows.count-1
        if tracked {windows[i].tracked+=1} else {windows[i].untracked+=1}
        if dark {windows[i].dim+=1}
        if gray {windows[i].gray+=1}
        if lost {windows[i].losses+=1}
    }
    mutating func matched(samples:Int,confirmed:Int,retired:Int,pairs:Int,overlap:Float,
                          applied:Bool,before:Float,after:Float,shift:Float,turn:Float) {
        guard !windows.isEmpty else {return}
        let i=windows.count-1
        var stats=windows[i].alignment ?? Alignment()
        defer {windows[i].alignment=stats}
        stats.samples+=max(0,samples)
        stats.confirmed+=min(max(0,samples),max(0,confirmed))
        stats.retired+=max(0,retired)
        guard pairs>0,(0...1).contains(overlap) else {return}
        stats.matchedFrames+=1
        stats.overlapPermilleSum+=Int((overlap*1000).rounded())
        guard applied,(0...0.10).contains(before),(0...before).contains(after),
              (0...0.10).contains(shift),(0...0.05).contains(turn) else {return}
        stats.adjustments+=1
        stats.residualBeforeMicrons+=Int((before*1_000_000).rounded())
        stats.residualAfterMicrons+=Int((after*1_000_000).rounded())
        stats.maxShiftMicrons=max(stats.maxShiftMicrons,Int((shift*1_000_000).rounded()))
        stats.maxRotationMillidegrees=max(stats.maxRotationMillidegrees,Int((turn*180_000/Float.pi).rounded()))
    }
    mutating func integrated(ar:Bool,hot:Bool,empty:Bool,full:Bool,points:Int) {
        guard !windows.isEmpty else {return}
        let i=windows.count-1
        if empty {windows[i].empty+=1} else {windows[i].fused+=1}
        if ar {windows[i].ar+=1}
        if hot {windows[i].warm+=1}
        if full {windows[i].atCapacity+=1}
        windows[i].points=points
    }
}
