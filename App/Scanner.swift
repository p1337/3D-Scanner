import ARKit
import CoreLocation
import CoreMotion
import SwiftUI

func geometry(_ points: [Point]) -> SCNGeometry {
    let vertices = SCNGeometrySource(vertices: points.map { SCNVector3($0.p.x, $0.p.y, $0.p.z) })
    let colors = points.flatMap { [Float($0.rgb.x)/255, Float($0.rgb.y)/255, Float($0.rgb.z)/255, Float(1)] }
    let source = SCNGeometrySource(data: colors.withUnsafeBytes { Data($0) }, semantic: .color,
        vectorCount: points.count, usesFloatComponents: true, componentsPerVector: 4,
        bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
    let element = SCNGeometryElement(data: nil, primitiveType: .point, primitiveCount: points.count, bytesPerIndex: 0)
    element.pointSize = 0.012
    element.minimumPointScreenSpaceRadius = 1.5
    element.maximumPointScreenSpaceRadius = 6
    let mesh = SCNGeometry(sources: [vertices,source], elements: [element])
    let material = SCNMaterial()
    material.lightingModel = .constant
    mesh.materials = [material]
    return mesh
}

final class Scanner: NSObject, ObservableObject, ARSessionDelegate, CLLocationManagerDelegate {
    let view = ARSCNView()
    private let altimeter = CMAltimeter()
    private var altitude: CMAltitudeData?
    private var initialHeading: CLHeading?
    private let gps = CLLocationManager()
    private let queue = DispatchQueue(label: "RaumScan.depth")
    private var cloud = Cloud()
    private var origin: simd_float4x4?
    private var last = -Double.infinity
    private var recording = false
    private var fix: Fix?
    private var shown = 0
    @Published var count = 0
    @Published var status = "Kamera wird vorbereitet"
    @Published var active = false
    @Published var busy = false
    @Published var accuracy: Double?
    @Published var error: String?
    func prepare() {
        guard ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) else {
            status = "LiDAR erforderlich"
            return
        }
        let config = ARWorldTrackingConfiguration()
        config.frameSemantics = .sceneDepth
        config.worldAlignment = .gravity
        view.session.delegateQueue = queue
        view.session.delegate = self
        view.session.run(config)
        gps.delegate = self
        gps.desiredAccuracy = kCLLocationAccuracyReduced
        gps.requestWhenInUseAuthorization()
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
            if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, l.horizontalAccuracy >= 0, abs(l.timestamp.timeIntervalSinceNow) < 120 else { return }
        fix = Fix(latitude: l.coordinate.latitude, longitude: l.coordinate.longitude,
                  accuracy: l.horizontalAccuracy, time: l.timestamp)
        accuracy = l.horizontalAccuracy
    }
    func close() {
        UIApplication.shared.isIdleTimerDisabled = false
        view.session.pause()
        gps.stopUpdatingLocation()
        gps.stopUpdatingHeading()
        altimeter.stopRelativeAltitudeUpdates()
    }
    // All mutable point, origin and journal state belongs to the AR delegate queue.
    private var draft: Draft?
    private var journalOK = true
    private var stopped = false
    private var sampleTime = 0.0
    private var sampleCount = 0
    private var background: Any?
    @Published var paused = false
    @Published var pointsOnly = false
    @Published var name: String?
    @Published var distance = "Bis 5 m"
    @Published var performance = "LiDAR"
    var ready: Bool { status == "Bereit" }
    var hint: String {
        if busy { return "Projekt wird gesichert …" }
        if paused { return "Pausiert · Position halten" }
        if !active && ready { return "Start Scan legt ein neues Projekt an" }
        return status
    }

    func togglePoints() {
        if !pointsOnly {
            background = view.scene.background.contents
            view.scene.background.contents = UIColor.black
        } else { view.scene.background.contents = background }
        pointsOnly.toggle()
    }
    func togglePause() {
        guard active && !busy else { return }
        paused.toggle()
        let resume = !paused
        queue.async {
            guard !self.stopped else {
                DispatchQueue.main.async { self.paused = false }
                return
            }
            self.sampleTime = 0
            self.sampleCount = 0
            self.recording = resume
        }
    }
    func start(radius: Float?) {
        guard !active, ready, !busy else { return }
        let newDraft: Draft
        do { newDraft = try Draft(radius: radius, location: fix) }
        catch { self.error = error.localizedDescription; return }
        active = true
        name = newDraft.project.name
        UIApplication.shared.isIdleTimerDisabled = true
        if let heading = gps.heading, heading.headingAccuracy >= 0,
           abs(heading.timestamp.timeIntervalSinceNow) < 5 { initialHeading = heading }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                if let data { self?.altitude = data }
            }
        }
        queue.async {
            self.draft = newDraft
            self.cloud.radius = radius
            self.recording = true
        }
    }
    func discard(done: @escaping () -> Void) {
        busy = true
        queue.async {
            self.recording = false
            do {
                try self.draft?.discard()
                DispatchQueue.main.async { done() }
            } catch {
                DispatchQueue.main.async { self.error = error.localizedDescription; self.busy = false }
            }
        }
    }
    func save(done: @escaping (Project) -> Void) {
        guard !busy else { return }
        busy = true
        let location = fix, heading = initialHeading, reading = altitude
        queue.async {
            self.recording = false
            self.stopped = true
            do {
                guard let draft = self.draft else { throw ScanError.empty }
                let project = try draft.finish(points: self.cloud.points, bounds: self.cloud.extent,
                    location: location, heading: heading?.magneticHeading, accuracy: heading?.headingAccuracy,
                    height: reading?.relativeAltitude.doubleValue, pressure: reading?.pressure.doubleValue)
                DispatchQueue.main.async { done(project) }
            } catch {
                DispatchQueue.main.async {
                    self.error = error.localizedDescription
                    self.paused = false
                    self.busy = false
                    self.status = "Speichern erneut versuchen"
                }
            }
        }
    }
    private func message(_ text: String) {
        DispatchQueue.main.async { if self.status != text { self.status = text } }
    }
    func session(_ session: ARSession, didFailWithError error: Error) {
        recording = false
        stopped = true
        message(error.localizedDescription)
    }
    func sessionWasInterrupted(_ session: ARSession) {
        guard draft != nil else { return }
        stopped = true
        recording = false
        DispatchQueue.main.async { self.paused = false }
        message("Unterbrochen · bisherigen Scan sichern")
    }
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard !stopped, frame.timestamp - last >= (recording ? 0.045 : 0.15) else { return }
        last = frame.timestamp
        guard case .normal = frame.camera.trackingState else { message("Langsam bewegen · Tracking sucht"); return }
        guard !recording || cloud.points.count < Cloud.limit else { message("Punktlimit erreicht · sichern"); return }
        guard let depth = frame.sceneDepth, let confidence = depth.confidenceMap else { message("Warte auf LiDAR"); return }

        let map = depth.depthMap, image = frame.capturedImage
        guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else {
            message("Unbekanntes Farbformat"); return
        }
        let buffers = [map, confidence, image]
        var locked = [CVPixelBuffer]()
        defer { for b in locked { CVPixelBufferUnlockBaseAddress(b, .readOnly) } }
        for b in buffers {
            guard CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return }
            locked.append(b)
        }
        guard let z = CVPixelBufferGetBaseAddress(map), let quality = CVPixelBufferGetBaseAddress(confidence),
              let yPlane = CVPixelBufferGetBaseAddressOfPlane(image, 0),
              let uv = CVPixelBufferGetBaseAddressOfPlane(image, 1) else { return }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        let zw = CVPixelBufferGetBytesPerRow(map), qw = CVPixelBufferGetBytesPerRow(confidence)
        let yw = CVPixelBufferGetBytesPerRowOfPlane(image, 0), uvw = CVPixelBufferGetBytesPerRowOfPlane(image, 1)
        let sx = Float(CVPixelBufferGetWidth(image))/Float(w), sy = Float(CVPixelBufferGetHeight(image))/Float(h)
        let k = frame.camera.intrinsics, pose = frame.camera.transform
        func depthAt(_ x: Int,_ y: Int) -> Float? {
            guard quality.load(fromByteOffset: y*qw+x, as: UInt8.self) >= 1 else { return nil }
            let d = z.load(fromByteOffset: y*zw+x*4, as: Float.self)
            return (0.2...5).contains(d) ? d : nil
        }
        guard recording else {
            if draft == nil {
                let readout = depthAt(w/2,h/2).map { String(format: "%.2f m", $0).replacingOccurrences(of: ".", with: ",") }
                DispatchQueue.main.async { self.distance = readout ?? "Bis 5 m" }
                message("Bereit")
            }
            return
        }
        func local(_ x: Int,_ y: Int,_ d: Float) -> V {
            let u = (Float(x)+0.5)*sx-0.5, v = (Float(y)+0.5)*sy-0.5
            return V((u-k[2].x)*d/k[0].x, (k[2].y-v)*d/k[1].y, -d)
        }
        if origin == nil {
            let back = V(pose[2].x, 0, pose[2].z)
            guard simd_length(back) > 0.05 else { message("Kamera etwas anheben"); return }
            let axis = simd_normalize(back)
            let base = simd_float4x4(columns: (SIMD4(axis.z,0,-axis.x,0), SIMD4(0,1,0,0), SIMD4(axis,0), pose[3]))
            if cloud.radius != nil {
                guard let d = depthAt(w/2,h/2) else { message("Objekt im Fadenkreuz erfassen"); return }
                let firstPose: simd_float4x4 = simd_mul(base.inverse, pose)
                let hit: SIMD4<Float> = simd_mul(firstPose, SIMD4<Float>(local(w/2,h/2,d), 1))
                cloud.target = V(hit.x,hit.y,hit.z)
            }
            origin = base
        }
        guard let base = origin else { return }
        let transform = base.inverse * pose
        func color(_ x: Int,_ y: Int) -> SIMD3<UInt8> {
            let i = Int((Float(x)+0.5)*sx), j = Int((Float(y)+0.5)*sy)
            let l = Float(yPlane.load(fromByteOffset: j*yw+i, as: UInt8.self))
            let offset = j/2*uvw+i/2*2
            let cb = Float(uv.load(fromByteOffset: offset, as: UInt8.self))-128
            let cr = Float(uv.load(fromByteOffset: offset+1, as: UInt8.self))-128
            func byte(_ f: Float) -> UInt8 { UInt8(clamping: Int(f.rounded())) }
            return SIMD3(byte(l+1.402*cr),byte(l-0.344136*cb-0.714136*cr),byte(l+1.772*cb))
        }
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: 0, to: w, by: 2) {
                guard let d = depthAt(x,y) else { continue }
                let p = local(x,y,d)
                guard simd_length_squared(p) <= 25 else { continue }
                let q: SIMD4<Float> = simd_mul(transform, SIMD4<Float>(p, 1))
                cloud.insert(V(q.x,q.y,q.z), color: color(x,y))
            }
        }
        if sampleTime == 0 { sampleTime = frame.timestamp }
        sampleCount += 1
        let window = frame.timestamp - sampleTime
        if window >= 1 {
            let hz = Int((Double(sampleCount)/window).rounded())
            DispatchQueue.main.async { self.performance = "LiDAR · \(hz) Hz" }
            sampleCount = 0
            sampleTime = frame.timestamp
        }
        let n = cloud.points.count
        message(n == 0 ? "Kein gültiger Messpunkt" : "Aufnahme · bis 5 m")
        guard n > shown else { return }
        let batch = Array(cloud.points[shown..<n])
        if journalOK {
            do { try draft?.append(batch) }
            catch {
                journalOK = false
                DispatchQueue.main.async { self.error = "Zwischenspeichern fehlgeschlagen. Bitte Scan stoppen und Speicher überprüfen." }
            }
        }
        let mesh = geometry(batch)
        shown = n
        DispatchQueue.main.async {
            let node = SCNNode(geometry: mesh)
            node.simdTransform = base
            self.view.scene.rootNode.addChildNode(node)
            self.count = n
        }
    }
}
