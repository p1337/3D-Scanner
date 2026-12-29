import SwiftUI

enum ScanSubject:Int {case room,object,person}

struct AdjustmentBounds:PreferenceKey {
    static let defaultValue=CGRect.zero
    static func reduce(value:inout CGRect,nextValue:()->CGRect) {value=nextValue()}
}

struct ScanOptions:View {
    @Binding var spacing:Double
    @Binding var distance:Double
    @Binding var minimum:Int
    @Binding var subject:ScanSubject
    @Binding var filter:DepthFilter
    let direct:Bool
    enum Adjustment {case confidence,range,mask,pitch}
    @Binding var active:Adjustment?
    private func title(_ key:Adjustment)->String {
        switch key {
        case .confidence:return direct ? "Glättung":"Qualität"
        case .range:return "Reichweite"
        case .mask:return "Maske"
        case .pitch:return "Punktabstand"
        }
    }
    private var millimeters:Int {Int((spacing*1000).rounded())}
    private var quality:String {direct ? filter.rawValue:["Alle","Mittel","Hoch"][min(2,max(0,minimum))]}
    private var mask:String {subject == .room ? "Raum":subject == .person ? "Person":"Objekt"}
    private var length:String {Float(distance).scanDistance}
    @Environment(\.scanPalette) private var palette

    var body:some View {
        VStack(spacing:3) {
            if let active {
                HStack {
                    Text(title(active)).font(.caption.weight(.semibold))
                    Spacer()
                    Button {self.active=nil} label:{
                        Image(systemName:"chevron.down").font(.caption.bold()).frame(width:44,height:36).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Einklappen")
                }.padding(.leading,11)
                Group {
                    switch active {
                    case .confidence:
                        if direct {
                            Picker("LiDAR-Glättung",selection:$filter) {
                                ForEach(DepthFilter.allCases,id:\.self) {Text($0.rawValue).tag($0)}
                            }.pickerStyle(.segmented)
                        } else {
                            Picker("Mindestqualität",selection:$minimum) {
                                Text("Alle").tag(0)
                                Text("Ab mittel").tag(1)
                                Text("Nur hoch").tag(2)
                            }.pickerStyle(.segmented)
                        }
                    case .range:
                        HStack(spacing:12) {
                            Text("0,3 m")
                            Slider(value:$distance,in:0.3...5,step:0.1)
                                .accessibilityLabel("Maximale Entfernung").accessibilityValue(length)
                            Text("5 m")
                        }
                    case .pitch:
                        HStack(spacing:12) {
                            Text("5 mm")
                            Slider(value:Binding(get:{Double(millimeters)},set:{spacing=$0/1000}),in:5...50,step:1)
                                .accessibilityLabel("Punktabstand").accessibilityValue("\(millimeters) Millimeter")
                            Text("50 mm")
                        }
                    case .mask:
                        Picker("Scanbereich",selection:$subject) {
                            Text("Raum").tag(ScanSubject.room)
                            Text("Objekt").tag(ScanSubject.object)
                            if !direct {Text("Person").tag(ScanSubject.person)}
                        }.pickerStyle(.segmented)
                    }
                }.font(.caption.weight(.medium)).monospacedDigit().frame(minHeight:40)
                    .padding(.horizontal,10).padding(.bottom,5)
            }
            HStack(spacing:3) {
                tile(.confidence,quality,"chart.bar.fill")
                tile(.range,length,"arrow.left.and.right")
                tile(.mask,mask,subject == .person ? "person.fill":subject == .room ? "house":"viewfinder")
                tile(.pitch,"\(millimeters) mm","circle.grid.3x3.fill")
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.78),in:RoundedRectangle(cornerRadius:18))
        .overlay(RoundedRectangle(cornerRadius:18).stroke(.white.opacity(0.15)))
        .background(GeometryReader {proxy in
            Color.clear.preference(key:AdjustmentBounds.self,value:proxy.frame(in:.named("camera-hit")))
        })
        .padding(.horizontal,12)
        .tint(palette.ink)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityAction(.escape) {active=nil}
    }
    private func tile(_ key:Adjustment,_ value:String,_ symbol:String) -> some View {
        let selected=active==key
        return Button {
            active=selected ? nil:key
        } label:{
            HStack(spacing:4) {
                Image(systemName:symbol).font(.system(size:12,weight:.semibold))
                Text(value).font(.system(size:14,weight:.semibold,design:.rounded)).monospacedDigit()
            }
            .padding(.horizontal,3).lineLimit(1).minimumScaleFactor(0.72)
            .frame(maxWidth:.infinity,minHeight:44)
            .foregroundStyle(Color.white)
            .background(selected ? palette.fill:Color.white.opacity(0.10),in:RoundedRectangle(cornerRadius:14))
            .overlay {
                if selected {RoundedRectangle(cornerRadius:14).strokeBorder(palette.ink.opacity(0.86),lineWidth:1.25)}
            }
        }.buttonStyle(.plain)
        .accessibilityLabel(title(key)).accessibilityValue(value)
        .accessibilityHint(selected ? "Einklappen":"Einstellung öffnen")
        .accessibilityAddTraits(selected ? .isSelected:[])
        .accessibilityIdentifier("scan.adjust.\(key)")
    }
}

enum CoverStyle:Int,CaseIterable {
    case quality,depth,normals
    var name:String {
        switch self {case .quality:return "Qualität";case .depth:return "Tiefe";case .normals:return "Flächen"}
    }
}

struct CoverageKey:View {
    var style=CoverStyle.quality
    var body:some View {
        HStack(spacing:10) {
            switch style {
            case .depth:
                Text("Nah")
                Capsule().fill(LinearGradient(colors:[.pink,.purple,.indigo,.blue,.cyan,.mint],
                                              startPoint:.leading,endPoint:.trailing))
                    .frame(width:104,height:8)
                Text("Fern")
            case .normals:
                Label("Flächenrichtung",systemImage:"move.3d")
            case .quality:
                dot("Grob",Color(red:1,green:0.67,blue:0.16))
                dot("Erfasst",Color(red:0.15,green:0.57,blue:1))
                dot("Bestätigt",Color(red:0.10,green:0.95,blue:0.66))
            }
        }.font(.caption2.weight(.semibold))
    }
    private func dot(_ label:String,_ color:Color) -> some View {
        HStack(spacing:4) {Circle().fill(color).frame(width:8,height:8);Text(label)}
    }
}

struct ScanStatus:View {
    @ObservedObject var scanner:Scanner
    @Binding var coverage:Bool
    @Binding var style:CoverStyle
    let subject:ScanSubject
    let range:Double
    var body:some View {
        HStack(spacing:6) {
            if !scanner.pointsOnly {
                Button {coverage.toggle()} label:{
                    HStack(spacing:9) {
                        Image(systemName:coverage ? "eye.fill":"eye.slash")
                            .foregroundStyle(coverage ? Color.accentColor:Color.white)
                        if coverage {CoverageKey(style:style)}
                        else {Text("Abdeckung einblenden").font(.caption.bold())}
                    }
                    .padding(.horizontal,12).frame(minHeight:44)
                    .background(Color.black.opacity(0.73),in:Capsule())
                }.buttonStyle(.plain)
                .accessibilityLabel(coverage ? "Farbige Abdeckung ausblenden":"Farbige Abdeckung einblenden")
            }
            Menu {
                if !scanner.pointsOnly {
                    Picker("Einfärbung",selection:$style) {
                        ForEach(CoverStyle.allCases,id:\.self) {Text($0.name).tag($0)}
                    }.disabled(!coverage)
                }
                Section("Aufnahme") {
                    Text(subject == .room ? "Raum":subject == .object ? "Objekt":"Person")
                    Text("Reichweite \(Float(range).scanDistance)")
                    Text("Punktabstand \(Int((scanner.actualPitch*1000).rounded())) mm")
                    Text("\(scanner.corrections.formatted()) Bilder ausgerichtet")
                }
            } label:{
                Image(systemName:scanner.pointsOnly ? "info.circle":"paintpalette").font(.body.weight(.medium))
                    .frame(width:44,height:44).background(Color.black.opacity(0.73),in:Circle())
            }.accessibilityLabel(scanner.pointsOnly ? "Aufnahmedetails":"Einfärbung und Aufnahmedetails")
        }.lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal,8)
    }
}
