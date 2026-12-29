import Foundation

private typealias Vec = SIMD3<Double>
private func norm3(_ p: Vec) -> Double { (p*p).sum().squareRoot() }
private func cross3(_ a: Vec,_ b: Vec) -> Vec {
    Vec(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x)
}

/// All computations keep the scan origin. Conversion to right-handed Z-up
/// occurs only in readouts and interchange files, just as in E57 and DXF.
struct Survey {
    struct Segment {
        let start,end: V
        var vector: SIMD3<Double> { SIMD3<Double>(end)-SIMD3<Double>(start) }
        var vertical: Double { vector.y }
        var horizontal: Double { hypot(vector.x,vector.z) }
        var slope: Double { atan2(vertical,horizontal)*180/Double.pi }
        var length: Double { norm3(vector) }
    }
    struct Face {
        let area: Double
        let peak: Double
        let horizontal: Double
    }
    var marks = [V]()
    var closed = false
    init() {}
    init(_ record: MeasureRecord) {
        marks = record.marks
        closed = record.closed
    }

    var edges: [Segment] {
        var edges = zip(marks,marks.dropFirst()).map { Segment(start:$0.0,end:$0.1) }
        if closed,marks.count>=3,let last = marks.last,let first = marks.first {
            edges.append(Segment(start:last,end:first))
        }
        return edges
    }

    var total: Double { edges.reduce(0) { $0+$1.length } }

    func angle(at atIndex: Int) -> Double? {
        let n = marks.count
        guard n>=3,marks.indices.contains(atIndex),closed || (atIndex>0 && atIndex<n-1) else { return nil }
        let b = Vec(marks[atIndex])
        let a = Vec(marks[(atIndex-1+n)%n])-b,c = Vec(marks[(atIndex+1)%n])-b
        let product = norm3(a)*norm3(c)
        guard product>=1e-10 else { return nil }
        return acos(min(1,max(-1,(a*c).sum()/product)))*180/Double.pi
    }

    /// Newell normal computed about the centroid for precision far from zero.
    /// Project to the plane to reject crossed or degenerate boundaries.
    var face: Face? {
        guard marks.count>=3 else { return nil }
        let mean = marks.reduce(Vec.zero) { $0+Vec($1) }/Double(marks.count)
        let points = marks.map { Vec($0)-mean }
        var normal = Vec.zero
        for i in points.indices { normal += cross3(points[i],points[(i+1)%points.count]) }
        let magnitude = norm3(normal)
        guard magnitude>2e-7 else { return nil }
        let axis = normal/magnitude
        let helper = abs(axis.x)<0.7 ? Vec(1,0,0):Vec(0,1,0)
        let tangent = cross3(axis,helper)
        let x = tangent/norm3(tangent),y = cross3(axis,x)
        var peak = 0.0
        var projection = PlanTrace()
        for p in points {
            peak = max(peak,abs((p*axis).sum()))
            guard projection.add(XY((p*x).sum(),(p*y).sum())) else { return nil }
        }
        guard projection.close(),let area = projection.area else { return nil }
        return Face(area:area,peak:peak,horizontal:area*abs(axis.y))
    }

    @discardableResult
    mutating func add(_ point: V) -> Bool {
        guard !closed,marks.count<100,abs(point.x)<10000,abs(point.y)<10000,abs(point.z)<10000,
              !marks.contains(where:{ norm3(Vec($0)-Vec(point))<0.001 }) else { return false }
        marks.append(point)
        return true
    }
    @discardableResult
    mutating func close(tolerance: Double) -> Bool {
        guard !closed,let face,face.peak<=tolerance else { return false }
        closed = true
        return true
    }
    mutating func undo() {
        if closed { closed = false }
        else { _ = marks.popLast() }
    }

    static func zUp(_ p: V) -> SIMD3<Double> { Vec(Double(p.x),-Double(p.z),Double(p.y)) }

    /// The table never includes GPS or camera metadata. Record names are
    /// quoted and neutralized before opening in a spreadsheet application.
    static func csv(_ records: [MeasureRecord]) -> Data {
        func text(_ input: String) -> String {
            var s = input.components(separatedBy:.newlines).joined(separator:" ").trimmingCharacters(in:.whitespacesAndNewlines)
            if let first = s.first,"=+-@".contains(first) { s = "'"+s }
            return "\""+s.replacingOccurrences(of:"\"",with:"\"\"")+"\""
        }
        func n(_ value: Double?) -> String {
            guard let value else { return "" }
            return String(format:"%.6f",locale:Locale(identifier:"en_US_POSIX"),value)
        }
        var body = "Messung,Name,Punkt,X_m,Y_m,Z_m,Ziel,Strecke_m,Horizontal_m,Hoehe_m,Neigung_Grad,Winkel_Grad,Summe_m,Flaeche_m2,Projektion_XY_m2\r\n"
        for (index,record) in records.enumerated() {
            let item = Survey(record), edges = item.edges
            let area = item.closed ? item.face:nil
            let length = item.total
            for (i,p) in record.marks.enumerated() {
                let v = zUp(p), edge = edges.indices.contains(i) ? edges[i]:nil
                let link = edge == nil ? "":String((i+1)%record.marks.count+1)
                let row = [String(index+1),text(record.name),String(i+1),n(v.x),n(v.y),n(v.z),link,
                           n(edge?.length),n(edge?.horizontal),n(edge?.vertical),n(edge?.slope),n(item.angle(at:i)),
                           i==0 ? n(length):"",i==0 ? n(area?.area):"",i==0 ? n(area?.horizontal):""]
                body += row.joined(separator:",")+"\r\n"
            }
        }
        return Data(body.utf8)
    }

    /// One numbered layer per measurement. Keeping original three-dimensional
    /// endpoints allows snapping to the same corners after linking the scan.
    static func dxf(_ records: [MeasureRecord]) -> Data {
        var contents = ""
        func pair(_ code: Int,_ s: String) { contents += "\(code)\n\(s)\n" }
        func point(_ p: V,code: Int) {
            let q = zUp(p)
            for i in 0..<3 { pair(code+10*i,String((q[i]*1e7).rounded()/1e7)) }
        }
        let layers = records.indices.map { String(format:"RS_MESSUNG_%02d",$0+1) }
        pair(0,"SECTION"); pair(2,"HEADER")
        pair(9,"$ACADVER"); pair(1,"AC1015")
        pair(9,"$INSUNITS"); pair(70,"6")
        pair(9,"$MEASUREMENT"); pair(70,"1")
        pair(0,"ENDSEC")
        pair(0,"SECTION"); pair(2,"TABLES")
        pair(0,"TABLE"); pair(2,"LAYER"); pair(5,"2"); pair(330,"0")
        pair(100,"AcDbSymbolTable"); pair(70,String(layers.count+2))
        for (i,layer) in (["0","RS_ORIGIN"]+layers).enumerated() {
            pair(0,"LAYER"); pair(100,"AcDbSymbolTableRecord"); pair(100,"AcDbLayerTableRecord")
            pair(2,layer); pair(70,"0"); pair(62,i==0 ? "7":String(1+(i-1)%6)); pair(6,"CONTINUOUS")
        }
        pair(0,"ENDTAB"); pair(0,"ENDSEC")
        pair(0,"SECTION"); pair(2,"ENTITIES")
        func entity(_ name: String,_ layer: String) {
            pair(0,name); pair(100,"AcDbEntity"); pair(8,layer)
        }
        entity("POINT","RS_ORIGIN")
        pair(100,"AcDbPoint"); point(.zero,code:10)
        for (i,record) in records.enumerated() {
            let layer = layers[i]
            for p in record.marks {
                entity("POINT",layer); pair(100,"AcDbPoint"); point(p,code:10)
            }
            for edge in Survey(record).edges {
                entity("LINE",layer); pair(100,"AcDbLine")
                point(edge.start,code:10); point(edge.end,code:11)
            }
        }
        pair(0,"ENDSEC"); pair(0,"EOF")
        return Data(contents.utf8)
    }
}
