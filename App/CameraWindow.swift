import SwiftUI

struct CameraWindow:View {
    @ObservedObject var scanner:Scanner
    let framing:CameraFraming
    let coverage:Bool
    var body:some View {
        GeometryReader { geo in
            let layout=scanner.lens.frames(in:geo.size,mode:framing)
            ZStack {
                Live(scanner:scanner).frame(width:layout.view.width,height:layout.view.height)
                if scanner.grayscale && !scanner.pointsOnly,let gray=scanner.depthImage {
                    Image(uiImage:gray).resizable().scaledToFill()
                        .frame(width:layout.view.width,height:layout.view.height)
                        .clipped().allowsHitTesting(false)
                }
                if !scanner.pointsOnly,let rgba=scanner.overlayImage,!scanner.active || coverage {
                    Image(uiImage:rgba).resizable().scaledToFill()
                        .frame(width:layout.view.width,height:layout.view.height)
                        .clipped().allowsHitTesting(false)
                }
            }
            .frame(width:layout.crop.width,height:layout.crop.height)
            .clipped()
            .position(layout.center)
            .transaction {$0.animation=nil}
        }.background(.black).ignoresSafeArea()
    }
}
