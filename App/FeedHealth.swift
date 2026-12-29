import Foundation

/// Local camera diagnostics. No image content or location leaves the scanner.
struct FeedHealth {
    var started: Double
    private(set) var lastFrame: Double?
    private(set) var lastGood: Double?
    private(set) var darkSince: Double?
    private(set) var missingDepthSince: Double?
    private(set) var width = 0, height = 0, valid = 0
    private(set) var tracking = "Startet"
    private(set) var orientation = false
    private(set) var calibration = "Wartet"
    private(set) var dim = false
    private(set) var grayscale = false

    mutating func receive(at now: Double, width: Int, height: Int, valid: Int,
                          dim: Bool, grayscale: Bool, tracking: String, inertial: Bool, calibration: String) {
        self.lastFrame = now
        self.width = width
        self.height = height
        self.valid = valid
        self.dim = dim
        self.grayscale = grayscale
        self.tracking = tracking
        self.orientation = inertial
        self.calibration = calibration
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
        return "\(valid.formatted()) · \(valid*100/(width*height)) %"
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
        return now-(lastFrame ?? started) >= 4
    }

    func summary(version: String, direct: Bool, status: String) -> String {
        ["RaumScan "+version, direct ? "LiDAR direkt" : "Auto", status,
         "Quelle · "+source, "Tiefe · "+dimensions, "Gültige Punkte · "+samples,
         "Kalibrierung · "+calibration, "Tracking · "+tracking,
         "Bewegungsdaten · "+(orientation ? "ja" : "nein"),
         "Dunkel · "+(dim ? "ja" : "nein")].joined(separator:"\n")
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
