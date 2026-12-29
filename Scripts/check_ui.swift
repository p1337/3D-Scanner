import Foundation
import CoreGraphics
import ImageIO

let url = URL(fileURLWithPath:CommandLine.arguments[1])
guard let src = CGImageSourceCreateWithURL(url as CFURL,nil),
      let image = CGImageSourceCreateImageAtIndex(src,0,nil) else { exit(2) }
let w = 224, h = 480
var bytes = [UInt8](repeating:0,count:w*h*4)
bytes.withUnsafeMutableBytes { raw in
    let ctx = CGContext(data:raw.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
}
// Compare the colored model inside its viewport. Cleanup has the tools beneath it.
let viewportY:ClosedRange<Int>
switch url.lastPathComponent {
case "cleanup.png":viewportY=114...230
case "flight.png","cutout.png":viewportY=78...218
default:viewportY=234...390
}
var violet=0, lavender=0, blue=0, gaps=0, clipped=0
var links=0, panels=0, formText=0
var orangeBody=0, litBody=0, sectionPatch=0
var dark = 0, captions = 0, strong = 0, terrain = 0, gray = 0
for y in 0..<h {
    for x in 0..<w {
        let i = (w*y+x)*4
        let r = Int(bytes[i]), g = Int(bytes[i+1]), b = Int(bytes[i+2])
        let saturation = max(r,g,b)-min(r,g,b)
        // The blue export button is already visible while SceneKit
        // compiles its first shader. Count only the center of the model.
        if x>35,x<188,y>109,y<355 {
            if r>g+34,r>b+56,r>117 {orangeBody+=1}
            if r+g+b>245 {litBody+=1}
            if b>g+8,b>r+40 {sectionPatch+=1}
        }
        if x>20,x<204,y>53,y<429 {
            if b>r+22 && r>g+5 && b>g+48 {violet+=1}
            if b>r+6 && r>g+1 && b>g+10 && b<=g+48 {lavender+=1}
            if b>r+65 && g>r+13 {blue+=1}
            if saturation<8 && r>32 && r<66 {gaps+=1}
        }
        if x>7,x<w-7,y>34,y<310 {
            if b>r+22,g>r+10,b>g+8 {links+=1}
            if r>24,r<39,abs(b-r)<10 {panels+=1}
            if r+g+b>240 {formText+=1}
        }
        if (x<2 || x>w-3),y>80,y<390,r+g+b>210 {clipped+=1}
        if r+g+b < 255 { dark += 1 }
        if r+g+b > 560 { captions += 1 }
        if x>56, x<168, y>92, y<240, saturation<10, r>100 { gray += 1 }
        if saturation > 70 { strong += 1 }
        if x>35,x<188,viewportY.contains(y),saturation>62 { terrain += 1 }
    }
}
print(url.lastPathComponent,"dark",dark,"text",captions,"color",strong,"scene",terrain)
// The reprojection fixture intentionally has no UI captions. Verify two
// depth bands plus the unobserved, unpainted region of the synthetic room.
if url.lastPathComponent=="coverMesh.png" {
    print("violet",violet,"lavender",lavender,"old blue",blue,"unobserved",gaps)
    guard dark>10000,terrain>4000,strong>20000,violet>15000,lavender>5000,blue<40,gaps>5000 else {exit(6)}
    exit(0)
}
// These forms use light blue text instead of solid color icons. Verify
// real form rows and labels in the content area, excluding the status bar.
if ["drivePack.png","driveSettings.png"].contains(url.lastPathComponent) {
    print("Drive rows",panels,"links",links,"label pixels",formText)
    guard dark>50000,panels>8000,links>250,formText>800 else {exit(9)}
    exit(0)
}
if ["print.png","colorPrint.png"].contains(url.lastPathComponent) {
    print("Orbit body",orangeBody,"lit",litBody)
    guard orangeBody>800,litBody>4000 else {exit(10)}
}
if url.lastPathComponent=="printSection.png" {
    print("Section fill",sectionPatch)
    guard sectionPatch>600 else {exit(11)}
}
if url.lastPathComponent=="refit.png" {
    print("Room pixels on the side edges",clipped)
    guard clipped<5,terrain>3600 else {exit(8)}
}
if url.lastPathComponent=="coverage.png" {
    guard violet>5000,lavender>4500,blue<40 else {exit(7)}
}
guard dark>5000,captions>95,strong>50 else { exit(3) }
if ["flight.png","cutout.png","editor.png","splats.png","practice.png","cleanup.png","photoModel.png","movieFull.png"].contains(url.lastPathComponent), terrain<80 { exit(4) }
if url.lastPathComponent=="metric.png",gray<900 { exit(5) }
