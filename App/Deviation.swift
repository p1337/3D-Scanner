import Foundation

private typealias D3 = SIMD3<Double>
private func dotD(_ a:D3,_ b:D3) -> Double {(a*b).sum()}
private func normD(_ p:D3) -> Double {sqrt(dotD(p,p))}
private func crossD(_ a:D3,_ b:D3) -> D3 {
    D3(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x)
}
private func unitD(_ p:D3) -> D3 {p/max(normD(p),1e-14)}

enum DeviationFailure: LocalizedError {
    case markers, sample, thin, tilt, area
    var errorDescription: String? {
        switch self {
        case .markers: return "Drei weit auseinanderliegende Punkte derselben Fläche wählen. Sie dürfen nicht auf einer Geraden liegen."
        case .sample: return "Zu wenige Messpunkte nahe der Fläche. Zuschnitt, Messbereich oder Bezugspunkte ändern."
        case .thin: return "Keine ausreichend breite Fläche. Ein kleineres Raster oder einen größeren Ausschnitt wählen."
        case .tilt: return "Die Fläche weicht zu stark von der gewählten Ausrichtung ab. Bitte Bezug und Messpunkte prüfen."
        case .area: return "Für dieses Raster ist der Bereich zu groß. Bitte zuerst zuschneiden."
        }
    }
}

struct DeviationOptions: Equatable {
    enum Source:String,CaseIterable { case floor="Boden",ceiling="Decke",marks="3 Punkte" }
    enum Reference:String,CaseIterable {case fit="Ausgleich",level="Waagerecht",vertical="Lotrecht",manual="Durch 3 Punkte"}
    var source:Source = .floor
    var reference:Reference = .level
    var grid=0.05
    var band=0.12
    var marks=[V]()
}

/// Each tile contributes one measured median to the regression, independent of
/// scan density. No averaging of positions or interpolation across gaps.
struct DeviationMap {
    struct Plane {
        let anchor,normal,u,v:SIMD3<Double>
        init(_ at:SIMD3<Double>,_ axis:SIMD3<Double>) {
            anchor=at
            let n=unitD(axis)
            normal=n
            if abs(n.y)>0.75 {
                let x=D3(1,0,0)
                u=unitD(x-n*n.x)
            } else {u=unitD(crossD(D3(0,1,0),n))}
            v=unitD(crossD(n,u))
        }
        func project(_ position:V) -> SIMD3<Double> {
            let d=D3(position)-anchor
            return D3(dotD(d,u),dotD(d,v),dotD(d,normal))
        }
        var slope: Double {acos(min(1,abs(normal.y))) * 180/Double.pi}
    }

    struct Cell {
        let key:Int
        let p:V
        let d:Double
        let count:Int
    }
    let plane:Plane
    let measured:Plane
    let options:DeviationOptions
    let grid:Double
    let width,height:Int
    let cells:[Cell]
    let total:Int
    let low,high,rms,median,p95:Double
    let included:Int
    let p05:Double
    let maxAbsolute:Double

    static func seed(_ points:[Point],options o:DeviationOptions) throws -> Plane {
        let up=D3(0,1,0)
        if o.source == .marks {
            guard o.marks.count==3 else {throw DeviationFailure.markers}
            let a=D3(o.marks[0]),b=D3(o.marks[1]),c=D3(o.marks[2])
            let span=max(normD(a-b),normD(b-c),normD(c-a))
            let area=crossD(b-a,c-a)
            guard span>0.08 && normD(area)/span>max(0.035,span*0.025) else {throw DeviationFailure.markers}
            let center=(a+b+c)/3
            var n=unitD(area)
            // Floors point up. Wall normals point towards the scan origin.
            let toward=dotD(n,-center)
            let flip=abs(n.y)>0.75 ? n.y<0 : (abs(toward)>1e-5 ? toward<0 : (abs(n.x)>abs(n.z) ? n.x<0:n.z<0))
            if flip {n = -n}
            return Plane(center,n)
        }
        var b=Bounds()
        for p in points {b.add(p.p)}
        let mid=D3(b.center)
        let sign=o.source == .floor ? -1.0:1.0
        let minHeight=Double(b.high.y-b.low.y)*0.08
        let step=0.025
        var bins=[Int:Int]()
        let flat=b.high.y-b.low.y<Float(o.band)*2
        for p in points {
            let h=Double(p.p.y)
            if !flat && sign*(h-mid.y)<minHeight {continue}
            let i=Int((h/step).rounded())
            bins[i,default:0]+=1
        }
        // Favor dense horizontal bands. Restrict ties to the requested side.
        var score=0,best=0
        for (i,n) in bins {
            let votes=2*n+(bins[i-1] ?? 0)+(bins[i+1] ?? 0)
            if votes>score || (votes==score && Double(i-best)*sign>0) {score=votes;best=i}
        }
        guard score>=50 else {throw DeviationFailure.sample}
        return Plane(D3(mid.x,Double(best)*step,mid.z),up)
    }

    private struct Observation {
        let position:V
        let x,y,d:Double
    }
    private struct SortedSample {
        let index,key:Int
        let d:Double
    }
    private struct Grid {
        let cells:[Cell]
        let step:Double
        let width,height:Int
        let count:Int
    }

    private static func tiles(_ points:[Point],plane:Plane,settings:DeviationOptions) throws -> Grid {
        var list=[Observation]()
        var minX=Double.infinity,minY=Double.infinity
        var maxX = -minX,maxY = -minY
        for (index,p) in points.enumerated() {
            if index%32768==0 {try Task.checkCancellation()}
            let r=plane.project(p.p)
            if abs(r.z)>settings.band {continue}
            list.append(Observation(position:p.p,x:r.x,y:r.y,d:r.z))
            minX=min(minX,r.x)
            minY=min(minY,r.y)
            maxX=max(maxX,r.x)
            maxY=max(maxY,r.y)
        }
        guard list.count>=48 else {throw DeviationFailure.sample}
        let widthM=maxX-minX,heightM=maxY-minY
        guard min(widthM,heightM)>0.06 else {throw DeviationFailure.thin}
        var step=settings.grid
        while widthM/step>1500 || heightM/step>1500 || (widthM/step+1)*(heightM/step+1)>450000 {
            step*=2
            if step>20 {throw DeviationFailure.area}
        }
        let w=Int(floor(widthM/step))+1,h=Int(floor(heightM/step))+1
        var sorted=[SortedSample]()
        sorted.reserveCapacity(list.count)
        for (i,item) in list.enumerated() {
            let col=min(w-1,Int((item.x-minX)/step))
            let row=min(h-1,Int((item.y-minY)/step))
            sorted.append(SortedSample(index:i,key:col+w*row,d:item.d))
        }
        sorted.sort {a,b in
            if a.key != b.key {return a.key<b.key}
            return a.d<b.d
        }
        try Task.checkCancellation()
        var cells=[Cell]()
        var first=0
        while first<sorted.count {
            let key=sorted[first].key
            var end=first+1
            while end<sorted.count && sorted[end].key==key {end+=1}
            let sample=list[sorted[(first+end)/2].index]
            cells.append(Cell(key:key,p:sample.position,d:sample.d,count:end-first))
            first=end
        }
        guard cells.count>=16,w>=3,h>=3 else {throw DeviationFailure.thin}
        return Grid(cells:cells,step:step,width:w,height:h,count:list.count)
    }

    private static func median(_ values:[Double]) -> Double {
        let z=values.sorted()
        return (z[z.count/2]+z[(z.count-1)/2])*0.5
    }
    // Robust least squares in an orthonormal local frame. The reweighting
    // limits the effect of walls, pipes, furniture and isolated sensor noise.
    private static func fit(_ cells:[Cell],seed:Plane) throws -> Plane {
        let p=cells.map {seed.project($0.p)}
        var a=0.0,b=0.0,c=median(p.map{$0.z})
        for _ in 0..<7 {
            try Task.checkCancellation()
            var deviations=[Double]()
            deviations.reserveCapacity(p.count)
            for q in p {deviations.append(abs(q.z-a*q.x-b*q.y-c))}
            let threshold=max(0.002,median(deviations)*2.22)
            var mean=D3.zero,weight=0.0
            for (i,q) in p.enumerated() {
                let w=threshold/max(threshold,deviations[i])
                mean += q*w
                weight+=w
            }
            guard weight>=8 else {throw DeviationFailure.thin}
            mean/=weight
            var xx=0.0,xy=0.0,yy=0.0,xz=0.0,yz=0.0
            for (i,q) in p.enumerated() {
                let t=q-mean,w=threshold/max(threshold,deviations[i])
                xx+=t.x*t.x*w
                xy+=t.x*t.y*w
                yy+=t.y*t.y*w
                xz+=t.x*t.z*w
                yz+=t.y*t.z*w
            }
            let det=xx*yy-xy*xy
            guard det>1e-7*(xx+yy)*(xx+yy),det/max(xx+yy,1e-8)>weight*0.00015 else {throw DeviationFailure.thin}
            a=(xz*yy-yz*xy)/det
            b=(yz*xx-xz*xy)/det
            c=mean.z-a*mean.x-b*mean.y
        }
        guard a*a+b*b<0.24 else {throw DeviationFailure.tilt}
        let n=seed.normal-seed.u*a-seed.v*b
        return Plane(seed.anchor+seed.normal*c,n)
    }

    static func build(_ points:[Point],options o:DeviationOptions) throws -> Self {
        guard points.count>=48,points.count<=750000,(0.005...2).contains(o.grid),(0.01...1).contains(o.band),
              points.allSatisfy({abs($0.p.x)<10000 && abs($0.p.y)<10000 && abs($0.p.z)<10000}) else {
            throw DeviationFailure.sample
        }
        let seed=try seed(points,options:o)
        let initial=try tiles(points,plane:seed,settings:o)
        let fit=try fit(initial.cells,seed:seed)
        let plane:Plane
        switch o.reference {
        case .fit:plane=fit
        case .manual:
            guard o.source == .marks else {throw DeviationFailure.markers}
            plane=seed
        case .level,.vertical:
            let axis:D3
            if o.reference == .level {
                guard abs(fit.normal.y)>0.90 else {throw DeviationFailure.tilt}
                axis=D3(0,1,0)
            } else {
                guard abs(fit.normal.y)<0.40 else {throw DeviationFailure.tilt}
                axis=unitD(D3(fit.normal.x,0,fit.normal.z))
            }
            let offsets=initial.cells.map { dotD(D3($0.p)-fit.anchor,axis) }
            plane=Plane(fit.anchor+axis*median(offsets),axis)
        }
        let selected=try tiles(points,plane:plane,settings:o)
        let values=selected.cells.map(\.d).sorted()
        let n=values.count
        let middle=(values[n/2]+values[(n-1)/2])*0.5
        let quadratic=sqrt(values.reduce(0.0){$0+$1*$1}/Double(n))
        return DeviationMap(plane:plane,measured:fit,options:o,grid:selected.step,width:selected.width,height:selected.height,
            cells:selected.cells,total:points.count,low:values[0],high:values[n-1],rms:quadratic,median:middle,
            p95:values[Int(Double(n-1)*0.95)],included:selected.count,p05:values[Int(Double(n-1)*0.05)],
            maxAbsolute:max(abs(values[0]),abs(values[n-1])))
    }

    func nearest(x:Double,y:Double) -> Cell? {
        guard (0...1).contains(x),(0...1).contains(y) else {return nil}
        let i=min(width-1,Int(x*Double(width))),j=min(height-1,Int((1-y)*Double(height)))
        let key=i+j*width
        var a=0,b=cells.count
        while a<b {
            let k=(a+b)/2
            if cells[k].key<key {a=k+1} else {b=k}
        }
        return a<cells.count && cells[a].key==key ? cells[a]:nil
    }

    static func color(_ d:Double,scale:Double) -> SIMD3<UInt8> {
        let t=max(-1,min(1,d/max(scale,0.000001)))
        let middle=D3(66,222,171),edge = t<0 ? D3(58,111,250):D3(255,86,62)
        let value=middle+(edge-middle)*abs(t)
        return SIMD3(UInt8(value.x.rounded()),UInt8(value.y.rounded()),UInt8(value.z.rounded()))
    }

    func points(scale:Double) -> [Point] {cells.map {Point(p:$0.p,rgb:Self.color($0.d,scale:scale))}}

    func csv() throws -> Data {
        // Decimal point and semicolon are independent of the iPhone's region.
        var output=Data("column;row;X_m;Y_m;Z_m;deviation_mm;samples;grid_m;normal_X;normal_Y;normal_Z\n".utf8)
        let n=plane.normal
        let tail=String(format:";%.5f;%.8f;%.8f;%.8f\n",grid,n.x,-n.z,n.y)
        for (i,cell) in cells.enumerated() {
            if i%1024==0 {try Task.checkCancellation()}
            let p=cell.p
            let key="\(cell.key%width);\(cell.key/width);"
            let row=String(format:"%.6f;%.6f;%.6f;%.3f;",Double(p.x),-Double(p.z),Double(p.y),cell.d*1000)
            output.append(contentsOf:(key+row+String(cell.count)+tail).utf8)
        }
        return output
    }
}
