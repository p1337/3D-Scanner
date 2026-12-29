import UIKit
import CoreVideo
import simd

/// Sensor buffers are landscape, with the top edge of the iPhone on the
/// right. Use the same orientation and aspect fill for masks and depth photos.
enum ScanDisplay {
    static func image(_ bytes:Data,width:Int,height:Int) -> UIImage? {
        guard bytes.count==width*height*4,let provider=CGDataProvider(data:bytes as CFData),
              let space=CGColorSpace(name:CGColorSpace.sRGB),
              let cg=CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,
                   bytesPerRow:4*width,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),
                   provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
        else {return nil}
        return UIImage(cgImage:cg,scale:1,orientation:.right)
    }

    static func excluded(_ depth:DepthSnapshot,range:Float,minimum:Int) -> UIImage? {
        let w=depth.width,h=depth.height
        var alpha=[UInt8](repeating:0,count:w*h)
        let valid=rsRangePreview(depth.value,range,Int32(minimum),&alpha,Int32(w*h))
        guard valid>=0 && valid<w*h else {return nil}
        var bytes=Data(count:4*w*h)
        bytes.withUnsafeMutableBytes { (out:UnsafeMutableRawBufferPointer) in
            for i in alpha.indices {out[4*i+3]=alpha[i]}
        }
        return image(bytes,width:w,height:h)
    }
}

extension Float {
    var scanDistance:String {
        String(format:"%.1f m",self).replacingOccurrences(of:".",with:",")
    }
}
