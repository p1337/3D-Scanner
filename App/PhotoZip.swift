import Foundation

/// Portrait camera transformed from native AR camera axes to a Z-up world.
private struct PosedImage: Encodable {
    let file_path: String
    let w,h: Int
    let fl_x,fl_y,cx,cy: Float
    let transform_matrix: [[Float]]

    init(header: FrameHeader, path: String,scale: Float) {
        file_path = "./"+path
        w = header.imageWidth
        h = header.imageHeight
        let k = header.intrinsics
        fl_x = k.y*Float(w)
        fl_y = k.x*Float(h)
        cx = (1-k.w)*Float(w)
        cy = k.z*Float(h)
        let m = header.cameraToScan
        transform_matrix = [
            [m[4], -m[0],m[8],m[12]*scale],
            [-m[6],m[2],-m[10],-m[14]*scale],
            [m[5],-m[1],m[9],m[13]*scale],
            [0,0,0,1]
        ]
    }
}
private struct PoseBundle: Encodable {
    let camera_model = "OPENCV"
    let k1 = 0, k2 = 0, p1 = 0, p2 = 0
    var frames = [PosedImage]()
}
struct ImageBundle: Encodable {
    let version = 1
    let scaleFromSensor: Float
    let radius: Float?
    let target: V?
    let crop: Bounds
    let units = "m"
    var scanAxes:ScanAxes?
    var groundAligned:Bool?
}

extension Project {
    /// Does not include GPS or the project name. Image contents are unredacted.
    func exportImages(to url: URL,withDepth: Bool,skipping skip: Set<Int> = [],progress: (Double) -> Void) throws {
        let all = try frames().filter { !skip.contains($0.id) }
        guard !all.isEmpty else { throw RecordIssue.missing }
        guard let zip = rsBeginZip(url.path) else { throw CocoaError(.fileWriteUnknown) }
        var complete = false
        defer {
            rsFreeZip(zip)
            if !complete { try? FileManager.default.removeItem(at:url) }
        }
        func add(_ name: String,_ bytes: Data) throws {
            let ok = bytes.withUnsafeBytes { rsAddBytes(zip,name,$0.baseAddress,Int32($0.count)) }
            guard ok == 1 else { throw CocoaError(.fileWriteUnknown) }
        }
        let scale = scaleFromSensor ?? 1
        var poses = PoseBundle()
        for (i,item) in all.enumerated() {
            try Task.checkCancellation()
            let header = try item.header()
            let image = item.image(header.suffix)
            let path = "images/"+image.lastPathComponent
            guard rsAddFile(zip,path,image.path,0) == 1 else { throw CocoaError(.fileWriteUnknown) }
            if withDepth {
                let rawSize = try item.raw.resourceValues(forKeys:[.fileSizeKey]).fileSize
                guard rawSize == header.payloadSize else { throw RecordIssue.corrupt }
                guard rsAddFile(zip,"depth/"+item.name+".rgbd",item.raw.path,1)==1,
                      rsAddFile(zip,"poses/"+item.name+".json",item.metadata.path,1)==1 else { throw CocoaError(.fileWriteUnknown) }
                if header.hasImage && !header.gray {
                    poses.frames.append(PosedImage(header:header,path:path,scale:header.metricScale(scale)))
                }
            }
            progress(Double(i+1)/Double(all.count))
        }
        if withDepth {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
            if !poses.frames.isEmpty { try add("transforms.json",encoder.encode(poses)) }
            try add("scan.json",encoder.encode(ImageBundle(scaleFromSensor:scale,radius:radius,target:target,crop:crop,scanAxes:scanAxes,groundAligned:groundAligned)))
            let info = """
            RaumScan RGB-D v1
            images/ enthält unbeschnittene, im Uhrzeigersinn um 90° gedrehte Aufnahmen.
            JPG = Kamera, PNG = Tiefenvorschau. Die Bilder können Personen enthalten.
            transforms.json enthält bei Farbaufnahmen Kameras im Nerfstudio-Format
            mit Z nach oben, OpenGL-Kamera und skalierten Translationen in Metern.
            Die Kamerapositionen enthalten die angewandten Lagekorrekturen. Die Metadaten enthalten kein GPS.

            poses/*.json und depth/*.rgbd verwenden die native Sensorlage ohne Drehung.
            Pro Pixel 8 Byte zeilenweise ab links oben, Little Endian.
            Float32 z = optische Tiefe in Metern, UInt8 R G B, UInt8 flags.
            flags & 7 ergibt 0 ungültig, 1 mittel, 2 hoch, 3 ohne Vertrauenswert, 5 niedrig.
            flags & 128 kennzeichnet Pixel außerhalb der optionalen Objektmaske.
            Nur gültige Tiefen im gewählten Messbereich sind enthalten.
            k = intrinsics, u = (x+0.5)/width, v = (y+0.5)/height.
            P = ((u-k[2])*z/k[0], (k[3]-v)*z/k[1], -z, 1).
            Relative Skalierung je Bild aus relativeScale, Standardwert 1.
            Scanpunkt = (cameraToScan * P).xyz * scan.scaleFromSensor * relativeScale.
            Die 4×4-Matrix steht spaltenweise. Y ist oben, -Z ist vorne.
            Für Revit und E57 (X,-Z,Y) verwenden. Bei groundAligned liegt der Boden auf Z = 0.
            scanAxes beschreibt den ursprünglichen Scanstart im ausgerichteten Projekt.
            right, up und back sind die drei Spalten der Rotation. origin ist die Translation in Metern.
            Die Posen sind bereits transformiert, scanAxes nicht ein zweites Mal anwenden.
            """
            try add("README.txt",Data(info.utf8))
        }
        guard rsFinishZip(zip) == 1 else { throw CocoaError(.fileWriteUnknown) }
        complete = true
    }
}
