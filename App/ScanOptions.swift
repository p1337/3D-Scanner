import SwiftUI

enum ScanSubject:Int {case room,object,person}

struct ScanOptions:View {
    @Binding var spacing:Double
    @Binding var distance:Double
    @Binding var minimum:Int
    @Binding var subject:ScanSubject
    @Binding var filter:DepthFilter
    let direct:Bool
    enum Adjustment {case confidence,range,mask,pitch}
    @State private var active:Adjustment = .range
    private var millimeters:Int {Int((spacing*1000).rounded())}
    private var quality:String {direct ? filter.rawValue:["Alle","Mittel","Hoch"][min(2,max(0,minimum))]}
    private var mask:String {subject == .room ? "Raum":subject == .person ? "Person":"Objekt"}
    private var length:String {Float(distance).scanDistance}
    @Environment(\.scanPalette) private var palette

    var body:some View {
        VStack(spacing:6) {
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
            }.font(.caption.weight(.medium)).monospacedDigit().frame(minHeight:38)
                .padding(.horizontal,12)
            HStack(spacing:4) {
                tile(.confidence,direct ? "Glättung":"Qualität",quality,"chart.bar.fill")
                tile(.range,"Reichweite",length,"arrow.left.and.right")
                tile(.mask,"Maske",mask,subject == .person ? "person.fill":subject == .room ? "house":"viewfinder")
                tile(.pitch,"Punktabstand","\(millimeters) mm","circle.grid.3x3.fill")
            }
        }
        .padding(6)
        .background(Color.black.opacity(0.74),in:RoundedRectangle(cornerRadius:20))
        .overlay(RoundedRectangle(cornerRadius:20).stroke(.white.opacity(0.15)))
        .padding(.horizontal,12)
        .tint(palette.ink)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
    private func tile(_ key:Adjustment,_ title:String,_ value:String,_ symbol:String) -> some View {
        let selected=active==key
        return Button {
            active=key
        } label:{
            VStack(spacing:3) {
                HStack(spacing:4) {
                    Image(systemName:symbol).font(.system(size:12,weight:.semibold))
                    Text(value).font(.system(size:15,weight:.semibold,design:.rounded)).monospacedDigit()
                }
                Text(title).font(.system(size:11,weight:.medium))
                    .foregroundStyle(Color.white.opacity(selected ? 0.92:0.73))
            }
            .padding(.horizontal,3).lineLimit(1).minimumScaleFactor(0.72)
            .frame(maxWidth:.infinity,minHeight:52)
            .foregroundStyle(Color.white)
            .background(selected ? palette.fill:Color.white.opacity(0.10),in:RoundedRectangle(cornerRadius:14))
            .overlay {
                if selected {RoundedRectangle(cornerRadius:14).strokeBorder(palette.ink.opacity(0.86),lineWidth:1.25)}
            }
        }.buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityValue(value)
        .accessibilityAddTraits(selected ? .isSelected:[])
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
        VStack(spacing:6) {
            if !scanner.pointsOnly {
                HStack(spacing:6) {
                Button {coverage.toggle()} label:{
                    HStack(spacing:9) {
                        Image(systemName:coverage ? "eye.fill":"eye.slash")
                            .foregroundStyle(coverage ? Color.accentColor:Color.white)
                        if coverage {CoverageKey(style:style)}
                        else {Text("Abdeckung einblenden").font(.caption.bold())}
                    }
                    .padding(.horizontal,14).frame(minHeight:39)
                    .background(Color.black.opacity(0.73),in:Capsule())
                }.buttonStyle(.plain)
                .accessibilityLabel(coverage ? "Farbige Abdeckung ausblenden":"Farbige Abdeckung einblenden")
                if coverage {
                    Menu {
                        Picker("Einfärbung",selection:$style) {
                            ForEach(CoverStyle.allCases,id:\.self) {Text($0.name).tag($0)}
                        }
                    } label:{
                        Image(systemName:"paintpalette").font(.body.weight(.medium))
                            .frame(width:43,height:43).background(Color.black.opacity(0.73),in:Circle())
                    }.accessibilityLabel("Einfärbung auswählen")
                }
                }
            }
            HStack(spacing:8) {
                Text(subject == .room ? "Raum":subject == .object ? "Objekt":"Person")
                Text("·")
                Text(Float(range).scanDistance)
                Text("·")
                Text("\(Int((scanner.actualPitch*1000).rounded())) mm")
                if scanner.corrections>0 {
                    Label(scanner.corrections.formatted(),systemImage:"scope")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel("\(scanner.corrections) Bilder ausgerichtet")
                }
            }.font(.caption.monospacedDigit().weight(.medium)).foregroundStyle(.white.opacity(0.85))
        }
    }
}
