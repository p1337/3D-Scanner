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
    var sectors = Set<Int>()
    var span: Float = 2
    var target: SIMD2<Float>?
    var duration = 0

    mutating func update(_ cloud: Cloud, transform: simd_float4x4, seconds: Double) {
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
            let offset = camera-focus
            if simd_length_squared(offset)>0.005 && simd_dot(forward,simd_normalize(-offset)) > 0.62 {
                let angle = atan2(offset.x,offset.y)+Float.pi
                sectors.insert(Int((angle*6/Float.pi).rounded())%12)
            }
            target = focus
        }
        // Equidistant positions in the append-only point sequence keep old
        // sections visible, even as the survey moves into a different room.
        samples.removeAll(keepingCapacity:true)
        let step = max(1,(cloud.points.count+2599)/2600)
        for i in stride(from:0,to:cloud.points.count,by:step) {
            let p = cloud.points[i].p
            samples.append(SIMD2(p.x,p.z))
        }
    }
}

struct ScanGuide: View {
    let map: ScanMap
    @State private var compact = false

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
            context.fill(points,with:.color(.mint.opacity(0.82)))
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

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration:0.18)) { compact.toggle() }
        } label: {
            VStack(spacing:6) {
                HStack(spacing:5) {
                    Image(systemName:compact ? "map" : "location.north.fill")
                    Text(String(format:"%02d:%02d",map.duration/60,map.duration%60)).monospacedDigit()
                }.font(.caption.bold()).foregroundStyle(.white)
                if !compact {
                    drawing.frame(width:112,height:110).clipped()
                    if map.target != nil {
                        HStack(spacing:2) {
                            ForEach(0..<12,id:\.self) { i in
                                Capsule().fill(map.sectors.contains(i) ? Color.mint : Color.white.opacity(0.22))
                                    .frame(width:7,height:4)
                            }
                        }
                        Text("\(map.sectors.count) / 12 Richtungen").font(.caption2).foregroundStyle(.white)
                    }
                }
            }.padding(compact ? 12 : 9)
             .background(.black.opacity(0.68),in:RoundedRectangle(cornerRadius:16))
             .overlay(RoundedRectangle(cornerRadius:16).stroke(.white.opacity(0.18)))
        }.buttonStyle(.plain)
         .accessibilityLabel("Scanübersicht")
         .accessibilityHint(compact ? "Karte einblenden" : "Karte verkleinern")
    }
}
