import SwiftUI

@main
struct RaumScan: App {
    var body: some Scene {
        WindowGroup {
            #if targetEnvironment(simulator) && DEBUG
            if Fixture.mode != nil {
                SimulatorHarness()
            } else { ScannerHome().preferredColorScheme(.dark).scanTheme() }
            #elseif os(iOS)
            ScannerHome().preferredColorScheme(.dark).scanTheme()
            #else
            SampleHome()
            #endif
        }
    }
}

struct ScanControls: View {
    var active: Bool
    var paused: Bool
    var pointsOnly: Bool
    var depthOnly = false
    var room: Bool
    var ready: Bool
    var primary: () -> Void
    var left: () -> Void
    var right: () -> Void
    var select: (Bool) -> Void
    var unavailable: (() -> Void)? = nil
    var adjustment: AnyView? = nil

    @Environment(\.scanPalette) private var palette
    var red: Color { Color(red: 1, green: 0.18, blue: 0.22) }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 550
            ZStack {
                VStack(spacing: 0) {
                    #if !os(iOS)
                    Text("DEMO · Beispieldaten").font(.caption.bold()).padding(.top,14)
                    #endif
                    Spacer()
                    if let adjustment {
                        adjustment
                    } else if !active {
                        HStack(spacing: 4) {
                            mode("Objekt", false)
                            mode("Raum", true)
                        }.padding(4).background(Color.white.opacity(0.13)).clipShape(Capsule())
                    }
                    HStack(spacing: 0) {
                        side(active ? (paused ? "Weiter" : "Pause") : "Projekte",
                             active ? (paused ? "play.fill" : "pause.fill") : "folder", left)
                        Button(action: { if ready { primary() } else { unavailable?() } }) {
                            VStack(spacing: 8) {
                                ZStack {
                                    Circle().stroke(Color.white, lineWidth: 3)
                                    if active {
                                        RoundedRectangle(cornerRadius: 8).fill(red).frame(width: 33, height: 33)
                                    } else {
                                        Circle().fill(red).padding(6)
                                    }
                                }.frame(width: compact ? 62 : 80, height: compact ? 62 : 80)
                            }.frame(width: 116).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!ready && unavailable == nil).opacity(ready ? 1 : 0.62)
                        .accessibilityLabel(active ? "Stopp" : ready ? "Start Scan":"Sensorcheck öffnen")
                        .accessibilityHint(active || !ready ? "":"Legt ein neues Projekt an")
                        side(active ? (pointsOnly ? (depthOnly ? "Tiefe":"Kamera") : "Punkte") : "Optionen",
                             active ? (pointsOnly ? (depthOnly ? "circle.lefthalf.filled":"camera") : "cube") : "slider.horizontal.3", right)
                    }.padding(.top, compact ? 6 : 13).padding(.bottom, compact ? 6 : 14)
                }
            }.foregroundColor(.white)
        }
    }

    private func side(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.title2).frame(width: 48,height: 48)
                    .background(Color.white.opacity(0.12)).clipShape(Circle())
            }.frame(maxWidth: .infinity)
        }.buttonStyle(.plain).accessibilityLabel(title)
    }

    private func mode(_ label: String, _ isRoom: Bool) -> some View {
        Button { select(isRoom) } label: {
            Text(label).font(.subheadline).bold()
                .frame(width: 90, height: 33)
                .foregroundColor(.white)
                .background(room == isRoom ? palette.fill : Color.clear).clipShape(Capsule())
        }.buttonStyle(.plain)
    }
}

struct ViewfinderShade: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Color.black.opacity(0.78),Color.clear],startPoint:.top,endPoint:.bottom)
            Color.clear
            LinearGradient(colors: [Color.clear,Color.black.opacity(0.95),Color.black],startPoint:.top,endPoint:.bottom)
        }.ignoresSafeArea().allowsHitTesting(false)
    }
}
