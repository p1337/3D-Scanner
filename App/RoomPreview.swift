import SwiftUI
import SceneKit
import simd

/// Use the same coordinates as the IFC solids. Rotate the model instead of
/// moving its physical origin to the centre of the view.
struct RoomPreview: UIViewRepresentable {
    let model: RoomShape
    let selected: Int

    private func color(_ i: Int) -> UIColor {
        i==selected ? .systemMint:UIColor(red:0.80,green:0.84,blue:0.91,alpha:1)
    }
    private func block(_ part: RoomShape.Block) -> SCNGeometry {
        let surface = SCNMaterial()
        surface.diffuse.contents = color(part.wall)
        surface.lightingModel = .lambert
        surface.isDoubleSided = true
        let lower = part.base.map { V(Float($0.x),Float(part.floor),-Float($0.y)) }
        let upper = lower.map { $0 + V(0,Float(part.height),0) }
        let positions = lower+upper
        var sources = [SCNVector3]()
        var normals = [SCNVector3]()
        func triangle(_ i: Int, _ j: Int, _ k: Int) {
            let a = positions[i], b = positions[j], c = positions[k]
            let n = simd_cross(b-a,c-a)
            guard simd_length_squared(n)>1e-14 else { return }
            let v = simd_normalize(n)
            for x in [a,b,c] {
                sources.append(SCNVector3(x.x,x.y,x.z))
                normals.append(SCNVector3(v.x,v.y,v.z))
            }
        }
        let positive = simd_cross(lower[1]-lower[0],lower[2]-lower[0]).y>0
        func quad(_ a: Int,_ b: Int,_ c: Int,_ d: Int) {
            if positive { triangle(a,b,c); triangle(a,c,d) }
            else { triangle(a,c,b); triangle(a,d,c) }
        }
        quad(3,2,1,0)
        quad(4,5,6,7)
        for i in 0...3 {
            let j = (i+1)%4
            quad(i,j,j+4,i+4)
        }
        let element = SCNGeometryElement(data:nil,primitiveType:.triangles,primitiveCount:sources.count/3,bytesPerIndex:4)
        let result = SCNGeometry(sources:[.init(vertices:sources),.init(normals:normals)],elements:[element])
        result.materials = [surface]
        return result
    }

    private func contents(_ root: SCNNode) -> Bounds {
        var b = Bounds()
        let p = model.parameters
        for (i,s) in model.sides.enumerated() {
            if p.includeSpace {
                let edge = SCNNode()
                let base = SCNBox(width:s.length,height:0.033,length:0.029,chamferRadius:0.009)
                let finish = SCNMaterial()
                finish.lightingModel = .constant
                finish.diffuse.contents = i == selected ? UIColor.systemOrange:UIColor.systemCyan
                base.materials = [finish]
                edge.geometry = base
                edge.simdPosition = V(Float(s.mid.x),Float(p.floor)+0.01,-Float(s.mid.y))
                edge.eulerAngles.y = Float(atan2(s.direction.y,s.direction.x))
                root.addChildNode(edge)
            }
            for vertex in [s.start,s.outerStart] {
                b.add(V(Float(vertex.x),Float(p.floor),-Float(vertex.y)))
                b.add(V(Float(vertex.x),Float(p.floor+p.height),-Float(vertex.y)))
            }
        }
        for item in model.blocks {
            let node = SCNNode(geometry:block(item))
            root.addChildNode(node)
        }
        return b
    }

    final class Coordinator {
        var profile: RoomProfile?
        var index = -1
        let contents = SCNNode()
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = UIColor(red:0.045,green:0.068,blue:0.087,alpha:1)
        let scene = SCNScene()
        view.scene = scene
        scene.rootNode.addChildNode(context.coordinator.contents)
        let bounds = contents(context.coordinator.contents)
        context.coordinator.profile = model.parameters
        context.coordinator.index = selected
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.zNear = 0.01
        camera.camera?.zFar = 10000
        camera.camera?.projectionDirection = .vertical
        camera.camera?.usesOrthographicProjection = true
        let d = max(0.1,simd_length(bounds.high-bounds.low))
        camera.camera?.orthographicScale = Double(d*1.04)
        camera.simdPosition = bounds.center+V(0.7,1.05,1.15)*d
        camera.simdLook(at:bounds.center)
        scene.rootNode.addChildNode(camera)
        view.pointOfView = camera
        view.allowsCameraControl = true
        view.defaultCameraController.target = SCNVector3(bounds.center.x,bounds.center.y,bounds.center.z)
        view.antialiasingMode = .multisampling4X
        illuminate(scene)
        return view
    }
    func updateUIView(_ uiView: SCNView,context: Context) {
        let c = context.coordinator
        guard c.profile != model.parameters || c.index != selected else { return }
        c.contents.childNodes.forEach { $0.removeFromParentNode() }
        _ = contents(c.contents)
        c.profile = model.parameters
        c.index = selected
        uiView.setNeedsDisplay()
    }
}
