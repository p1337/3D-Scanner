import SwiftUI
import SceneKit
import simd

/// Snapshot made on the capture queue at the low overview refresh rate. It
/// retains neither a camera frame nor the large mutable point array.
struct LiveCloud {
    let mesh: SCNGeometry
    let extent: Bounds
    let device: simd_float4x4
    let object: Bool
    let count: Int

    init?(_ cloud: SurfaceSample, pose: simd_float4x4, gray: Bool,coverage:Bool=false) {
        guard !cloud.points.isEmpty else {return nil}
        let samples = cloud.points
        count = samples.count
        extent = cloud.extent
        device = pose
        object = cloud.target != nil
        let diagonal = max(0.01,simd_length(extent.high-extent.low))
        mesh = geometry(samples,voxel:max(cloud.voxel,diagonal/160),depthOnly:gray,hideBacks:true,ortho:true,coverage:coverage)
        let element = mesh.elements[0]
        // The small viewport needs substantially smaller dots than the
        // main view, especially when looking through an enclosing wall.
        element.minimumPointScreenSpaceRadius = object ? 1.8:1.15
        element.maximumPointScreenSpaceRadius = object ? 3.8:2.1
    }
}

struct LiveOrbit: UIViewRepresentable {
    let sample: LiveCloud
    final class Scene: SCNView {
        private let orbit = SCNNode()
        private let dots = SCNNode()
        private let location = SCNNode()
        private let start = SCNNode()
        private var focusPoint = V.zero
        private var volumeSize = V(repeating:1)
        private var yaw:Float = 0.53
        private var tilt:Float = 0.36
        private var zoom:Float = 1

        init() {
            super.init(frame:.zero,options:nil)
            preferredFramesPerSecond=24
            rendersContinuously=false
            backgroundColor=UIColor(red:0.038,green:0.067,blue:0.085,alpha:1)
            let data=SCNScene()
            scene=data
            let lens=SCNCamera()
            lens.usesOrthographicProjection=true
            lens.projectionDirection = .vertical
            lens.zNear=0.001
            lens.zFar=100000
            orbit.camera=lens
            data.rootNode.addChildNode(orbit)
            pointOfView=orbit
            data.rootNode.addChildNode(dots)
            for marker in [location,start] {
                let origin=SCNSphere(radius:1)
                origin.segmentCount=10
                let color = marker === start ? UIColor.white : UIColor.systemMint
                let mat=SCNMaterial()
                mat.lightingModel = .constant
                mat.diffuse.contents=color
                mat.readsFromDepthBuffer=false
                mat.writesToDepthBuffer=false
                origin.materials=[mat]
                marker.geometry=origin
                marker.renderingOrder = marker === start ? 4:6
                data.rootNode.addChildNode(marker)
            }
            // The camera points down its local -Z axis.
            let arrow=SCNCone(topRadius:0,bottomRadius:1.2,height:4)
            arrow.radialSegmentCount=10
            arrow.materials=location.geometry?.materials ?? []
            let node=SCNNode(geometry:arrow)
            node.simdEulerAngles=V(-Float.pi/2,0,0)
            node.simdPosition=V(0,0,-2.5)
            node.renderingOrder=5
            location.addChildNode(node)
            let turn=UIPanGestureRecognizer(target:self,action:#selector(rotate(_:)))
            turn.maximumNumberOfTouches=1
            addGestureRecognizer(turn)
            addGestureRecognizer(UIPinchGestureRecognizer(target:self,action:#selector(pinch(_:))))
            let reset=UITapGestureRecognizer(target:self,action:#selector(home))
            reset.numberOfTapsRequired=2
            addGestureRecognizer(reset)
        }
        required init?(coder:NSCoder){return nil}
        override func layoutSubviews() {super.layoutSubviews(); fit()}
        func update(_ input:LiveCloud) {
            guard dots.geometry !== input.mesh else {return}
            dots.geometry=input.mesh
            focusPoint=input.extent.center
            volumeSize=input.extent.high-input.extent.low
            let radius=max(0.0007,simd_length(volumeSize)*0.012)
            start.simdScale=V(repeating:radius*0.68)
            location.simdTransform=input.device
            location.simdScale=V(repeating:radius)
            start.isHidden=input.object
            location.isHidden=input.object
            fit()
        }

        private func fit() {
            guard bounds.width>1,bounds.height>1 else {return}
            let aspect = Float(bounds.width/bounds.height)
            let ratio = max(0.1,aspect)
            let side=V(cos(yaw),0,-sin(yaw))
            let eye=V(sin(yaw)*cos(tilt),sin(tilt),cos(yaw)*cos(tilt))
            let up=simd_cross(eye,side)
            let lateral=V(abs(side.x),abs(side.y),abs(side.z))
            let vertical=V(abs(up.x),abs(up.y),abs(up.z))
            let span=max(simd_dot(lateral,volumeSize)/ratio,simd_dot(vertical,volumeSize))
            let diameter=max(0.055,simd_length(volumeSize))
            orbit.simdPosition=focusPoint+eye*(diameter+1)
            orbit.simdLook(at:focusPoint)
            orbit.camera?.orthographicScale=Double(max(0.025,span*0.55)/zoom)
            setNeedsDisplay()
        }
        @objc private func rotate(_ gesture:UIPanGestureRecognizer) {
            let t=gesture.translation(in:self)
            yaw-=Float(t.x/max(1,bounds.width))*Float.pi
            tilt=min(1.47,max(-1.47,tilt+Float(t.y/max(1,bounds.height))*2.2))
            gesture.setTranslation(.zero,in:self)
            fit()
        }
        @objc private func pinch(_ gesture:UIPinchGestureRecognizer) {
            zoom=max(0.42,min(4,zoom*Float(gesture.scale)))
            gesture.scale=1
            fit()
        }
        @objc private func home() {yaw=0.53;tilt=0.36;zoom=1;fit()}
    }
    func makeUIView(context:Context) -> Scene {
        let v=Scene()
        v.update(sample)
        return v
    }
    func updateUIView(_ uiView:Scene,context:Context){uiView.update(sample)}
}
