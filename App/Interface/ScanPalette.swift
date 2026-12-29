import SwiftUI

/// The signal colors for recording, quality and errors have fixed meanings.
/// These pairs are only for actions on the dark UI and their selected state.
enum ScanPalette:String,CaseIterable {
    case deep="Tiefblau",cornflower="Kornblume",sage="Salbei",plum="Pflaume",slate="Graphit"
    static let key="scanAccent"
    var pair:(UInt32,UInt32) {
        switch self {
        case .deep:return (0x004260,0x9CCFF4)
        case .cornflower:return (0x324D89,0xADC7FF)
        case .sage:return (0x32564B,0xACD8C1)
        case .plum:return (0x583D69,0xD6B6F1)
        case .slate:return (0x41464F,0xD0D6DF)
        }
    }
    private func srgb(_ hex:UInt32) -> Color {
        Color(.sRGB,red:Double(hex>>16)/255,green:Double((hex>>8)&255)/255,blue:Double(hex&255)/255)
    }
    var fill:Color {srgb(pair.0)}
    var ink:Color {srgb(pair.1)}
}

private struct PaletteKey:EnvironmentKey {static let defaultValue=ScanPalette.deep}
extension EnvironmentValues {
    var scanPalette:ScanPalette {
        get {self[PaletteKey.self]}
        set {self[PaletteKey.self]=newValue}
    }
}
private struct AccentTheme:ViewModifier {
    @AppStorage(ScanPalette.key) private var palette=ScanPalette.deep
    func body(content:Content) -> some View {
        content.environment(\.scanPalette,palette).accentColor(palette.ink).tint(palette.ink)
    }
}
private struct PrimaryControl:ViewModifier {
    @Environment(\.scanPalette) private var palette
    func body(content:Content) -> some View {
        content.buttonStyle(.borderedProminent).tint(palette.fill).foregroundStyle(.white)
    }
}
extension View {
    func scanTheme() -> some View {modifier(AccentTheme())}
    func primaryControl() -> some View {modifier(PrimaryControl())}
}

struct PaletteControls:View {
    @AppStorage(ScanPalette.key) private var selected=ScanPalette.deep
    var body:some View {
        VStack(spacing:8) {
            HStack {
                Text("Akzentfarbe")
                Spacer()
                Text(selected.rawValue).foregroundStyle(selected.ink)
            }
            HStack(spacing:9) {
                ForEach(ScanPalette.allCases,id:\.self) { shade in
                    Button {selected=shade} label:{
                        Capsule().fill(shade.fill)
                            .overlay(Capsule().strokeBorder(shade.ink.opacity(selected==shade ? 1:0.38),
                                                            lineWidth:selected==shade ? 2:1))
                            .overlay {
                                if selected==shade {Image(systemName:"checkmark").font(.body.bold()).foregroundStyle(.white)}
                            }
                            .frame(maxWidth:.infinity).frame(height:38).padding(.vertical,3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(shade.rawValue)
                    .accessibilityAddTraits(selected==shade ? .isSelected:[])
                }
            }
        }.padding(.vertical,4)
    }
}
