import SwiftUI

/// The cut comes from the same indexed triangles as the STL and 3MF.
/// Its plane stays parallel to the bed when the user rotates the preview.
private struct PrintCut: Sendable {
    let xy:[Float]
    let offsets:[UInt32]
    let area:Double

    init?(_ model:PrintObject,at z:Double) {
        let section=rsPrintSection(model.data,Float(z))
        defer {rsFreePrintSection(section)}
        guard let points=section.xy,let indices=section.offsets,
              section.pointCount>2,section.loopCount>0,section.areaMM2>0 else {return nil}
        xy=Array(UnsafeBufferPointer(start:points,count:Int(section.pointCount)*2))
        offsets=Array(UnsafeBufferPointer(start:indices,count:Int(section.loopCount)+1))
        area=Double(section.areaMM2)/100
    }

    var description:String {
        let n=offsets.count-1
        let unit=n==1 ? "Kontur":"Konturen"
        let value=area.formatted(.number.precision(.fractionLength(0...2)))
        return "\(n) \(unit) · \(value) cm²"
    }

    func path(scale:CGFloat)->Path {
        var path=Path()
        for i in 1..<offsets.count {
            let start=Int(offsets[i-1])*2,end=Int(offsets[i])*2
            for j in stride(from:start,to:end,by:2) {
                let p=CGPoint(x:CGFloat(xy[j])*scale,y:-CGFloat(xy[j+1])*scale)
                if j==start {path.move(to:p)} else {path.addLine(to:p)}
            }
            path.closeSubpath()
        }
        return path
    }
}

struct PrintSectionView:View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scanPalette) private var palette
    @State private var cut:PrintCut?
    @State private var loaded=false
    @State private var height:Double
    let model:PrintObject

    init(model:PrintObject) {
        self.model=model
        _height=State(initialValue:model.settings.stand ? model.settings.thickness+0.1:model.settings.totalHeight/2)
    }
    private var mid:Double {model.settings.baseHeight+model.settings.height/2}
    private var limit:Double {model.settings.totalHeight-0.01}
    private var label:String {height.formatted(.number.precision(.fractionLength(0...2)))+" mm"}

    private var diagram:some View {
        let span=CGFloat(model.standInfo.shadowMM)
        let width=max(span,CGFloat(model.data.widthMM)),depth=max(span,CGFloat(model.data.depthMM))
        let radius=CGFloat(model.data.baseWidthMM)/2
        let ink=palette.ink,fill=palette.fill
        let section=cut
        return Canvas { ctx,size in
            let scale=0.9*min(size.width/width,size.height/depth)
            guard scale.isFinite,scale>0 else {return}
            let x=size.width/2,y=size.height/2
            ctx.translateBy(x:x,y:y)
            let step=CGFloat(pow(10.0,log10(32.0/Double(scale)).rounded()))*scale
            var grid=Path()
            let n=Int(ceil(max(x,y)/step))
            for i in (-n)...n {
                let v=CGFloat(i)*step
                grid.move(to:CGPoint(x:v,y:-y));grid.addLine(to:CGPoint(x:v,y:y))
                grid.move(to:CGPoint(x:-x,y:v));grid.addLine(to:CGPoint(x:x,y:v))
            }
            ctx.stroke(grid,with:.color(.white.opacity(0.085)),lineWidth:0.75)
            if radius>0 {
                let r=radius*scale
                let rim=Path(ellipseIn:CGRect(x:-r,y:-r,width:2*r,height:2*r))
                ctx.stroke(rim,with:.color(ink.opacity(0.55)),style:StrokeStyle(lineWidth:1,dash:[4,5]))
            }
            if let section {
                let path=section.path(scale:scale)
                ctx.fill(path,with:.color(fill),style:FillStyle(eoFill:true))
                ctx.stroke(path,with:.color(ink),style:StrokeStyle(lineWidth:1.5,lineJoin:.round))
            }
        }
        .background(Color(red:0.05,green:0.065,blue:0.085),in:RoundedRectangle(cornerRadius:20))
        .clipShape(RoundedRectangle(cornerRadius:20))
        .accessibilityLabel("Horizontaler Schnitt durch das Druckmodell")
    }

    private func preset(_ title:String,_ z:Double,_ id:String)->some View {
        let selected=abs(height-z)<0.0051
        return Button {height=z} label:{
            Text(title).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth:.infinity,minHeight:44)
                .background(selected ? palette.fill:Color.white.opacity(0.09),in:RoundedRectangle(cornerRadius:13))
        }.buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected:[])
            .accessibilityIdentifier("section."+id)
    }

    private func update() async {
        let z=height,object=model
        // Let rapid dragging cancel obsolete work before copying a path.
        await Task.yield()
        guard !Task.isCancelled else {return}
        let section=await Task.detached(priority:.userInitiated) {PrintCut(object,at:z)}.value
        guard !Task.isCancelled,height==z else {return}
        cut=section
        loaded=true
        #if targetEnvironment(simulator) && DEBUG
        if Fixture.mode=="printSection" {
            let valid=section?.offsets.count==3 && (section?.area ?? 0)>0
            Fixture.report("Section at \(z) mm · \(section?.description ?? "empty")",error:!valid)
        }
        #endif
    }

    var body:some View {
        NavigationStack {
            VStack(spacing:12) {
                diagram
                HStack {
                    Text(label).font(.headline)
                    Spacer(minLength:8)
                    Text(cut?.description ?? (loaded ? "Kein Schnitt":"…"))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("section.measurement")
                }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                Slider(value:$height,in:0.01...limit,step:0.01)
                    .accessibilityLabel("Schnitthöhe ab Druckbett")
                    .accessibilityValue(label)
                    .accessibilityIdentifier("section.height")
                HStack(spacing:6) {
                    if model.settings.stand {
                        preset("Sockel",model.settings.thickness/2,"base")
                        preset("Kontakt",model.settings.thickness+0.1,"contact")
                    } else {preset("Unten",0.1,"lower")}
                    preset("Mitte",mid,"middle")
                    preset("Oben",model.settings.totalHeight-model.settings.height*0.1,"upper")
                }
            }.padding(16)
                .navigationTitle("Querschnitt").navigationBarTitleDisplayMode(.inline)
                .toolbar {ToolbarItem(placement:.confirmationAction){
                    Button("Fertig"){dismiss()}.accessibilityIdentifier("section.done")
                }}
                .task(id:height) {await update()}
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.fraction(0.78),.large])
        .presentationDragIndicator(.visible)
    }
}
