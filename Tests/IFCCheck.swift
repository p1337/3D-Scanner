import Foundation

@main
struct IFCCheck {
    static func main() throws {
        let path = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        try FileManager.default.createDirectory(at:path,withIntermediateDirectories:true)
        let guid = IFCWriter.guid(UUID(uuidString:"b076a920-7b6f-4335-8559-196cce7a4831")!)
        print(guid)
        try guid.write(to:path.appendingPathComponent("guid.txt"),atomically:true,encoding:.utf8)
        let samples = [-1.0,0.0,0.4,-20.004002,0.0000001,-0.00000049,-0.00000051]
        for x in samples {
            let text = try IFCWriter.real(x)
            precondition(!text.contains(",") && !text.contains("E") && abs(Double(text)!-x)<=0.0000005)
        }
        let dense = CommandLine.arguments.contains("--atelier")
        var data = [Point]()
        if dense { data = PracticeRoom.points() }
        else {
            for y in 0...21 { for x in 0...35 {
                data.append(Point(p:V(0.1+Float(x)*0.024,-1.45,-0.7-Float(y)*0.024),
                                  rgb:SIMD3(UInt8(50+x*5),UInt8(10+y*10),117)))
            }}
        }
        var xyz = [Float](), rgb = [UInt8]()
        for point in data {
            xyz.append(contentsOf:[point.p.x,point.p.y,point.p.z])
            rgb.append(contentsOf:[point.rgb.x,point.rgb.y,point.rgb.z])
        }
        var mesh = buildSurface(xyz,rgb,Int32(data.count),0.02)
        defer { freeSurface(mesh) }
        precondition(mesh.vertexCount>300 && mesh.indexCount>1000)
        let file = path.appendingPathComponent("Mesh.ifc")
        try IFCReference.write(mesh,to:file,name:"Tür · Or't \\ Terrasse")
        let vertices = Data(bytes:mesh.vertices!,count:Int(mesh.vertexCount)*40)
        let indices = Data(bytes:mesh.indices!,count:Int(mesh.indexCount)*4)
        try vertices.write(to:path.appendingPathComponent("vertices.bin"))
        try indices.write(to:path.appendingPathComponent("indices.bin"))
        print("IFC4",mesh.vertexCount,"vertices",mesh.indexCount/3,"faces")
        mesh.indexCount -= 1
        do {
            try IFCReference.write(mesh,to:path.appendingPathComponent("Broken.ifc"),name:"bad")
            preconditionFailure("Accepted an invalid item")
        } catch BIMIssue.empty {}
    }
}
