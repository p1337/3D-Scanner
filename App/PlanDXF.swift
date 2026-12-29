import Foundation

/// DXF 2000, metres, same right-handed project axes as E57. No project names,
/// GPS fixes or image paths are embedded. An independent layer carries each
/// kind of information so the measured slice remains available for checking.
enum CADSection {
    static func write(_ slice: PlanSection,trace: PlanTrace,showLines: Bool,spatial: Bool,to url: URL) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".tmp")
        let manager = FileManager.default
        guard manager.createFile(atPath:tmp.path,contents:nil) else { throw CocoaError(.fileWriteUnknown) }
        let file = try FileHandle(forWritingTo:tmp)
        defer { try? file.close(); try? manager.removeItem(at:tmp) }
        var chunk = ""
        func pair(_ code: Int,_ text: String) { chunk += "\(code)\n\(text)\n" }
        func flush() throws {
            try Task.checkCancellation()
            try file.write(contentsOf:Data(chunk.utf8))
            chunk.removeAll(keepingCapacity:true)
        }
        let cut = slice.settings
        func xyz(_ p: XY) -> SIMD3<Double> {
            if spatial { return cut.axis.xyz(p,level:Double(cut.level)) }
            return SIMD3(p.x,p.y,0)
        }
        func number(_ x: Double) -> String { String((x*1e7).rounded()/1e7) }
        func coord(_ value: SIMD3<Double>,base: Int) {
            pair(base,number(value.x))
            pair(base+10,number(value.y))
            pair(base+20,number(value.z))
        }
        func point(_ p: XY,layer: String) {
            pair(0,"POINT"); pair(100,"AcDbEntity"); pair(8,layer)
            pair(100,"AcDbPoint"); coord(xyz(p),base:10)
        }
        func line(_ p: XY,_ q: XY,layer: String) {
            pair(0,"LINE"); pair(100,"AcDbEntity"); pair(8,layer)
            pair(100,"AcDbLine"); coord(xyz(p),base:10); coord(xyz(q),base:11)
        }

        pair(999,"RaumScan / \(cut.axis.axisName) \(number(Double(cut.level))) m / band \(number(Double(cut.width))) m")
        pair(0,"SECTION"); pair(2,"HEADER")
        pair(9,"$ACADVER"); pair(1,"AC1015")
        pair(9,"$INSUNITS"); pair(70,"6")
        pair(9,"$MEASUREMENT"); pair(70,"1")
        var extents = slice.bounds
        for p in trace.marks { extents.add(p) }
        pair(9,"$EXTMIN"); coord(xyz(extents.low),base:10)
        pair(9,"$EXTMAX"); coord(xyz(extents.high),base:10)
        pair(0,"ENDSEC")
        pair(0,"SECTION"); pair(2,"TABLES")
        pair(0,"TABLE"); pair(2,"LAYER"); pair(5,"2"); pair(330,"0")
        pair(100,"AcDbSymbolTable"); pair(70,"5")
        for (name,color) in [("0","7"),("RS_POINTS","8"),("RS_EDGES","4"),("RS_MEASURE","30"),("RS_ORIGIN","1")] {
            pair(0,"LAYER"); pair(100,"AcDbSymbolTableRecord"); pair(100,"AcDbLayerTableRecord")
            pair(2,name); pair(70,"0"); pair(62,color); pair(6,"CONTINUOUS")
        }
        pair(0,"ENDTAB"); pair(0,"ENDSEC")
        pair(0,"SECTION"); pair(2,"ENTITIES")
        for (i,p) in slice.points.enumerated() {
            point(p,layer:"RS_POINTS")
            if i%1024 == 1023 { try flush() }
        }
        if showLines {
            for edge in slice.lines { line(edge.a,edge.b,layer:"RS_EDGES") }
        }
        for (p,q) in trace.edges { line(p,q,layer:"RS_MEASURE") }
        // The global origin is always zero. The plane itself may be offset.
        pair(0,"POINT"); pair(100,"AcDbEntity"); pair(8,"RS_ORIGIN")
        pair(100,"AcDbPoint"); coord(.zero,base:10)
        pair(0,"ENDSEC"); pair(0,"EOF")
        try flush()
        try file.close()
        try manager.moveItem(at:tmp,to:url)
    }
}
