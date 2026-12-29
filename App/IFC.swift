import Foundation

/// A local, metric IFC4 model. Placement is identical to E57 and the 3D DXF
/// (x, -z, y), including negative elevations. No latitude, media, or GPS.
enum BIMIssue: LocalizedError {
    case empty, number, geometry, outline, size, opening, write
    var errorDescription: String? {
        switch self {
        case .empty: return "Für das IFC-Modell fehlen zusammenhängende Flächen."
        case .number: return "Bitte Maße in Metern eingeben."
        case .geometry: return "Die Form lässt sich so nicht in IFC übertragen."
        case .outline: return "Zeichne einen geschlossenen Grundriss entlang der inneren Raumkanten."
        case .size: return "Prüfe Höhe, Bodenlage und Wandstärke."
        case .opening: return "Prüfe Abstand und Größe der Öffnungen. Sie dürfen sich nicht überschneiden."
        case .write: return "IFC konnte nicht gespeichert werden. Prüfe den freien Speicher."
        }
    }
}

/// STEP text is written in bounded blocks, so a phone never needs an
/// in-memory copy of a multi-million-index ASCII file.
final class IFCWriter {
    static func guid(_ value: UUID = UUID()) -> String {
        let map = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_$".utf8)
        var bytes = [UInt8]()
        // IFC encodes 128 bits in 22 base64 digits with four leading zeros.
        var bits = 4
        var hold = 0
        withUnsafeBytes(of:value.uuid) { raw in
            for b in raw {
                hold = hold*256+Int(b)
                bits += 8
                while bits>=6 {
                    bits -= 6
                    bytes.append(map[hold>>bits])
                    hold &= (1<<bits)-1
                }
            }
        }
        return "'"+String(decoding:bytes,as:UTF8.self)+"'"
    }

    /// Locale-independent STEP real. Six decimal places resolve a micrometre
    /// in a metre model without the cost of a locale formatter per vertex.
    static func real(_ value: Double) throws -> String {
        guard value.isFinite, abs(value)<1.0e10 else { throw BIMIssue.number }
        let scaled = Int((abs(value)*1_000_000).rounded())
        let prefix = value<0 && scaled != 0 ? "-" : ""
        let whole = prefix+String(scaled/1_000_000)+"."
        let frac = scaled%1_000_000
        if frac==0 { return whole }
        return whole+String(1_000_000+frac).dropFirst()
    }

    static func word(_ input: String) -> String {
        // Encode all text that could have a STEP meaning with standard X2
        // escapes. Single quotes are doubled. Includes surrogate pairs.
        var out = "'"
        var hex = ""
        for value in input.prefix(160).utf16 {
            if (32...126).contains(value), value != 92 {
                if !hex.isEmpty { out += "\\X2\\"+hex+"\\X0\\"; hex = "" }
                if value==39 { out += "'" }
                out.append(Character(Unicode.Scalar(value)!))
            } else {
                hex += String(String(0x10000+Int(value),radix:16,uppercase:true).dropFirst())
            }
        }
        if !hex.isEmpty { out += "\\X2\\"+hex+"\\X0\\" }
        return out+"'"
    }

    private let file: FileHandle
    private var line = ""
    private var sequence = 0
    private(set) var context = ""
    private(set) var storey = ""
    private(set) var placement = ""
    private(set) var z = ""
    private(set) var x = ""
    private(set) var zero = ""
    private(set) var zUp = ""

    init(_ url: URL, name: String) throws {
        try Data().write(to:url,options:.withoutOverwriting)
        file = try FileHandle(forWritingTo:url)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate,.withTime,.withDashSeparatorInDate,.withColonSeparatorInTime]
        let stamp = formatter.string(from:Date())
        try chunk("""
        ISO-10303-21;
        HEADER;
        FILE_DESCRIPTION(('ViewDefinition [ReferenceView_V1.2]'),'2;1');
        FILE_NAME('RaumScan.ifc','\(stamp)',('RaumScan'),('RaumScan'),'RaumScan','RaumScan','');
        FILE_SCHEMA(('IFC4'));
        ENDSEC;
        DATA;

        """)
        zero = try entity("IFCCARTESIANPOINT((0.,0.,0.))")
        z = try entity("IFCDIRECTION((0.,0.,1.))")
        x = try entity("IFCDIRECTION((1.,0.,0.))")
        zUp = try entity("IFCAXIS2PLACEMENT3D(\(zero),\(z),\(x))")
        context = try entity("IFCGEOMETRICREPRESENTATIONCONTEXT($,'Model',3,1.E-5,\(zUp),$)")
        let units = try [("LENGTH","METRE"),("AREA","SQUARE_METRE"),("VOLUME","CUBIC_METRE"),("PLANEANGLE","RADIAN")].map { kind,unit in
            try entity("IFCSIUNIT(*,.\(kind)UNIT.,$,.\(unit).)")
        }
        let unit = try entity("IFCUNITASSIGNMENT(("+units.joined(separator:",")+"))")
        let project = try entity("IFCPROJECT(\(Self.guid()),$,\(Self.word(name)),$,$,$,$,(\(context)),\(unit))")
        let origin = try entity("IFCLOCALPLACEMENT($,\(zUp))")
        let site = try entity("IFCSITE(\(Self.guid()),$,'Scanursprung',$,$,\(origin),$,$,.ELEMENT.,$,$,$,$,$)")
        let bp = try entity("IFCLOCALPLACEMENT(\(origin),\(zUp))")
        let building = try entity("IFCBUILDING(\(Self.guid()),$,'Aufmass',$,$,\(bp),$,$,.ELEMENT.,$,$,$)")
        placement = try entity("IFCLOCALPLACEMENT(\(bp),\(zUp))")
        storey = try entity("IFCBUILDINGSTOREY(\(Self.guid()),$,'Scanebene',$,$,\(placement),$,$,.ELEMENT.,0.)")
        try aggregate(project,[site])
        try aggregate(site,[building])
        try aggregate(building,[storey])
    }

    func aggregate(_ parent: String,_ children: [String]) throws {
        guard !children.isEmpty else { return }
        try entity("IFCRELAGGREGATES(\(Self.guid()),$,$,$,\(parent),("+children.joined(separator:",")+"))")
    }

    func contain(_ elements: [String]) throws {
        guard !elements.isEmpty else { return }
        try entity("IFCRELCONTAINEDINSPATIALSTRUCTURE(\(Self.guid()),$,$,$,("+elements.joined(separator:",")+"),\(storey))")
    }

    func chunk(_ data: String) throws {
        line += data
        if line.utf8.count>=131072 { try flush() }
    }

    private func flush() throws {
        try Task.checkCancellation()
        try file.write(contentsOf:Data(line.utf8))
        line.removeAll(keepingCapacity:true)
    }

    private func next() -> String { sequence += 1; return "#"+String(sequence) }

    @discardableResult
    func entity(_ data: String) throws -> String {
        let id = next()
        try chunk(id+"="+data+";\n")
        return id
    }

    func array(_ prefix: String,count: Int,suffix: String = "))",entry: (Int) throws -> String) throws -> String {
        guard count>0 else { throw BIMIssue.empty }
        let id = next()
        try chunk(id+"="+prefix+"(")
        for i in 0..<count {
            let item = try entry(i)
            try chunk((i==0 ? "" : i%64==0 ? ",\n":",")+item)
        }
        try chunk(suffix+";\n")
        return id
    }

    func finish() throws {
        try chunk("ENDSEC;\nEND-ISO-10303-21;\n")
        try flush()
        try file.synchronize()
        try file.close()
    }

    func shape(_ item: String,kind: String) throws -> String {
        let body = try entity("IFCSHAPEREPRESENTATION(\(context),'Body','\(kind)',(\(item)))")
        return try entity("IFCPRODUCTDEFINITIONSHAPE($,$,(\(body)))")
    }
}

/// Reference geometry for programs that can link IFC directly. This is a
/// single survey proxy, never a set of falsely classified walls or fixtures.
enum IFCReference {
    static func write(_ mesh: RSSurface,to url: URL, name: String) throws {
        guard mesh.owner != nil, let points = mesh.vertices, let indices = mesh.indices,
              mesh.indexCount>0,mesh.indexCount%3==0,mesh.vertexCount>=3 else { throw BIMIssue.empty }
        let count = Int(mesh.indexCount)/3
        let photo = rsPhotoTexture(mesh)
        let side = Int(photo.side), tile = Int(photo.tile)
        let doc = try IFCWriter(url,name:name)
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at:url) } }
        let coordinates = try doc.array("IFCCARTESIANPOINTLIST3D(",count:Int(mesh.vertexCount)) { i in
            let p = points[i]
            return try "("+IFCWriter.real(Double(p.x))+","+IFCWriter.real(-Double(p.z))+","+IFCWriter.real(Double(p.y))+")"
        }
        let triangles = try doc.array("IFCTRIANGULATEDFACESET(\(coordinates),$,$,",count:count,suffix:"),$)") { i in
            let a = indices[i*3], b = indices[i*3+1], c = indices[i*3+2]
            guard a<mesh.vertexCount, b<mesh.vertexCount, c<mesh.vertexCount, a != b,b != c,c != a else {
                throw BIMIssue.geometry
            }
            return "(\(a+1),\(b+1),\(c+1))"
        }
        // Each face has one indexed colour. Use a center texel on a baked
        // mesh, otherwise average the surveyed colours of the three vertices.
        var palette = [Int:Int]()
        var colors = [SIMD3<UInt8>]()
        var assignments = [UInt32]()
        assignments.reserveCapacity(count)
        func quantize(_ v: Float) -> Int { Int((min(1,max(0,v))*31).rounded()) }
        for i in 0..<count {
            if i%16384==0 { try Task.checkCancellation() }
            let r,g,b: Int
            if let pixels = photo.rgb, side>0, tile>=4, side>=tile {
                let col = i%(side/tile), row = i/(side/tile)
                guard (row+1)*tile<=side else { throw BIMIssue.geometry }
                let index = 3*((row*tile+tile/3)*side+col*tile+tile/3)
                r = Int(pixels[index])>>3
                g = Int(pixels[index+1])>>3
                b = Int(pixels[index+2])>>3
            } else {
                let a = points[Int(indices[i*3])], s = points[Int(indices[i*3+1])], t = points[Int(indices[i*3+2])]
                r = quantize((a.red+s.red+t.red)/3)
                g = quantize((a.green+s.green+t.green)/3)
                b = quantize((a.blue+s.blue+t.blue)/3)
            }
            let id = r*1024+g*32+b
            if palette[id]==nil {
                colors.append(SIMD3(UInt8(r),UInt8(g),UInt8(b)))
                palette[id] = colors.count
            }
            assignments.append(UInt32(palette[id]!))
        }
        let lut = try (0...31).map { try IFCWriter.real(Double($0)/31) }
        let table = try doc.array("IFCCOLOURRGBLIST(",count:colors.count) { i in
            let rgb = colors[i]
            return "("+lut[Int(rgb.x)]+","+lut[Int(rgb.y)]+","+lut[Int(rgb.z)]+")"
        }
        _ = try doc.array("IFCINDEXEDCOLOURMAP(\(triangles),1.,\(table),",count:count) { String(assignments[$0]) }
        let shape = try doc.shape(triangles,kind:"Tessellation")
        let position = try doc.entity("IFCLOCALPLACEMENT(\(doc.placement),\(doc.zUp))")
        let item = try doc.entity("IFCBUILDINGELEMENTPROXY(\(IFCWriter.guid()),$,'LiDAR','Reference mesh','RaumScan',\(position),\(shape),$,.NOTDEFINED.)")
        try doc.contain([item])
        try doc.finish()
        completed = true
    }
}
