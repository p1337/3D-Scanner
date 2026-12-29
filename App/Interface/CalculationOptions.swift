import SwiftUI

/// The same controls are reachable from the model button and a print preview.
/// In the print preview a closed body is mandatory, including without a base.
struct CalculationOptions: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scanPalette) private var palette
    @State private var solid:Bool
    @State private var settings:PrintSettings
    @State private var photos:Bool
    @State private var heightText:String
    @FocusState private var typing:Bool
    let hasPhotos:Bool
    let originalHeight:Double
    let printingOnly:Bool
    let apply:(ModelQuality,Bool,PrintSettings?,Bool)->Void

    init(quality:ModelQuality,photos:Bool,hasPhotos:Bool,originalHeight:Double,
         current:PrintSettings?,printingOnly:Bool=false,
         apply:@escaping (ModelQuality,Bool,PrintSettings?,Bool)->Void) {
        self.apply=apply
        self.hasPhotos=hasPhotos
        self.originalHeight=originalHeight
        self.printingOnly=printingOnly
        var plan=current ?? PrintSettings.suggested(for:originalHeight)
        if current==nil {plan.detail=quality.rawValue}
        _solid=State(initialValue:current != nil || printingOnly)
        _settings=State(initialValue:plan)
        _photos=State(initialValue:photos)
        _heightText=State(initialValue:Self.millimetres(plan.height))
    }
    private static func millimetres(_ value:Double)->String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
    }
    private var valid:Bool { !solid || settings.valid }
    private func commit(_ run:Bool) {
        guard valid else {return}
        typing=false
        apply(ModelQuality(rawValue:settings.detail) ?? .standard,photos,solid ? settings:nil,run)
        dismiss()
    }
    private var stand:Binding<Bool> {
        Binding(get:{settings.stand},set:{ value in
            if value {solid=true}
            settings.stand=value
        })
    }
    private var closeHoles:Binding<Bool> {
        Binding(get:{solid},set:{ value in
            solid=value
            if !value {settings.stand=false}
        })
    }
    private var height:some View {
        HStack {
            Text("Motivhöhe")
            Spacer()
            TextField("mm",text:$heightText)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .monospacedDigit().frame(minWidth:62,maxWidth:112)
                .focused($typing).accessibilityIdentifier("print.height")
                .onChange(of:heightText) { _,input in
                    let text=input.trimmingCharacters(in:.whitespacesAndNewlines)
                    settings.height=Double(text.replacingOccurrences(of:",",with:".")) ?? 0
                }
            Text("mm").foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var printRows:some View {
        if solid {
            Section {
                height
                if !settings.valid {
                    Text("Motivhöhe von 5 bis 5.000 mm wählen.").font(.footnote).foregroundStyle(.orange)
                }
                Picker("3MF-Farben",selection:$settings.colors) {
                    Text("Eine").tag(0)
                    ForEach([2,3,4,5,6,8],id:\.self) { Text("Bis zu \($0)").tag($0) }
                }
                Picker("Lückenschluss",selection:$settings.bridge) {
                    Text("Klein").tag(0)
                    Text("Normal").tag(1)
                    Text("Stark").tag(2)
                }
            } footer:{
                if (5...5000).contains(originalHeight) {
                    Button("Originalhöhe übernehmen · \(Self.millimetres(originalHeight)) mm") {
                        heightText=Self.millimetres(originalHeight)
                        typing=false
                    }
                }
            }
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Qualität",selection:$settings.detail) {
                        ForEach(ModelQuality.allCases,id:\.self) { tier in Text(tier.name).tag(tier.rawValue) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("calculation.quality")
                    if hasPhotos && !solid {Toggle("Fototextur",isOn:$photos)}
                }
                Section {
                    if printingOnly {
                        Label("Geschlossenes Volumen",systemImage:"checkmark.seal").foregroundStyle(palette.ink)
                    } else {
                        Toggle("Löcher schließen",isOn:closeHoles).accessibilityIdentifier("print.closed")
                    }
                    Toggle(isOn:stand) {
                        VStack(alignment:.leading,spacing:3) {
                            Text("Runder Sockel")
                            Text("5 mm hoch · Ø 1,5 × Schatten").font(.caption).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("print.stand")
                        .accessibilityHint("Verbinden mit einem runden Sockel. Der Durchmesser ist das 1,5-Fache des kleinsten Kreises um den Schatten des Motivs.")
                } header:{Text("3D-Druck")}
                printRows
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge:.bottom) {
                Button {commit(true)} label:{
                    HStack(spacing:8) {
                        Image(systemName:solid ? "printer":"cube.fill")
                        Text("Berechnen")
                        if solid && settings.valid {
                            Text("· \(Self.millimetres(settings.totalHeight)) mm").monospacedDigit()
                        }
                    }.font(.headline).frame(maxWidth:.infinity,minHeight:32)
                }.primaryControl().controlSize(.large).disabled(!valid)
                    .accessibilityIdentifier("calculation.run")
                    .padding(.horizontal).padding(.bottom,10).padding(.top,6).background(.bar)
            }
            .navigationTitle(printingOnly ? "Druckoptionen":"Berechnung").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button {dismiss()} label:{ Image(systemName:"xmark") }.accessibilityLabel("Abbrechen")
                }
                if !printingOnly {
                    ToolbarItem(placement:.confirmationAction) {Button("Fertig"){commit(false)}.disabled(!valid)}
                }
                ToolbarItemGroup(placement:.keyboard) {Spacer();Button("Fertig"){typing=false}}
            }
        }
        .presentationDetents([.height(580),.large])
        .presentationDragIndicator(.visible)
        #if targetEnvironment(simulator) && DEBUG
        .onAppear {
            if Fixture.mode=="printOptions" {
                Fixture.report("Calculation settings · close \(solid) · round \(settings.stand) · total \(settings.totalHeight) mm")
            }
        }
        #endif
    }
}
