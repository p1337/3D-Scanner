#if !os(iOS)
import SwiftUI

struct SampleHome: View {
    @State private var active = false
    @State private var room = false
    @State private var paused = false
    @State private var pointsOnly = false
    @State private var screen = 0
    @State private var count = 0
    @State private var radius = 1
    @State private var selected = 0
    @State private var angle = 0
    @State private var projects: [Bool] = []

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if screen == 0 {
                SampleScene(dots: active, dark: pointsOnly, room: room, angle: 0).ignoresSafeArea()
                ViewfinderShade()
                ScanControls(active: active, paused: paused, pointsOnly: pointsOnly, room: room, ready: true,
                    title: active ? "Scan \(count)" : "RaumScan",
                    status: active ? (paused ? "Aufnahme pausiert" : "Langsam um das Objekt bewegen") : "Start Scan legt ein neues Projekt an",
                    distance: active ? (room ? "164.820 Punkte" : "86.450 Punkte") : "1,24 m",
                    info: "DEMO · Beispieldaten",
                    primary: {
                        if active {
                            active = false
                            selected = count
                            screen = 1
                            angle = 0
                        } else {
                            count += 1
                            projects.append(room)
                            active = true
                            paused = false
                            pointsOnly = false
                        }
                    }, left: { if active { paused.toggle() } else { screen = 2 } },
                    right: { if active { pointsOnly.toggle() } else { screen = 3 } },
                    select: { room = $0 })
            } else if screen == 1 {
                SampleScene(dots: true, dark: true, room: projects[selected-1], angle: angle).ignoresSafeArea()
                VStack(spacing: 20) {
                    Text("Scan \(selected)").font(.title).bold()
                    Text("Demoprojekt · Farbige Punktwolke").font(.subheadline)
                    Spacer()
                    Button("Ansicht drehen") { angle = (angle+1)%8 }.buttonStyle(.bordered)
                    HStack(spacing: 24) {
                        Button("Projekte") { screen = 2 }
                        Button("Neuer Scan") { screen = 0 }.buttonStyle(.borderedProminent)
                    }
                }.padding(28)
            } else {
                VStack(spacing: 18) {
                    Text(screen == 2 ? "Projekte" : "Optionen").font(.title).bold()
                    if screen == 2 {
                        if count == 0 { Text("Starte deinen ersten Scan.") }
                        ScrollView {
                            VStack(spacing: 12) {
                                ForEach(0..<count, id: \.self) { i in
                                    Button("Scan \(i+1)   ·   " + (projects[i] ? "Raum" : "Objekt")) {
                                        selected = i+1
                                        angle = 0
                                        screen = 1
                                    }.buttonStyle(.bordered)
                                }
                            }
                        }
                    } else {
                        Text("Objektradius")
                        HStack {
                            ForEach(0..<3, id: \.self) { i in
                                Button((i == radius ? "✓ " : "") + ["0,5 m","1 m","2 m"][i]) {
                                    radius = i
                                    room = false
                                }.buttonStyle(.bordered)
                            }
                        }
                        Text("Im Raummodus werden Punkte bis 5 m Entfernung erfasst.").font(.subheadline)
                    }
                    Spacer()
                    Text("Demo · Projekte bleiben bis zum Neuladen erhalten.").font(.caption)
                    Button("Zur Kamera") { screen = 0 }.buttonStyle(.borderedProminent)
                }.padding(24)
            }
        }.foregroundColor(.white)
    }
}

// A small lathed test object and pedestal. The same 3D samples are used
// in the live illustration and in the rotating point view.
struct SampleScene: View {
    let dots: Bool
    let dark: Bool
    let room: Bool
    let angle: Int
    var clay: Color { Color(red:0.92,green:0.43,blue:0.25) }
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let scale = min(w/395, h/780)
            ZStack {
                if !dark {
                    LinearGradient(colors:[Color(red:0.19,green:0.26,blue:0.27),Color(red:0.54,green:0.60,blue:0.58)],startPoint:.leading,endPoint:.trailing)
                    Path { p in
                        p.move(to: CGPoint(x:w*0.68,y:0))
                        p.addLine(to:CGPoint(x:w,y:0))
                        p.addLine(to:CGPoint(x:w,y:h*0.35))
                        p.addLine(to:CGPoint(x:0,y:h*0.62))
                        p.addLine(to:CGPoint(x:0,y:h*0.31))
                        p.closeSubpath()
                    }.fill(Color(red:1,green:0.92,blue:0.71).opacity(0.26))
                    Rectangle().fill(Color.black.opacity(0.12)).frame(width: 4,height: h).offset(x:-w*0.36)
                    Rectangle().fill(Color.white.opacity(0.14)).frame(width: 2,height: h).offset(x:-w*0.36+3)
                    ZStack {
                        Rectangle().fill(LinearGradient(colors:[Color(red:0.25,green:0.23,blue:0.19),Color(red:0.67,green:0.61,blue:0.51)],startPoint:.leading,endPoint:.trailing))
                            .frame(width:316,height:400).offset(y:306)
                        Ellipse().fill(Color(red:0.78,green:0.74,blue:0.65)).frame(width:316,height:78).offset(y:106)
                        Ellipse().fill(Color.black.opacity(0.19)).frame(width:174,height:45).offset(x:-32,y:105)
                        Ellipse().fill(Color.black.opacity(0.22)).frame(width:124,height:29).offset(y:102)
                        vase.fill(LinearGradient(colors:[Color(red:0.32,green:0.12,blue:0.08),clay,Color(red:1,green:0.67,blue:0.40),clay],startPoint:.leading,endPoint:.trailing))
                        grooves.stroke(Color.black.opacity(0.13),lineWidth:1.6)
                        Ellipse().fill(Color(red:1,green:0.72,blue:0.52)).frame(width:88,height:21).offset(y:-131)
                        Ellipse().fill(Color(red:0.36,green:0.13,blue:0.08)).frame(width:77,height:15).offset(y:-130)
                    }.frame(width:340,height:420).scaleEffect(scale).offset(y:-h*0.085)
                } else {
                    Color(red:0.034,green:0.066,blue:0.075)
                }
                if dots {
                    ZStack {
                        if room { roomCloud.fill(Color(red:0.59,green:0.78,blue:0.76).opacity(0.8)) }
                        surface(0).fill(Color(red:0.70,green:0.29,blue:0.16))
                        surface(1).fill(Color(red:0.99,green:0.53,blue:0.26))
                        surface(2).fill(Color(red:1,green:0.77,blue:0.51))
                    }.frame(width:340,height:420).scaleEffect(scale).offset(y:-h*0.085)
                }
                if !dark {
                    corners.stroke(Color.white.opacity(0.9),lineWidth:2).frame(width:340,height:420).scaleEffect(scale).offset(y:-h*0.085)
                }
            }.frame(width:w,height:h)
        }.allowsHitTesting(false)
    }

    var corners: Path {
        Path { p in
            for i in [1,-1] {
                for j in [1,-1] {
                    p.move(to:CGPoint(x:170+i*99,y:200+j*153))
                    p.addLine(to:CGPoint(x:170+i*122,y:200+j*153))
                    p.addLine(to:CGPoint(x:170+i*122,y:200+j*130))
                }
            }
        }
    }

    // Width at each section of the ceramic vessel.
    func radiusAt(_ i: Int) -> Double {
        let t = Double(i)/80.0
        if t < 0.22 { return 44 - 13 * t }
        if t < 0.58 {
            let f = (t-0.22)/0.36
            return 41.14 + 55 * f*f*(3-2*f)
        }
        let f = (t-0.58)/0.42
        return 96.14 - 46 * f*f
    }
    var vase: Path {
        Path { p in
            p.move(to: CGPoint(x:126,y:79))
            for i in 0...80 { p.addLine(to:CGPoint(x:170-radiusAt(i),y:79+Double(i)*2.9)) }
            p.addQuadCurve(to: CGPoint(x:220,y:311), control:CGPoint(x:170,y:329))
            for i in 0...80 { p.addLine(to:CGPoint(x:170+radiusAt(80-i),y:311-Double(i)*2.9)) }
            p.closeSubpath()
        }
    }
    var grooves: Path {
        Path { p in
            for j in -12...12 {
                let t = Double(j)/12.5
                for i in 0...80 {
                    let pt = CGPoint(x:170+radiusAt(i)*t, y:79+Double(i)*2.9+8*(1-t*t))
                    if i==0 { p.move(to:pt) } else { p.addLine(to:pt) }
                }
            }
        }
    }
    func surface(_ band: Int) -> Path {
        let cs = [1.0,0.707,0,-0.707,-1,-0.707,0,0.707][angle]
        let sn = [0.0,0.707,1,0.707,0,-0.707,-1,-0.707][angle]
        return Path { p in
            for i in 0...80 {
                let r = radiusAt(i)
                for j in -24...24 {
                    let t = Double(j)/24
                    let z = (1-t*t).squareRoot()
                    let shade = t < -0.5 ? 0 : (t < 0.15 || t > 0.85 ? 1 : 2)
                    if shade == band {
                        let x = 170+r*(t*cs-z*sn)
                        let y = 79+Double(i)*2.9 + (t*sn+z*cs)*r*0.18
                        p.addEllipse(in:CGRect(x:x-1,y:y-1,width:2.1,height:2.1))
                    }
                }
            }
        }
    }
    var roomCloud: Path {
        Path { p in
            for i in 0...47 {
                for j in 0...54 {
                    let x = Double(i)*7+5
                    let y = Double(j)*7
                    if y > 320 || x < 68 || x > 272 || y < 54 {
                        p.addEllipse(in:CGRect(x:x,y:y,width:1.7,height:1.7))
                    }
                }
            }
        }
    }
}
#endif
