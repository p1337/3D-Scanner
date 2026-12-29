import Foundation

/// A co-registered upright raster with integer pixel centres, like OpenCV.
/// Keep the sensor z in millimetres. Per-frame scale converts it into metres
/// of the calibrated project even when separate surveys have been merged.
struct MetricFrame:Encodable {
    let source_index:Int
    let time_seconds:Double
    let color,depth,confidence:String
    let has_color:Bool
    let width,height:Int
    let fx,fy,cx,cy:Float
    let depth_scale:Double
    let world_from_camera:[[Float]]
    let valid_pixels:Int

    init(_ item:FrameItem,_ h:FrameHeader,scale:Float,count:Int) {
        source_index=item.id
        time_seconds=h.seconds
        color="color/"+item.name+".png"
        depth="depth/"+item.name+".png"
        confidence="confidence/"+item.name+".png"
        has_color=h.hasImage && !h.gray
        width=h.height
        height=h.width
        let k=h.intrinsics,m=h.cameraToScan
        fx=k.y*Float(width)
        fy=k.x*Float(height)
        cx=(1-k.w)*Float(width)-0.5
        cy=k.z*Float(height)-0.5
        depth_scale=1000/Double(scale)
        // Camera x right, y down, z forward. Project X, -Z, Y (Z-up).
        world_from_camera=[
            [m[4],m[0],-m[8],m[12]*scale],
            [-m[6],-m[2],m[10],-m[14]*scale],
            [m[5],m[1],-m[9],m[13]*scale],
            [0,0,0,1]]
        valid_pixels=count
    }
}

struct DepthBundle:Encodable {
    let format="RaumScan-RGBD-1"
    let world="right-handed, Z up, metres, project origin"
    var scan_start_metres:[Float]?
    var ground_at_z_zero:Bool?
    let camera="OpenCV, x right, y down, z forward, integer pixel centers"
    let depth_unit="sensor millimetres, 0 invalid, divide by depth_scale for project metres"
    let confidence_values=["invalid","medium","high","unavailable","low"]
    var frames=[MetricFrame]()
}

struct DepthRaster {
    let width:Int,height:Int
    let colors:[UInt8]
    let millimetres:[UInt16]
    let confidence:[UInt8]
    let valid:Int

    init(_ h:FrameHeader,_ raw:Data,scale:Float=1,crop:Bounds?=nil,honorMask:Bool=true) throws {
        try h.validate()
        guard raw.count==h.payloadSize,(0.01...100).contains(scale) else {throw RecordIssue.corrupt}
        let w=h.height,l=h.width,n=w*l
        var distance=[UInt16](repeating:0,count:n)
        var quality=[UInt8](repeating:0,count:n)
        var rgb=[UInt8](repeating:0,count:n*3)
        var count=0
        try raw.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in
            for i in 0..<n {
                if i%16384==0 {try Task.checkCancellation()}
                let k=i*8
                let flag=bytes[k+7]
                guard flag&3 != 0,!honorMask || flag&128==0 else {continue}
                let z=Float(bitPattern:UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:k,as:UInt32.self)))
                guard let p=h.point(at:i,z:z),crop?.contains(p*scale) != false else {continue}
                let j=(i%l)*w+(w-1-i/l)
                distance[j]=UInt16((z*1000).rounded()).littleEndian
                quality[j]=(flag&7)==5 ? 4:flag&3
                rgb[3*j]=bytes[k+4]
                rgb[3*j+1]=bytes[k+5]
                rgb[3*j+2]=bytes[k+6]
                count+=1
            }
        }
        width=w
        height=l
        colors=rgb
        millimetres=distance
        confidence=quality
        valid=count
    }

    /// The screen view uses oblique lighting and contrast on valid surfaces.
    /// The three PNG planes remain independent of this display mapping.
    func shaded() -> Data {
        var result=Data(count:width*height)
        let z=millimetres
        result.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer) in
            for i in z.indices where z[i]>0 {
                let d=Int(UInt16(littleEndian:z[i]))
                func slope(_ a:Int,_ b:Int) -> Float {
                    let u=Int(UInt16(littleEndian:z[a])),v=Int(UInt16(littleEndian:z[b]))
                    guard u>0,v>0,max(abs(u-d),abs(v-d))<max(15,d/32) else {return 0}
                    return max(-1,min(1,Float(v-u)*Float(width)/(2*Float(d))))
                }
                let sx=i%width>0 && i%width<width-1 ? slope(i-1,i+1):0
                let sy=i>=width && i<z.count-width ? slope(i-width,i+width):0
                let tone=Float(275)-104.5*log1p(Float(d)*0.0016)
                bytes[i]=UInt8(min(255,max(38,tone+sx*29+sy*46)))
            }
        }
        return result
    }

    func append(to zip:UnsafeMutableRawPointer,frame:MetricFrame) throws {
        func plane<T>(_ bytes:[T],_ path:String,_ bpp:Int32) throws {
            let ok=bytes.withUnsafeBytes {
                rsAddPNG(zip,path,$0.baseAddress,Int32($0.count),Int32(width),Int32(height),bpp)
            }
            guard ok==1 else {throw CocoaError(.fileWriteUnknown)}
        }
        try plane(millimetres,frame.depth,2)
        try plane(colors,frame.color,3)
        try plane(confidence,frame.confidence,1)
    }
}

extension Project {
    /// Stream one aligned triplet per selected view. Never include a source
    /// JPEG, location, project name, or RGB from an invalid/cropped pixel.
    func exportRGBD(to url:URL,skipping skip:Set<Int>,progress:(Double)->Void) throws {
        let items=try frames().filter{!skip.contains($0.id)}
        guard !items.isEmpty else {throw RecordIssue.missing}
        guard let zip=rsBeginZip(url.path) else {throw CocoaError(.fileWriteUnknown)}
        var complete=false
        defer {
            rsFreeZip(zip)
            if !complete {try? FileManager.default.removeItem(at:url)}
        }
        var bundle=DepthBundle()
        if let axes=scanAxes {
            bundle.scan_start_metres=[axes.origin.x,-axes.origin.z,axes.origin.y]
            bundle.ground_at_z_zero=groundAligned
        }
        // The same calibration can be composed in a different order when
        // merging surveys. Accommodate round-off only at the original bounds.
        // Explicit user cuts remain strict on each modified face.
        var box=crop
        for axis in 0..<3 {
            if box.low[axis]==extent.low[axis] {box.low[axis]-=max(0.000001,3*extent.low[axis].ulp)}
            if box.high[axis]==extent.high[axis] {box.high[axis]+=max(0.000001,3*extent.high[axis].ulp)}
        }
        var total=0
        for (i,item) in items.enumerated() {
            try Task.checkCancellation()
            let h=try item.header()
            let data=try fittingPixels(item,h)
            let scale=h.metricScale(scaleFromSensor ?? 1)
            let raster=try DepthRaster(h,data,scale:scale,crop:box)
            let frame=MetricFrame(item,h,scale:scale,count:raster.valid)
            try raster.append(to:zip,frame:frame)
            bundle.frames.append(frame)
            total+=raster.valid
            progress(Double(i+1)/Double(items.count))
        }
        guard total>0 else {throw ScanError.empty}
        try Task.checkCancellation()
        func add(_ name:String,_ data:Data) throws {
            let ok=data.withUnsafeBytes {rsAddBytes(zip,name,$0.baseAddress,Int32($0.count))}
            guard ok==1 else {throw CocoaError(.fileWriteUnknown)}
        }
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.withoutEscapingSlashes,.sortedKeys,.prettyPrinted]
        try add("cameras.json",encoder.encode(bundle))
        let notes="""
        RaumScan · RGB-D-Paket für Open3D und OpenCV

        Pro Bild gibt es drei gleich große PNGs in Hochformat-Ausrichtung.
        depth enthält 16-Bit-Tiefe entlang der optischen Achse in Sensormillimetern.
        0 steht für ungültige oder ausgeblendete Messungen. Die Farben dieser Pixel sind schwarz.
        color enthält die zugeordneten RGB-Werte am Tiefenraster. Bei has_color=false sind es Graustufen.
        confidence enthält pro Pixel einen Code. 0 ungültig, 1 mittel, 2 hoch, 3 ohne Konfidenzangabe, 4 niedrig.
        Das Paket enthält keine Originalfotos oder GPS-Felder. Sichtbare Personen können erkennbar sein.

        In cameras.json gehört jede Matrix zu genau einem Bild. Pixelzentren u,v beginnen bei 0.
        Mit Z = depth[v,u] / depth_scale erhältst du die kalibrierte Z-Tiefe in Metern.
        X = (u-cx) * Z / fx und Y = (v-cy) * Z / fy.
        world_from_camera @ [X,Y,Z,1] liefert Projektkoordinaten wie im E57 mit Z nach oben.
        In Open3D sind depth_scale und ein ausreichend großes depth_trunc pro Aufnahme zu setzen.
        Erzeuge zuerst eine Punktwolke im Kamerasystem und transformiere sie mit world_from_camera.
        Der Projektursprung bleibt erhalten. Der Zuschnitt und aktive Bildmasken werden angewendet.
        Manuelle Radierungen der 3D-Punktwolke wirken sich nicht auf die ursprünglichen Bilder aus.
        """
        try add("README.txt",Data(notes.utf8))
        guard rsFinishZip(zip)==1 else {throw CocoaError(.fileWriteUnknown)}
        complete=true
    }
}
