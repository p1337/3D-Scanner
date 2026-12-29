import SwiftUI
import SceneKit

/// Snapshot of the material assignment used by both the 3MF writer and
/// preview. Each index buffer is a subset of the original closed surface.
struct PrintMaterials {
    let base: Int
    let original: [Color]
    private let parts: [Data]

    init?(_ model: RSPrint) {
        let map = rsPrintColors(model)
        let mesh = model.surface
        let n = Int(map.count)
        guard (1...8).contains(n),let rgb = map.rgb,let ids = map.face,let indices = mesh.indices else {return nil}
        base = Int(map.base)
        original = (0..<n).map { j in
            Color(.sRGB,red:Double(rgb[3*j])/255,green:Double(rgb[3*j+1])/255,blue:Double(rgb[3*j+2])/255)
        }
        let count = Int(mesh.indexCount)/3
        var sizes = [Int](repeating:0,count:n)
        for f in 0..<count {
            let id = Int(ids[f])
            guard id<n else {return nil}
            sizes[id] += 3
        }
        guard !sizes.contains(0) else {return nil}
        var buffers = sizes.map { size -> [UInt32] in
            var data = [UInt32]()
            data.reserveCapacity(size)
            return data
        }
        for f in 0..<count {
            let id = Int(ids[f])
            for i in 0..<3 { buffers[id].append(indices[f*3+i]) }
        }
        parts = buffers.map { group in group.withUnsafeBytes { Data($0) } }
    }

    /// Convert extended sRGB or P3 picked by iOS to a 3MF display color.
    static func rgb(_ colors:[Color]) -> [UInt8] {
        var bytes = [UInt8]()
        guard let space = CGColorSpace(name:CGColorSpace.sRGB) else {return []}
        for swatch in colors {
            guard let c = UIColor(swatch).cgColor.converted(to:space,intent:.relativeColorimetric,options:nil),
                  let components = c.components,components.count>=3 else {return []}
            for component in components.prefix(3) {
                guard component.isFinite else {return []}
                bytes.append(UInt8((min(1,max(0,component))*255).rounded()))
            }
        }
        return bytes
    }

    func geometry(_ mesh: RSSurface) -> SCNGeometry {
        let n = Int(mesh.vertexCount),stride = MemoryLayout<RSVertex>.stride
        let data = Data(bytes:mesh.vertices!,count:n*stride)
        func source(_ semantic: SCNGeometrySource.Semantic,_ offset: Int) -> SCNGeometrySource {
            SCNGeometrySource(data:data,semantic:semantic,vectorCount:n,usesFloatComponents:true,
                              componentsPerVector:3,bytesPerComponent:4,dataOffset:offset,dataStride:stride)
        }
        let groups = parts.map { SCNGeometryElement(data:$0,primitiveType:.triangles,primitiveCount:$0.count/12,bytesPerIndex:4) }
        let shape = SCNGeometry(sources:[source(.vertex,0),source(.normal,12)],elements:groups)
        shape.materials = original.map { color in
            let material = SCNMaterial()
            material.lightingModel = .lambert
            material.diffuse.contents = UIColor(color)
            return material
        }
        return shape
    }
}

struct SpoolPicker: View {
    let map: PrintMaterials
    @Binding var colors: [Color]
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(colors.count == 1 ? "1 Material":"\(colors.count) Materialien").font(.subheadline.bold())
                Spacer()
                Button("Zurücksetzen") { colors = map.original }.font(.footnote).buttonStyle(.borderless)
            }
            LazyVGrid(columns:[GridItem(.adaptive(minimum:64),spacing:9)],spacing:12) {
                ForEach(colors.indices,id:\.self) { i in
                    VStack(spacing:4) {
                        ColorPicker("Farbe \(i+1)",selection:$colors[i],supportsOpacity:false)
                            .labelsHidden().frame(minWidth:44,minHeight:44)
                            .accessibilityLabel("Farbe \(i+1)"+(i==map.base ? " und Sockel":""))
                        Text(i==map.base ? "\(i+1) · Sockel":"\(i+1)").font(.caption.monospacedDigit())
                    }
                }
            }
            Text("Farbe antippen, um sie anzupassen. 3MF enthält die Flächenzuordnung. Filamente im Slicer prüfen. STL enthält nur die Form.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
