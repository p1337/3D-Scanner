import Foundation

/// Corners represent the measured interior face. Added thickness is an explicit
/// user setting outside the area, never inferred from a one-sided point cloud.
struct RoomShape {
    struct Side {
        let start,end: XY
        let outerStart,outerEnd: XY
        let direction,normal: XY
        let length: Double
        var mid: XY { (start+end)*0.5 }
        func along(_ p: XY) -> Double { ((p-start)*direction).sum() }
        func distance(_ p: XY) -> Double { ((p-start)*normal).sum() }
        func at(_ distance: Double) -> XY { start+direction*distance }
    }
    let trace: PlanTrace
    let parameters: RoomProfile
    let sides: [Side]
    let area: Double
    var volume: Double { area*parameters.height }
    var perimeter: Double { trace.length }
    static func profile(_ bounds: Bounds) -> RoomProfile {
        let floor = Double(bounds.low.y)
        let h = Double(bounds.high.y)-floor
        return RoomProfile(floor:(floor*1000).rounded()/1000,
                           height:h>1.3 && h<15 ? (h*1000).rounded()/1000:2.5)
    }

    init(_ input: PlanTrace,_ p: RoomProfile) throws {
        guard p.bounded, (0.25...100).contains(p.height), (0.01...2).contains(p.thickness),
              p.includeWalls || p.includeSpace else { throw BIMIssue.size }
        guard input.closed, (3...80).contains(input.marks.count) else { throw BIMIssue.outline }
        let marks = input.marks
        var outline = PlanTrace()
        for v in marks {
            guard abs(v.x)<20000,abs(v.y)<20000,outline.add(v) else { throw BIMIssue.outline }
        }
        guard outline.close(),let area = outline.area, area>=0.02 else { throw BIMIssue.outline }
        let n = marks.count
        let anticlockwise = outline.edges.reduce(0.0) { $0+$1.0.x*$1.1.y-$1.0.y*$1.1.x }>0
        let sign: Double = anticlockwise ? 1 : -1
        var normals = [XY](), directions = [XY](), lengths = [Double]()
        for (u,v) in outline.edges {
            let distance = norm2(v-u)
            guard distance>0.04 && distance<2000 else { throw BIMIssue.outline }
            let delta = (v-u)/distance
            normals.append(XY(delta.y,-delta.x)*sign)
            directions.append(delta)
            lengths.append(distance)
        }
        let thickness = p.includeWalls ? p.thickness:0
        var exterior = PlanTrace()
        for i in marks.indices {
            let u = normals[(i+n-1)%n], v = normals[i]
            let divisor = 1+(u*v).sum()
            guard divisor>0.025 || !p.includeWalls else { throw BIMIssue.geometry }
            let offset = (u+v)*(thickness/max(0.025,divisor))
            guard exterior.add(marks[i]+offset) else { throw BIMIssue.geometry }
        }
        guard exterior.close() else { throw BIMIssue.geometry }
        var edges = [Side]()
        for i in marks.indices {
            let j = (i+1)%n, a = exterior.marks[i], b = exterior.marks[j]
            let along = ((b-a)*directions[i]).sum()
            guard along>0.025 else { throw BIMIssue.geometry }
            edges.append(Side(start:marks[i],end:marks[j],outerStart:a,outerEnd:b,
                              direction:directions[i],normal:normals[i],length:lengths[i]))
        }
        if p.includeWalls {
            for i in marks.indices {
                let edge = edges[i]
                let cuts = p.holes.filter { $0.edge==i }.sorted { $0.start<$1.start }
                let clearStart = max(0,edge.along(edge.outerStart))
                let clearEnd = min(edge.length,edge.along(edge.outerEnd))
                var previous = clearStart
                for cut in cuts {
                    guard cut.start>=previous+0.01,cut.width>=0.05,cut.end<=clearEnd-0.01,
                          cut.sill>=0,cut.height>=0.05,cut.top<=p.height-0.005 else { throw BIMIssue.opening }
                    previous = cut.end
                }
            }
            guard p.holes.allSatisfy({ $0.edge<n }) else { throw BIMIssue.opening }
        }
        self.trace = outline
        self.parameters = p
        self.sides = edges
        self.area = area
    }

    /// Pieces used to inspect precisely the same wall outlines and openings
    /// that will be written with IfcRelVoidsElement.
    struct Block {
        let wall: Int
        let base: [XY]
        let floor, height: Double
    }
    var blocks: [Block] {
        let p = parameters
        guard p.includeWalls else { return [] }
        var result = [Block]()
        for (i,s) in sides.enumerated() {
            func append(_ start: Double,_ end: Double,_ low: Double,_ high: Double) {
                guard high>low && end>start else { return }
                let a = s.at(start), b = s.at(end)
                let c = end==s.length ? s.outerEnd:b+s.normal*p.thickness
                let d = start==0 ? s.outerStart:a+s.normal*p.thickness
                result.append(Block(wall:i,base:[a,b,c,d],floor:p.floor+low,height:high-low))
            }
            var prev = 0.0
            for cut in p.holes.filter({$0.edge==i}).sorted(by:{$0.start<$1.start}) {
                append(prev,cut.start,0,p.height)
                append(cut.start,cut.end,0,cut.sill)
                append(cut.start,cut.end,cut.top,p.height)
                prev = cut.end
            }
            append(prev,s.length,0,p.height)
        }
        return result
    }
}
