import SceneKit
import UIKit

extension ClipRegion {
    // All points stay resident while the handle moves. The CPU only computes
    // the final mask or an asynchronous count, never a new geometry per drag.
    func install(on material:SCNMaterial) {
        let cull=material.shaderModifiers?[.geometry]?.replacingOccurrences(of:"#pragma body",with:"") ?? ""
        material.shaderModifiers=[.geometry:"""
        #pragma arguments
        float4 clipLo;
        float4 clipHi;
        float4 clipBall;
        float4 clipPlane;
        #pragma body
        float3 rs_p=float3(_geometry.position.x,-_geometry.position.z,_geometry.position.y);
        float3 rs_d=rs_p-clipBall.xyz;
        bool rs_in = clipLo.w<0.5 ? (all(rs_p>=clipLo.xyz) && all(rs_p<=clipHi.xyz)) :
                     (clipLo.w<1.5 ? dot(rs_p,clipPlane.xyz)>=clipPlane.w :
                        dot(rs_d,rs_d)<=clipBall.w*clipBall.w);
        if (clipLo.w<2.5 && (rs_in == (clipHi.w>0.0))) {
            if (abs(clipHi.w)<1.5) {
                _geometry.color.rgb = _geometry.color.rgb*0.15 + float3(0.82,0.44,0.025);
            } else {
                _geometry.position.xyz += float3(10000000.0);
            }
        }
        \(cull)
        """]
        update(material)
    }

    func update(_ material:SCNMaterial) {
        func send(_ vector:V,_ extra:Float,_ key:String) {
            material.setValue(NSValue(scnVector4:SCNVector4(vector.x,vector.y,vector.z,extra)),forKey:key)
        }
        send(low,kind.shaderID,"clipLo")
        send(high,(inverted ? 1: -1)*(ghost ? 1:2),"clipHi")
        send(center,radius,"clipBall")
        send(normal,level,"clipPlane")
    }

    func guide(_ bounds:Bounds) -> SCNNode {
        let holder=SCNNode()
        holder.name="crop-geometry"
        guard kind != .brush else {return holder}
        let colors:[UIColor]=[.systemPink,.systemGreen,.systemBlue]
        let active=kind == .box ? colors[side.axis]:.systemBlue
        let diagonal=max(0.06,simd_length(bounds.high-bounds.low))
        func outline(_ points:[V],_ color:UIColor,thick:Bool=false) {
            guard points.count>1 else {return}
            var ends=[V]()
            for i in points.indices {
                let a=Self.scene(points[i]),b=Self.scene(points[(i+1)%points.count])
                if thick {
                    guard simd_length(a-b)>0.00001 else {continue}
                    let line=SCNCylinder(radius:CGFloat(diagonal*0.0016),height:CGFloat(simd_length(a-b)))
                    line.radialSegmentCount=6
                    line.firstMaterial?.lightingModel = .constant
                    line.firstMaterial?.diffuse.contents=color
                    line.firstMaterial?.readsFromDepthBuffer=false
                    line.firstMaterial?.writesToDepthBuffer=false
                    let n=SCNNode(geometry:line)
                    n.simdPosition=(a+b)*0.5
                    n.simdOrientation=simd_quatf(from:V(0,1,0),to:simd_normalize(b-a))
                    n.renderingOrder=8
                    holder.addChildNode(n)
                } else {ends += [a,b]}
            }
            if !ends.isEmpty {
                let line=SurveyGrid.lines(ends,color:color)
                line.geometry?.firstMaterial?.readsFromDepthBuffer=false
                line.renderingOrder=7
                holder.addChildNode(line)
            }
        }
        func sheet(_ points:[V]) {
            let source=SCNGeometrySource(vertices:points.map {SCNVector3(Self.scene($0))})
            let faces=SCNGeometryElement(indices:[Int32(0),1,2,2,3,0],primitiveType:.triangles)
            let surface=SCNGeometry(sources:[source],elements:[faces])
            let m=SCNMaterial()
            m.diffuse.contents=active.withAlphaComponent(0.095)
            m.isDoubleSided=true
            m.lightingModel = .constant
            m.readsFromDepthBuffer=false
            m.writesToDepthBuffer=false
            m.blendMode = .alpha
            surface.materials=[m]
            let n=SCNNode(geometry:surface)
            n.renderingOrder=4
            holder.addChildNode(n)
        }
        switch kind {
        case .box:
            for face in ClipSide.allCases {
                let i=face.axis,j=(i+1)%3,k=(i+2)%3
                var a=low
                a[i]=face.upper ? high[i]:low[i]
                var b=a,d=a
                b[j]=high[j]
                d[k]=high[k]
                var c=b
                c[k]=high[k]
                let quad=[a,b,c,d]
                if face==side {sheet(quad)}
                outline(quad,colors[i].withAlphaComponent(side==face ? 1:0.60),thick:face==side)
            }
        case .plane:
            let axis=abs(normal.z)<0.92 ? V(0,0,1):V(1,0,0)
            let u=simd_normalize(simd_cross(normal,axis))*(diagonal*0.47)
            let v=simd_cross(normal,u)
            let p=handle
            let quad=[p-u-v,p+u-v,p+u+v,p-u+v]
            sheet(quad)
            outline(quad,active,thick:true)
        case .sphere:
            // Three reusable ring meshes are legible at Retina scale without
            // allocating hundreds of cylinder nodes while the handle moves.
            for i in 0..<3 {
                let torus=SCNTorus(ringRadius:CGFloat(radius),pipeRadius:CGFloat(min(radius*0.04,diagonal*0.00115)))
                torus.ringSegmentCount=88
                torus.pipeSegmentCount=6
                let material=SCNMaterial()
                material.lightingModel = .constant
                material.diffuse.contents=colors[i].withAlphaComponent(0.82)
                material.readsFromDepthBuffer=false
                material.writesToDepthBuffer=false
                torus.materials=[material]
                let ring=SCNNode(geometry:torus)
                var normal=V.zero
                normal[i]=1
                ring.simdOrientation=simd_quatf(from:V(0,1,0),to:Self.scene(normal))
                ring.simdPosition=Self.scene(center)
                ring.renderingOrder=7
                holder.addChildNode(ring)
            }
        case .brush:break
        }
        let button=SCNSphere(radius:CGFloat(diagonal*0.015))
        button.segmentCount=20
        button.firstMaterial?.diffuse.contents=UIColor.white
        button.firstMaterial?.lightingModel = .constant
        button.firstMaterial?.readsFromDepthBuffer=false
        button.firstMaterial?.writesToDepthBuffer=false
        let knob=SCNNode(geometry:button)
        knob.renderingOrder=10
        knob.simdPosition=Self.scene(handle)
        holder.addChildNode(knob)
        return holder
    }
}

struct ClipInteraction {
    var region:ClipRegion
    var radius:Float
    var brushEnabled:Bool
    var through:Bool
    var adjust:(Float)->Void
    var stroke:(BrushStroke)->Void
}

/// There is a single, small hit area for the active face. Touches elsewhere
/// are left to SceneKit's camera. The brush has an explicit navigation mode.
@MainActor
final class ClipGesture:NSObject,UIGestureRecognizerDelegate {
    private weak var view:SCNView?
    private weak var owner:Viewer.PickerDelegate?
    private let gesture=UIPanGestureRecognizer()
    private let trail=CAShapeLayer()
    private var startValue:Float=0
    private var delta=SIMD2<Float>.zero
    private var samples=[SIMD2<Float>]()
    private var camera:BrushCamera?
    private var path=UIBezierPath()
    private var handle=false

    init(_ view:SCNView,owner:Viewer.PickerDelegate) {
        self.owner=owner
        self.view=view
        super.init()
        gesture.addTarget(self,action:#selector(drag(_:)))
        gesture.maximumNumberOfTouches=1
        gesture.delegate=self
        let others=view.gestureRecognizers ?? []
        view.addGestureRecognizer(gesture)
        for other in others where other is UIPanGestureRecognizer {other.require(toFail:gesture)}
        #if targetEnvironment(simulator) && DEBUG
        if ["box","plane","ball","brush"].contains(Fixture.mode ?? "") {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds:1_300_000_000)
                self?.exerciseBrush()
            }
        }
        #endif
        trail.lineCap = .round
        trail.lineJoin = .round
        trail.fillColor=UIColor.clear.cgColor
    }

    #if targetEnvironment(simulator) && DEBUG
    private func exerciseBrush() {
        guard let view,let viewer=owner?.owner,let action=viewer.clip,
              let snap=projection(view,model:viewer) else {
            Fixture.report("No brush projection",error:true);return
        }
        var residual:Float=0,n=0
        for p in viewer.points.enumerated() where p.offset%31==0 {
            guard let mapped=snap.projected(p.element) else {continue}
            let pixel=view.projectPoint(SCNVector3(p.element.p))
            residual=max(residual,hypot(mapped.x-pixel.x,mapped.y-pixel.y))
            n+=1
        }
        do {
            guard residual<1.6,n>20 else {
                Fixture.report("Camera alignment \(residual) from \(n) compared projections",error:true);return
            }
            if action.region.kind == .brush {
                let center=snap.screen*0.5
                let samples=[center-SIMD2(20,0),center+SIMD2(20,0)]
                let stroke=BrushStroke(camera:snap,centers:samples,radius:14,through:false,keepPainted:false)
                let filtered=try stroke.classify(viewer.points)
                guard filtered.contains(0),filtered.contains(1) else {throw RecordIssue.corrupt}
                action.stroke(stroke)
            } else {
                let mask=try action.region.classify(viewer.points)
                guard mask.contains(0),mask.contains(1) else {throw RecordIssue.corrupt}
            }
            Fixture.report("\(action.region.kind.rawValue) · \(n) camera projections · max \(residual) pt · selection OK")
        } catch {Fixture.report(String(describing:error),error:true)}
    }
    #endif

    private func projection(_ view:SCNView,model:Viewer) -> BrushCamera? {
        guard let node=view.pointOfView,let camera=node.camera else {return nil}
        let width=Float(view.bounds.width),height=Float(view.bounds.height)
        guard width>1,height>1 else {return nil}
        func point(_ x:Float,_ y:Float) -> V {
            let p=view.unprojectPoint(SCNVector3(x,y,0.5))
            return V(p.x,p.y,p.z)
        }
        let center=point(width/2,height/2)
        let dx=point(width,height/2)-point(0,height/2)
        let dy=point(width/2,height)-point(width/2,0)
        let eye=node.presentation.simdWorldPosition
        let fwd=simd_normalize(node.presentation.simdWorldFront)
        let distance=simd_dot(center-eye,fwd)
        guard distance>0,simd_length_squared(dx)>0,simd_length_squared(dy)>0 else {return nil}
        let ortho=camera.usesOrthographicProjection
        let scale=ortho ? Float(1):distance
        let x=dx*(width*scale/simd_length_squared(dx))
        let y=dy*(height*scale/simd_length_squared(dy))
        let offset=SIMD2(simd_dot(eye-center,x),simd_dot(eye-center,y))/scale
        return BrushCamera(eye:eye,horizontal:x,vertical:y,forward:fwd,
                           screen:SIMD2(width,height),ortho:ortho,depthTolerance:max(0.003,model.voxel*2.5),
                           cull:model.hideBacks,offset:offset)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer) -> Bool {
        guard let view,let viewer=owner?.owner,let action=viewer.clip else {return false}
        let region=action.region
        handle=region.kind != .brush
        if !handle {
            guard action.brushEnabled,let snapshot=projection(view,model:viewer) else {return false}
            camera=snapshot
            return true
        }
        let span=max(0.04,simd_length(viewer.bounds.high-viewer.bounds.low))
        let world=ClipRegion.scene(region.handle)
        let target=view.projectPoint(SCNVector3(world))
        let other=view.projectPoint(SCNVector3(world+ClipRegion.scene(region.handleDirection)*(span*0.04)))
        let touch=gestureRecognizer.location(in:view)
        guard target.z>0,target.z<1,hypot(Float(touch.x)-target.x,Float(touch.y)-target.y)<44 else {return false}
        startValue=region.value
        let projected=SIMD2(other.x-target.x,other.y-target.y)
        let d=simd_length_squared(projected)
        delta=d>5 ? projected*(span*0.04/d):SIMD2(span/Float(max(100,view.bounds.width)),0)
        return true
    }
    private func clear() {
        trail.removeFromSuperlayer()
        trail.path=nil
        path=UIBezierPath()
        camera=nil
        samples.removeAll(keepingCapacity:true)
    }
    @objc func drag(_ pan:UIPanGestureRecognizer) {
        guard let view,let action=owner?.owner.clip else {clear();return}
        if pan.state == .cancelled || pan.state == .failed {clear();return}
        let motion=pan.translation(in:view)
        if handle {
            let change=SIMD2(Float(motion.x),Float(motion.y))
            action.adjust(startValue+simd_dot(delta,change))
            return
        }
        let p=pan.location(in:view)
        if pan.state == .began {
            trail.frame=view.bounds
            trail.lineWidth=CGFloat(action.radius*2)
            trail.strokeColor=(action.region.inverted ? UIColor.systemGreen:UIColor.systemOrange).withAlphaComponent(0.48).cgColor
            view.layer.addSublayer(trail)
            let first=CGPoint(x:p.x-motion.x,y:p.y-motion.y)
            path.move(to:first)
            samples=[SIMD2(Float(first.x),Float(first.y))]
        }
        let point=SIMD2(Float(p.x),Float(p.y))
        if samples.isEmpty || simd_distance(samples.last ?? point,point)>2 || pan.state == .ended {
            samples.append(point)
            path.addLine(to:p)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            trail.path=path.cgPath
            CATransaction.commit()
        }
        if pan.state == .ended {
            if let camera,!samples.isEmpty {
                action.stroke(BrushStroke(camera:camera,centers:samples,radius:action.radius,through:action.through,
                                          keepPainted:action.region.inverted))
            }
            clear()
        }
    }

    func dot(at p:CGPoint) {
        guard let view,let viewer=owner?.owner,let action=viewer.clip,action.brushEnabled,
              let camera=projection(view,model:viewer) else {return}
        action.stroke(BrushStroke(camera:camera,centers:[SIMD2(Float(p.x),Float(p.y))],
                                  radius:action.radius,through:action.through,keepPainted:action.region.inverted))
    }
}
