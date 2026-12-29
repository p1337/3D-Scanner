import Foundation

/// Look for rectangular gaps with a measured lintel and both jambs. Absence of
/// returns can also mean glass or occlusion, so nothing is accepted implicitly.
enum OpeningFinder {
    private struct WallGrid {
        let w,h: Int
        let dx,dz: Double
        var live: [UInt8]
        var hits = [XY]()
        init?(length: Double,height: Double,spacing: Double) {
            let pitch = min(0.12,max(0.04,spacing*2.35))
            guard length>=0.65, length<=60, height>=1.1, height<=16 else { return nil }
            w = min(720,Int(ceil(length/pitch)))
            h = min(320,Int(ceil(height/pitch)))
            dx = length/Double(w)
            dz = height/Double(h)
            live = [UInt8](repeating:0,count:w*h)
        }

        mutating func add(_ u: Double,_ z: Double) {
            guard u>=0,u<=Double(w)*dx,z>0.035,z<=Double(h)*dz else { return }
            let col = min(w-1,Int(u/dx)), row = min(h-1,Int(z/dz))
            live[row*w+col] = 1
            hits.append(XY(u,z))
        }

        mutating func holes(edge: Int) -> [WallOpening] {
            guard hits.count>max(160,w*h/6) else { return [] }
            var marked = live
            // Heal isolated holes smaller than two cells. Refine the resulting
            // rectangles below against the actual (undilated) measurements.
            for y in 0..<h {
                for x in 0..<w where live[y*w+x] != 0 {
                    for j in max(0,y-1)...min(h-1,y+1) {
                        for i in max(0,x-1)...min(w-1,x+1) { marked[j*w+i] = 1 }
                    }
                }
            }
            var found = [WallOpening]()
            var queue = [Int]()
            for start in 0..<marked.count where marked[start]==0 {
                queue.removeAll(keepingCapacity:true)
                queue.append(start)
                marked[start] = 2
                var x0 = w,y0 = h,x1 = 0,y1 = 0
                var cursor = 0
                while cursor<queue.count {
                    let i = queue[cursor], x = i%w, y = i/w
                    cursor += 1
                    x0 = min(x0,x); x1 = max(x1,x); y0 = min(y0,y); y1 = max(y1,y)
                    func add(_ neighbor: Int) {
                        if marked[neighbor]==0 { marked[neighbor] = 2; queue.append(neighbor) }
                    }
                    if x>0 { add(i-1) }
                    if x+1<w { add(i+1) }
                    if y>0 { add(i-w) }
                    if y+1<h { add(i+w) }
                }
                let cols = x1-x0+1,rows = y1-y0+1
                guard x0>=2,x1<w-2,y1<h-2,Double(cols)*dx>=0.24,Double(rows)*dz>=0.28,
                      Double(queue.count)>=0.82*Double(cols*rows) else { continue }
                let xA = Double(x0)*dx, xB = Double(x1+1)*dx
                let yA = Double(y0)*dz, yB = Double(y1+1)*dz
                let marginX = (xB-xA)*0.1, marginZ = (yB-yA)*0.12
                var left = [Int:Double](),right = [Int:Double](),head = [Int:Double](),base = [Int:Double]()
                for p in hits {
                    let x = p.x, y = p.y
                    let row = Int(y/dz),column = Int(x/dx)
                    if y>=yA+marginZ && y<yB-marginZ {
                        if x<=xA && xA-x<dx*4 { left[row] = max(left[row] ?? -1,x) }
                        if x>=xB && x-xB<dx*4 { right[row] = min(right[row] ?? .infinity,x) }
                    }
                    if x>=xA+marginX && x<xB-marginX {
                        if y>=yB && y-yB<dz*4 { head[column] = min(head[column] ?? .infinity,y) }
                        if y<=yA && yA-y<dz*4 { base[column] = max(base[column] ?? 0,y) }
                    }
                }
                func seam(_ samples: [Int:Double],_ span: Int,_ pitch: Double) -> Double? {
                    guard samples.count>=max(3,span/2) else { return nil }
                    let data = samples.values.sorted()
                    guard data[data.count*9/10]-data[data.count/10]<pitch*1.6 else { return nil }
                    return data[data.count/2]
                }
                guard let a = seam(left,rows,dx),let b = seam(right,rows,dx),let top = seam(head,cols,dz) else { continue }
                let bottom: Double
                if y0<=2 { bottom = 0 }
                else if let sill = seam(base,cols,dz) { bottom = sill }
                else { continue }
                guard b-a>=0.36, b-a<=6,top-bottom>=0.4 else { continue }
                let type: WallOpening.Kind = bottom>0.2 ? .window : (top>=1.72 && b-a<=2.6 ? .door:.gap)
                func mm(_ x: Double) -> Double { (1000*x).rounded()/1000 }
                found.append(WallOpening(kind:type,edge:edge,start:mm(a),width:mm(b-a),sill:mm(bottom),height:mm(top-bottom)))
                if found.count>=24 { break }
            }
            return found
        }
    }

    static func find(_ shape: RoomShape,points: [Point],spacing: Float) throws -> [WallOpening] {
        let p = shape.parameters
        var candidates = [WallOpening]()
        let gate = min(0.13,max(0.055,Double(spacing)*2.1))
        for (i,s) in shape.sides.enumerated() {
            try Task.checkCancellation()
            guard var grid = WallGrid(length:s.length,height:p.height,spacing:Double(spacing)) else { continue }
            let low = XY(min(s.start.x,s.end.x)-gate,min(s.start.y,s.end.y)-gate)
            let high = XY(max(s.start.x,s.end.x)+gate,max(s.start.y,s.end.y)+gate)
            for point in points {
                let v = XY(Double(point.p.x),-Double(point.p.z))
                guard v.x>=low.x,v.y>=low.y,v.x<=high.x,v.y<=high.y,abs(s.distance(v))<=gate else { continue }
                grid.add(s.along(v),Double(point.p.y)-p.floor)
            }
            for item in grid.holes(edge:i) {
                guard candidates.count+p.holes.count<24 else { return candidates }
                var settings = p
                settings.includeWalls = true
                settings.holes += candidates+[item]
                // Includes overlap and re-entrant miter checks.
                if (try? RoomShape(shape.trace,settings)) != nil { candidates.append(item) }
            }
        }
        return candidates
    }
}
