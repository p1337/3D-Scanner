import Foundation

/// A sparse luma probe. Only samples existing pixels. Never used to reject
/// live depth or remove a photograph, even when a surface has no texture.
enum DetailProbe {
    static func score(_ yPlane: UnsafePointer<UInt8>,width: Int,height: Int,stride row: Int) -> Float? {
        guard width>=12,height>=12,row>=width else { return nil }
        var detail = 0, within = 0, count = 0
        for y in stride(from:2,to:height-2,by:max(1,height/60)) {
            for x in stride(from:2,to:width-2,by:max(1,width/84)) {
                let i = y*row+x
                let l = Int(yPlane[i])
                let dx = 2*l-Int(yPlane[i-2])-Int(yPlane[i+2])
                let dy = 2*l-Int(yPlane[i-row*2])-Int(yPlane[i+row*2])
                let contrast = min(90,abs(dx)+abs(dy))
                if (14...243).contains(l) {
                    within += 1
                    detail += max(0,contrast-7)
                }
                count += 1
            }
        }
        guard count>0 else { return nil }
        let exposure = Float(within)/Float(count)
        let energy = Float(detail)/Float(count)
        return min(1,0.22*exposure+0.78*energy/(energy+7))
    }
}

struct FrameChoice {
    let item: FrameItem
    let center, forward, up: V
    let color, manual: Bool
    let detail, coverage: Float

    init(_ item: FrameItem,_ header: FrameHeader,_ projectScale: Float) {
        let m = header.cameraToScan
        self.item = item
        center = V(m[12],m[13],m[14])*header.metricScale(projectScale)
        forward = V(-m[8],-m[9],-m[10])
        up = V(m[4],m[5],m[6])
        color = header.hasImage && !header.gray
        manual = header.manual == true
        detail = header.detailScore ?? 0.5
        coverage = header.depthFraction ?? 0.6
    }
    var score: Float {
        min(1,coverage*1.35)*0.45+(color ? 0.15+detail*0.40 : 0.28)
    }

    private func delta(_ other: Self) -> Float {
        let t = center-other.center, a = forward-other.forward, b = up-other.up
        let angular = max((a*a).sum(),(b*b).sum()).squareRoot()
        return (t*t).sum().squareRoot()+angular*0.4
    }

    /// Group consecutive, nearly identical camera poses. Distance from a
    /// fixed group anchor (not the preceding frame) keeps a slow pan intact.
    static func distinct(_ frames: [Self],threshold: Float) -> [Self] {
        var kept = [Self]()
        var anchor: Self?
        for frame in frames {
            if let a = anchor,frame.color==a.color,frame.delta(a)<threshold,
               let last = kept.last {
                if frame.manual && last.manual {
                    kept.append(frame)
                } else if frame.manual || (!last.manual && frame.score>last.score) {
                    kept[kept.count-1] = frame
                }
            } else {
                kept.append(frame)
                anchor = frame
            }
        }
        return kept
    }

    /// Allocate the limited fitting budget along the camera trajectory. Marks
    /// have priority, but cannot take more slots than the user's detail preset.
    static func limited(_ frames: [Self],limit: Int) -> [FrameItem] {
        guard limit>0 else { return [] }
        if frames.count<=limit { return frames.map(\.item) }
        let picks = frames.filter(\.manual)
        if picks.count>=limit {
            if limit==1 { return [picks[picks.count/2].item] }
            return (0..<limit).map { picks[$0*(picks.count-1)/(limit-1)].item }
        }
        let auto = frames.filter { !$0.manual }
        let remaining = limit-picks.count
        var distance = [Float](repeating:0,count:auto.count)
        for i in 1..<auto.count {
            // Small floor handles stationary sequences, cap limits tracking jumps.
            distance[i] = distance[i-1]+min(0.35,max(0.003,auto[i].delta(auto[i-1])))
        }
        let length = distance.last ?? 0
        var kept = picks.map(\.item),start = 0
        for slot in 0..<remaining {
            let endMax = auto.count-(remaining-slot-1)
            var end = start+1
            let stop = length*Float(slot+1)/Float(remaining)
            while end<endMax && (distance[end]<stop || slot+1==remaining) { end += 1 }
            let target = length*(Float(slot)+0.5)/Float(remaining)
            var best = start, value = -Float.infinity
            for i in start..<end {
                let off = abs(distance[i]-target)/max(0.003,length/Float(remaining))
                let score = auto[i].score-0.18*off
                if score>value { value = score; best = i }
            }
            kept.append(auto[best].item)
            start = end
        }
        return kept.sorted { $0.id<$1.id }
    }
}

extension Project {
    func frameChoices(_ items: [FrameItem],progress: (Double) -> Void = { _ in }) throws -> [FrameChoice] {
        var choices = [FrameChoice]()
        choices.reserveCapacity(items.count)
        for (i,item) in items.enumerated() {
            try Task.checkCancellation()
            choices.append(FrameChoice(item,try item.header(),scaleFromSensor ?? 1))
            if i%32==0 { progress(Double(i+1)/Double(items.count)) }
        }
        progress(1)
        return choices
    }

    func selectedFrames(limit: Int,colorsOnly: Bool = false) throws -> [FrameItem] {
        let skip = Set(excludedFrames ?? [])
        let all = try frames().filter { !skip.contains($0.id) }
        if all.count<=limit && !colorsOnly { return all }
        let rows = try frameChoices(all).filter { !colorsOnly || $0.color }
        return FrameChoice.limited(rows,limit:limit)
    }
}
