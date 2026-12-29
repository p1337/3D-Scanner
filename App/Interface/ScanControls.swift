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
    var title: String
    var status: String
    var distance: String
    var info: String
    var primary: () -> Void
    var left: () -> Void
    var right: () -> Void
    var select: (Bool) -> Void
    var unavailable: (() -> Void)? = nil
    var adjustment: AnyView? = nil
    var showCrosshair=true

    @Environment(\.scanPalette) private var palette
    var accent: Color { palette.ink }
    var red: Color { Color(red: 1, green: 0.18, blue: 0.22) }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 550
            ZStack {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Circle().fill(active ? red : accent).frame(width: 9, height: 9)
                        Text(title).font(.headline).bold().lineLimit(1)
                        Spacer()
                        Text(info).font(.caption).bold().foregroundColor(accent)
                    }.padding(.horizontal, 22).padding(.top, 14)
                    Spacer()
                    if !compact && !distance.isEmpty {
                        Text(distance).font(.subheadline).bold()
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(Color.black.opacity(0.52)).clipShape(Capsule())
                            .padding(.bottom, 12)
                    }
                    if !status.isEmpty {
                        Text(status).font(.subheadline).lineLimit(2)
                            .multilineTextAlignment(.center).padding(.horizontal,14)
                            .shadow(color:.black,radius:2).padding(.bottom,compact ? 5:8)
                    }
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
                                Text(active ? "Stopp" : "Start Scan").font(.subheadline).bold()
                            }.frame(width: 116).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!ready && unavailable == nil).opacity(ready ? 1 : 0.62)
                        .accessibilityLabel(active ? "Stopp" : ready ? "Start Scan":"Sensorcheck öffnen")
                        .accessibilityHint(active || !ready ? "":"Legt ein neues Projekt an")
                        side(active ? (pointsOnly ? (depthOnly ? "Tiefe":"Kamera") : "Punkte") : "Optionen",
                             active ? (pointsOnly ? (depthOnly ? "circle.lefthalf.filled":"camera") : "cube") : "slider.horizontal.3", right)
                    }.padding(.top, compact ? 6 : 13).padding(.bottom, compact ? 6 : 14)
                }
                if !compact && showCrosshair {
                    ZStack {
                        Rectangle().fill(Color.white).frame(width: 18,height: 2)
                        Rectangle().fill(Color.white).frame(width: 2,height: 18)
                    }.allowsHitTesting(false)
                }
            }.foregroundColor(.white)
        }
    }

    private func side(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.title2).frame(width: 48,height: 48)
                    .background(Color.white.opacity(0.12)).clipShape(Circle())
                Text(title).font(.caption)
            }.frame(maxWidth: .infinity)
        }.buttonStyle(.plain)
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
