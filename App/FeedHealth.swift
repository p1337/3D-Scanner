import Foundation

/// Local camera diagnostics. No image content or location leaves the scanner.
struct FeedHealth {
    var started: Double
    private(set) var lastFrame: Double?
    private(set) var lastGood: Double?
    private(set) var darkSince: Double?
    private(set) var missingDepthSince: Double?
    private(set) var insufficientSince: Double?
    private(set) var range: RangeProbe?
    private(set) var width = 0, height = 0, valid = 0
    private(set) var tracking = "Startet"
    private(set) var orientation = false
    private(set) var calibration = "Wartet"
    private(set) var dim = false
    private(set) var grayscale = false
    private(set) var readings=[SensorReport.Reading]()

    mutating func receive(at now: Double, width: Int, height: Int, valid: Int,
                          dim: Bool, grayscale: Bool, tracking: String, inertial: Bool, calibration: String,
                          probe: RangeProbe? = nil,keepHistory:Bool=false) {
        self.range = probe
        if valid>=80 {insufficientSince=nil}
        else if insufficientSince==nil {insufficientSince=now}
        self.lastFrame = now
        self.width = width
        self.height = height
        self.valid = valid
        self.dim = dim
        self.grayscale = grayscale
        self.tracking = tracking
        self.orientation = inertial
        self.calibration = calibration
        if keepHistory {
            let item=SensorReport.Reading(self)
            if let last=readings.last,last.milliseconds>item.milliseconds {readings.removeAll()}
            if readings.last?.milliseconds==item.milliseconds {readings.removeLast()}
            readings.removeAll {$0.milliseconds<item.milliseconds-30000}
            if readings.count>=96 {readings.removeFirst()}
            readings.append(item)
        } else if !readings.isEmpty {readings.removeAll()}
        if width==0 || height==0 {
            if missingDepthSince==nil { missingDepthSince = now }
        } else { missingDepthSince = nil }
        if valid>=80 {
            lastGood = now
            darkSince = nil
        } else if dim {
            if darkSince == nil { darkSince = now }
        } else { darkSince = nil }
    }

    var dimensions: String { width>0 ? "\(width) × \(height)" : "Wartet" }
    var samples: String {
        if width<=0 || height<=0 { return "Keine" }
        let percent=valid*100/(width*height)
        let text=(valid>0 && percent==0) ? "< 1":String(percent)
        return "\(valid.formatted()) · \(text) %"
    }
    var source: String { lastFrame == nil ? "Wartet" : grayscale ? "Tiefenbild" : "Kamera + Tiefe" }

    func missing(at now: Double) -> Bool {
        guard let lastGood else { return now-started >= 4 }
        return now-lastGood >= 1.8
    }

    func tryDirect(at now: Double, direct: Bool, recording: Bool) -> Bool {
        guard !direct && !recording else { return false }
        // Some AR sessions supply black frames without depth. Others never
        // deliver a first frame at all while visual tracking initializes.
        if let darkSince, now-darkSince >= 1.3 { return true }
        if let missingDepthSince,now-missingDepthSince>=3.2 { return true }
        // An apparently bright AR frame can still be all low-confidence.
        // Never switch sources while recording or on a transient dropout.
        if let since=insufficientSince,now-since>=4.5,
           range?.problem != .near,range?.problem != .far {return true}
        return now-(lastFrame ?? started) >= 4
    }

    func advice(now:Double,permissionDenied:Bool,previewOnly:Bool,weak:Bool) -> SensorAdvice {
        if permissionDenied {return .permission}
        if let lastFrame,now-lastFrame>=1.8 {return .stopped}
        if lastFrame == nil {return now-started>=4 ? .stopped:.waiting}
        if previewOnly || calibration=="Fehlt" {return .calibration}
        if width==0 || height==0 {return .noMap}
        if valid<80 {return range?.problem ?? .noReturn}
        return weak ? .flat:.ready
    }

    func summary(version: String, direct: Bool, status: String) -> String {
        var rows=["RaumScan "+version, direct ? "LiDAR direkt" : "Auto", status,
         "Quelle · "+source, "Tiefe · "+dimensions, "Gültige Punkte · "+samples,
         "Kalibrierung · "+calibration, "Tracking · "+tracking,
         "Bewegungsdaten · "+(orientation ? "ja" : "nein"),
         "Dunkel · "+(direct ? "ohne RGB" : (dim ? "ja" : "nein"))]
        if let range {
            rows.append("Stichprobe · \(range.count) Werte, \(range.accepted) gültig, \(range.near) zu nah, \(range.far) zu weit, \(range.rejected) unsicher, \(range.empty) leer")
        }
        return rows.joined(separator:"\n")
    }
}

/// A short local snapshot for cases where the scanner cannot create a
/// project at all. No raw image, pose, wall-clock time, device ID or
/// free-form status strings are retained. The timeline lives in RAM only.
struct SensorReport:Codable {
    enum Source:String,Codable {case ar,depth,pivot,seeking,waiting}
    enum Calibration:String,Codable {case ar,lidar,video,missing,waiting}
    struct Reading:Codable {
        let milliseconds,width,height,valid:Int
        let dim,gray,inertial:Bool
        let tracking:Source
        let calibration:Calibration
        let tested,accepted,near,far,rejected,empty:Int
        init(_ feed:FeedHealth) {
            milliseconds=SensorReport.elapsed((feed.lastFrame ?? feed.started)-feed.started)
            width=feed.width;height=feed.height;valid=feed.valid
            dim=feed.dim;gray=feed.grayscale;inertial=feed.orientation
            switch feed.tracking {
            case "ARKit":tracking = .ar
            case "Tiefenabgleich":tracking = .depth
            case "Standscan":tracking = .pivot
            case "Sucht":tracking = .seeking
            default:tracking = .waiting
            }
            switch feed.calibration {
            case "ARKit":calibration = .ar
            case "LiDAR":calibration = .lidar
            case "Videokalibrierung":calibration = .video
            case "Fehlt":calibration = .missing
            default:calibration = .waiting
            }
            let probe=feed.range ?? RangeProbe()
            tested=probe.count;accepted=probe.accepted;near=probe.near
            far=probe.far;rejected=probe.rejected;empty=probe.empty
        }
    }
    private static func elapsed(_ seconds:Double)->Int {
        guard seconds.isFinite else {return 0}
        return Int((min(86400,max(0,seconds))*1000).rounded())
    }
    let schema:Int,kind:String,exportBuild:Int,systemMajor:Int,systemMinor:Int
    let direct,needsMotion:Bool
    let reason:SensorAdvice
    let elapsedMS:Int
    let lastFrameMS:Int?
    let lastGoodMS:Int?
    let readings:[Reading]
    init(_ feed:FeedHealth,reason:SensorAdvice,direct:Bool,needsMotion:Bool,
         now:Double,includeHistory:Bool) {
        schema=2;kind="sensor"
        let system=ProcessInfo.processInfo.operatingSystemVersion
        exportBuild=Int(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "") ?? 0
        systemMajor=system.majorVersion;systemMinor=system.minorVersion
        self.direct=direct;self.needsMotion=needsMotion;self.reason=reason
        elapsedMS=Self.elapsed(now-feed.started)
        lastFrameMS=feed.lastFrame.map {Self.elapsed(now-$0)}
        lastGoodMS=includeHistory ? feed.lastGood.map {Self.elapsed(now-$0)} : nil
        if includeHistory && !feed.readings.isEmpty {
            let earliest=elapsedMS-30000
            readings=feed.readings.filter {$0.milliseconds>=earliest}
        } else {readings=feed.lastFrame==nil ? []:[Reading(feed)]}
    }
    func data()throws->Data {
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        return try encoder.encode(self)
    }
}

/// Sparse classification of rejected samples for live help only. The
/// calibrated, full-resolution depth pipeline retains its own acceptance test.
struct RangeProbe {
    var count=0, near=0, far=0, rejected=0, accepted=0
    var empty:Int {max(0,count-near-far-rejected-accepted)}
    var ratio:Int {accepted*100/max(1,count)}

    static func sample(_ data:UnsafeRawPointer,width:Int,height:Int,pitch:Int,
                       confidence:UnsafeRawPointer?,qualityPitch:Int,intrinsics k:SIMD4<Float>) -> Self? {
        guard width>=8,height>=8,width<=2048,height<=2048,width*height<=1500000,
              pitch>=width*4,pitch<=262144,confidence==nil || (qualityPitch>=width && qualityPitch<=262144),
              (0.01...12).contains(k.x),(0.01...12).contains(k.y),
              (0...1).contains(k.z),(0...1).contains(k.w) else {return nil}
        var result=Self()
        let dx=max(1,width/24),dy=max(1,height/18)
        for y in stride(from:dy/2,to:height,by:dy) {
            let py=((Float(y)+0.5)/Float(height)-k.w)/k.y
            for x in stride(from:dx/2,to:width,by:dx) {
                result.count+=1
                let z=data.loadUnaligned(fromByteOffset:pitch*y+4*x,as:Float.self)
                guard z.isFinite,z>0 else {continue}
                if z<0.2 {result.near+=1;continue}
                let px=((Float(x)+0.5)/Float(width)-k.z)/k.x
                if z>5 || z*z*(1+px*px+py*py)>25 {result.far+=1;continue}
                if let confidence,confidence.load(fromByteOffset:y*qualityPitch+x,as:UInt8.self)<1 {
                    result.rejected+=1
                } else {result.accepted+=1}
            }
        }
        return result
    }
    var problem:SensorAdvice {
        guard count>0 else {return .noReturn}
        let minimum=max(1,count/5)
        if near>=minimum && near>=far && near>=rejected {return .near}
        if far>=minimum && far>=rejected {return .far}
        if rejected>=minimum {return .lowConfidence}
        return .noReturn
    }
}

enum SensorAdvice:String,Codable {
    case waiting, permission, stopped, calibration, noMap, near, far, lowConfidence, noReturn, flat, ready
    var title:String {
        switch self {
        case .waiting:return "Sensor startet"
        case .permission:return "Kamerazugriff fehlt"
        case .stopped:return "Kein aktuelles Kamerasignal"
        case .calibration:return "Nur Vorschau"
        case .noMap:return "Keine Tiefenkarte"
        case .near:return "Zu nah am Motiv"
        case .far:return "Außerhalb von 5 m"
        case .lowConfidence:return "Tiefe unsicher"
        case .noReturn:return "Zu wenige Tiefenwerte"
        case .flat:return "Wenig Struktur"
        case .ready:return "Tiefe verfügbar"
        }
    }
    func suggestion(direct:Bool) -> String {
        switch self {
        case .waiting:return "Die Rückkamera auf eine Zimmerecke richten und kurz ruhig halten."
        case .permission:return "In den iPhone-Einstellungen den Kamerazugriff für RaumScan erlauben."
        case .stopped:return "Andere Kamera-Apps schließen. Prüfe, ob das iPhone sehr warm ist. Kamera erneut starten."
        case .calibration:return "Die Tiefe ist sichtbar, aber die Kameradaten für die räumliche Position fehlen. Kurz warten oder den Modus wechseln."
        case .noMap:return direct ? "Rückkamera und LiDAR freihalten. Bei Bedarf LiDAR neu starten." : "Eine Ecke anvisieren. Bei Dunkelheit „LiDAR S/W“ wählen oder das Licht einschalten."
        case .near:return "Mit der Kamera etwas zurückgehen. Halte mindestens 20 cm Abstand, bei kleinen Motiven zunächst etwa 50 cm."
        case .far:return "Näher an eine feste Oberfläche gehen. Für den ersten Versuch eine Ecke in 1 bis 3 m Abstand wählen."
        case .lowConfidence:return "Das iPhone ruhig halten. Eine matte Oberfläche anvisieren und bei Bedarf Licht einschalten."
        case .noReturn:return "Rückkamera und LiDAR freihalten. Eine matte Wand in 1 bis 3 m Abstand wählen. Glas und Spiegel meiden."
        case .flat:return "Eine Ecke oder einen Vorsprung mit ins Bild nehmen. Für reine Drehungen am festen Standort eignet sich der Standscan."
        case .ready:return "Mit dem roten Knopf starten. Die erste Kameraposition bleibt als Bezug gespeichert."
        }
    }
}

/// Debounce short LiDAR dropouts. Only transition events should cause haptics.
struct TrackingSignal {
    enum Event { case lost, recovered }
    private(set) var lost = false
    private var since: Double?
    private var stableSince: Double?
    mutating func receive(at t: Double,valid: Bool) -> Event? {
        if valid {
            since = nil
            if stableSince == nil { stableSince = t }
            if lost,t-(stableSince ?? t)>=0.18 {
                lost = false
                return .recovered
            }
        } else {
            stableSince = nil
            if since == nil { since = t }
            if !lost,t-(since ?? t)>=0.34 {
                lost = true
                return .lost
            }
        }
        return nil
    }
}

/// The raw Z image can remain visible during lens startup. Without calibration
/// it cannot set the origin, estimate the range to a ray, or contribute points.
enum RangePreview {
    private static let intensity: [UInt8] = (0...5000).map { mm in
        let t = Float(mm)*0.001
        return UInt8(min(255,max(35,275-104.5*log1p(t*1.6))))
    }
    static func render(_ source: UnsafeRawPointer,width: Int,height: Int,stride: Int) -> Data? {
        guard width>=8,height>=8,width<=2048,height<=2048,width*height<=1500000,
              stride>=width*4,stride<=262144 else { return nil }
        var result = Data(count:width*height)
        let count = result.withUnsafeMutableBytes { raw -> Int in
            let dst = raw.bindMemory(to:UInt8.self)
            var found = 0
            for y in 0..<height {
                for x in 0..<width {
                    let z = source.loadUnaligned(fromByteOffset:y*stride+x*4,as:Float.self)
                    if z>=0.2 && z<=5 {
                        found += 1
                        dst[y*width+x] = intensity[Int(z*1000)]
                    }
                }
            }
            return found>8 ? found:0
        }
        return count>0 ? result:nil
    }
}

/// 12 azimuth sectors in three elevation bands. A sector is credited only
/// while the object stays near the camera axis. The result describes where
/// the camera has been, not whether an occluded surface is complete.
struct ViewCoverage {
    var rows = [UInt16](repeating:0,count:3)
    var directions: Int { (rows[0]|rows[1]|rows[2]).nonzeroBitCount }
    var upper: Int { rows[0].nonzeroBitCount }
    var lower: Int { rows[2].nonzeroBitCount }
    var hint: String {
        if directions<5 { return "Langsam umrunden" }
        if upper<2 { return "Auch von oben" }
        if lower<2 { return "Auch von unten" }
        if directions<12 { return "Lücken ergänzen" }
        return "Rückseite prüfen"
    }
    mutating func update(camera: V, direction: V, target: V) {
        let v = camera-target
        let length = (v*v).sum().squareRoot()
        let forward = (direction*direction).sum().squareRoot()
        guard length>0.08 && length<7, forward>0.1, (-v*direction).sum()>0.78*length*forward else { return }
        let sine = v.y/length
        let row = sine>0.30 ? 0:sine < -0.30 ? 2:1
        let azimuth = atan2(v.x,v.z)+Float.pi
        let bin = Int((azimuth*6/Float.pi).rounded())%12
        rows[row] |= UInt16(1)<<max(0,bin)
    }
}

/// Only an explicit user action can resume recording after a background or
/// camera interruption. Require a continuous run of fresh matches first.
struct ResumeGate {
    private(set) var required = false
    private(set) var ready = false
    private var start: Double?
    private var prior: Double?
    private var samples = 0

    mutating func interrupt() {
        self = ResumeGate()
        required = true
    }
    mutating func observe(time: Double,matched: Bool) {
        guard required else {return}
        if !matched || !time.isFinite { interrupt();return }
        if let prior,time<=prior || time-prior>0.35 { interrupt() }
        prior = time
        if start==nil {start=time}
        samples += 1
        ready = samples>=3 && time-(start ?? time)>=0.18
    }
    mutating func resume(now: Double) -> Bool {
        guard required else {return true}
        guard ready,let t=prior,now>=t-0.1,now-t<=0.38 else {
            interrupt()
            return false
        }
        self = ResumeGate()
        return true
    }
}

/// A filtered depth buffer can occasionally remain empty despite a running
/// stream. Try the sensor output without temporal smoothing once before start.
enum DepthFilter: String, CaseIterable {
    case automatic = "Auto", smooth = "Glatt", unfiltered = "Ohne"
    var initial: Bool { self != .unfiltered }
    func retry(_ feed: FeedHealth,at now:Double,active: Bool,filtered:Bool) -> Bool {
        guard self == .automatic,filtered,!active,feed.width>0,feed.valid<80,
              let last=feed.lastFrame,now-last < 0.9 else {return false}
        return now-(feed.lastGood ?? feed.started)>2.1
    }
}
