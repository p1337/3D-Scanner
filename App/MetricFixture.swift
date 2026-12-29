#if targetEnvironment(simulator) && DEBUG
import UIKit

extension Fixture {
    /// One intentionally black camera image paired with genuine synthetic
    /// depth measurements. Unlike the app's normal demo, it is only present
    /// in a manually launched simulator QA process.
    static func metric(_ source:Project) throws -> Project {
        let first=source.frame(1)
        let h=try first.header()
        let frame=FrameHeader(width:h.width,height:h.height,imageWidth:h.imageWidth,imageHeight:h.imageHeight,
                              intrinsics:h.intrinsics,cameraToScan:h.cameraToScan,seconds:0,viaAR:true,
                              hasImage:true,gray:true,masked:false,overlap:nil,target:h.target)
        let size=CGSize(width:h.imageWidth,height:h.imageHeight)
        let format=UIGraphicsImageRendererFormat()
        format.scale=1
        format.opaque=true
        let image=UIGraphicsImageRenderer(size:size,format:format).jpegData(withCompressionQuality:0.95) { draw in
            UIColor.black.setFill()
            draw.fill(CGRect(origin:.zero,size:size))
        }
        let raw=try FrameItem.checkedData(first.raw,max:h.payloadSize)
        let raster=try DepthRaster(h,raw)
        let shade=raster.shaded()
        var bytes=raw
        var cloud=[Point]()
        var bounds=Bounds()
        bytes.withUnsafeMutableBytes { (data:UnsafeMutableRawBufferPointer) in
            for i in 0..<(h.width*h.height) {
                let j=(i%h.width)*h.height+h.height-1-i/h.width
                let color=shade[j]
                for c in 4...6 {data[8*i+c]=color}
                let z=data.loadUnaligned(fromByteOffset:i*8,as:Float.self)
                if color>0,let p=frame.point(at:i,z:z) {
                    bounds.add(p)
                    cloud.append(Point(p:p,rgb:SIMD3<UInt8>(repeating:color)))
                }
            }
        }
        guard cloud.count>1000 else {throw RecordIssue.corrupt}
        let dark=Project(name:"Licht aus · Übungsbild",extent:bounds,crop:bounds,count:cloud.count,
                         voxelSize:0.0035,frameCount:1,labels:["Simulation"])
        try dark.save(cloud)
        try dark.frame(1).save(header:frame,pixels:bytes,image:image)
        return dark
    }

    static func checkMetric(_ source:Project,_ test:Project) throws -> String {
        let item=test.frame(1)
        guard let automatic=PhotoTools.calibrated(item,look:.automatic,max:160)?.cgImage,
              let original=PhotoTools.calibrated(item,look:.original,max:160)?.cgImage else {throw RecordIssue.corrupt}
        func center(_ image:CGImage) -> Int {
            let w=image.width,h=image.height
            var data=[UInt8](repeating:0,count:w*h)
            return data.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer) in
                guard let ctx=CGContext(data:bytes.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,
                                        space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else {return -1}
                ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
                return Int(bytes[(h/2)*w+w/2])
            }
        }
        let current=center(automatic),black=center(original)
        guard current>100,black>=0,black<4 else {throw RecordIssue.corrupt}
        let depth=try PhotoDepth(item,projectScale:1)
        guard let hit=depth.hit(SIMD2(0.5,0.5)),abs(hit.depth-0.401148)<0.00001 else {throw RecordIssue.corrupt}
        let dir=Project.root.appendingPathComponent("export")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        try source.exportRGBD(to:dir.appendingPathComponent("Orbit-RGBD.zip"),skipping:[]){_ in}
        try test.exportRGBD(to:dir.appendingPathComponent("Dunkel-RGBD.zip"),skipping:[]){_ in}
        try ProjectBackup.write(test,to:dir.appendingPathComponent("Licht-aus.raumscan"))
        return "Black JPEG \(black), metric depth preview \(current) at \(hit.depth) m · \(test.count) points · 29 aligned 16-bit PNG triplets"
    }
}
#endif
