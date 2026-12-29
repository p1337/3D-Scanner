import Foundation

typealias XY = SIMD2<Double>

enum CutAxis: String, CaseIterable {
    case level = "Grundriss", front = "Vorne", side = "Seite"
    var axisName: String {
        switch self { case .level: return "Z"; case .front: return "Y"; case .side: return "X" }
    }
    var labels: String {
        switch self { case .level: return "X / Y"; case .front: return "X / Z"; case .side: return "Y / Z" }
    }
    func project(_ p: V) -> V {
        switch self {
        case .level: return V(p.x,-p.z,p.y)
        case .front: return V(p.x,p.y,-p.z)
        case .side: return V(-p.z,p.y,p.x)
        }
    }
    func range(_ bounds: Bounds) -> ClosedRange<Float> {
        let a = project(bounds.low).z, b = project(bounds.high).z
        return min(a,b)...max(a,b)
    }
    func xyz(_ uv: XY,level: Double) -> SIMD3<Double> {
        switch self {
        case .level: return SIMD3(uv.x,uv.y,level)
        case .front: return SIMD3(uv.x,level,uv.y)
        case .side: return SIMD3(level,uv.x,uv.y)
        }
    }
}

struct CutSettings: Equatable {
    var axis: CutAxis
    var level: Float
    var width: Float
    var minLength: Float
    var pitch: Float
    init(_ bounds: Bounds, voxel: Float,axis: CutAxis = .level) {
        self.axis = axis
        let span = axis.range(bounds)
        let h = span.upperBound-span.lowerBound
        let low = axis.project(bounds.low), high = axis.project(bounds.high)
        let length = max(abs(high.x-low.x),abs(high.y-low.y))
        // Height is relative to the project origin. The lower crop plane is
        // only an initial hint, never a claim that the actual floor was found.
        level = span.lowerBound+(axis == .level && h>1.6 ? 1.15 : h/2)
        width = min(0.22,max(0.02,h*0.09))
        minLength = min(0.45,max(0.04,length*0.06))
        pitch = min(0.06,max(0.002,voxel))
    }
    var start: Float { level-width/2 }
    var end: Float { level+width/2 }
}

struct PlanBounds {
    var low: XY
    var high: XY
    init(_ a: XY, _ b: XY) {
        low = XY(min(a.x,b.x),min(a.y,b.y))
        high = XY(max(a.x,b.x),max(a.y,b.y))
    }
    var center: XY { (low+high)*0.5 }
    var span: XY { high-low }
    mutating func add(_ p: XY) {
        low = XY(min(low.x,p.x),min(low.y,p.y))
        high = XY(max(high.x,p.x),max(high.y,p.y))
    }
}

private func cross2(_ a: XY,_ b: XY) -> Double { a.x*b.y-a.y*b.x }
func norm2(_ p: XY) -> Double { hypot(p.x,p.y) }

struct PlanEdge {
    let a,b: XY
    let support: Int
    let rms: Double
    var length: Double { norm2(a-b) }
    func meeting(_ other: PlanEdge,margin: Double) -> XY? {
        let u = b-a, v = other.b-other.a
        let den = cross2(u,v)
        guard abs(den) > 0.28*length*other.length else { return nil }
        let d = other.a-a
        let t = cross2(d,v)/den, s = cross2(d,u)/den
        guard t*length >= -margin, (1-t)*length >= -margin,
              s*other.length >= -margin, (1-s)*other.length >= -margin else { return nil }
        return a+u*t
    }
    func closest(_ p: XY) -> XY {
        let direction = b-a
        let t = ((p-a)*direction).sum()/max(1e-14,(direction*direction).sum())
        return a+direction*min(1,max(0,t))
    }
}

struct PlanTrace {
    var marks = [XY]()
    var closed = false
    var edges: [(XY,XY)] {
        var pairs = Array(zip(marks,marks.dropFirst()))
        if closed, marks.count>=3, let first = marks.first, let last = marks.last { pairs.append((last,first)) }
        return pairs
    }
    var length: Double { edges.reduce(0) { $0 + norm2($1.1-$1.0) } }
    var area: Double? {
        guard closed, marks.count>=3, let origin = marks.first else { return nil }
        var result: Double = 0
        for (u,v) in edges { result += cross2(u-origin,v-origin) }
        return abs(result)/2
    }
    mutating func undo() {
        if closed { closed = false }
        else if !marks.isEmpty { marks.removeLast() }
    }

    private func crosses(_ a: XY,_ b: XY,_ p: XY,_ q: XY) -> Bool {
        let u = b-a,v = q-p
        let r = cross2(u,p-a),s = cross2(u,q-a)
        let t = cross2(v,a-p),z = cross2(v,b-p)
        let overlap = max(min(a.x,b.x),min(p.x,q.x))<=min(max(a.x,b.x),max(p.x,q.x))+1e-9 &&
                      max(min(a.y,b.y),min(p.y,q.y))<=min(max(a.y,b.y),max(p.y,q.y))+1e-9
        return overlap && r*s<=1e-14 && t*z<=1e-14
    }

    @discardableResult
    mutating func add(_ p: XY) -> Bool {
        guard !closed, marks.count<200, p.x.isFinite,p.y.isFinite,
              !marks.contains(where:{ norm2($0-p)<0.001 }) else { return false }
        if let a = marks.last, marks.count>=3 {
            for (u,v) in edges.dropLast() where crosses(a,p,u,v) { return false }
        }
        marks.append(p)
        return true
    }

    @discardableResult
    mutating func close() -> Bool {
        guard !closed, marks.count>=3, let a = marks.last, let b = marks.first else { return false }
        for (u,v) in edges.dropFirst().dropLast() where crosses(a,b,u,v) { return false }
        closed = true
        if (area ?? 0)<1e-7 { closed = false; return false }
        return true
    }
}

struct PlanSection {
    let settings: CutSettings
    let bounds: PlanBounds
    let points: [XY]
    let lines: [PlanEdge]
    let corners: [XY]
    let observations: Int
    let grid: Float
    init(_ input: [Point], settings: CutSettings) throws {
        self.settings = settings
        var triples = [Float]()
        triples.reserveCapacity(input.count*3)
        for sample in input {
            let p = settings.axis.project(sample.p)
            triples.append(p.x)
            triples.append(p.y)
            triples.append(p.z)
        }
        try Task.checkCancellation()
        let slice = rsSection(triples,Int32(input.count),settings.start,settings.end,settings.pitch,settings.minLength)
        defer { rsFreeSection(slice) }
        guard slice.count>0, let data = slice.points else { throw ScanError.empty }
        try Task.checkCancellation()
        observations = Int(slice.observations)
        grid = slice.grid
        var pts = [XY]()
        pts.reserveCapacity(Int(slice.count))
        let first = XY(Double(data[0]),Double(data[1]))
        var box = PlanBounds(first,first)
        for i in 0..<Int(slice.count) {
            let p = XY(Double(data[2*i]),Double(data[2*i+1]))
            box.add(p)
            pts.append(p)
        }
        points = pts
        bounds = box
        var edges = [PlanEdge]()
        for row in UnsafeBufferPointer(start:slice.edges,count:Int(slice.edgeCount)) {
            edges.append(PlanEdge(a:XY(Double(row.ax),Double(row.ay)),b:XY(Double(row.bx),Double(row.by)),
                                  support:Int(row.support),rms:Double(row.rms)))
        }
        lines = edges
        let margin = min(0.12,max(0.014,Double(slice.grid)*7))
        var matches = [XY]()
        for i in edges.indices {
            for j in 0..<i {
                if let p = edges[i].meeting(edges[j],margin:margin) { matches.append(p) }
            }
        }
        corners = matches
    }
    func snap(_ p: XY,radius: Double,edges: Bool) -> XY? {
        var limit = radius
        var hit: XY?
        func consider(_ point: XY) {
            let d = norm2(point-p)
            if d<limit { limit = d; hit = point }
        }
        if edges {
            for item in corners { consider(item) }
            if let hit { return hit }
            limit = radius*0.55
            for line in lines { consider(line.a); consider(line.b) }
            if let hit { return hit }
            limit = radius
            for line in lines { consider(line.closest(p)) }
            if let hit { return hit }
        }
        for sample in points { consider(sample) }
        return hit
    }
}
