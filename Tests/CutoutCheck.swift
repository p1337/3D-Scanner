import Foundation

func testCutout(_ root:URL) throws {
    let w=64,h=48
    let frame=FrameHeader(width:w,height:h,imageWidth:h,imageHeight:w,
                       intrinsics:SIMD4<Float>(1,4.0/3,0.5,0.5),
                       cameraToScan:[0,-1,0,0,1,0,0,0,0,0,1,0,0.1,0,0,1],
                       seconds:0,viaAR:true,hasImage:true,gray:false,masked:false,overlap:nil,target:nil)
    let scale:Float=1.04
    var raw=Data(count:frame.payloadSize)
    var points=[Point](),bounds=Bounds()
    var labels=[UInt8](repeating:0,count:w*h)
    raw.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer) in
        for i in 0..<(w*h) {
            let x=i%w,y=i/w
            let object=x>=16 && x<48 && y>=12 && y<36
            let z:Float=object ? 1:1.75
            bytes.storeBytes(of:z,toByteOffset:i*8,as:Float.self)
            bytes[i*8+4]=object ? 240:10
            bytes[i*8+7]=2
            let p=frame.point(at:i,z:z)!*scale
            points.append(Point(p:p,rgb:SIMD3<UInt8>(bytes[i*8+4],0,0)))
            bounds.add(p)
            // Two adjacent foreground instances with identical metric depth.
            if object {labels[x*h+h-y-1]=x<32 ? 3:6}
        }
    }
    let photo=try PhotoDepth(header:frame,raw:raw,projectScale:scale)
    let seed=SubjectView.uv(20*w+21,w,h)
    let map=labels.withUnsafeBytes {InstanceMap($0.baseAddress!,width:h,height:w,pitch:h)!}
    let depth=try SubjectView(photo:photo,pixels:raw,touch:seed,labels:nil,radius:1)
    let obj=try SubjectView(photo:photo,pixels:raw,touch:seed,labels:map,radius:1)
    precondition(depth.mask.reduce(0){$0+Int($1)}==768 && !depth.usedVision)
    precondition(obj.mask.reduce(0){$0+Int($1)}==384 && obj.usedVision)
    precondition(depth.classify(depth.seed,thickness:0.2,margin:0.01) == .surface)
    let p=frame.point(at:20*w+21,z:1.15)!*scale
    precondition(depth.classify(p,thickness:0.2,margin:0.01) == .behind)
    precondition(depth.classify(p,thickness:0.1,margin:0.01) == .unknown)
    let detour=frame.point(at:20*w+40,z:1)!*scale
    precondition(obj.classify(detour,thickness:0.2,margin:0.01) == .other)
    let reidentified=labels.map{UInt8($0==3 ? 9:0)}
    let second=reidentified.withUnsafeBytes {InstanceMap($0.baseAddress!,width:h,height:w,pitch:h)!}
    let xy=SubjectView.correspondence(obj.samples,photo:photo,labels:second)
    precondition(xy != nil && second.label(xy!)==9)
    precondition(SubjectView.correspondence(depth.samples,photo:photo,labels:second)==nil)
    precondition(SubjectView.correspondence([V.zero],photo:photo,labels:map)==nil)
    precondition((try? SubjectView(photo:photo,pixels:raw,touch:SIMD2(-0.2,0),labels:nil,radius:1))==nil)
    let settings=CutoutSettings(radius:1,thickness:0.2,vision:true)
    let cut=SubjectVolume(views:[obj],settings:settings,crop:bounds,margin:0.01)
    let selected=try cut.select(points)
    precondition(selected.count==384 && selected.allSatisfy{$0.rgb.x==240})
    let doc=Project(name:"Isolierung",extent:bounds,crop:bounds,count:points.count,
                    voxelSize:0.01,frameCount:1,scaleFromSensor:scale)
    let fs=FileManager.default
    defer {try? fs.removeItem(at:doc.folder)}
    try doc.save(points)
    try doc.frame(1).save(header:frame,pixels:raw,image:Data("demo".utf8))
    let copy=try cut.save(selected,project:doc){_ in}
    defer {try? fs.removeItem(at:copy.folder)}
    let original=try Data(contentsOf:doc.frame(1).raw)
    precondition(copy.id != doc.id && copy.count==384 && original==raw)
    let filtered=try Data(contentsOf:copy.frame(1).raw)
    for i in 0..<(w*h) {
        precondition(filtered[i*8+7]==(obj.mask[i]==1 ? 2:130))
    }
    let location=root.appendingPathComponent("Cutout.raumscan")
    try ProjectBackup.write(copy,to:location)
    let restored=try ProjectBackup.readArchive(location)
    defer {try? fs.removeItem(at:restored.folder)}
    let next=try restored.rebuild(RebuildSettings()){_ in}
    defer {try? fs.removeItem(at:next.folder)}
    precondition(next.count==384)
    print("Depth and image cutout, shared landmarks across instance changes, metric thickness and 384/384 masked RGB-D rays after restore + recomputation OK")
}
