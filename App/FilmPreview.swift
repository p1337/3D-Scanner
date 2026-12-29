import SwiftUI

struct FilmPreview:View {
    let scene:FilmScene
    let sample:FilmSample
    let failed:()->Void
    @Environment(\.scenePhase) private var phase
    @State private var displayed:CGImage?
    @State private var pending:FilmSample?
    @State private var frames:FilmFrames?
    @State private var task:Task<Void,Never>?
    @State private var generation=UUID()

    // At most one frame in flight and one requested position. Fast scrubbing
    // drops intermediate positions, never the final camera or the first frame.
    private func request() {
        pending=sample
        guard task==nil,phase != .background else {return}
        let renderer=frames ?? FilmFrames(scene)
        frames=renderer
        let key=generation
        task=Task { @MainActor in
            defer {if generation==key {task=nil}}
            do {
                while let next=pending,!Task.isCancelled {
                    pending=nil
                    let image=try await renderer.render(next.camera,look:next.look)
                    try Task.checkCancellation()
                    displayed=image
                }
            } catch is CancellationError {}
            catch {if !Task.isCancelled {failed()}}
        }
    }

    private func suspend() {
        generation=UUID()
        task?.cancel()
        task=nil
        pending=nil
    }

    var body:some View {
        Color(red:0.041,green:0.06,blue:0.081)
            .overlay {
                if let displayed {Image(decorative:displayed,scale:1).resizable()}
                else {ProgressView()}
            }
            .onAppear {request()}
            .onChange(of:sample){_,_ in request()}
            .onChange(of:phase){_,value in
                if value == .active {request()} else {suspend()}
            }
            .onDisappear {suspend()}
    }
}

/// Both preview surfaces accept the same drag and pinch. Move in screen
/// coordinates, then express the displacement in the model's normalized bounds.
struct FilmCanvas:View {
    let scene:FilmScene
    let plan:FilmPlan
    let position:Double
    @Binding var edit:FilmSettings
    let move:Bool
    let touched:()->Void
    let failed:()->Void
    @State private var anchor:FilmSettings?
    @State private var initialZoom:Float?
    private func drag(_ size:CGSize) -> some Gesture {
        DragGesture(minimumDistance:3)
            .onChanged {value in
                guard edit.motion != .path else {return}
                if anchor==nil {touched();anchor=edit}
                guard let anchor else {return}
                let scale=Float(max(1,min(size.width,size.height)))
                let dx=Float(value.translation.width)/scale,dy=Float(value.translation.height)/scale
                if move {
                    let axes=plan.sample(position).camera.attitude
                    let delta=(axes.up*dy-axes.right*dx)*(plan.diagonal*0.72/max(0.35,edit.zoom))
                    for i in 0..<3 {
                        let shift=delta[i]/max(plan.span[i],0.001)
                        edit.framing[i]=min(0.85,max(-0.85,anchor.framing[i]+shift))
                    }
                } else {
                    edit.start=(anchor.start-dx*155).truncatingRemainder(dividingBy:360)
                    edit.tilt=min(87,max(-87,anchor.tilt+dy*100))
                }
            }
            .onEnded {_ in anchor=nil}
    }
    private var pinch:some Gesture {
        MagnifyGesture().onChanged {event in
            if initialZoom==nil {touched();initialZoom=edit.zoom}
            edit.zoom=min(5,max(0.35,(initialZoom ?? 1)*Float(event.magnification)))
        }.onEnded {_ in initialZoom=nil}
    }
    var body:some View {
        GeometryReader { geo in
            FilmPreview(scene:scene,sample:plan.sample(position),failed:failed)
                .id(ObjectIdentifier(scene))
                .contentShape(Rectangle())
                .gesture(drag(geo.size))
                .simultaneousGesture(pinch)
        }
        .aspectRatio(CGFloat(plan.aspect),contentMode:.fit)
        .clipShape(RoundedRectangle(cornerRadius:14))
        .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(.white.opacity(0.15)))
        .accessibilityLabel("Filmvorschau")
    }
}

struct CameraControls:View {
    @Binding var edit:FilmSettings
    @Binding var move:Bool
    let reset:()->Void
    var body:some View {
        HStack(spacing:8) {
            if edit.motion != .path {
                Picker("Geste",selection:$move) {
                    Text("Drehen").tag(false)
                    Text("Verschieben").tag(true)
                }.pickerStyle(.segmented)
            }
            Spacer(minLength:0)
            Text(String(format:"%.2f×",edit.zoom))
                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                .accessibilityLabel("Zoom \(Int(edit.zoom*100)) Prozent")
            Button(action:reset) { Image(systemName:"arrow.counterclockwise").frame(width:40,height:40) }
                .accessibilityLabel("Bildausschnitt zurücksetzen")
        }.frame(minHeight:40)
    }
}
