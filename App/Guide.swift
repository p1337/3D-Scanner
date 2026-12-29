import SwiftUI
import simd

/// A sparse, bounded top-down index of observed positions. It is never used
/// as a map for tracking or as input to a saved cloud.
struct ScanMap {
    var samples = [SIMD2<Float>]()
    var path = [SIMD2<Float>]()
    var center = SIMD2<Float>.zero
    var camera = SIMD2<Float>.zero
    var forward = SIMD2<Float>(0,-1)
    var coverage = ViewCoverage()
    var span: Float = 2
    var target: SIMD2<Float>?
    var duration = 0
    var sweep: UInt32?
    var spatial: LiveCloud?

    mutating func update(_ cloud: SurfaceSample, transform: simd_float4x4, seconds: Double) {
        camera = SIMD2(transform[3].x,transform[3].z)
        let d = SIMD2(-transform[2].x,-transform[2].z)
        if simd_length_squared(d)>0.01 { forward = simd_normalize(d) }
        duration = max(0,Int(seconds))
        if path.isEmpty || simd_distance(path.last ?? .zero,camera)>0.025 {
            path.append(camera)
            if path.count>320 { path.removeFirst(40) }
        }
        let low = SIMD2(cloud.extent.low.x,cloud.extent.low.z)
        let high = SIMD2(cloud.extent.high.x,cloud.extent.high.z)
        let a = simd_min(low,simd_min(camera,.zero)), b = simd_max(high,simd_max(camera,.zero))
        center = (a+b)*0.5
        span = max(0.35,b.x-a.x,b.y-a.y)*1.25
        if let point = cloud.target {
            let focus = SIMD2(point.x,point.z)
            let position = V(transform[3].x,transform[3].y,transform[3].z)
            let direction = V(-transform[2].x,-transform[2].y,-transform[2].z)
            coverage.update(camera:position,direction:direction,target:point)
            target = focus
        }
        // Refresh from the current bounded sample. A deleted layer must
        // disappear from the top-down guide as well.
        samples.removeAll(keepingCapacity:true)
        let step = max(1,(cloud.points.count+2599)/2600)
        for i in stride(from:0,to:cloud.points.count,by:step) {
            let p = cloud.points[i].p
            samples.append(SIMD2(p.x,p.z))
        }
    }
}

struct ScanGuide: View {
    @Environment(\.scanPalette) private var palette
    let map: ScanMap
    @State private var compact = false
    @State private var enlarged = false
    @AppStorage("orbitOverview") private var spatial = true

    private var drawing: some View {
        Canvas { context,size in
            let factor = Float(min(size.width,size.height))/map.span
            func xy(_ p: SIMD2<Float>) -> CGPoint {
                let t = (p-map.center)*factor
                return CGPoint(x:size.width/2+CGFloat(t.x),y:size.height/2+CGFloat(t.y))
            }
            func dot(_ at: CGPoint,_ r: CGFloat) -> Path {
                Path(ellipseIn:CGRect(x:at.x-r,y:at.y-r,width:2*r,height:2*r))
            }
            let scale = CGFloat(factor)
            let step: CGFloat = scale > 62 ? 0.25 : (scale<12 ? 2 : 1)
            let origin = xy(.zero)
            var grid = Path()
            let gridStep = max(6,scale*step)
            for x in stride(from:origin.x.truncatingRemainder(dividingBy:gridStep),to:size.width,by:gridStep) {
                grid.move(to:CGPoint(x:x,y:0))
                grid.addLine(to:CGPoint(x:x,y:size.height))
            }
            for y in stride(from:origin.y.truncatingRemainder(dividingBy:gridStep),to:size.height,by:gridStep) {
                grid.move(to:CGPoint(x:0,y:y))
                grid.addLine(to:CGPoint(x:size.width,y:y))
            }
            context.stroke(grid,with:.color(.white.opacity(0.11)),lineWidth:0.6)
            var points = Path()
            for p in map.samples {
                let q = xy(p)
                points.addRect(CGRect(x:q.x-0.65,y:q.y-0.65,width:1.3,height:1.3))
            }
            context.fill(points,with:.color(.white.opacity(0.82)))
            var route = Path()
            for (i,p) in map.path.enumerated() {
                if i==0 { route.move(to:xy(p)) } else { route.addLine(to:xy(p)) }
            }
            context.stroke(route,with:.color(.white.opacity(0.9)),lineWidth:1.35)
            context.stroke(dot(origin,3),with:.color(.white),lineWidth:1.4)
            if let target = map.target {
                context.fill(dot(xy(target),2.8),with:.color(.orange))
            }
            let position = xy(map.camera)
            let u = map.forward/factor, v = SIMD2(-u.y,u.x)
            var pointer = Path()
            pointer.move(to:xy(map.camera+u*9))
            pointer.addLine(to:xy(map.camera-u*4+v*5))
            pointer.addLine(to:xy(map.camera-u*4-v*5))
            pointer.closeSubpath()
            context.fill(dot(position,7),with:.color(.black.opacity(0.58)))
            context.fill(pointer,with:.color(.white))
        }
    }

    @ViewBuilder private var coverage: some View {
        if let sweep = map.sweep {
            HStack(spacing:1) {
                ForEach(0..<24,id:\.self) { i in
                    let done = sweep & (UInt32(1)<<i) != 0
                    Capsule().fill(done ? Color.accentColor:Color.white.opacity(0.24)).frame(width:3,height:6)
                }
            }
            Text("\(sweep.nonzeroBitCount) / 24 Richtungen").font(.caption2).foregroundStyle(.white)
        } else if map.target != nil {
            VStack(spacing:3) {
                ForEach(0..<3,id:\.self) { row in
                    HStack(spacing:2) {
                        Image(systemName:row==0 ? "arrow.down.right":row==1 ? "arrow.right":"arrow.up.right")
                            .font(.system(size:8,weight:.bold)).foregroundStyle(.white).frame(width:10)
                        ForEach(0..<12,id:\.self) { i in
                            let covered = map.coverage.rows[row] & (UInt16(1)<<i) != 0
                            Capsule().fill(covered ? Color.accentColor : Color.white.opacity(0.23))
                                .frame(width:6,height:4)
                        }
                    }
                }
            }
            Text("\(map.coverage.directions) / 12 Richtungen").font(.caption2).foregroundStyle(.white)
            Text(map.coverage.hint).font(.caption2.bold()).foregroundStyle(Color.accentColor)
                .lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth:112)
        }
    }

    private var clockButton:some View {
        Button {
            withAnimation(.easeInOut(duration:0.18)) { compact.toggle() }
        } label: {
            HStack(spacing:5) {
                Image(systemName:compact ? "chevron.down" : "chevron.up")
                Text(String(format:"%02d:%02d",map.duration/60,map.duration%60)).monospacedDigit()
            }.font(.caption.bold()).foregroundStyle(.white).frame(minWidth:62,minHeight:34)
                .contentShape(Rectangle())
        }.accessibilityLabel(compact ? "Scanübersicht öffnen":"Scanübersicht ausblenden")
    }

    var body: some View {
        VStack(spacing:5) {
            HStack(spacing:7) {
                clockButton
                if !compact {
                    Button { enlarged.toggle() } label:{
                        Image(systemName:enlarged ? "arrow.down.right.and.arrow.up.left":"arrow.up.left.and.arrow.down.right")
                            .font(.caption.bold()).foregroundStyle(.white)
                            .frame(width:38,height:34).contentShape(Rectangle())
                    }.accessibilityLabel(enlarged ? "Übersicht verkleinern":"Übersicht vergrößern")
                }
            }
            if !compact {
                Group {
                    if spatial,let cloud=map.spatial {
                        LiveOrbit(sample:cloud)
                            .accessibilityLabel("3D-Vorschau deiner Punktwolke")
                            .accessibilityHint("Zum Drehen wischen, zum Zurücksetzen doppelt tippen")
                    } else { drawing }
                }
                .frame(width:enlarged ? 222:132,height:enlarged ? 215:125)
                .clipShape(RoundedRectangle(cornerRadius:10))
                HStack(spacing:4) {
                    switcher("3D",true)
                    switcher("Karte",false)
                }
                coverage
            }
        }.padding(.horizontal,9).padding(.bottom,compact ? 2:10).padding(.top,3)
            .background(.black.opacity(0.75),in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).stroke(.white.opacity(0.18)))
            .buttonStyle(.plain)
    }

    private func switcher(_ title:String,_ look:Bool) -> some View {
        let chosen=look==spatial
        return Button { spatial=look } label:{
            Text(title).font(.caption.bold()).frame(width:enlarged ? 95:62,height:32)
                .foregroundStyle(Color.white)
                .background(chosen ? palette.fill:Color.white.opacity(0.12),in:Capsule())
        }.accessibilityAddTraits(chosen ? .isSelected:[])
    }
}
