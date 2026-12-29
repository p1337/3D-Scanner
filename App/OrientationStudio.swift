import SceneKit
import SwiftUI

enum SurveyGrid {
    static func lines(_ ends:[V],color:UIColor) -> SCNNode {
        let vertices=ends.map {SCNVector3($0.x,$0.y,$0.z)}
        let source=SCNGeometrySource(vertices:vertices)
        let primitive=SCNGeometryElement(indices:ends.indices.map{Int32($0)},primitiveType:.line)
        let geometry=SCNGeometry(sources:[source],elements:[primitive])
        let material=SCNMaterial()
        material.diffuse.contents=color
        material.lightingModel = .constant
        material.writesToDepthBuffer=false
        geometry.materials=[material]
        return SCNNode(geometry:geometry)
    }
    static func make(_ box:Bounds,axes:Bool=true) -> SCNNode {
        let root=SCNNode()
        root.name="survey-grid"
        let size=box.high-box.low
        let diagonal=max(0.06,simd_length(size))
        let step=powf(10,floorf(log10f(diagonal/4)))
        let spacing=step*(diagonal/step>24 ? 2:1)
        let start=V((box.center.x/spacing).rounded()*spacing,0,(box.center.z/spacing).rounded()*spacing)
        let k=Int(ceil(diagonal*0.68/spacing))
        let edge=Float(k)*spacing
        var grid=[V]()
        for i in -k...k {
            let offset=Float(i)*spacing
            grid += [start+V(offset,0,-edge),start+V(offset,0,edge),
                     start+V(-edge,0,offset),start+V(edge,0,offset)]
        }
        root.addChildNode(lines(grid,color:UIColor(white:0.64,alpha:0.3)))
        // A tabletop scan often sits well in front of the camera origin.
        // Placing a full-size Z marker at that origin fills the screen.
        guard axes,simd_length(box.center)<diagonal*0.59 else {return root}
        let span=diagonal*0.16
        let vectors:[(V,UIColor,String)] = [(V(1,0,0),.systemPink,"X"),(V(0,0,-1),.systemMint,"Y"),(V(0,1,0),.systemBlue,"Z")]
        for (dir,color,label) in vectors {
            let rod=SCNNode(geometry:SCNCylinder(radius:CGFloat(diagonal*0.0016),height:CGFloat(span)))
            rod.geometry?.firstMaterial?.diffuse.contents=color
            rod.geometry?.firstMaterial?.lightingModel = .constant
            rod.simdPosition=dir*(span/2)
            rod.simdOrientation=simd_quatf(from:V(0,1,0),to:dir)
            root.addChildNode(rod)
            let glyph=SCNText(string:label,extrusionDepth:0)
            glyph.font=UIFont.boldSystemFont(ofSize:12)
            glyph.flatness=0.15
            glyph.firstMaterial?.lightingModel = .constant
            glyph.firstMaterial?.diffuse.contents=color
            let title=SCNNode(geometry:glyph)
            title.simdScale=V(repeating:diagonal/490)
            title.simdPosition=dir*(span*1.04)
            title.constraints=[SCNBillboardConstraint()]
            root.addChildNode(title)
        }
        return root
    }
}

struct OrientationStudio:View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var storage:Storage
    @Binding var project:Project
    let points:[Point]
    let didSave:()->Void
    @State private var displayed=[Point]()
    @State private var box=Bounds()
    @State private var staged=Alignment()
    @State private var history=[Alignment]()
    @State private var angle=ViewAngle.free
    @State private var role=SurfaceRole.wall
    @State private var correction:Float=0
    @State private var through=true
    @State private var grid=true
    @State private var turn=false
    @State private var key=UUID()
    @State private var busy=false
    @State private var status=""
    @State private var ask=false
    @State private var touched=false
    private var pitch:Float {project.voxelSize ?? 0.01}
    private var keepOriginal:Int {
        (project.sections ?? []).filter{staged.axes.transform($0)==nil}.count
    }
    private var instruction:String {
        switch role {
        case .wall:return "Eine gerade Wand antippen"
        case .floor:return "Boden antippen für Z = 0"
        case .base:return "Die Seite antippen, auf der das Objekt stehen soll"
        }
    }
    private var axisInfo:String {
        let reference=(project.scanAxes ?? ScanAxes()).followed(by:staged.axes)
        let value=atan2(-reference.right.z,reference.right.x)*180/Float.pi
        return String(format:"%.1f°    ·    Kamera auf %.3f m",value,reference.origin.y).replacingOccurrences(of:".",with:",")
    }
    private func replace(_ selection:Alignment,message:String,undo:Bool=false) {
        guard selection.axes.valid else {status="Ausrichtung nicht möglich";return}
        let input=points
        busy=true
        Task { @MainActor in
            let preview=await Task.detached(priority:.userInitiated) { ()->([Point],Bounds) in
                let step=max(1,(input.count+169999)/170000)
                var extent=Bounds()
                var sample=[Point]()
                sample.reserveCapacity(input.count/step+1)
                for j in stride(from:0,to:input.count,by:step) {
                    let p=selection.axes.applying(input[j])
                    extent.add(p.p)
                    sample.append(p)
                }
                return (sample,extent)
            }.value
            if !undo && !displayed.isEmpty {
                history.append(staged)
                if history.count>24 {history.removeFirst()}
            }
            staged=selection
            displayed=preview.0
            box=preview.1
            status=message
            key=UUID()
            busy=false
            touched=true
            #if targetEnvironment(simulator) && DEBUG
            if Fixture.mode=="axes" {
                if selection.ground && selection.wall {
                    Fixture.report("Room 28 degrees · selected wall · auto fit \(selection.count) patches · origin \(selection.axes.origin.y) m · Z=0")
                } else if undo {match()}
                else {Fixture.report("Missing room fit",error:true)}
            }
            #endif
        }
    }
    private func compose(_ edit:Alignment,_ message:String) {
        var next=edit
        next.axes=staged.axes.followed(by:edit.axes)
        if let hit=edit.picked {next.picked=edit.axes.move(hit)}
        if staged.ground && abs(edit.axes.origin.y)<0.00001 && edit.axes.up.y>0.999999 {next.ground=true}
        if staged.wall && edit.axes.right.x>0.999999 && edit.axes.up.y>0.999999 {next.wall=true}
        replace(next,message:message)
    }
    private func match(_ pick:(V,V)?=nil) {
        guard !busy,!points.isEmpty else {return}
        busy=true
        let current=staged.axes,original=points,request=role
        let voxel=pitch,extent=box
        let eye=current.move(project.scanAxes?.origin ?? .zero)
        Task { @MainActor in
            let edit=await Task.detached(priority:.userInitiated) { ()->Alignment? in
                let all=current == ScanAxes() ? original:original.map(current.applying)
                if let p=pick {
                    return Alignment.pick(all,pitch:voxel,hit:p.0,ray:p.1,role:request,extent:extent)
                }
                let match=Alignment.room(all,pitch:voxel,eyeY:eye.y)
                return match.usable ? match:nil
            }.value
            guard let edit else {
                status=pick==nil ? "Keine eindeutige Fläche · bitte antippen":"Keine passende Ebene · etwas weiter von der Kante tippen"
                busy=false
                return
            }
            if pick==nil {
                let found=edit.ground ? (edit.wall ? "Boden und Wand":"Boden"):"Wand"
                compose(edit,found+" erkannt")
            } else {
                let residual=String(format:"%.1f mm",edit.deviation*1000).replacingOccurrences(of:".",with:",")
                compose(edit,"\(edit.count.formatted()) Punkte · Streuung \(residual)")
            }
        }
    }
    private func save() {
        guard !busy else {return}
        busy=true
        let input=project,data=points,fit=staged
        Task { @MainActor in
            defer {busy=false}
            do {
                let copy=try await Task.detached(priority:.userInitiated) {try input.oriented(fit,points:data)}.value
                didSave()
                project=copy
                if storage.automatic {storage.backup(copy)}
                dismiss()
            } catch {status=error.localizedDescription}
        }
    }
    private func spin(_ degrees:Float) {
        guard abs(degrees)>0.001 else {return}
        compose(Alignment(axes:.yaw(degrees * .pi / 180)),"Drehung übernommen")
        correction=0
    }
    private var preview:some View {
        ZStack {
            if displayed.isEmpty {Color.black}
            else {
                Viewer(points:displayed,bounds:box,model:nil,measurement:$status,voxel:pitch,
                       references:staged.picked.map{[$0]} ?? [],onReference:{p,d in match((p,d))},
                       angle:angle,pointScale:1.28,fitView:true,hideBacks:through,showGrid:grid,gridAxes:true)
                    .id(key).clipped()
                VStack {
                    HStack {
                        Text(axisInfo).font(.caption.monospacedDigit()).padding(9).background(.black.opacity(0.7),in:Capsule())
                        Spacer()
                        Button {grid.toggle();key=UUID()} label:{
                            Image(systemName:grid ? "grid":"grid.circle").frame(width:42,height:42).background(.black.opacity(0.66),in:Circle())
                        }.accessibilityLabel("Koordinatengitter")
                    }
                    Spacer()
                    HStack {
                        Button {through.toggle()} label:{
                            Label(through ? "Durchblick":"Alle Seiten",systemImage:through ? "cube.transparent":"cube")
                        }
                        Spacer()
                        Menu {
                            ForEach(ViewAngle.allCases,id:\.self) { mode in
                                Button(mode.rawValue,systemImage:mode.symbol) {angle=mode;key=UUID()}
                            }
                        } label:{Label(angle.rawValue,systemImage:angle.symbol)}
                    }.font(.subheadline).buttonStyle(.bordered)
                }.padding(10)
            }
            if busy {ProgressView().padding(16).background(.regularMaterial,in:RoundedRectangle(cornerRadius:14))}
        }
    }
    private var controls:some View {
        VStack(spacing:12) {
            Text(status.isEmpty ? instruction:status)
                .font(.subheadline.weight(.medium)).multilineTextAlignment(.center).lineLimit(2)
                .frame(minHeight:33).minimumScaleFactor(0.78)
            Picker("Fläche auswählen",selection:$role) {
                ForEach([SurfaceRole.wall,.floor,.base],id:\.self) { item in Text(item.name).tag(item) }
            }.pickerStyle(.segmented).onChange(of:role) {_,_ in status="";turn=false}
            if turn {
                HStack {
                    Button {spin(-90)} label:{Image(systemName:"rotate.left")}.accessibilityLabel("90 Grad nach links")
                    Slider(value:$correction,in:-45...45,step:0.1,onEditingChanged:{ if !$0 {spin(correction)} })
                        .accessibilityLabel("Drehung in Grad")
                    Text(String(format:"%.1f°",correction)).font(.caption.monospacedDigit()).frame(width:48)
                    Button {spin(90)} label:{Image(systemName:"rotate.right")}.accessibilityLabel("90 Grad nach rechts")
                }
            }
            HStack(spacing:9) {
                Button {match()} label:{Label("Auto",systemImage:"wand.and.stars")}
                Button {turn.toggle()} label:{Label("Drehen",systemImage:"rotate.3d")}
                Menu {
                    Button("Horizontal zentrieren",systemImage:"scope") {
                        let shift=V(-box.center.x,0,-box.center.z)
                        compose(Alignment(axes:ScanAxes(origin:shift)),"In X und Y zentriert")
                    }
                    if let original=project.scanAxes {
                        Button("Achsen bei Scanstart",systemImage:"camera") {
                            replace(Alignment(axes:original.inverse,reset:true),message:"Zur ursprünglichen Kamera zurück")
                        }
                    }
                    Button("Zurücksetzen",systemImage:"arrow.counterclockwise") {
                        replace(Alignment(),message:"Vorschau zurückgesetzt")
                    }
                } label:{Image(systemName:"ellipsis").frame(minWidth:26,minHeight:26)}
                .accessibilityLabel("Weitere Werkzeuge")
                Spacer(minLength:0)
                Button {
                    if let last=history.popLast() {replace(last,message:"",undo:true)}
                } label:{Image(systemName:"arrow.uturn.backward")}.disabled(history.isEmpty)
                    .accessibilityLabel("Rückgängig")
            }.font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.75).buttonStyle(.bordered)
            Button {
                if keepOriginal>0 || points.count != project.count {ask=true}
                else {save()}
            } label:{
                Text("Als Kopie sichern").bold().frame(maxWidth:.infinity)
            }.primaryControl().controlSize(.large).disabled(staged.axes == ScanAxes() && !staged.reset)
        }.padding(.horizontal,16).padding(.bottom,10).padding(.top,4)
    }
    var body:some View {
        NavigationStack {
            VStack(spacing:0) {
                preview.frame(maxHeight:.infinity)
                controls
            }.disabled(busy)
            .navigationTitle("Ausrichten").navigationBarTitleDisplayMode(.inline)
            .toolbar {ToolbarItem(placement:.cancellationAction){Button("Schließen"){dismiss()}.disabled(busy)}}
            .confirmationDialog("Ausschnitt ausrichten?",isPresented:$ask) {
                Button("Kopie sichern") {save()}
            } message: {
                Text("Die Kopie enthält sichtbare Punkte und die ursprünglichen Bilder. \(keepOriginal) nicht mehr achsenparallele Schnitte bleiben im Original.")
            }
        }
        .onAppear {
            guard !touched else {return}
            role=project.radius==nil ? .wall:.base
            through=project.radius==nil
            replace(Alignment(),message:"",undo:true)
        }
    }
}
