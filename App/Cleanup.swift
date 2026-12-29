import Foundation

enum CloudEdit: Int32 {
    case erase, keepPart, largest, specks, floor, through
}

struct CleanOptions {
    var cell: Float
    var radius: Float = 0.035
    var minimum: Int32 = 30
    var margin: Float = 0.008
    init(voxel: Float) {
        cell = min(0.06,max(0.003,voxel*1.6))
        radius = min(0.25,max(0.018,voxel*4))
        margin = min(0.04,max(0.004,voxel*1.3))
    }
}

enum CleaningProblem: LocalizedError {
    case noPlane, empty, invalid, unchanged
    var errorDescription: String? {
        switch self {
        case .noPlane: return "Keine sichere Auflagefläche gefunden. Tippe auf Boden oder Tisch."
        case .empty: return "Das würde alle Punkte entfernen. Ändere die Auswahl."
        case .invalid: return "Auswahl fehlgeschlagen. Prüfe den Abstand der Punkte."
        case .unchanged: return "Die Auswahl hat keine Punkte entfernt."
        }
    }
}

/// Edits refer to original indices. Even twelve undo steps for a full scan cost
/// at most 9 MB of mask data. Only the current set is copied for display.
struct CloudSelection {
    let source: [Point]
    private(set) var displayed: [Point]
    private(set) var revision = UUID()
    private var mask: [UInt8]
    private var history = [[UInt8]]()
    private var redoHistory = [[UInt8]]()
    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !redoHistory.isEmpty }
    var removed: Int { source.count-displayed.count }

    init(_ points: [Point]) {
        source = points
        displayed = points
        mask = .init(repeating:1,count:points.count)
    }

    private mutating func set(_ next: [UInt8]) {
        mask = next
        var show = [Point]()
        show.reserveCapacity(next.count)
        for i in source.indices where next[i] != 0 { show.append(source[i]) }
        displayed = show
        revision = UUID()
    }

    mutating func undo() {
        guard let old = history.popLast() else { return }
        redoHistory.append(mask)
        set(old)
    }

    mutating func redo() {
        guard let next = redoHistory.popLast() else { return }
        history.append(mask)
        set(next)
    }

    @discardableResult
    mutating func apply(_ edit: CloudEdit, seed: V? = nil, options: CleanOptions) throws -> RSSelection {
        let n = displayed.count
        guard n>0, n<=Cloud.limit else { throw CleaningProblem.invalid }
        var xyz = [Float]()
        xyz.reserveCapacity(n*3)
        for item in displayed {
            xyz.append(item.p.x)
            xyz.append(item.p.y)
            xyz.append(item.p.z)
        }
        try Task.checkCancellation()
        var keep = [UInt8](repeating:0,count:n)
        let anchor = seed.map { [$0.x,$0.y,$0.z] }
        let result = rsSelect(xyz,Int32(n),edit.rawValue,anchor,options.cell,options.radius,options.minimum,options.margin,&keep)
        guard result.result != -2 else { throw CleaningProblem.noPlane }
        guard result.result==1 else { throw CleaningProblem.invalid }
        guard result.kept>0 else { throw CleaningProblem.empty }
        guard result.kept<n else { throw CleaningProblem.unchanged }
        try Task.checkCancellation()
        try applyMask(keep)
        return result
    }

    /// The mask is indexed by the currently displayed selection, not the
    /// source cloud. Merge it into the original indices for precise undo.
    mutating func applyMask(_ keep:[UInt8]) throws {
        guard keep.count==displayed.count,keep.allSatisfy({$0<=1}) else {throw CleaningProblem.invalid}
        guard keep.contains(1) else {throw CleaningProblem.empty}
        guard keep.contains(0) else {throw CleaningProblem.unchanged}
        var next = mask
        var index = 0
        for i in mask.indices where mask[i] != 0 {
            next[i] = keep[index]
            index += 1
        }
        if history.count>=12 { history.removeFirst() }
        history.append(mask)
        redoHistory.removeAll()
        set(next)
    }

    func save(_ original: Project) throws -> Project {
        guard removed>0 else { throw CleaningProblem.unchanged }
        var box = Bounds()
        for item in displayed { box.add(item.p) }
        return try original.derived(points:displayed,bounds:box,suffix:"Bereinigt") {
            $0.cleanedGeometry = true
        }
    }
}
