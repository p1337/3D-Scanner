#if targetEnvironment(simulator) && DEBUG
import ARKit
import SwiftUI

extension Fixture {
    static func testOrientation() throws -> Project {
        let v=ScanAxes.yaw(-0.49)
        let data=PracticeRoom.points().map(v.applying)
        var bounds=Bounds()
        for p in data {bounds.add(p.p)}
        let document=Project(name:"Atelier · gedreht",extent:bounds,crop:bounds,count:data.count,voxelSize:0.02)
        try document.save(data)
        let tap=Alignment.pick(data,pitch:0.02,hit:v.move(V(0,0,-2.7)),ray: -v.back,role:.wall,extent:bounds)
        guard let tap,tap.count>100,abs(tap.axes.rotate(v.right).z)<0.001 else {throw RecordIssue.corrupt}
        let result=Alignment.room(data,pitch:0.02,eyeY:0)
        let oriented=try document.oriented(result,points:data)
        let q=try oriented.load()
        let residual=zip(q,PracticeRoom.points()).map { simd_distance($0.0.p,$0.1.p+V(0,1.45,0)) }.max() ?? 10
        guard residual<0.003,oriented.groundAligned==true,oriented.wallAligned==true else {throw RecordIssue.corrupt}
        let folder=Project.root.appendingPathComponent("export")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try ProjectBackup.write(oriented,to:folder.appendingPathComponent("Atelier-Z0.raumscan"))
        return document
    }

    // The front plane is red, seen from inside with a -Z normal. It should
    // disappear when an outside camera at +Z looks into the room.
    static func testFaces() throws -> Project {
        var data=[Point]()
        var bounds=Bounds()
        for front in [true,false] {
            for y in -48...48 {
                for x in -72...72 {
                    let p=V(Float(x)*0.012,Float(y)*0.012,front ? 0.7:-0.7)
                    let c:SIMD3<UInt8>=front ? SIMD3(247,58,43):SIMD3(26,214,177)
                    let view:UInt32=front ? 0x03810000:0x037f0000
                    data.append(Point(p:p,rgb:c,view:view))
                    bounds.add(p)
                }
            }
        }
        let doc=Project(name:"Wandtest",extent:bounds,crop:bounds,count:data.count,voxelSize:0.012,hasViewData:true)
        try doc.save(data)
        let sample=try doc.displayPoints()
        let ray=V(0,0,-1),eye=V(0,0,4)
        guard closestPoint(sample,start:eye,direction:ray,tolerance:0.001,hideBacks:true,eye:eye)?.z == -0.7,
              closestPoint(sample,start:eye,direction:ray,tolerance:0.001,hideBacks:false)?.z == 0.7,
              closestPoint(sample,start:eye,direction:ray,tolerance:0.001,hideBacks:true)?.z == -0.7 else {
            throw RecordIssue.corrupt
        }
        let room=try PracticeRoom.create()
        let old=try room.displayPoints()
        let wall=old.filter{$0.p.z>0.89 && $0.p.x<0 && $0.p.y>0}
        guard wall.count>5000,wall.filter({$0.direction.z < -0.9}).count*100>wall.count*90 else {
            throw RecordIssue.corrupt
        }
        return doc
    }

    static func mappingCheck() throws -> String {
        let d=try sensor()
        let pose=matrix_identity_float4x4
        guard let map=ScanSurface(pitch:0.01,maxRange:3.1) else {throw RecordIssue.corrupt}
        let initial=try map.integrate(depth:d,pose:pose,colors:nil,step:1,overlay:true)
        guard map.count>1000,let initial,ScanDisplay.image(initial,width:d.width,height:d.height) != nil else {throw RecordIssue.corrupt}
        let count=map.count
        _=try map.integrate(depth:d,pose:pose,colors:nil,step:1,overlay:true)
        var wrong=pose
        wrong[3]=SIMD4<Float>(0.018,-0.022,0.026,1)
        let (adjusted,fit)=map.align(depth:d,camera:wrong)
        let error=simd_length(V(adjusted[3].x,adjusted[3].y,adjusted[3].z))
        guard fit.applied != 0,fit.after<fit.before*0.4,error<0.008 else {
            throw NSError(domain:"Pose error \(error), fit \(fit.before) → \(fit.after)",code:13)
        }
        let sample=map.sample()
        guard sample.points.allSatisfy({simd_length($0.p)<=3.10001 && simd_length($0.direction)>0.98}) else {throw RecordIssue.corrupt}
        return "Mapped \(count) points · 3.1 m radial limit · RMS \(fit.before) → \(fit.after) · position error \(error)"
    }
}

struct FaceExample:View {
    let points:[Point]
    let bounds:Bounds
    @State private var hint=""
    var body:some View {
        VStack(spacing:12) {
            ForEach([true,false],id:\.self) { through in
                Text(through ? "Durchblick · hintere Wand":"Alle Seiten · vordere Wand")
                    .font(.headline)
                Viewer(points:points,bounds:bounds,model:nil,measurement:$hint,voxel:0.012,
                       angle:.front,pointScale:2.1,fitView:true,hideBacks:through)
            }
        }.padding(16)
    }
}
/// Render the same unlit triangles used by ARSCNView with a fixed exposure.
/// This checks per-vertex alpha, winding and visible gaps without a camera.
struct CoverExample:UIViewRepresentable {
    func makeUIView(context:Context) -> SCNView {
        let v=SCNView()
        let scene=SCNScene()
        v.scene=scene
        let camera=SCNNode()
        camera.camera=SCNCamera()
        camera.camera?.zNear=0.01
        camera.camera?.zFar=30
        camera.camera?.fieldOfView=69
        camera.camera?.projectionDirection = .vertical
        camera.simdOrientation=simd_quatf(angle:.pi/2,axis:V(0,0,1))
        scene.rootNode.addChildNode(camera)
        scene.background.contents=UIColor(white:0.19,alpha:1)
        v.pointOfView=camera
        do {
            let frame=try Fixture.sensor()
            let pose=matrix_identity_float4x4
            guard let map=ScanSurface(pitch:0.01,maxRange:3.1) else {throw RecordIssue.corrupt}
            map.setAppearance(1)
            for _ in 0..<4 {
                _=try map.integrate(depth:frame,pose:pose,colors:nil,step:1,overlay:true)
            }
            let previous=map.count
            guard let pixels=map.inspect(frame,pose:pose,step:1),
                  let data=map.coverMesh(pixels),map.count==previous,data.1.count>120000 else {throw RecordIssue.corrupt}
            let shape=ScanDisplay.mesh(data)
            scene.rootNode.addChildNode(SCNNode(geometry:shape))
            Fixture.report("Read-only reprojection · \(previous) unchanged · \(data.1.count/12) camera-anchored triangles")
        } catch {Fixture.report(String(describing:error),error:true)}
        return v
    }
    func updateUIView(_ uiView:SCNView,context:Context) {}
}
#endif
