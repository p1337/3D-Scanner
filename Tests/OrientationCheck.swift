import Foundation

@main
struct OrientationCheck {
    static func near(_ a:V,_ b:V,eps:Float=0.00001) {
        let d=a-b
        precondition((d*d).sum()<eps*eps,"Different \(a) \(b)")
    }
    static func main() throws {
        var folders=[URL]()
        let manager=FileManager.default
        defer {for f in folders {try? manager.removeItem(at:f)}}
        var pose=ScanAxes.yaw(-0.49)
        pose.origin=V(0.35,0,0.12)
        let data=PracticeRoom.points().map(pose.applying)
        var bounds=Bounds()
        for p in data {bounds.add(p.p)}
        let fit=Alignment.room(data,pitch:0.02,eyeY:0)
        precondition(fit.ground && fit.wall && fit.axes.valid)
        near(fit.axes.rotate(pose.right),V(1,0,0),eps:0.001)
        near(fit.axes.origin,V(0,1.45,0),eps:0.002)
        var doc=Project(name:"Ausrichtung",extent:bounds,crop:bounds,count:data.count,voxelSize:0.02,frameCount:1,
                        target:V(0.3,-0.5,-1),scaleFromSensor:1.04)
        let sample=V(1.0,0.3,-0.6)
        doc.measurements=[MeasureRecord(name:"Lot",marks:[sample,.zero],closed:false)]
        doc.sections=[SectionRecord(name:"Schnitt",axis:"Z",level:0.35,width:0.1,minLength:0.3,
                                    marks:[[0,0],[2,0],[1,1]],closed:true,
                                    lines:true,room:RoomProfile(floor:-1.45,height:2.7))]
        try doc.save(data);folders.append(doc.folder)
        let h=FrameHeader(width:16,height:16,imageWidth:16,imageHeight:16,
                          intrinsics:SIMD4<Float>(1,1,0.5,0.5),cameraToScan:[1,0,0,0,0,1,0,0,0,0,1,0,-0.04,0.1,0.07,1],
                          seconds:0.2,viaAR:true,hasImage:true,gray:false,masked:false,
                          overlap:0.9,target:sample,relativeScale:0.94)
        let file=doc.frame(1)
        let bytes=Data(repeating:11,count:16*16*8)
        try file.save(header:h,pixels:bytes,image:Data("image".utf8))
        let candidate=try doc.oriented(fit,points:data)
        folders.append(candidate.folder)
        near(candidate.extent.low,V(-2.4,0,-2.7)+fit.axes.rotate(pose.origin),eps:0.004)
        near(candidate.measurements![0].marks[0],fit.axes.move(sample))
        precondition(abs(candidate.sections![0].room!.floor)<0.002)
        let fresh=try candidate.frame(1).header()
        let scale=h.metricScale(1.04)
        near(fresh.target!*scale,fit.axes.move(sample*scale))
        for i in [3,65,123,254] {
            near(fresh.point(at:i,z:1.35)!*scale,fit.axes.move(h.point(at:i,z:1.35)!*scale))
        }
        let raw=try Data(contentsOf:candidate.frame(1).raw)
        precondition(bytes==raw)
        let src=try file.header()
        precondition(src.cameraToScan==h.cameraToScan)
        let archive=candidate.folder.appendingPathComponent("rotated.raumscan")
        try ProjectBackup.write(candidate,to:archive)
        let restored=try ProjectBackup.readArchive(archive)
        folders.append(restored.folder)
        precondition(restored.scanAxes==candidate.scanAxes)
        let undo=Alignment(axes:restored.scanAxes!.inverse,reset:true)
        let original=try restored.oriented(undo,points:restored.load())
        folders.append(original.folder)
        precondition(original.scanAxes==nil)
        let back=try original.load()
        for i in stride(from:0,to:back.count,by:17) {near(back[i].p,data[i].p)}
        let orig=try original.frame(1).header()
        near(orig.target!,sample)
        near(orig.point(at:2,z:1)!,h.point(at:2,z:1)!)
        let wall=Alignment.pick(data,pitch:0.02,hit:pose.move(V(0,0,-2.7)),ray: -pose.back,role:.wall,extent:bounds)!
        near(wall.axes.rotate(pose.right),V(1,0,0),eps:0.0001)
        let ground=Alignment.pick(data,pitch:0.02,hit:pose.move(V(1.2,-1.45,0)),ray:V(0,-1,0),role:.floor,extent:bounds)!
        near(ground.axes.origin,V(0,1.45,0),eps:0.0001)
        let stand=Alignment.pick(data,pitch:0.02,hit:pose.move(V(0,0,-2.7)),ray: -pose.back,role:.base,extent:bounds)!
        near(stand.axes.rotate(pose.back),V(0,-1,0),eps:0.0002)
        precondition(abs(stand.axes.move(pose.move(V(0,0,-2.7))).y)<0.0002)
        let up=V(0,1,0),east=V(1,0,0),north=V(0,0,-1)
        near(Placement(turns:V(90,0,0)).image(north),up)
        near(Placement(turns:V(0,90,0)).image(east),-up)
        near(Placement(turns:V(0,0,90)).image(east),north)
        let flight=SavedFlight(name:"Test",samples:[ScanAxes(),pose],lens:[1.1,1.3])
        let freshRoom=doc
        doc.flights=[flight]
        doc.scanAxes=pose
        doc.requestedVoxel=0.01
        doc.meshRecipe=MeshRecipe(steps:[MeshEdit(smooth:2,keep:65)])
        let edit=Placement(pivot:bounds.center,turns:V(0,0,-55),shift:V(0.7,-0.05,1.8),factor:1.75)
        near(edit.image(bounds.center),bounds.center+V(0.7,1.8,0.05))
        let placed=try doc.placed(edit,points:data)
        folders.append(placed.folder)
        let corrected=try placed.frame(1).header()
        let correctedScale=corrected.metricScale(placed.scaleFromSensor!)
        near(corrected.target!*correctedScale,edit.image(h.target!*scale))
        for i in [3,65,123,254] {
            near(corrected.point(at:i,z:1.35)!*correctedScale,edit.image(h.point(at:i,z:1.35)!*scale))
        }
        let measured=placed.measurements![0].marks
        near(measured[0],edit.image(sample))
        near(placed.target!,edit.image(doc.target!))
        near(placed.flights![0].samples[1].origin,edit.image(pose.origin))
        near(placed.scanAxes!.move(sample*edit.factor),edit.image(pose.move(sample)))
        precondition(placed.flights![0].lens==flight.lens)
        precondition(placed.meshRecipe==doc.meshRecipe)
        let section=placed.sections![0]
        precondition(abs(section.room!.floor-Double(edit.image(V(0,-1.45,0)).y))<0.0001)
        precondition(abs(section.width-0.175)<0.0001)
        let archive2=placed.folder.appendingPathComponent("moved.raumscan")
        try ProjectBackup.write(placed,to:archive2)
        let again=try ProjectBackup.readArchive(archive2)
        folders.append(again.folder)
        let result=try again.load()
        for i in stride(from:0,to:result.count,by:977) {near(result[i].p,edit.image(data[i].p))}
        let edited=try Placement(pivot:bounds.center,turns:V(15,35,27),shift:V(0,0,-0.5),factor:0.72)
            .aligned(data,center:true,ground:true)
        let tilted=try doc.placed(edited,points:data)
        folders.append(tilted.folder)
        near(V(tilted.extent.center.x,tilted.extent.low.y,tilted.extent.center.z),.zero)
        precondition(tilted.sections?.isEmpty==true && tilted.groundAligned==true)
        precondition(doc.sections?.count==1 && FileManager.default.fileExists(atPath:doc.folder.path))
        precondition(!Placement(turns:V(0,.nan,0)).valid && !Placement(factor:0).valid)
        print("Rotations, pivot, scale, translations, actual lowest point, sections, photo poses, custom flight, archive and originals OK")
        let automatic=freshRoom.aligningNewRoom(data)
        folders.append(automatic.folder)
        precondition(automatic.id != doc.id && automatic.name==doc.name && !manager.fileExists(atPath:doc.folder.path))
        _=try automatic.frame(1).header()
        print("Atelier rotated 28°, floor, selected wall, face down, camera poses, target, sections, measurement, backup, inverse and auto-save OK")
    }
}
