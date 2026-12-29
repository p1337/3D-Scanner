import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// One image result. Rectangles refer to the displayed portrait image.
struct ImageFinding: Identifiable {
    enum Kind: String,CaseIterable {
        case scene = "Bild", subject = "Objekt", text = "Text", code = "Code"
        var symbol: String {
            switch self {
            case .scene: return "photo"
            case .subject: return "viewfinder"
            case .text: return "text.viewfinder"
            case .code: return "barcode.viewfinder"
            }
        }
        var mayTag: Bool { self == .scene || self == .subject }
    }
    let id = UUID()
    let kind: Kind
    let content: String
    let box: CGRect?
    let confidence: Float
    var mark: V?
    var onPhoto: SIMD2<Float>?

    static func portrait(_ bottomLeft: CGRect) -> CGRect? {
        let rect = CGRect(x:bottomLeft.minX,y:1-bottomLeft.maxY,width:bottomLeft.width,height:bottomLeft.height)
        let clipped = rect.intersection(CGRect(x:0,y:0,width:1,height:1))
        guard clipped.width>0, clipped.height>0, clipped.minX.isFinite,clipped.minY.isFinite else {return nil}
        return clipped
    }

    /// Use a real, visible depth sample near the center of the detection.
    /// No depth is inferred from 2D classification or from neighboring photos.
    mutating func locate(in photo: PhotoDepth,project: Project,region: InstanceMap? = nil,instance: UInt8? = nil) {
        mark = nil
        onPhoto = nil
        guard let box else {return}
        let center = SIMD2<Float>(Float(box.midX),Float(box.midY))
        let step = SIMD2<Float>(Float(box.width),Float(box.height))*0.13
        var hits = [(PhotoDepth.Hit,Float)]()
        for dy in -2...2 {
            for dx in -2...2 {
                let p = center+SIMD2<Float>(Float(dx),Float(dy))*step
                if let region,let instance,region.label(p) != instance {continue}
                guard let hit = photo.hit(p,masked:project.useFrameMasks ?? true,highConfidence:project.highConfidenceOnly==true),
                      project.crop.contains(hit.point),box.contains(CGPoint(x:Double(hit.image.x),y:Double(hit.image.y))) else { continue }
                if let region,let instance,region.label(hit.image) != instance { continue }
                if !hits.contains(where:{ $0.0.image==hit.image }) {hits.append((hit,Float(dx*dx+dy*dy)))}
            }
        }
        guard hits.count>=3 else {return}
        let depths = hits.map{$0.0.depth}.sorted()
        let z = depths[depths.count/2]
        let support = hits.filter { abs($0.0.depth-z)<=max(0.035*photo.scale,z*0.05) }
        guard support.count>=max(3,(hits.count+1)/2) else {return}
        let selected = support.min(by:{$0.1<$1.1})?.0
        mark = selected?.point
        onPhoto = selected?.image
    }
}

struct InstanceMap {
    struct Region {
        let number: UInt8
        let box: CGRect
        let area: Int
    }
    let width,height: Int
    let pixels: [UInt8]
    init?(_ data: UnsafeRawPointer,width: Int,height: Int,pitch: Int) {
        guard width>0,height>0,width<=8192,height<=8192,width*height<=16_777_216,pitch>=width,pitch<=65536 else {return nil}
        self.width = width
        self.height = height
        var pixels = [UInt8](repeating:0,count:width*height)
        pixels.withUnsafeMutableBytes { raw in
            for y in 0..<height {
                raw.baseAddress!.advanced(by:y*width).copyMemory(from:data.advanced(by:y*pitch),byteCount:width)
            }
        }
        self.pixels = pixels
    }
    func label(_ uv: SIMD2<Float>)->UInt8 {
        guard uv.x>=0,uv.x<1,uv.y>=0,uv.y<1 else {return 0}
        return pixels[min(height-1,Int(uv.y*Float(height)))*width+min(width-1,Int(uv.x*Float(width)))]
    }
    func regions(limit: Int) -> [Region] {
        var low = [SIMD2<Int>](repeating:SIMD2(width,height),count:256)
        var high = [SIMD2<Int>](repeating:.zero,count:256)
        var count = [Int](repeating:0,count:256)
        for y in 0..<height {
            for x in 0..<width {
                let k = Int(pixels[y*width+x])
                guard k>0 else { continue }
                low[k].x = min(low[k].x,x)
                low[k].y = min(low[k].y,y)
                high[k].x = max(high[k].x,x+1)
                high[k].y = max(high[k].y,y+1)
                count[k]+=1
            }
        }
        let total = width*height
        var output = [Region]()
        for k in 1...255 where count[k]>=max(32,total/250) && count[k]<total*97/100 {
            let size = high[k] &- low[k]
            let box = CGRect(x:Double(low[k].x)/Double(width),y:Double(low[k].y)/Double(height),
                             width:Double(size.x)/Double(width),height:Double(size.y)/Double(height))
            output.append(Region(number:UInt8(k),box:box,area:count[k]))
        }
        return Array(output.sorted(by:{$0.area != $1.area ? $0.area>$1.area:$0.number<$1.number}).prefix(max(0,limit)))
    }
}

struct PhotoMatch: Identifiable {
    let file: FrameItem
    let findings: [ImageFinding]
    var id: Int { file.id }
    func matches(_ text: String) -> Bool {
        text.isEmpty || file.name.contains(text) || findings.contains {$0.content.localizedCaseInsensitiveContains(text)}
    }
    static func frequent(_ photos: [Self]) -> [(term:String,count:Int)] {
        var counts = [String:Int]()
        for photo in photos {
            let tags = Set(photo.findings.filter{$0.kind.mayTag}.map(\.content))
            for term in tags where !term.isEmpty { counts[term,default:0] += 1 }
        }
        return counts.map { (term:$0.key,count:$0.value) }.sorted { a,b in
            if a.count != b.count {return a.count>b.count}
            return a.term.localizedStandardCompare(b.term) == .orderedAscending
        }
    }
}
