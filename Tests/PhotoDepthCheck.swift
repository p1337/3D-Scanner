import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

func testPhotoDepth() throws {
    let pose: [Float] = [0,0,-1,0,0,1,0,0,1,0,0,0,1,0.2,0.9,1]
    var h = FrameHeader(width:48,height:32,imageWidth:320,imageHeight:480,
        intrinsics:SIMD4<Float>(0.91,1.04,0.46,0.52),cameraToScan:pose,seconds:0,viaAR:true,
        hasImage:true,gray:false,masked:true,overlap:nil,target:nil,relativeScale:0.94)
    var samples = Data(count:h.payloadSize)
    func write(_ n:Int,_ z:Float,_ flags:UInt8) {
        samples.withUnsafeMutableBytes { raw in
            let target:UnsafeMutableRawBufferPointer = raw
            target.storeBytes(of:z.bitPattern.littleEndian,toByteOffset:n*8,as:UInt32.self)
            target[n*8+7] = flags
        }
    }
    for i in 0..<48*32 { write(i,1.24,2) }
    let shot = try PhotoDepth(header:h,raw:samples,projectScale:1.04)
    for i in 0..<48*32 {
        let uv = SIMD2<Float>(1-(Float(i/48)+0.5)/32,(Float(i%48)+0.5)/48)
        let hit = shot.hit(uv)!
        let actual = h.point(at:i,z:1.24)!*(Float(0.94)*1.04)
        precondition(hit.point==actual && hit.image==uv && hit.confidence==2)
        let back = shot.projection(hit.point)!
        precondition(abs(back.x-uv.x)<1e-5 && abs(back.y-uv.y)<1e-5)
        precondition(shot.projection(h.point(at:i,z:1.44)!*shot.scale)==nil)
    }
    let uv = SIMD2<Float>(0.5,0.5)
    let i = 16*48+24
    for z:Float in [0,0.19,7.4,1.8,.nan,.infinity] {
        write(i,z,2)
        let shot = try PhotoDepth(header:h,raw:samples,projectScale:1)
        precondition(shot.hit(uv)==nil)
    }
    write(i,1.24,129)
    let masked = try PhotoDepth(header:h,raw:samples,projectScale:1)
    precondition(masked.hit(uv)==nil && masked.hit(uv,masked:false) != nil)
    precondition(masked.hit(uv,masked:false,highConfidence:true)==nil)
    precondition(masked.hit(SIMD2<Float>(.nan,0))==nil && masked.hit(SIMD2<Float>(0,1.4))==nil)
    h.relativeScale = 0
    precondition((try? PhotoDepth(header:h,raw:samples,projectScale:1))==nil)
    print("Upright images, 1536 visible depth hits and backprojections, 1536 occlusions, invalid data and confidence filters OK")
}

func testPhotoIndex() throws {
    let f = FrameHeader(width:100,height:64,imageWidth:640,imageHeight:1000,
        intrinsics:SIMD4<Float>(1,1,0.5,0.5),cameraToScan:[1,0,0,0,0,1,0,0,0,0,1,0,0.2,0,0,1],
        seconds:1,viaAR:true,hasImage:true,gray:false,masked:false,overlap:nil,target:nil)
    var rgba = Data(count:f.payloadSize)
    rgba.withUnsafeMutableBytes { raw in
        let ptr:UnsafeMutableRawBufferPointer = raw
        for i in 0..<f.width*f.height {
            ptr.storeBytes(of:Float(1.5).bitPattern.littleEndian,toByteOffset:i*8,as:UInt32.self)
            ptr[i*8+7] = 2
        }
    }
    let frame = try PhotoDepth(header:f,raw:rgba,projectScale:1.04)
    let extent = Bounds(low:V(repeating:-2),high:V(repeating:2))
    var project = Project(name:"Test",extent:extent,crop:extent,count:10)
    var pixels = [UInt8](repeating:0,count:100*80)
    for y in 0..<100 {
        for x in 64..<80 {pixels[80*y+x]=244}
        for x in 3..<9 where (5..<18).contains(y) { pixels[80*y+x]=255 }
        for x in 16..<48 where (10..<70).contains(y) { pixels[80*y+x]=5 }
    }
    let map = pixels.withUnsafeBytes { InstanceMap($0.baseAddress!,width:64,height:100,pitch:80)! }
    let regions = map.regions(limit:4)
    precondition(regions.count==2 && regions[0].number==5 && regions[1].number==255)
    precondition(map.regions(limit:1).count==1 && map.label(SIMD2(0.5,0.3))==5)
    let box = regions[0].box
    let rect = ImageFinding.portrait(CGRect(x:0.25,y:0.30,width:0.5,height:0.60))!
    precondition(abs(rect.minY-box.minY)<1e-6 && box.height==0.6)
    var item = ImageFinding(kind:.subject,content:"Stuhl",box:box,confidence:0.71)
    item.locate(in:frame,project:project,region:map,instance:5)
    let p = item.mark!
    precondition(abs(p.z+1.56)<1e-5 && abs(p.x-0.052)<0.012)
    item.locate(in:frame,project:project,region:map,instance:255)
    precondition(item.mark==nil)
    project.crop.low.z = -1
    item.locate(in:frame,project:project)
    precondition(item.mark==nil)
    let text = ImageFinding(kind:.code,content:"SECRET-CODE",box:nil,confidence:1)
    let matches = [PhotoMatch(file:project.frame(1),findings:[item,item,text]),PhotoMatch(file:project.frame(2),findings:[item])]
    let terms = PhotoMatch.frequent(matches)
    precondition(terms.count==1 && terms[0].term=="Stuhl" && terms[0].count==2)
    precondition(matches[0].matches("secret") && !matches[1].matches("secret"))
    print("Image regions, stride, clipping, 3D location, instance labels, private text and code exclusion passed")
}
