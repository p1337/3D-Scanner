import ARKit
import AVFoundation
import CoreLocation
import CoreMotion
import SwiftUI

// Source pixels are sRGB, whereas SceneKit consumes linear vertex colours.
// Convert only display buffers. File formats retain their own colour spaces.
let displayRGB: [Float] = (0...255).map { value -> Float in
    let x = Float(value)/255
    return x<=0.04045 ? x/12.92 : pow((x+0.055)/1.055,2.4)
}

private let liveDepthRGB: [Float] = (0...255).map { i in
    displayRGB[min(255,40+i)]
}

func geometry<C: Collection>(_ points: C, voxel: Float = 0.01, depthOnly: Bool = false) -> SCNGeometry where C.Element == Point {
    // One contiguous vertex/color buffer rather than an allocation for every color.
    let ramp = depthOnly ? liveDepthRGB : displayRGB
    let stride = 28
    var buffer = Data(count:points.count*stride)
    buffer.withUnsafeMutableBytes { raw in
        let floats = raw.bindMemory(to:Float.self)
        var i = 0
        for p in points {
            floats[i] = p.p.x
            floats[i+1] = p.p.y
            floats[i+2] = p.p.z
            floats[i+3] = ramp[Int(p.rgb.x)]
            floats[i+4] = ramp[Int(p.rgb.y)]
            floats[i+5] = ramp[Int(p.rgb.z)]
            floats[i+6] = 1
            i += 7
        }
    }
    let vertices = SCNGeometrySource(data:buffer,semantic:.vertex,vectorCount:points.count,
        usesFloatComponents:true,componentsPerVector:3,bytesPerComponent:4,dataOffset:0,dataStride:stride)
    let colors = SCNGeometrySource(data:buffer,semantic:.color,vectorCount:points.count,
        usesFloatComponents:true,componentsPerVector:4,bytesPerComponent:4,dataOffset:12,dataStride:stride)
    let element = SCNGeometryElement(data:nil,primitiveType:.point,primitiveCount:points.count,bytesPerIndex:0)
    element.pointSize = CGFloat(max(0.001,min(0.09,voxel*(depthOnly ? 1.65:1.15))))
    element.minimumPointScreenSpaceRadius = depthOnly ? 3.8:1.5
    element.maximumPointScreenSpaceRadius = depthOnly ? 12:6
    let mesh = SCNGeometry(sources:[vertices,colors],elements:[element])
    let material = SCNMaterial()
    material.lightingModel = .constant
    mesh.materials = [material]
    return mesh
}

final class Scanner: NSObject, ObservableObject, ARSessionDelegate, CLLocationManagerDelegate {
    let direct: Bool

    init(forceDirect: Bool = false) {
        let explicit = UserDefaults.standard.bool(forKey:"directLiDAR")
        #if targetEnvironment(simulator) && DEBUG
        direct = Fixture.mode == "depth" || Fixture.mode == "darkScan" || Fixture.mode == "pivot" || Fixture.mode == "liveColor" || explicit || forceDirect
        #else
        direct = explicit || forceDirect
        #endif
        super.init()
    }
    let lamp = ScanLight()
    private lazy var arView = ARSCNView()
    private lazy var depthView: SCNView = {
        let v = SCNView()
        v.scene = SCNScene()
        v.backgroundColor = .black
        let cam = SCNNode()
        cam.camera = SCNCamera()
        cam.camera?.zNear = 0.01
        cam.camera?.zFar = 150
        cam.camera?.projectionDirection = .vertical
        v.scene?.rootNode.addChildNode(cam)
        v.pointOfView = cam
        return v
    }()
    var view: SCNView { direct ? depthView : arView }
    private let cloudRoot = SCNNode()
    private var currentChunk: SCNNode?
    private let raw = DirectLiDAR()
    private let motion = MotionFeed()
    private let altimeter = CMAltimeter()
    private var altitude: CMAltitudeData?
    private var initialHeading: CLHeading?
    private let gps = CLLocationManager()
    private var fix: Fix?
    private var visible = false
    private var background: Any?
    private let ingress = DispatchQueue(label:"RaumScan.ingress",qos:.userInteractive)
    private let queue = DispatchQueue(label:"RaumScan.depth",qos:.userInitiated)
    private let slot = DispatchSemaphore(value:1)

    // Single-owner scan state. ARKit and AVFoundation hand off at most one frame.
    private var cloud = Cloud()
    private let tracking = DepthTracker()
    private var pivot: PivotTracker?
    private var signal = TrackingSignal()
    private var resumeGate = ResumeGate()
    @Published private(set) var recovering = false
    @Published private(set) var alignedAfterPause = false
    @Published private(set) var filtered = true
    private var filterMode: DepthFilter = .automatic
    @Published var weakStructure = false
    @Published var trackingLost = false
    @Published var recoveryCount = 0
    private var last = -Double.infinity
    private var lastRender = -Double.infinity
    private var chunkStart = 0
    private var recording = false
    private var draft: Draft?
    private var recorder: Recorder?
    private var photoRequest: UUID?
    @Published var awaitingPhoto = false
    @Published var photoStatus = ""
    private var lastPhotoMessage: UUID?
    private var journalOK = true
    private var adaptive = false
    private var stopped = false
    private var sampleTime = 0.0
    private var sampleCount = 0
    private var gauge = LightGauge()
    private lazy var projector = DepthProjector()
    private var scratch = [ProjectedPoint]()
    private let foreground = Foreground()
    private var useVision = true
    private var maskStart: Double?
    private var lastMessage = ""
    private var lastPreview = -Double.infinity
    private var wasGray = false
    private var wasDark = false
    private var forceGray = false
    private var lastHealth = -Double.infinity
    private var lastValidPreview = -Double.infinity
    @Published private(set) var health = FeedHealth(started:ProcessInfo.processInfo.systemUptime)
    private var firstScanTime: Double?
    private var guide = ScanMap()
    private var liveOrbit = true

    func setOverview(_ enabled:Bool) {
        queue.async { self.liveOrbit=enabled }
    }
    private var lastMap = -Double.infinity
    @Published var scanMap: ScanMap?
    @Published var switchSuggested = false
    @Published var timeout = false

    @Published var count = 0
    @Published var savedImages = 0
    @Published var imageNote: String?
    @Published var status = "Kamera wird vorbereitet"
    @Published var active = false
    @Published var busy = false
    @Published var accuracy: Double?
    @Published var error: String?
    @Published var paused = false
    @Published var pointsOnly = false
    @Published var name: String?
    @Published var distance = "Bis 5 m"
    @Published var performance = "LiDAR"
    @Published var dark = false
    @Published var grayscale = false
    @Published var depthImage: UIImage?
    @Published var previewOnly = false
    @Published var permissionDenied = false

    var ready: Bool { status == "Bereit" && !timeout && !previewOnly }
    var advice:SensorAdvice {
        health.advice(now:ProcessInfo.processInfo.systemUptime,permissionDenied:permissionDenied,
                      previewOnly:previewOnly,weak:weakStructure)
    }
    var hint: String {
        if busy { return "Projekt wird gesichert …" }
        if paused && recovering {
            return alignedAfterPause && !timeout ? "Position erkannt · mit Weiter fortsetzen":"Unterbrochen · zur letzten Position zurück oder sichern"
        }
        if paused { return "Pausiert · Position halten" }
        if active && timeout && !status.hasPrefix("Unterbrochen") {
            return "Kein Tiefensignal · anhalten oder sichern"
        }
        if !active && ready {
            if weakStructure { return "Wenig Struktur · eine Ecke oder Kante ins Bild nehmen" }
            if grayscale { return "LiDAR in S/W · nah hell, fern dunkel" }
            return "Start Scan legt ein neues Projekt an"
        }
        return status
    }

    func prepare() {
        guard !visible else { return }
        visible = true
        #if targetEnvironment(simulator) && DEBUG
        if Fixture.mode == "liveColor" {
            Task { @MainActor in await self.exerciseColorSession() }
            return
        }
        if Fixture.mode == "pivot" {
            Task { @MainActor in await self.exercisePivotSession() }
            return
        }
        if Fixture.mode == "darkScan" {
            Task { @MainActor in await self.exerciseDepthSession() }
            return
        }
        if Fixture.mode == "depth" {
            do {
                let image = try Fixture.sensor()
                show(image,gray:true,dark:true,time:1)
                process(depth:image,input:nil,ar:nil,reliable:false,time:1,hot:false)
                let cloud = Cloud()
                var scratch = [ProjectedPoint]()
                guard let pose = tracking.next(depth:image,time:1,ar:nil,motion:nil) else { throw ScanError.empty }
                image.merge(into:cloud,pose:pose.camera,scratch:&scratch)
                guard cloud.points.count > 5000 else { throw ScanError.empty }
                try Fixture.recovery(image)
                Fixture.report("Tracking recovered · LiDAR S/W · \(image.value.count) depths, \(cloud.points.count) grayscale points")
            } catch { Fixture.report(String(describing:error),error:true) }
            return
        }
        #endif
        switch AVCaptureDevice.authorizationStatus(for:.video) {
        case .authorized: launch()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for:.video) { [weak self] allowed in
                DispatchQueue.main.async {
                    guard let self, self.visible else { return }
                    if allowed { self.launch() } else { self.denied() }
                }
            }
        default: denied()
        }
    }

    private func denied() {
        status = "Kamerazugriff erforderlich"
        permissionDenied = true
    }

    private func launch() {
        forceGray = UserDefaults.standard.bool(forKey:"forceGray")
        view.scene?.rootNode.addChildNode(cloudRoot)
        health = FeedHealth(started:ProcessInfo.processInfo.systemUptime)
        checkFeed()
        if direct {
            grayscale = true
            raw.receive = { [weak self] data,time,lens in self?.receiveDirect(data,time:time,lens:lens) }
            raw.failure = { [weak self] message in
                DispatchQueue.main.async { self?.status = message }
            }
            raw.interrupted = { [weak self] in self?.interruptCapture() }
            filterMode = DepthFilter(rawValue:UserDefaults.standard.string(forKey:"depthFilter") ?? "") ?? .automatic
            filtered = filterMode.initial
            raw.start(filtered:filtered)
        } else {
            guard ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) else {
                status = "LiDAR erforderlich"
                return
            }
            let config = ARWorldTrackingConfiguration()
            config.frameSemantics = .sceneDepth
            config.worldAlignment = .gravity
            config.isLightEstimationEnabled = true
            arView.session.delegateQueue = ingress
            arView.session.delegate = self
            arView.session.run(config)
        }
        gps.delegate = self
        gps.desiredAccuracy = kCLLocationAccuracyReduced
        gps.requestWhenInUseAuthorization()
        motion.start()
    }

    func setFilter(_ mode:DepthFilter) {
        guard direct && !active else {return}
        filterMode = mode
        filtered = mode.initial
        raw.filter(filtered)
    }

    func returnedToApp() {
        guard visible else {return}
        if direct {raw.wake()}
        if active {UIApplication.shared.isIdleTimerDisabled = true}
    }

    func setGray(_ enabled: Bool) { queue.async { self.forceGray = enabled } }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if visible && (manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways) {
            manager.startUpdatingLocation()
            if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
        } else {
            fix = nil
            accuracy = nil
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, l.horizontalAccuracy >= 0, abs(l.timestamp.timeIntervalSinceNow) < 120 else { return }
        fix = Fix(latitude: l.coordinate.latitude, longitude: l.coordinate.longitude,
                  accuracy: l.horizontalAccuracy, time: l.timestamp)
        accuracy = l.horizontalAccuracy
    }
    func close() {
        guard visible else { return }
        visible = false
        UIApplication.shared.isIdleTimerDisabled = false
        lamp.stop()
        if direct { raw.stop() } else { arView.session.pause() }
        gps.stopUpdatingLocation()
        gps.stopUpdatingHeading()
        altimeter.stopRelativeAltitudeUpdates()
        motion.stop()
    }

    func togglePoints() {
        if !direct, !pointsOnly {
            background = arView.scene.background.contents
            arView.scene.background.contents = UIColor.black
        } else if !direct { arView.scene.background.contents = background }
        pointsOnly.toggle()
    }
    /// A manual photo is paired only with a fresh, accepted depth pose. Never
    /// take an unrelated shot after a tracking outage or a long pause.
    func takePhoto() {
        guard active && !busy && !paused && !awaitingPhoto else { return }
        awaitingPhoto = true
        photoStatus = ""
        let request = UUID()
        queue.async {
            self.photoRequest = request
            self.queue.asyncAfter(deadline:.now()+1.25) { [weak self] in
                guard let self,self.photoRequest == request else { return }
                self.photoRequest = nil
                self.photoFeedback("Kein Einzelbild · kurz still halten")
            }
        }
    }
    private func photoFeedback(_ text: String) {
        DispatchQueue.main.async {
            let id = UUID()
            self.lastPhotoMessage = id
            self.awaitingPhoto = false
            self.photoStatus = text
            self.queue.asyncAfter(deadline:.now()+1.4) {
                DispatchQueue.main.async {
                    if self.lastPhotoMessage == id { self.photoStatus = "" }
                }
            }
        }
    }
    func togglePause(at time:Double = ProcessInfo.processInfo.systemUptime) {
        guard active && !busy else { return }
        if paused && recovering && (!alignedAfterPause || timeout) {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        let resume = paused
        if !recovering {paused.toggle()}
        queue.async {
            guard !self.stopped else {
                DispatchQueue.main.async { self.paused = false }
                return
            }
            if resume && self.resumeGate.required {
                guard self.resumeGate.resume(now:time) else {
                    DispatchQueue.main.async {self.alignedAfterPause=false;self.paused=true}
                    return
                }
                DispatchQueue.main.async {
                    self.recovering=false
                    self.alignedAfterPause=false
                    self.paused=false
                }
            }
            self.sampleTime = 0
            self.sampleCount = 0
            self.recording = resume
            if !resume && self.photoRequest != nil {
                self.photoRequest = nil
                self.photoFeedback("")
            }
        }
    }
    func start(radius: Float?, spacing: Float, vision: Bool, frequency: Int, adaptive: Bool,station: Bool = false) {
        guard !active, ready, !busy else { return }
        let fixed = station && direct && radius == nil
        let newDraft: Draft
        do { newDraft = try Draft(radius:radius,location:fix,voxel:spacing,fixedStation:fixed) }
        catch { self.error = error.localizedDescription; return }
        active = true
        name = newDraft.project.name
        UIApplication.shared.isIdleTimerDisabled = true
        if let heading = gps.heading, heading.headingAccuracy >= 0,
           abs(heading.timestamp.timeIntervalSinceNow)<5 { initialHeading = heading }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to:.main) { [weak self] data,_ in
                if let data { self?.altitude = data }
            }
        }
        queue.async {
            self.draft = newDraft
            self.pivot = fixed ? PivotTracker():nil
            self.recorder = Recorder(project:newDraft.project,frequency:frequency) { [weak self] total,warning in
                DispatchQueue.main.async {
                    self?.savedImages = total
                    self?.imageNote = warning
                }
            }
            self.cloud = Cloud(voxel:spacing)
            self.cloud.radius = radius
            self.adaptive = adaptive && radius == nil
            self.useVision = vision && radius != nil && !self.direct
            self.recording = true
            self.last = -Double.infinity
        }
    }

    func discard(done: @escaping () -> Void) {
        busy = true
        queue.async {
            self.recording = false
            do {
                _ = self.recorder?.finish()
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
                    height: reading?.relativeAltitude.doubleValue, pressure: reading?.pressure.doubleValue,
                    frameCount:self.recorder?.finish() ?? 0,target:self.cloud.target,actualVoxel:self.cloud.voxel)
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
        guard lastMessage != text else { return }
        lastMessage = text
        DispatchQueue.main.async {
            self.status = text
            if text == "Bereit" { self.timeout = false }
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        queue.async {
            self.recording = false
            self.stopped = true
            if self.draft != nil {
                DispatchQueue.main.async {
                    self.paused=false
                    self.recovering=false
                    self.lamp.stop()
                }
                self.message("Unterbrochen · bisherigen Scan sichern")
            } else {self.message(error.localizedDescription)}
        }
    }

    func sessionWasInterrupted(_ session: ARSession) { interruptCapture() }

    /// The geometry queue owns all frame transitions. Neither returning to
    /// the foreground nor receiving a new AR pose starts writing on its own.
    func interruptCapture() {
        queue.async {
            guard let draft=self.draft,!self.stopped else { return }
            self.recording=false
            self.signal=TrackingSignal()
            self.last = -Double.infinity
            self.tracking.interrupted()
            self.resumeGate.interrupt()
            if self.photoRequest != nil {
                self.photoRequest=nil
                self.photoFeedback("")
            }
            do { try draft.checkpoint() }
            catch {
                DispatchQueue.main.async { self.error = "Zwischenspeichern fehlgeschlagen. Bitte Scan sichern." }
            }
            DispatchQueue.main.async {
                guard self.visible && self.active else {return}
                self.trackingLost=false
                self.paused=true
                self.recovering=true
                self.alignedAfterPause=false
                self.lamp.stop()
            }
        }
    }

    private func schedule(time: Double, work: @escaping (Bool) -> Void) {
        guard slot.wait(timeout:.now()) == .success else { return }
        queue.async {
            defer { self.slot.signal() }
            let state = ProcessInfo.processInfo.thermalState
            let hot = state == .serious || state == .critical
            let interval: Double = self.recording ? (hot ? 0.079 : 0.030) : 0.065
            guard !self.stopped, time-self.last >= interval else { return }
            self.last = time
            autoreleasepool { work(hot) }
        }
    }

    private func show(_ image: DepthSnapshot?, gray: Bool, dark: Bool, time: Double) {
        if gray, let image, image.value.count>=80 { lastValidPreview = time }
        if gray && wasGray && (image?.value.count ?? 0)<80 && time-lastValidPreview<0.24 { return }
        let changed = wasGray != gray || wasDark != dark
        guard changed || (gray && time-lastPreview >= 0.049) else { return }
        lastPreview = time
        wasDark = dark
        wasGray = gray
        let photo = gray ? image?.preview(shaded:true) : nil
        DispatchQueue.main.async {
            if self.dark != dark { self.dark = dark }
            if self.grayscale != gray { self.grayscale = gray }
            if self.previewOnly { self.previewOnly = false }
            self.depthImage = photo
        }
    }

    /// One low-rate main-thread watchdog can still fire if the camera never
    /// provides a callback. It is disarmed as soon as the scanner is closed.
    private func checkFeed() {
        guard visible else { return }
        if UIApplication.shared.applicationState == .active {
            let time = ProcessInfo.processInfo.systemUptime
            let missing = health.missing(at:time)
            if timeout != missing { timeout = missing }
            if direct && filterMode.retry(health,at:time,active:active,filtered:filtered) {
                filtered = false
                raw.filter(false)
            }
            let suggested = health.tryDirect(at:time,direct:direct,recording:active) && !lamp.on
            if switchSuggested != suggested { switchSuggested = suggested }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.38) { [weak self] in self?.checkFeed() }
    }

    private func recordTracking(time: Double,valid: Bool) {
        if resumeGate.required {
            let previous=resumeGate.ready
            resumeGate.observe(time:time,matched:valid)
            if previous != resumeGate.ready {
                let ready=resumeGate.ready
                DispatchQueue.main.async {
                    self.alignedAfterPause=ready
                    if ready && self.recovering && UserDefaults.standard.object(forKey:"trackingFeedback") as? Bool != false {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }
                }
            }
        }
        guard recording else { return }
        guard let event = signal.receive(at:time,valid:valid) else { return }
        DispatchQueue.main.async {
            guard self.visible && self.active else { return }
            self.trackingLost = event == .lost
            if !self.paused && UserDefaults.standard.object(forKey:"trackingFeedback") as? Bool != false {
                UINotificationFeedbackGenerator().notificationOccurred(event == .lost ? .warning:.success)
            }
        }
    }

    private func report(_ image: DepthSnapshot?,time: Double,dim: Bool,gray: Bool,
                        tracking: String,calibration: String) {
        if (image?.value.count ?? 0)<80 { recordTracking(time:time,valid:false) }
        guard time-lastHealth>=0.32 else { return }
        lastHealth = time
        let width = image?.width ?? 0, height = image?.height ?? 0
        let valid = Int(image?.value.count ?? 0)
        let inertial = motion.reading(at:time) != nil
        let weak = draft == nil && valid>=80 && tracking != "ARKit" && image?.supportsTracking == false
        let recovered = self.tracking.recoveries
        let probe = image?.range
        let now = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async {
            guard self.visible else { return }
            if self.weakStructure != weak { self.weakStructure = weak }
            if self.recoveryCount != recovered { self.recoveryCount = recovered }
            self.health.receive(at:now,width:width,height:height,valid:valid,dim:dim,
                                grayscale:gray,tracking:tracking,inertial:inertial,calibration:calibration,probe:probe)
            if valid>=80 {
                if self.timeout { self.timeout = false }
                if self.switchSuggested { self.switchSuggested = false }
            }
        }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let time = frame.timestamp
        schedule(time:time) { hot in
            let dim = self.gauge.update(frame:frame)
            let trackingOK: Bool
            if case .normal = frame.camera.trackingState { trackingOK = true } else { trackingOK = false }
            let image = frame.capturedImage
            let matrix = frame.camera.intrinsics
            let w = Float(CVPixelBufferGetWidth(image)), h = Float(CVPixelBufferGetHeight(image))
            let k = SIMD4<Float>(matrix[0].x/w,matrix[1].y/h,(matrix[2].x+0.5)/w,(matrix[2].y+0.5)/h)
            let gray = dim || self.forceGray
            // Depth and luminance are evaluated before AR tracking. A missing
            // visual world map must never disable a valid depth-only scan.
            guard let data = frame.sceneDepth ?? frame.smoothedSceneDepth,
                  let depth = DepthSnapshot(depth:data.depthMap,quality:data.confidenceMap,intrinsics:k) else {
                self.report(nil,time:time,dim:dim,gray:gray,tracking:trackingOK ? "ARKit" : "Sucht",
                            calibration:"ARKit")
                self.show(nil,gray:gray,dark:dim,time:time)
                if self.draft != nil { self.message("Kein Tiefensignal · anhalten oder sichern") }
                else { self.message(dim ? "Keine Tiefe · oben „LiDAR S/W“ wählen" : "Warte auf LiDAR") }
                return
            }
            var input: FrameInput?
            if let quality = data.confidenceMap, !gray {
                input = FrameInput(depth:data.depthMap,confidence:quality,color:image,intrinsics:matrix)
            }
            self.report(depth,time:time,dim:dim,gray:gray || input == nil,tracking:trackingOK ? "ARKit" : "Tiefenabgleich",
                        calibration:"ARKit")
            self.show(depth,gray:gray || input == nil,dark:dim,time:time)
            self.process(depth:depth,input:input,ar:frame.camera.transform,reliable:trackingOK,time:time,hot:hot,photo:image)
        }
    }

    private func receiveDirect(_ data: AVDepthData, time: Double, lens: SIMD4<Float>?) {
        schedule(time:time) { hot in
            let metric = data.converting(toDepthDataType:kCVPixelFormatType_DepthFloat32)
            let k: SIMD4<Float>
            let source: String
            if let camera = metric.cameraCalibrationData ?? data.cameraCalibrationData {
                let m = camera.intrinsicMatrix
                let w = Float(camera.intrinsicMatrixReferenceDimensions.width)
                let h = Float(camera.intrinsicMatrixReferenceDimensions.height)
                k = SIMD4<Float>(m[0].x/w,m[1].y/h,(m[2].x+0.5)/w,(m[2].y+0.5)/h)
                source = "LiDAR"
            } else if let lens {
                k = lens
                source = "Videokalibrierung"
            } else {
                self.report(nil,time:time,dim:false,gray:true,tracking:"Wartet",calibration:"Fehlt")
                self.message("Nur Vorschau · Kamerakalibrierung fehlt")
                if time-self.lastPreview>0.1 {
                    self.lastPreview = time
                    let image = DepthSnapshot.previewOnly(metric.depthDataMap)
                    DispatchQueue.main.async {
                        guard self.visible else { return }
                        self.depthImage = image
                        self.previewOnly = image != nil
                    }
                }
                return
            }
            guard let depth = DepthSnapshot(depth:metric.depthDataMap,quality:nil,intrinsics:k) else {
                self.report(nil,time:time,dim:false,gray:true,tracking:"Wartet",calibration:source)
                self.message("Warte auf Tiefendaten")
                return
            }
            self.report(depth,time:time,dim:false,gray:true,tracking:self.pivot != nil ? "Standscan":"Tiefenabgleich",calibration:source)
            self.show(depth,gray:true,dark:false,time:time)
            self.process(depth:depth,input:nil,ar:nil,reliable:false,time:time,hot:hot)
        }
    }

    private func process(depth: DepthSnapshot, input: FrameInput?, ar: simd_float4x4?,
                         reliable: Bool, time: Double, hot: Bool, photo: CVPixelBuffer? = nil,orientation: MotionReading? = nil) {
        guard depth.value.count >= 80 else {
            let issue=depth.range?.problem ?? .noReturn
            message(issue.title+" · 20 cm bis 5 m Abstand")
            return
        }
        if draft == nil {
            if time-lastRender > 0.18 {
                lastRender = time
                let readout = depth.center.map { String(format:"%.2f m",simd_length($0)).replacingOccurrences(of:".",with:",") }
                DispatchQueue.main.async { self.distance = readout ?? "Bis 5 m" }
            }
            message("Bereit")
            return
        }
        if cloud.points.count>=Cloud.limit && (!adaptive || cloud.voxel>=0.0799) && recorder?.automatic != true && photoRequest == nil {
            message("Punktlimit erreicht · sichern")
            return
        }
        if firstScanTime == nil { firstScanTime = time }
        if cloud.radius != nil && cloud.target == nil && depth.center == nil {
            message("Objekt im Fadenkreuz erfassen")
            return
        }
        let device = orientation ?? motion.reading(at:time)
        let measured: ScanPose?
        if let pivot { measured=pivot.next(depth:depth,time:time,motion:device,collect:recording) }
        else { measured=tracking.next(depth:depth,time:time,ar:reliable ? ar:nil,motion:device) }
        guard let pose=measured else {
            recordTracking(time:time,valid:false)
            message(pivot?.warning ?? (tracking.lacksAnchor ? "Startfläche zu glatt · an einer Ecke neu starten" :
                    "Zu wenig Struktur · zurück zur letzten Ecke"))
            return
        }
        recordTracking(time:time,valid:true)
        let transform = pose.camera
        if cloud.radius != nil && cloud.target == nil, let center = depth.center {
            let hit: SIMD4<Float> = simd_mul(transform,SIMD4<Float>(center,1))
            cloud.target = V(hit.x,hit.y,hit.z)
        }
        guard recording else { return }
        // Only change the live grid in room mode. Store full-resolution raw
        // frames independently so that a small crop can be rebuilt in detail.
        var replaced = false
        if adaptive && cloud.needsSpace(for:Int(depth.value.count)) {
            repeat { cloud = cloud.coarsened() }
            while cloud.needsSpace(for:Int(depth.value.count))
            chunkStart = 0
            replaced = true
            if journalOK {
                do { try draft?.replace(with:cloud) }
                catch {
                    journalOK = false
                    DispatchQueue.main.async { self.error = "Zwischenspeichern fehlgeschlagen. Bitte Scan stoppen und Speicher überprüfen." }
                }
            }
        }
        let before = cloud.points.count
        var method = "LiDAR S/W"
        var mask: ObjectMask?
        if let input {
            if let target = cloud.target, useVision, !hot {
                mask = foreground.current(image:input.color,time:time,toCamera:transform.inverse,
                                          intrinsics:input.k,target:target)
                if maskStart == nil { maskStart = time }
                if mask == nil && time-(maskStart ?? time)<0.45 {
                    message("Objekt wird erkannt …")
                    return
                }
            }
            let step = hot ? 2 : 1
            if projector?.merge(input,toScan:transform,stride:step,mask:mask,into:cloud) == true {
                method = "Metal"
            } else if input.mergeCPU(toScan:transform,step:step,mask:mask,into:cloud) {
                method = "CPU"
            } else {
                depth.merge(into:cloud,pose:transform,scratch:&scratch)
            }
        } else {
            depth.merge(into:cloud,pose:transform,scratch:&scratch)
        }
        if pivot != nil { method = "Standscan" }
        else if !pose.viaAR { method = "LiDAR · ICP" }
        if sampleTime == 0 { sampleTime = time }
        else { sampleCount += 1 }
        let window = time-sampleTime
        if window >= 1 {
            let hz = Int((Double(sampleCount)/window).rounded())
            let adaptiveInfo = adaptive && draft?.project.requestedVoxel != nil ? " · \(Int((cloud.voxel*1000).rounded())) mm" : ""
            let text = method+" · \(hz) Hz"+adaptiveInfo
            DispatchQueue.main.async { self.performance = text }
            sampleCount = 0
            sampleTime = time
        }
        let n = cloud.points.count
        if n > 0 {
            let manual = photoRequest != nil
            let started = recorder?.capture(snapshot:depth,image:photo,gray:input == nil,pose:pose,time:time,
                                             target:cloud.target,mask:mask,hot:hot,manual:manual) ?? false
            if manual && started {
                photoRequest = nil
                photoFeedback(input == nil ? "Tiefenbild aufgenommen" : "Foto aufgenommen")
            }
        }
        if n == 0 { message("Kein Messpunkt im Ausschnitt") }
        else if n >= Cloud.limit { message("Punktlimit erreicht · Einzelbilder prüfen") }
        else if hot { message("iPhone warm · Leistung angepasst") }
        else if let pivot {
            message("Nur drehen · "+String(Int((pivot.agreement*100).rounded()))+" % Tiefenübereinstimmung")
        }
        else if let alignment = pose.alignment {
            let value = Int((alignment.overlap*100).rounded())
            message("LiDAR-Abgleich · \(value) % Überlappung")
        } else if mask != nil { message("Objekt erkannt · bis 5 m") }
        else { message(input == nil ? "LiDAR in S/W · nah hell, fern dunkel" : "Aufnahme · bis 5 m") }
        if n > before && journalOK {
            do { try draft?.append(Array(cloud.points[before..<n])) }
            catch {
                journalOK = false
                DispatchQueue.main.async { self.error = "Zwischenspeichern fehlgeschlagen. Bitte Scan stoppen und Speicher überprüfen." }
            }
        }
        guard n > 0, replaced || before == 0 || time-lastRender >= 0.075 else { return }
        lastRender = time
        if time-lastMap>=0.25 && !hot {
            guide.sweep = pivot?.coverage
            guide.spatial = liveOrbit ? LiveCloud(cloud,pose:transform,gray:input==nil) : nil
            guide.update(cloud,transform:transform,seconds:time-(firstScanTime ?? time))
            lastMap = time
            let sample = guide
            DispatchQueue.main.async { self.scanMap = sample }
        }
        let batch = cloud.points[chunkStart..<n]
        let object = batch.isEmpty ? nil : geometry(batch,voxel:cloud.voxel,depthOnly:input==nil)
        let seal = batch.count >= 24_000
        if seal { chunkStart = n }
        let visual: simd_float4x4 = ar.map { simd_mul($0,transform.inverse) } ?? matrix_identity_float4x4
        let fx = depth.k.x
        let resetDisplay = replaced
        DispatchQueue.main.async {
            if resetDisplay {
                self.cloudRoot.childNodes.forEach { $0.removeFromParentNode() }
                self.currentChunk = nil
            }
            if self.direct {
                let upright = simd_float4x4(columns:(SIMD4(0,1,0,0),SIMD4(-1,0,0,0),SIMD4(0,0,1,0),SIMD4(0,0,0,1)))
                self.depthView.pointOfView?.simdTransform = simd_mul(transform,upright)
                self.depthView.pointOfView?.camera?.fieldOfView = CGFloat(2*atan(0.5/Double(fx))*180/Double.pi)
            } else { self.cloudRoot.simdTransform = visual }
            if let object {
                let node = self.currentChunk ?? SCNNode()
                node.geometry = object
                if node.parent == nil { self.cloudRoot.addChildNode(node) }
                self.currentChunk = seal ? nil : node
            }
            self.count = n
        }
    }
}

#if targetEnvironment(simulator) && DEBUG
extension Scanner {
    @MainActor
    private func exerciseColorSession() async {
        do {
            let example=try await Practice.open(reusing:[])
            let files=try example.frames()
            let first=try Fixture.ColorFrame(files[0])
            let comparison=try first.compare()
            view.scene?.rootNode.addChildNode(cloudRoot)
            process(depth:first.image,input:first.input,ar:first.transform,reliable:true,time:1,hot:false)
            await withCheckedContinuation { wait in DispatchQueue.main.async {wait.resume()} }
            guard ready else {throw ScanError.empty}
            start(radius:0.5,spacing:0.0035,vision:false,frequency:2,adaptive:false)
            for file in files {
                let frame=try Fixture.ColorFrame(file)
                await withCheckedContinuation { wait in
                    queue.async {
                        self.process(depth:frame.image,input:frame.input,ar:frame.transform,reliable:true,
                                     time:frame.time,hot:false,photo:frame.input.color)
                        _ = self.recorder?.finish()
                        DispatchQueue.main.async {wait.resume()}
                    }
                }
            }
            guard count>21500,savedImages==28,let map=scanMap,let cloud=map.spatial,cloud.object,
                  cloud.count>10000,cloud.count<=24576,map.coverage.directions>=10 else {
                Fixture.report("Incomplete RGB · \(count) points · \(savedImages) frames · \(scanMap?.coverage.directions ?? 0) directions · \(status)",error:true)
                return
            }
            save { project in
                self.busy=false
                do {
                    let points=try project.load()
                    let frames=try project.frames().map{try $0.header()}
                    let orange=points.filter{Int($0.rgb.x)-Int($0.rgb.z)>80}.count
                    guard orange>1500,frames.count==28,frames.allSatisfy({!$0.gray && $0.hasImage && $0.viaAR}) else {throw RecordIssue.corrupt}
                    let dir=Project.root.appendingPathComponent("export")
                    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
                    try ProjectBackup.write(project,to:dir.appendingPathComponent("LiveColor.raumscan"))
                    Fixture.report("RGB · \(points.count) points · \(orange) orange · \(frames.count) JPEG · \(map.coverage.directions) directions · \(comparison)")
                } catch {Fixture.report(String(describing:error),error:true)}
            }
        } catch {Fixture.report(String(describing:error),error:true)}
    }

    @MainActor
    private func exercisePivotSession() async {
        do {
            try Fixture.testMotion()
            view.scene?.rootNode.addChildNode(cloudRoot)
            let (initial,_) = try Fixture.pivot(0)
            show(initial,gray:true,dark:true,time:1)
            process(depth:initial,input:nil,ar:nil,reliable:false,time:1,hot:false)
            await withCheckedContinuation { wait in DispatchQueue.main.async { wait.resume() } }
            guard ready else {throw ScanError.empty}
            start(radius:nil,spacing:0.02,vision:false,frequency:2,adaptive:true,station:true)
            for i in 0...24 {
                let (frame,reading)=try Fixture.pivot(i)
                await withCheckedContinuation { wait in
                    queue.async {
                        self.show(frame,gray:true,dark:true,time:reading.time)
                        self.process(depth:frame,input:nil,ar:nil,reliable:false,time:reading.time,hot:false,orientation:reading)
                        _ = self.recorder?.finish()
                        DispatchQueue.main.async {wait.resume()}
                    }
                }
            }
            guard count>60000,savedImages==25,scanMap?.sweep?.nonzeroBitCount==24 else {
                Fixture.report("Incomplete pivot · \(count) points · \(savedImages) frames · \(status)",error:true)
                return
            }
            guard scanMap?.spatial?.object == false else {throw RecordIssue.corrupt}
            save { project in
                self.busy = false
                do {
                    let points=try project.load()
                    let frames=try project.frames().map {try $0.header()}
                    let allOnSurface=points.allSatisfy { item in
                        let p=item.p
                        let wall=min(abs(abs(p.x)-2.6),abs(abs(p.z)-1.8))
                        let cap=min(abs(p.y-1.25),abs(p.y+1.45))
                        return min(wall,cap)<0.0001 && simd_length(p)<5.0
                    }
                    guard project.fixedStation==true,allOnSurface,frames.allSatisfy({ frame in
                        frame.gray && !frame.hasImage && frame.cameraToScan[12...14].allSatisfy {$0==0}
                    }),abs(project.extent.high.x-2.6)<0.002,abs(project.extent.low.z+1.8)<0.002 else {
                        throw RecordIssue.corrupt
                    }
                    var result=project
                    result.name="Standscan · Simulation"
                    let dir=Project.root.appendingPathComponent("export")
                    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
                    try ProjectBackup.write(result,to:dir.appendingPathComponent("Standscan.raumscan"))
                    Fixture.report("Pivot 360° · all 24 headings · \(points.count) valid points · \(frames.count) PNG · origin fixed")
                } catch {Fixture.report(String(describing:error),error:true)}
            }
        } catch {Fixture.report(String(describing:error),error:true)}
    }

    /// Exercise the production recording path off-device, with real metric
    /// displacement, a pause, a manual depth image and a saved project.
    @MainActor
    private func exerciseDepthSession() async {
        do {
            view.scene?.rootNode.addChildNode(cloudRoot)
            let initial = try Fixture.sensor()
            show(initial,gray:true,dark:true,time:1)
            process(depth:initial,input:nil,ar:nil,reliable:false,time:1,hot:false)
            await withCheckedContinuation { wait in DispatchQueue.main.async { wait.resume() } }
            guard ready else { throw ScanError.empty }
            start(radius:nil,spacing:0.01,vision:false,frequency:2,adaptive:true)
            guard active else { throw ScanError.empty }
            for i in 0...24 {
                let depth = try Fixture.sensor(travel:Float(i)*0.008)
                let time = 3.0+Double(i)*0.08
                if i==3 { takePhoto() }
                if i==8 || i==10 { togglePause() }
                if i==13 { interruptCapture() }
                if i==17 {
                    guard paused,recovering,alignedAfterPause else {throw RecordIssue.corrupt}
                    togglePause(at:time)
                }
                let previous = count
                await withCheckedContinuation { wait in
                    queue.async {
                        self.report(depth,time:time,dim:true,gray:true,tracking:"Tiefenabgleich",calibration:"LiDAR")
                        self.show(depth,gray:true,dark:true,time:time)
                        self.process(depth:depth,input:nil,ar:nil,reliable:false,time:time,hot:false)
                        _ = self.recorder?.finish()
                        DispatchQueue.main.async { wait.resume() }
                    }
                }
                if paused && previous != count { throw RecordIssue.corrupt }
                if i==13 && (!paused || !recovering || alignedAfterPause) {throw RecordIssue.corrupt}
                if i==17 && (paused || recovering) {throw RecordIssue.corrupt}
            }
            guard count>45_000, savedImages>=4, !trackingLost, error==nil else {
                Fixture.report("Capture failed at \(count) points, \(savedImages) shots. \(status)",error:true)
                return
            }
            togglePoints()
            save { project in
                self.busy = false
                do {
                    let points = try project.load()
                    let frames = try project.frames().map { try $0.header() }
                    let numManual = frames.filter { $0.manual == true }.count
                    let first = frames.first!.cameraToScan, last = frames.last!.cameraToScan
                    let expected = Float(frames.last!.seconds)*0.10
                    guard frames.allSatisfy({ $0.gray && !$0.hasImage && !$0.viaAR }),numManual==1,
                          points.allSatisfy({ $0.rgb.x==$0.rgb.y && $0.rgb.x==$0.rgb.z }),
                          first[12]==0, first[13]==0, first[14]==0,
                          abs(last[12]+expected)<0.02,abs(last[13])<0.015,abs(last[14])<0.015 else {
                        Fixture.report("Invalid motion at \(last[12]), expected \(-expected) m, manual \(numManual)",error:true)
                        return
                    }
                    let path = Project.root.appendingPathComponent("export")
                    try FileManager.default.createDirectory(at:path,withIntermediateDirectories:true)
                    try ProjectBackup.write(project,to:path.appendingPathComponent("DarkTest.raumscan"))
                    Fixture.report("Dark scan · \(points.count) points · \(frames.count) PNG · manual, pause and camera recovery · last X \(last[12]) m, expected \(-expected) m")
                } catch { Fixture.report(String(describing:error),error:true) }
            }
        } catch { Fixture.report(String(describing:error),error:true) }
    }
}
#endif
