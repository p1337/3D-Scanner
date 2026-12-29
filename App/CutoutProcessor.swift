import UIKit
import Vision

struct CutoutResult {
    let volume:SubjectVolume
    let points:[Point]
    let bounds:Bounds
    let overlay:UIImage?
    let id=UUID()
}

enum CutoutProcessor {
    private static func labels(_ item:FrameItem,_ h:FrameHeader) -> InstanceMap? {
        guard h.hasImage,!h.gray,
              let cg=PhotoTools.thumbnail(item.image(h.suffix),max:1152)?.cgImage,
              let request=try? VisionProcessor.perform(cg,make:{VNGenerateForegroundInstanceMaskRequest()}),
              let pixels=request.results?.first?.instanceMask else {return nil}
        return VisionProcessor.map(pixels)
    }

    /// The display follows the portrait JPEG/PNG. Keep the saved sensor grid
    /// exactly as it is and rotate only this small, temporary selection layer.
    static func layer(_ view:SubjectView) -> UIImage? {
        let w=view.height,h=view.width
        var rgba=Data(count:4*w*h)
        rgba.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer) in
            for i in view.mask.indices where view.mask[i]>0 {
                let j=4*((i%h)*w+(w-1-i/h))
                bytes[j]=36
                bytes[j+1]=239
                bytes[j+2]=185
                bytes[j+3]=255
            }
        }
        guard let provider=CGDataProvider(data:rgba as CFData),
              let image=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:4*w,
                                space:CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)
        else {return nil}
        return UIImage(cgImage:image)
    }

    static func calculate(project:Project,points:[Point],source:FrameItem,touch:SIMD2<Float>,
                          settings:CutoutSettings,progress:(Double)->Void) throws -> CutoutResult {
        func read(_ item:FrameItem) throws -> (PhotoDepth,Data,InstanceMap?) {
            try autoreleasepool {
                let header=try item.header()
                let data=try project.fittingPixels(item,header)
                let photo=try PhotoDepth(header:header,raw:data,projectScale:project.scaleFromSensor ?? 1)
                let map=settings.vision ? labels(item,header):nil
                return (photo,data,map)
            }
        }
        try Task.checkCancellation()
        let (photo,pixels,map)=try read(source)
        let first=try SubjectView(photo:photo,pixels:pixels,touch:touch,labels:map,radius:settings.radius)
        guard project.crop.contains(first.seed) else {throw SubjectError.empty}
        var views=[first]
        progress(0.13)
        if first.usedVision {
            var landmarks=first.samples
            let candidates=try project.selectedFrames(limit:12,colorsOnly:true)
                .filter{$0.id != source.id}.sorted{abs($0.id-source.id)<abs($1.id-source.id)}
            for (index,file) in candidates.enumerated() {
                try Task.checkCancellation()
                if views.count==8 {break}
                defer {progress(0.13+0.62*Double(index+1)/Double(candidates.count))}
                let (other,raw,labels)=try read(file)
                guard let labels,
                      let xy=SubjectView.correspondence(landmarks,photo:other,labels:labels),
                      let next=try? SubjectView(photo:other,pixels:raw,touch:xy,labels:labels,
                                                radius:settings.radius,anchor:first.seed),
                      next.usedVision else {continue}
                views.append(next)
                landmarks+=next.samples
            }
        }
        try Task.checkCancellation()
        progress(0.78)
        let volume=SubjectVolume(views:views,settings:settings,crop:project.crop,
                                 margin:max(0.008,min(0.05,(project.voxelSize ?? 0.01)*1.3)))
        let selected=try volume.select(points)
        var bounds=Bounds()
        for p in selected {bounds.add(p.p)}
        progress(1)
        return CutoutResult(volume:volume,points:selected,bounds:bounds,overlay:layer(first))
    }
}
