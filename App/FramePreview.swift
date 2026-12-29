import SwiftUI

enum FrameAppearance:String,CaseIterable {
    case automatic="Auto",original="Original",depth="Tiefe"

    func showsDepth(_ header:FrameHeader) -> Bool {
        self == .depth || (self == .automatic && (header.gray || !header.hasImage))
    }
}

struct FramePicker:View {
    @Binding var look:FrameAppearance
    var body:some View {
        Picker("Bildquelle",selection:$look) {
            ForEach(FrameAppearance.allCases,id:\.self) { value in Text(value.rawValue).tag(value) }
        }.pickerStyle(.segmented)
    }
}

extension PhotoTools {
    /// An AR frame can contain a perfectly valid depth map and a completely
    /// black JPEG. Use the paired depth for display, keep the JPEG untouched.
    static func calibrated(_ file:FrameItem,look:FrameAppearance,max:Int) -> UIImage? {
        guard let h=try? file.header() else {return nil}
        if look.showsDepth(h),let source=try? FrameItem.checkedData(file.raw,max:h.payloadSize),
           let raster=try? DepthRaster(h,source,honorMask:false),
           let provider=CGDataProvider(data:raster.shaded() as CFData),
           let cg=CGImage(width:raster.width,height:raster.height,bitsPerComponent:8,bitsPerPixel:8,
                          bytesPerRow:raster.width,space:CGColorSpaceCreateDeviceGray(),
                          bitmapInfo:CGBitmapInfo(rawValue:0),provider:provider,decode:nil,
                          shouldInterpolate:true,intent:.defaultIntent) {
            return UIImage(cgImage:cg)
        }
        if look == .depth {return nil}
        return thumbnail(file.image(h.suffix),max:max)
    }
}

/// A cancellable frame loader shared by the grid and the single-photo viewer.
/// It never invokes Vision for a thumbnail or writes a replacement photo.
struct FramePreview:View {
    let frame:FrameItem
    var look:FrameAppearance = .automatic
    var pixels=360
    @State private var bitmap:UIImage?
    @State private var broken=false
    var body:some View {
        Group {
            if let bitmap {Image(uiImage:bitmap).resizable()}
            else if broken {Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange)}
            else {ProgressView()}
        }
        .task(id:frame.folder.path+look.rawValue) {
            bitmap=nil
            broken=false
            let file=frame,method=look,size=pixels
            let worker=Task.detached(priority:.utility) {PhotoTools.calibrated(file,look:method,max:size)}
            let result=await withTaskCancellationHandler(operation:{await worker.value},onCancel:{worker.cancel()})
            if !Task.isCancelled {
                bitmap=result
                broken=result==nil
            }
        }
    }
}
