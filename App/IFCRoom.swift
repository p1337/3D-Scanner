import Foundation

/// A measured outline and explicit assumptions, kept separate from the
/// tessellated reference. Actual wall bodies are extrusions, with real
/// openings related to their own wall. No fictitious doors, frames or glazing.
extension RoomShape {
    func writeIFC(to url: URL,name: String) throws {
        let doc = try IFCWriter(url,name:name)
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at:url) } }
        let p = parameters
        func real(_ value: Double) throws -> String { try IFCWriter.real(value) }
        func guid() -> String { IFCWriter.guid() }
        func position(_ xy: XY,_ base: Double) throws -> String {
            let origin = try doc.entity("IFCCARTESIANPOINT((\(real(xy.x)),\(real(xy.y)),\(real(base))))")
            return try doc.entity("IFCAXIS2PLACEMENT3D(\(origin),\(doc.z),\(doc.x))")
        }

        func extrusion(_ outline: [XY],floor: Double,height: Double) throws -> String {
            let vertices = try outline.map { v in try doc.entity("IFCCARTESIANPOINT((\(real(v.x)),\(real(v.y))))") }
            guard let first = vertices.first else { throw BIMIssue.geometry }
            let contour = try doc.entity("IFCPOLYLINE(("+(vertices+[first]).joined(separator:",")+"))")
            let profile = try doc.entity("IFCARBITRARYCLOSEDPROFILEDEF(.AREA.,$,\(contour))")
            let base = try position(.zero,floor)
            let item = try doc.entity("IFCEXTRUDEDAREASOLID(\(profile),\(base),\(doc.z),\(real(height)))")
            return try doc.shape(item,kind:"SweptSolid")
        }

        func local(_ parent: String) throws -> String {
            try doc.entity("IFCLOCALPLACEMENT(\(parent),\(doc.zUp))")
        }

        if p.includeSpace {
            let shape = try extrusion(trace.marks,floor:p.floor,height:p.height)
            let frame = try local(doc.placement)
            let space = try doc.entity("IFCSPACE(\(guid()),$,'Innenraum',$,$,\(frame),\(shape),$,.ELEMENT.,.SPACE.,\(real(p.floor)))")
            try doc.aggregate(doc.storey,[space])
            let fields: [(String,String,Double)] = [("AREA","NetFloorArea",area),("VOLUME","NetVolume",volume),
                                                     ("LENGTH","FinishCeilingHeight",p.height),("LENGTH","NetPerimeter",perimeter)]
            let dims = try fields.map { type,label,value in
                try doc.entity("IFCQUANTITY\(type)('\(label)',$,$,\(real(value)),$)")
            }
            let quantities = try doc.entity("IFCELEMENTQUANTITY(\(guid()),$,'Qto_SpaceBaseQuantities',$,$,("+dims.joined(separator:",")+"))")
            try doc.entity("IFCRELDEFINESBYPROPERTIES(\(guid()),$,$,$,(\(space)),\(quantities))")
        }

        var walls = [String]()
        if p.includeWalls {
            for (i,s) in sides.enumerated() {
                let body = try extrusion([s.start,s.end,s.outerEnd,s.outerStart],floor:p.floor,height:p.height)
                let placement = try local(doc.placement)
                let wall = try doc.entity("IFCWALL(\(guid()),$,'Wand \(i+1)','Dicke nach Eingabe',$,\(placement),\(body),$,.STANDARD.)")
                walls.append(wall)
                for hole in p.holes where hole.edge==i {
                    let a = s.at(hole.start), b = s.at(hole.end)
                    let over = s.normal*0.002
                    let out = s.normal*p.thickness+over
                    let lower = hole.sill==0 ? 0.002:0
                    let openingShape = try extrusion([a-over,b-over,b+out,a+out],
                        floor:p.floor+hole.sill-lower,height:hole.height+lower)
                    let objectName = hole.kind == .door ? "Türöffnung":hole.kind == .window ? "Fensteröffnung":"Durchbruch"
                    let openingFrame = try local(placement)
                    let opening = try doc.entity("IFCOPENINGELEMENT(\(guid()),$,\(IFCWriter.word(objectName)),$,$,\(openingFrame),\(openingShape),$,.OPENING.)")
                    try doc.entity("IFCRELVOIDSELEMENT(\(guid()),$,$,$,\(wall),\(opening))")
                }
            }
            try doc.contain(walls)
            let thickness = try doc.entity("IFCPROPERTYSINGLEVALUE('WallThicknessInput',$,IFCLENGTHMEASURE(\(real(p.thickness))),$)")
            let height = try doc.entity("IFCPROPERTYSINGLEVALUE('HeightInput',$,IFCLENGTHMEASURE(\(real(p.height))),$)")
            let method = try doc.entity("IFCPROPERTYSINGLEVALUE('Source',$,IFCTEXT('Interior outline and editable dimensions'),$)")
            let set = try doc.entity("IFCPROPERTYSET(\(guid()),$,'RaumScan_Input',$,(\(thickness),\(height),\(method)))")
            try doc.entity("IFCRELDEFINESBYPROPERTIES(\(guid()),$,$,$,("+walls.joined(separator:",")+"),\(set))")
        }
        try doc.finish()
        completed = true
    }
}
