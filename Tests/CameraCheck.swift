import Foundation

@main
struct CameraCheck {
    static func main() throws {
        // A 4:3 landscape camera with an effective diagonal of 24 mm.
        let focus:Float=Float(24.0 / sqrt(1872.0)) * 2400
        let k=SIMD4<Float>(focus/1920,focus/1440,0.5,0.5)
        let lens=ScanLens.calibrated(k,width:1920,height:1440)!
        precondition(abs(lens.nativeMM!-24)<0.0001)
        var widths=[Double]()
        for screen in [CGSize(width:390,height:844),CGSize(width:430,height:932),CGSize(width:320,height:568),CGSize(width:430,height:450)] {
            let wide=lens.frames(in:screen,mode:.wide)
            let fill=lens.frames(in:screen,mode:.fill)
            precondition(abs(wide.view.width/wide.view.height-0.75)<0.00001)
            precondition(abs(wide.crop.width/wide.crop.height-0.75)<0.00001)
            precondition(wide.view==wide.crop)
            precondition(fill.view==screen && fill.view==fill.crop)
            precondition(abs(wide.center.x-screen.width/2)<0.00001)
            precondition(wide.center.y-wide.crop.height/2 >= -0.00001)
            precondition(wide.center.y+wide.crop.height/2<=screen.height+0.001)
            let horizontalFraction=screen.width/(screen.height*0.75)
            widths.append(Double(wide.crop.width/wide.view.width/horizontalFraction))
        }
        let bigger=ScanLens(aspect:4/3,nativeMM:30)
        let full=bigger.frames(in:CGSize(width:390,height:844),mode:.wide)
        precondition(full.view==full.crop && full.view.width==390)
        precondition(ScanLens.calibrated(.zero,width:1920,height:1440)==nil)
        var laser=LaserReadout()
        for i in 0..<90 {
            let read=laser.update(metres:i%2==0 ? 1.156:1.164,time:Double(i)/20)
            precondition(read==116)
        }
        precondition(laser.update(metres:0.54,time:4.51)==54)
        precondition(laser.update(metres:nil,time:4.54)==nil)
        precondition(laser.update(metres:Float.nan,time:4.6)==nil)
        precondition(laser.update(metres:1.04,time:4.7)==104)
        print("Full native frame · same image centre · visible width compared to 19.5:9 display fill",widths.prefix(2))
        print("90 jittered range readings stable at 116 cm · 54 cm foreground accepted immediately · no stale returns")
    }
}
