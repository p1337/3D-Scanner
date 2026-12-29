import Foundation

func testChoice(_ folder: URL) throws {
    let width = 300,height = 220,row = width+16
    let flat = [UInt8](repeating:125,count:row*height)
    var chess = flat
    for y in 0..<height {
        for x in 0..<width { chess[y*row+x] = (x/9+y/7)%2==0 ? 50:227 }
    }
    let blank = DetailProbe.score(flat,width:width,height:height,stride:row)!
    let sharp = DetailProbe.score(chess,width:width,height:height,stride:row)!
    precondition(sharp-blank>0.3)
    precondition(DetailProbe.score(flat,width:width,height:height,stride:width-1)==nil)
    let project = Project(name:"Choices",extent:Bounds(low:.zero,high:.one),crop:Bounds(low:.zero,high:.one),
                          count:1,voxelSize:0.01,frameCount:240)
    let red = [Point(p:V(0.1,0.2,0.3),rgb:SIMD3<UInt8>(255,0,0))]
    defer { try? FileManager.default.removeItem(at:project.folder) }
    try project.save(red)
    for i in 1...240 {
        let color = i%3==0 || i==10 || i==11
        let header = FrameHeader(width:8,height:8,imageWidth:240,imageHeight:320,
            intrinsics:SIMD4(1,1.3,0.5,0.5),cameraToScan:[1,0,0,0,0,1,0,0,0,0,1,0,Float(i)/100,0,0,1],
            seconds:Double(i),viaAR:true,hasImage:color,gray:!color,masked:false,overlap:nil,target:nil,
            manual:i==10 || i==11 || i==240,detailScore:i%2==0 ? sharp:blank,depthFraction:0.8)
        try project.frame(i).save(header:header,pixels:Data(count:512),image:Data([1]))
    }
    let rows = try project.frameChoices(project.frames())
    let reduced = FrameChoice.distinct(rows.filter(\.color),threshold:0.0601)
    let used = reduced.map { $0.item.id }
    precondition(used.contains(10) && used.contains(11) && used.contains(240))
    precondition((25...44).contains(reduced.count))
    let colors = try project.selectedFrames(limit:64,colorsOnly:true)
    precondition(colors.count==64 && colors.allSatisfy{ $0.id%3==0 || $0.id==10 || $0.id==11 })
    for limit in 0...250 {
        let result = FrameChoice.limited(rows,limit:limit).map(\.id)
        precondition(Set(result).count==min(limit,240) && result==result.sorted())
        if limit>=3 { precondition(Set([10,11,240]).isSubset(of:result)) }
    }
    print("Photo selection, padded luma, 251 fitting budgets, manual priority, camera coverage and RGB eligibility passed")
}
