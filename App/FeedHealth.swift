import Foundation

/// Local camera diagnostics. No image content or location leaves the scanner.
struct FeedHealth {
    var started: Double
    private(set) var lastFrame: Double?
    private(set) var lastGood: Double?
    private(set) var darkSince: Double?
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
