import SwiftUI

private struct LaserSight:View {
    let cm:Int?
    let outside:Bool
    private var reading:String {
        guard let cm else {return "– –"}
        return String(format:"%d,%02d m",cm/100,cm%100)
    }
    var body: some View {
        ZStack {
            // Fixed centre. The caption never changes the aim point.
            Circle().stroke(.black.opacity(0.62),lineWidth:2.5).frame(width:22,height:22)
            Circle().stroke(.white.opacity(0.92),lineWidth:1.25).frame(width:22,height:22)
            ForEach(0..<4,id:\.self) { mark in
                Capsule().fill(.white).frame(width:1.5,height:5)
                    .offset(y:-13).rotationEffect(.degrees(Double(mark)*90))
                    .shadow(color:.black,radius:1)
            }
            Circle().fill(cm==nil ? Color.gray:Color(red:1,green:0.065,blue:0.10))
                .frame(width:7,height:7).overlay(Circle().stroke(.white,lineWidth:1))
                .shadow(color:cm==nil ? .black:.red,radius:2)
        }.frame(width:34,height:34)
        .overlay {
            Text(reading).font(.system(size:14,weight:.semibold,design:.rounded).monospacedDigit())
                .foregroundStyle(outside ? Color.orange:Color.white)
                .padding(.horizontal,11).frame(height:29)
                .background(.black.opacity(0.72),in:Capsule()).fixedSize()
                .offset(y:38)
        }
        .accessibilityElement(children:.ignore).accessibilityLabel("LiDAR-Abstand in der Bildmitte")
        .accessibilityValue(cm==nil ? "Kein gültiger Messwert":reading)
        .allowsHitTesting(false)
    }
}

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
            .overlay {
                if !scanner.pointsOnly && !scanner.permissionDenied {
                    LaserSight(cm:scanner.timeout || scanner.previewOnly ? nil:scanner.laserCM,outside:scanner.outOfRange)
                }
            }
            .position(layout.center)
            .transaction {$0.animation=nil}
        }.background(.black).ignoresSafeArea()
    }
}
