import SceneKit
import SwiftUI
import simd

enum ViewAngle: String,CaseIterable {
    case free = "Perspektive", top = "Oben", front = "Vorne", side = "Rechts"
    var symbol: String {
        switch self {
        case .free: return "cube"
        case .top: return "square.tophalf.filled"
        case .front: return "square"
        case .side: return "square.righthalf.filled"
        }
    }
}

extension Point {
    var scanColor:SIMD3<UInt8> {
        switch grade {
        case 1:return SIMD3(212,199,227)
        case 2:return SIMD3(181,153,235)
        case 3:return SIMD3(140,105,217)
        default:return rgb
        }
    }
}

enum CloudTint: String,CaseIterable {
    case original = "Punktfarben", coverage = "Scanqualität", elevation = "Höhenfarben", monochrome = "Einfarbig"
    func display(_ data: [Point],bounds: Bounds) -> [Point] {
        switch self {
        case .original: return data
        case .coverage: return data.map {Point(p:$0.p,rgb:$0.scanColor,view:$0.view)}
        case .monochrome: return data.map { Point(p:$0.p,rgb:SIMD3<UInt8>(209,224,234),view:$0.view) }
        case .elevation:
            let range = max(0.0001,bounds.high.y-bounds.low.y)
            let stops: [V] = [V(82,54,130),V(119,83,180),V(163,122,214),V(199,178,237),V(240,227,252)]
            let colors = (0...256).map { index -> SIMD3<UInt8> in
                let t = Float(index)/64
                let i = min(3,Int(t)),f = t-Float(i)
                let low: V = stops[i] * (Float(1) - f)
                let high: V = stops[i + 1] * f
                let color = low + high
                return SIMD3<UInt8>(UInt8(color.x.rounded()),UInt8(color.y.rounded()),UInt8(color.z.rounded()))
            }
            return data.map { item in
                let t = max(0,min(1,(item.p.y-bounds.low.y)/range))
                return Point(p:item.p,rgb:colors[Int(t*256)],view:item.view)
            }
        }
    }
}

/// SceneKit receives its actual aspect ratio after makeUIView. Frame the
/// complete scan once, then leave the user's zoom alone during measurement.
private final class FittedView: SCNView {
    var fitting: (Bounds,ViewAngle)?
    var immersive=false
    var subjects=[Point]()
    var didFit: ((SCNView) -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let (cloud,mode) = fitting,let node = pointOfView,let camera = node.camera,
              bounds.width>1,bounds.height>1 else { return }
        fitting = nil
        let ratio = Float(bounds.width/bounds.height)
        let verticalFit=immersive ? min(1.70,Float(bounds.height/max(220,bounds.height-330))):1
        let size = cloud.high-cloud.low
        let diagonal = max(0.06,simd_length(size))
        var center = cloud.center
        let pad = max(0.04,diagonal*0.04)
        camera.zNear = Double(max(0.001,min(0.02,diagonal*0.001)))
        camera.zFar = Double(max(500,diagonal*12))
        camera.projectionDirection = .vertical
        if mode == .free,immersive,
           let fit=ProjectFit.choose(points:subjects,bounds:cloud,width:Float(bounds.width),height:Float(bounds.height)) {
            center=fit.target
            // Preserve all three axes of the chosen frustum. Looking at a
            // target alone can roll a steep room view and clip the corners.
            node.simdTransform=simd_float4x4(columns:(
                SIMD4<Float>(fit.right,0),SIMD4<Float>(fit.up,0),
                SIMD4<Float>(fit.back,0),SIMD4<Float>(fit.eye,1)
            ))
        } else if mode == .free {
            let tanHalf = tan(Float(53)*Float.pi/360)
            let tilt: Float = 0.17
            let cosT: Float = 1/sqrt(1+tilt*tilt)
            let sinT = cosT*tilt
            let h = size.y*cosT+size.z*sinT
            let far = (size.z*cosT+size.y*sinT)/2
            let distance = max(0.05,far+max(h*verticalFit,size.x/ratio)*0.56/tanHalf+diagonal*0.035)
            node.simdPosition = center+V(0,distance*sinT,distance*cosT)
            node.simdLook(at:center)
        } else {
            let w = mode == .side ? size.z:size.x
            let h = mode == .top ? size.z:size.y
            camera.usesOrthographicProjection = true
            // SceneKit uses half the displayed height as orthographicScale.
            camera.orthographicScale = Double(max(0.024,max(h*0.57,w/ratio*0.625)+pad*0.15))
            let rotation: simd_quatf
            switch mode {
            case .top: rotation = simd_quatf(angle:-.pi/2,axis:V(1,0,0))
            case .side: rotation = simd_quatf(angle:.pi/2,axis:V(0,1,0))
            default: rotation = simd_quatf(angle:0,axis:V(0,1,0))
            }
            node.simdOrientation = rotation
            node.simdPosition = center+rotation.act(V(0,0,diagonal*1.25))
            defaultCameraController.interactionMode = .pan
        }
        defaultCameraController.target = SCNVector3(center.x,center.y,center.z)
        didFit?(self)
        didFit = nil
        setNeedsDisplay()
    }
}

extension Placement {
    // Scale and rotate on the GPU while dragging. The editable source and
    // recorded cameras remain untouched until the copy is saved.
    var sceneMatrix:simd_float4x4 {
        let v=axes
        return simd_float4x4(columns:(SIMD4<Float>(v.right*factor,0),SIMD4<Float>(v.up*factor,0),
                                     SIMD4<Float>(v.back*factor,0),SIMD4<Float>(v.origin,1)))
    }
}

struct Viewer: UIViewRepresentable {
    let points: [Point]
    let bounds: Bounds
    let model: ScanModel?
    @Binding var measurement: String
    var voxel: Float = 0.01
    var references: [V]?
    var onReference: ((V,V) -> Void)?
    var selectionID: UUID?
    var angle: ViewAngle = .free
    var style: CloudTint = .original
    var pointScale: Float = 1
    var showWireframe = false
    var closedChain: Bool?
    var fitView = false
    var hideBacks = true
    var showGrid = false
    var gridAxes = false
    var clip:ClipInteraction?
    var placement:Placement?
    var frameRequest:Int=0
    var immersive=false
    private var frameBounds:Bounds {placement?.envelope(bounds) ?? bounds}
    private func cloudGeometry() -> SCNGeometry {
        let value=geometry(style.display(points,bounds:bounds),voxel:voxel*pointScale,
                           hideBacks:hideBacks,ortho:angle != .free)
        if let clip,let material=value.firstMaterial {clip.region.install(on:material)}
        return value
    }
    func makeCoordinator() -> PickerDelegate { PickerDelegate(self) }
    final class PickerDelegate: NSObject {
        var owner: Viewer
        weak var cloudNode: SCNNode?
        var editing:ClipGesture?
        var first: V?
        var dots = [SCNNode]()
        var current = [V]()
        var closure: Bool?
        init(_ viewer: Viewer) { owner = viewer }

        private func dimension(_ length: Float,at position: V,radius: Float) -> SCNNode {
            let text = (Double(length).formatted(.number.locale(Locale(identifier:"de_DE")).precision(.fractionLength(3)))+" m") as NSString
            let font = UIFont.monospacedDigitSystemFont(ofSize:16,weight:.semibold)
            let attrs: [NSAttributedString.Key:Any] = [.font:font,.foregroundColor:UIColor.white]
            let size = text.size(withAttributes:attrs)
            let frame = CGRect(x:0,y:0,width:ceil(size.width)+24,height:32)
            let image = UIGraphicsImageRenderer(size:frame.size).image { _ in
                UIColor(white:0.03,alpha:0.92).setFill()
                UIBezierPath(roundedRect:frame,cornerRadius:14).fill()
                text.draw(at:CGPoint(x:12,y:(32-size.height)/2),withAttributes:attrs)
            }
            let height = CGFloat(radius)*5.5
            let shape = SCNPlane(width:height*frame.width/frame.height,height:height)
            let mat = SCNMaterial()
            mat.diffuse.contents = image
            mat.lightingModel = .constant
            mat.isDoubleSided = true
            mat.readsFromDepthBuffer = false
            mat.writesToDepthBuffer = false
            shape.materials = [mat]
            let node = SCNNode(geometry:shape)
            node.simdPosition = position
            node.renderingOrder = 24
            node.constraints = [SCNBillboardConstraint()]
            return node
        }

        func draw(_ marks: [V],in view: SCNView) {
            guard marks != current || closure != owner.closedChain else { return }
            closure = owner.closedChain
            current = marks
            dots.forEach { $0.removeFromParentNode() }
            dots.removeAll()
            guard let camera = view.pointOfView, let scene = view.scene, !marks.isEmpty else { return }
            let eye = camera.presentation.simdWorldPosition
            let colors: [UIColor] = [.systemOrange,.systemMint,.systemPink,.systemCyan,.systemYellow,.systemPurple]
            let reference = camera.camera?.usesOrthographicProjection == true ?
                2*Float(camera.camera?.orthographicScale ?? 1) : simd_distance(eye,marks[0])
            let radius = max(0.0006,reference*0.007)
            func mark(_ shape: SCNGeometry,_ p: V,_ color: UIColor) -> SCNNode {
                let m = SCNMaterial()
                m.lightingModel = .constant
                m.diffuse.contents = color
                m.readsFromDepthBuffer = false
                m.writesToDepthBuffer = false
                shape.materials = [m]
                let node = SCNNode(geometry:shape)
                node.renderingOrder = 20
                node.simdPosition = p
                scene.rootNode.addChildNode(node)
                dots.append(node)
                return node
            }
            for (i,p) in marks.enumerated() {
                let sphere = SCNSphere(radius:CGFloat(radius))
                _ = mark(sphere,p,colors[i%colors.count])
            }
            var edges = [(Int,Int)]()
            if let closed = closure {
                if marks.count>=2 { edges = (1..<marks.count).map { ($0-1,$0) } }
                if closed && marks.count>=3 { edges.append((marks.count-1,0)) }
            } else if marks.count==3 { edges = [(0,1),(0,2),(1,2)] }
            else if marks.count==2 { edges = [(0,1)] }
            for (i,j) in edges where j<marks.count {
                let a = marks[i], b = marks[j]
                let length = simd_distance(a,b)
                guard length>0.0001 else { continue }
                let line = SCNCylinder(radius:CGFloat(radius*0.25),height:CGFloat(length))
                line.radialSegmentCount = 8
                let node = mark(line,(a+b)*0.5,.white)
                node.renderingOrder = 18
                node.simdOrientation = simd_quatf(from:V(0,1,0),to:(b-a)/length)
                if (owner.closedChain != nil || owner.onReference == nil),edges.count<=8,length>radius*24 {
                    let label = dimension(length,at:(a+b)*0.5,radius:radius)
                    scene.rootNode.addChildNode(label)
                    dots.append(label)
                }
            }
        }

        @MainActor @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard !owner.immersive,owner.placement == nil,let view = gesture.view as? SCNView, let camera = view.pointOfView else { return }
            let pos = gesture.location(in:view)
            if let clip=owner.clip,clip.region.kind == .brush {
                if clip.brushEnabled {editing?.dot(at:pos)}
                return
            }
            let near = view.unprojectPoint(SCNVector3(Float(pos.x),Float(pos.y),0))
            let start = V(near.x,near.y,near.z)
            let far = view.unprojectPoint(SCNVector3(Float(pos.x),Float(pos.y),0.9))
            let delta = V(far.x,far.y,far.z)-start
            guard simd_length_squared(delta)>0 else { return }
            let ray = simd_normalize(delta)
            let ortho = camera.camera?.usesOrthographicProjection == true
            let pixel = 4/Float(max(1,view.bounds.height))
            let radius = ortho ? 2*Float(camera.camera?.orthographicScale ?? 1)*pixel : 0
            let nearRadius = min(0.005,max(0.0005,owner.voxel*0.52))
            guard let p = closestPoint(owner.points,start:start,direction:ray,
                                      tolerance:ortho ? 0:pixel,minimumRadius:max(radius,nearRadius),
                                      hideBacks:owner.model==nil && owner.hideBacks,
                                      eye:ortho ? nil:camera.presentation.simdWorldPosition) else {
                owner.measurement = "Kein Treffer · näher heranzoomen"
                return
            }
            if let choose = owner.onReference { choose(p,ray); return }
            if let a = first {
                draw([a,p],in:view)
                let length = simd_distance(a,p)*1000, height = abs(a.y-p.y)*1000
                owner.measurement = String(format:"≈ %.0f mm · Höhenunterschied %.0f mm",length,height)
                first = nil
            } else {
                draw([p],in:view)
                first = p
                owner.measurement = "Zweiten Punkt antippen"
            }
        }
    }
    func makeUIView(context: Context) -> SCNView {
        let v = FittedView()
        v.immersive=immersive
        if immersive {v.subjects=points}
        v.backgroundColor = UIColor(white: 0.06, alpha: 1)
        let scene = SCNScene()
        v.scene = scene
        if showGrid {scene.rootNode.addChildNode(SurveyGrid.make(frameBounds,axes:gridAxes))}
        let content=SCNNode(geometry:model?.sceneGeometry() ?? cloudGeometry())
        if let placement {content.simdTransform=placement.sceneMatrix}
        scene.rootNode.addChildNode(content)
        context.coordinator.cloudNode=content
        if model != nil {illuminate(scene)}
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.zNear = 0.005
        camera.camera?.zFar = 500
        camera.camera?.fieldOfView = 53
        let distance = max(0.05,simd_length(bounds.high - bounds.low)*1.13)
        camera.simdPosition = bounds.center + V(0,distance*0.17,distance)
        camera.simdLook(at: bounds.center)
        scene.rootNode.addChildNode(camera)
        v.pointOfView = camera
        if fitView || angle != .free {
            v.fitting = (frameBounds,angle)
            v.didFit = { [weak delegate = context.coordinator] view in
                guard let delegate,let marks=delegate.owner.references,!marks.isEmpty else {return}
                delegate.current = []
                delegate.draw(marks,in:view)
            }
        }
        v.allowsCameraControl = true
        v.defaultCameraController.target = SCNVector3(bounds.center.x,bounds.center.y,bounds.center.z)
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(PickerDelegate.tap(_:))))
        if let clip {
            scene.rootNode.addChildNode(clip.region.guide(bounds))
            context.coordinator.editing=ClipGesture(v,owner:context.coordinator)
        }
        return v
    }
    func updateUIView(_ uiView: SCNView, context: Context) {
        let owner = context.coordinator.owner
        if placement != owner.placement {
            SCNTransaction.begin()
            SCNTransaction.disableActions=true
            context.coordinator.cloudNode?.simdTransform=placement?.sceneMatrix ?? matrix_identity_float4x4
            SCNTransaction.commit()
            uiView.setNeedsDisplay()
        }
        if frameRequest != owner.frameRequest,let fitted=uiView as? FittedView {
            if immersive {fitted.subjects=points}
            fitted.fitting=(frameBounds,angle)
            fitted.setNeedsLayout()
        }
        // A new surface or atlas replaces only the geometry. The camera,
        // orbit target, zoom and current measurements survive processing.
        if model !== owner.model {
            if model != nil,let scene=uiView.scene,!scene.rootNode.childNodes.contains(where:{$0.light != nil}) {
                illuminate(scene)
            }
            context.coordinator.cloudNode?.geometry=model?.sceneGeometry() ?? cloudGeometry()
            uiView.setNeedsDisplay()
        } else if model == nil && (selectionID != owner.selectionID || owner.style != style || owner.hideBacks != hideBacks) {
            context.coordinator.cloudNode?.geometry = cloudGeometry()
            uiView.setNeedsDisplay()
        }
        if model==nil,let element = context.coordinator.cloudNode?.geometry?.elements.first {
            element.pointSize = CGFloat(max(0.0002,min(0.18,voxel*1.15*pointScale)))
            element.minimumPointScreenSpaceRadius = CGFloat(1.5*pointScale)
            element.maximumPointScreenSpaceRadius = CGFloat(6*pointScale)
        }
        if let root=uiView.scene?.rootNode {
            if owner.showGrid != showGrid || owner.gridAxes != gridAxes || frameRequest != owner.frameRequest {
                root.childNode(withName:"survey-grid",recursively:false)?.removeFromParentNode()
                if showGrid {root.addChildNode(SurveyGrid.make(frameBounds,axes:gridAxes))}
            }
            if let region=clip?.region,region != owner.clip?.region {
                SCNTransaction.begin()
                SCNTransaction.animationDuration=0
                root.childNode(withName:"crop-geometry",recursively:false)?.removeFromParentNode()
                root.addChildNode(region.guide(bounds))
                if let material=context.coordinator.cloudNode?.geometry?.firstMaterial {
                    region.update(material)
                }
                SCNTransaction.commit()
                uiView.setNeedsDisplay()
            }
        }
        uiView.debugOptions = showWireframe ? [.showWireframe]:[]
        context.coordinator.owner = self
        if let references { context.coordinator.draw(references,in:uiView) }
    }
}
