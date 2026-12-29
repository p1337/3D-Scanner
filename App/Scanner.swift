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

func geometry<C: Collection>(_ points: C, voxel: Float = 0.01, depthOnly: Bool = false,
                             hideBacks:Bool=false,ortho:Bool=false,coverage:Bool=false) -> SCNGeometry where C.Element == Point {
    // One contiguous vertex/color buffer rather than an allocation for every color.
    let ramp = depthOnly && !coverage ? liveDepthRGB : displayRGB
    let stride = hideBacks ? 40:28
    var buffer = Data(count:points.count*stride)
    buffer.withUnsafeMutableBytes { raw in
        let floats = raw.bindMemory(to:Float.self)
        var i = 0
        for p in points {
            floats[i] = p.p.x
            floats[i+1] = p.p.y
            floats[i+2] = p.p.z
            let c=coverage ? p.scanColor:p.rgb
            floats[i+3] = ramp[Int(c.x)]
            floats[i+4] = ramp[Int(c.y)]
            floats[i+5] = ramp[Int(c.z)]
            floats[i+6] = 1
            if hideBacks {
                let n=p.direction
                floats[i+7]=n.x
                floats[i+8]=n.y
                floats[i+9]=n.z
            }
            i += stride/4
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
    var sources=[vertices,colors]
    if hideBacks {
        sources.append(SCNGeometrySource(data:buffer,semantic:.normal,vectorCount:points.count,
            usesFloatComponents:true,componentsPerVector:3,bytesPerComponent:4,dataOffset:28,dataStride:stride))
    }
    let mesh = SCNGeometry(sources:sources,elements:[element])
    let material = SCNMaterial()
    material.lightingModel = .constant
    if hideBacks {
        // Point primitives have no intrinsic winding. Evaluate their signed
        // normal on the GPU for every camera move, using parallel rays in
        // orthographic views. Unknown normals remain double-sided.
        let ray=ortho ? "float3(0.0,0.0,1.0)":"-(scn_node.modelViewTransform * _geometry.position).xyz"
        material.shaderModifiers=[.geometry:"""
        #pragma body
        float3 rs_normal = (scn_node.modelViewTransform * float4(_geometry.normal, 0.0)).xyz;
        float3 rs_eye = \(ray);
        if (dot(rs_normal, rs_eye) < 0.0) {
            _geometry.position.xyz += float3(10000000.0);
        }
        """]
    }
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
    private var coaching:ARCoachingOverlayView?
    private var coachShown=false
    private var coachStarted:TimeInterval?
    private let coating=SCNNode()
    private var paintMode=0
    // At most one preview waiting for the UI, including retained geometry.
    private let frameSlot=DispatchSemaphore(value:1)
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
    var view: SCNView {
        #if targetEnvironment(simulator) && DEBUG
        if Fixture.idleControls || Fixture.mode=="coverage" || Fixture.mode=="finish" {return depthView}
        #endif
        return direct ? depthView:arView
    }
    private let cloudRoot = SCNNode()
    private var currentChunk: SCNNode?
    private var renderPoints=false
    private var paintCoverage=true
    private var lastOverlay = -Double.infinity
    private var lastJournal = -Double.infinity
    private var selectedRange:Float=5
    private var selectedMinimum=1
    private var scanPerson=false
    private var lastFit=RSMapFit()
    @Published private(set) var overlayImage:UIImage?
    @Published private(set) var outOfRange=false
    @Published private(set) var actualPitch:Float=0.01
    @Published private(set) var corrections=0
    @Published private(set) var retiredPoints=0
    @Published private(set) var confirmed=0

    func configure(range:Float,minimum:Int,coverage:Bool,style:Int=0) {
        queue.async {
            if self.draft==nil {
                self.selectedRange=min(5,max(0.3,range))
                self.selectedMinimum=self.direct ? 1:min(2,max(0,minimum))
            }
            self.paintCoverage=coverage
            self.paintMode=style
            self.surface?.setAppearance(style)
            self.lastOverlay = -Double.infinity
            if !coverage && self.draft != nil {self.clearOverlay()}
        }
    }

    // One missing depth callback must not blink a valid, AR-anchored
    // surface off and on. A flat depth mask never coasts across motion.
    private var coatingRevision:UInt64=0
    private func clearOverlay(brief:Bool=false) {
        DispatchQueue.main.async {
            let at=self.coatingRevision
            let clear={ [weak self] in
                guard let self,at==self.coatingRevision else {return}
                self.coatingRevision &+= 1
                if self.overlayImage != nil {self.overlayImage=nil}
                self.coating.geometry=nil
            }
            if brief && self.coating.geometry != nil {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.12,execute:clear)
            } else {clear()}
        }
    }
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
    private var surface:ScanSurface?
    private let tracking = DepthTracker()
    private var trace:CaptureLog?
    private var firstTraceTime:Double?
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
    private var recording = false
    private var draft: Draft?
    private var recorder: Recorder?
    private var photoRequest: UUID?
    @Published var awaitingPhoto = false
    @Published var photoStatus = ""
    private var lastPhotoMessage: UUID?
    private var journalOK = true
    private var stopped = false
    private var sampleTime = 0.0
    private var sampleCount = 0
    private var gauge = LightGauge()
    private lazy var projector = DepthProjector()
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
        #if targetEnvironment(simulator) && DEBUG
        if Fixture.mode=="liveColor" || Fixture.mode=="pivot" {return}
        #endif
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
    @Published private(set) var laserCM:Int?
    @Published private(set) var lens=ScanLens()
    private var measuredLens:ScanLens?
    private var laser=LaserReadout()
    private var lastLaser = -Double.infinity
    @Published var performance = "LiDAR"
    @Published var dark = false
    @Published var grayscale = false
    @Published var depthImage: UIImage?
    @Published var previewOnly = false
    #if targetEnvironment(simulator) && DEBUG
    @Published var fixtureStop=false
    #endif
    @Published var permissionDenied = false

    var ready: Bool { status == "Bereit" && !timeout && !previewOnly }
    var advice:SensorAdvice {
        health.advice(now:ProcessInfo.processInfo.systemUptime,permissionDenied:permissionDenied,
                      previewOnly:previewOnly,weak:weakStructure)
    }
    private var quietStatus=false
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
            if outOfRange {return "Motiv zu weit weg · Reichweite erhöhen oder näher heran"}
            if weakStructure { return "Wenig Struktur · eine Ecke oder Kante ins Bild nehmen" }
            return ""
        }
        return quietStatus ? "":status
    }

    func prepare() {
        guard !visible else { return }
        visible = true
        #if targetEnvironment(simulator) && DEBUG
        if Fixture.idleControls || ["coverage","finish"].contains(Fixture.mode ?? "") {
            Task { @MainActor in await self.exerciseRefinement() }
            return
        }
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
            // Select a real calibrated wide-angle stream advertised by ARKit.
            // Prefer a whole 4:3 frame and 60 fps. Use the system default
            // if this generation exposes no matching wide-angle format.
            let wide=ARWorldTrackingConfiguration.supportedVideoFormats.filter { format in
                let pixels=format.imageResolution
                return format.captureDeviceType == .builtInWideAngleCamera &&
                    pixels.width*3==pixels.height*4 && format.framesPerSecond>=30
            }
            if let format=wide.min(by: { a,b in
                func cost(_ size:CGSize,_ fps:Int) -> CGFloat {
                    abs(size.width-1920) + (fps<60 ? 4000:0)
                }
                return cost(a.imageResolution,a.framesPerSecond)<cost(b.imageResolution,b.framesPerSecond)
            }) {config.videoFormat=format}
            config.frameSemantics = .sceneDepth
            config.worldAlignment = .gravity
            config.isLightEstimationEnabled = true
            let coach=ARCoachingOverlayView(frame:arView.bounds)
            coach.autoresizingMask=[.flexibleWidth,.flexibleHeight]
            coach.session=arView.session
            coach.activatesAutomatically=false
            coach.goal = .tracking
            coach.isUserInteractionEnabled=false
            arView.addSubview(coach)
            coaching=coach
            arView.scene.rootNode.addChildNode(coating)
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
        coating.geometry=nil
        coaching?.setActive(false,animated:false)
        coaching?.removeFromSuperview()
        coaching=nil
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
        coating.geometry=nil
        overlayImage=nil
        let enabled=pointsOnly
        cloudRoot.isHidden = !enabled
        queue.async {
            self.renderPoints=enabled
            if enabled {self.lastRender = -Double.infinity}
            if enabled {self.redrawSample()}
        }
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
            if !resume {
                self.writeJournal()
                self.clearOverlay()
            }
            if !resume && self.photoRequest != nil {
                self.photoRequest = nil
                self.photoFeedback("")
            }
        }
    }
    func start(radius: Float?, spacing: Float, vision: Bool, frequency: Int, adaptive: Bool,station: Bool = false,
               maxRange:Float=5,minimum:Int=1,person:Bool=false) {
        guard !active, ready, !busy else { return }
        let fixed = station && direct && radius == nil
        let newDraft: Draft
        let minQuality=direct ? 1:minimum
        guard let map=ScanSurface(pitch:spacing,maxRange:maxRange,minimum:minQuality,
                                  adaptive:adaptive && radius==nil,radius:radius) else {
            error="Punktspeicher konnte nicht vorbereitet werden."
            return
        }
        do { newDraft = try Draft(radius:radius,location:fix,voxel:spacing,fixedStation:fixed,
                                  maxRange:maxRange,minimumConfidence:minQuality,person:person) }
        catch { self.error = error.localizedDescription; return }
        active = true
        coaching?.setActive(false,animated:false)
        overlayImage=nil
        actualPitch=spacing
        cloudRoot.isHidden = !pointsOnly
        name = newDraft.project.name
        UIApplication.shared.isIdleTimerDisabled = true
        if let heading = gps.heading, heading.headingAccuracy >= 0,
           abs(heading.timestamp.timeIntervalSinceNow)<5 { initialHeading = heading }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to:.main) { [weak self] data,_ in
                if let data { self?.altitude = data }
            }
        }
        let build=Int(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "") ?? 0
        let diagnostics=UserDefaults.standard.object(forKey:"captureDiagnostics") as? Bool ?? true
        queue.async {
            self.trace=diagnostics ? CaptureLog(build:build,direct:self.direct):nil
            self.firstTraceTime=nil
            self.draft = newDraft
            self.pivot = fixed ? PivotTracker():nil
            self.recorder = Recorder(project:newDraft.project,frequency:frequency) { [weak self] total,warning in
                DispatchQueue.main.async {
                    self?.savedImages = total
                    self?.imageNote = warning
                }
            }
            map.setAppearance(self.paintMode)
            self.surface=map
            self.selectedRange=maxRange
            self.selectedMinimum=minQuality
            self.scanPerson=person
            self.useVision = (vision || person) && radius != nil && !self.direct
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
    func save(alignRoom:Bool=false,done: @escaping (Project) -> Void) {
        guard !busy else { return }
        busy = true
        let location = fix, heading = initialHeading, reading = altitude, warning=imageNote != nil
        queue.async {
            self.recording = false
            self.stopped = true
            do {
                guard let draft = self.draft, let surface=self.surface else { throw ScanError.empty }
                let cloud=surface.sample()
                guard cloud.points.count==surface.count else {throw RecordIssue.corrupt}
                self.trace?.writeIssue=warning
                let project = try draft.finish(points:cloud.points,bounds:cloud.extent,
                    location: location, heading: heading?.magneticHeading, accuracy: heading?.headingAccuracy,
                    height: reading?.relativeAltitude.doubleValue, pressure: reading?.pressure.doubleValue,
                    frameCount:self.recorder?.finish() ?? 0,target:cloud.target,actualVoxel:cloud.voxel,
                    correctedFrames:surface.corrected,retiredPoints:surface.retired,captureLog:self.trace)
                let final=alignRoom ? project.aligningNewRoom(cloud.points):project
                DispatchQueue.main.async { done(final) }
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
    private func writeJournal() {
        guard journalOK,let draft,let surface,surface.count>0 else {return}
        do {try surface.checkpoint(draft)}
        catch {
            journalOK=false
            DispatchQueue.main.async {self.error="Zwischenspeichern fehlgeschlagen. Bitte Scan sichern und freien Speicher prüfen."}
        }
    }

    private func message(_ text: String,quiet:Bool=false) {
        guard lastMessage != text else { return }
        lastMessage = text
        DispatchQueue.main.async {
            self.quietStatus=quiet || text=="Bereit"
            self.status = text
            if text == "Bereit" { self.timeout = false }
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        queue.async {
            self.recording = false
            self.stopped = true
            if self.draft != nil {
                self.writeJournal()
                self.clearOverlay()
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
            guard self.draft != nil,!self.stopped else { return }
            self.recording=false
            self.signal=TrackingSignal()
            self.last = -Double.infinity
            self.tracking.interrupted()
            self.trace?.interrupted+=1
            self.resumeGate.interrupt()
            if self.photoRequest != nil {
                self.photoRequest=nil
                self.photoFeedback("")
            }
            self.writeJournal()
            self.clearOverlay()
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
        let signalEvent=signal.receive(at:time,valid:valid)
        if firstTraceTime==nil {firstTraceTime=time}
        trace?.observe(seconds:time-(firstTraceTime ?? time),tracked:valid,dark:wasDark,gray:wasGray,lost:signalEvent == .lost)
        guard let event=signalEvent else {return}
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
                                grayscale:gray,tracking:tracking,inertial:inertial,calibration:calibration,probe:probe,
                                keepHistory:UserDefaults.standard.object(forKey:"captureDiagnostics") as? Bool ?? true)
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
            self.calibrate(k,width:Int(w),height:Int(h))
            let gray = dim || self.forceGray
            // Help with the initial AR map only. Never cover valid grayscale
            // depth or block start while the LiDAR-only fallback can track.
            if self.coachStarted==nil {self.coachStarted=time}
            let age=time-(self.coachStarted ?? time)
            let wantsCoach = !trackingOK && !gray && self.draft==nil && age<5
            if wantsCoach != self.coachShown {
                self.coachShown=wantsCoach
                DispatchQueue.main.async {
                    guard self.visible else {return}
                    self.coaching?.setActive(wantsCoach && !self.active,animated:true)
                }
            }
            // Depth and luminance are evaluated before AR tracking. A missing
            // visual world map must never disable a valid depth-only scan.
            guard let data = frame.sceneDepth ?? frame.smoothedSceneDepth,
                  let depth = DepthSnapshot(depth:data.depthMap,quality:data.confidenceMap,intrinsics:k,minimum:min(1,self.selectedMinimum)) else {
                self.updateLaser(nil,time:time)
                self.clearOverlay(brief:trackingOK && !gray)
                self.report(nil,time:time,dim:dim,gray:gray,tracking:trackingOK ? "ARKit" : "Sucht",
                            calibration:"ARKit")
                self.show(nil,gray:gray,dark:dim,time:time)
                if self.draft != nil { self.message("Kein Tiefensignal · anhalten oder sichern") }
                else { self.message(dim ? "Keine Tiefe · in Optionen „LiDAR S/W“ wählen" : "Warte auf LiDAR") }
                return
            }
            var input: FrameInput?
            if let quality = data.confidenceMap, !gray {
                input = FrameInput(depth:data.depthMap,confidence:quality,color:image,intrinsics:matrix)
            }
            self.report(depth,time:time,dim:dim,gray:gray,tracking:trackingOK ? "ARKit" : "Tiefenabgleich",
                        calibration:"ARKit")
            self.show(depth,gray:gray,dark:dim,time:time)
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
                self.updateLaser(nil,time:time)
                self.clearOverlay()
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
                self.updateLaser(nil,time:time)
                self.clearOverlay()
                self.report(nil,time:time,dim:false,gray:true,tracking:"Wartet",calibration:source)
                self.message("Warte auf Tiefendaten")
                return
            }
            self.report(depth,time:time,dim:false,gray:true,tracking:self.pivot != nil ? "Standscan":"Tiefenabgleich",calibration:source)
            self.show(depth,gray:true,dark:false,time:time)
            self.process(depth:depth,input:nil,ar:nil,reliable:false,time:time,hot:hot)
        }
    }

    private func calibrate(_ k:SIMD4<Float>,width:Int,height:Int) {
        guard let next=ScanLens.calibrated(k,width:width,height:height) else {return}
        // Ignore small changes in intrinsics as autofocus moves. Otherwise
        // every focus adjustment changes both the crop and AR viewport.
        if let old=measuredLens,abs(old.aspect-next.aspect)<0.001,
           abs((old.nativeMM ?? 0)-(next.nativeMM ?? 0))<1.6 {return}
        measuredLens=next
        DispatchQueue.main.async {self.lens=next}
    }
    private func updateLaser(_ distance:Float?,time:Double) {
        let amount=laser.update(metres:distance,time:time)
        guard distance==nil || time-lastLaser>=0.075 else {return}
        lastLaser=time
        let outside=(distance ?? 0)>selectedRange
        DispatchQueue.main.async {
            guard self.visible else {return}
            if self.laserCM != amount {self.laserCM=amount}
            if self.outOfRange != outside {self.outOfRange=outside}
        }
    }

    private func process(depth: DepthSnapshot, input: FrameInput?, ar: simd_float4x4?,
                         reliable: Bool, time: Double, hot: Bool, photo: CVPixelBuffer? = nil,orientation: MotionReading? = nil) {
        if direct || measuredLens==nil {calibrate(depth.k,width:depth.width,height:depth.height)}
        updateLaser(depth.value.count>=80 ? depth.center.map{simd_length($0)}:nil,time:time)
        guard depth.value.count >= 80 else {
            clearOverlay(brief:reliable && !wasGray)
            let issue=depth.range?.problem ?? .noReturn
            message(issue.title+" · 20 cm bis 5 m Abstand")
            return
        }
        guard let surface else {
            if time-lastRender>0.13 {
                lastRender=time
                let range=selectedRange
                let mask=(range<4.999 || selectedMinimum>1) ?
                    ScanDisplay.excluded(depth,range:range,minimum:selectedMinimum):nil
                DispatchQueue.main.async {
                    guard !self.active else {return}
                    if mask != nil || self.overlayImage != nil {self.overlayImage=mask}
                }
            }
            message("Bereit")
            return
        }
        if firstScanTime==nil {firstScanTime=time}
        if surface.radius != nil && surface.target==nil {
            guard let center=depth.center,simd_length(center)<=surface.maxRange else {
                clearOverlay()
                message("Motiv in die Bildmitte · bis "+surface.maxRange.scanDistance)
                return
            }
        }
        let device=orientation ?? motion.reading(at:time)
        let measured:ScanPose?
        lastFit=RSMapFit()
        if let pivot {measured=pivot.next(depth:depth,time:time,motion:device,collect:recording)}
        else {
            measured=tracking.next(depth:depth,time:time,ar:reliable ? ar:nil,motion:device) { camera in
                guard self.recording && surface.count>=80 else {return camera}
                let (pose,fit)=surface.align(depth:depth,camera:camera)
                self.lastFit=fit
                return pose
            }
        }
        guard let pose=measured else {
            recordTracking(time:time,valid:false)
            clearOverlay(brief:reliable && !wasGray)
            message(pivot?.warning ?? (tracking.lacksAnchor ? "Startfläche zu glatt · an einer Ecke neu starten" :
                    "Zu wenig Struktur · zurück zur letzten Ecke"))
            return
        }
        recordTracking(time:time,valid:true)
        let transform=pose.camera
        if surface.radius != nil && surface.target==nil,let center=depth.center {
            let hit:SIMD4<Float>=simd_mul(transform,SIMD4<Float>(center,1))
            guard surface.clip(target:V(hit.x,hit.y,hit.z)) else {message("Ziel zu weit entfernt");return}
        }
        guard recording else {
            if paintCoverage && !renderPoints && time-lastOverlay>(hot ? 0.18:0.09) {
                let step=hot ? 2:1
                lastOverlay=time
                if var pixels=surface.inspect(depth,pose:transform,step:step) {
                    surface.stabilize(&pixels,pose:transform,time:time)
                    present(pixels,surface:surface,depth:depth,step:step,world:reliable && !wasGray ? ar:nil)
                } else {clearOverlay()}
            }
            return
        }
        var mask:ObjectMask?
        if let input,let target=surface.target,useVision,(!hot || scanPerson) {
            mask=foreground.current(image:input.color,time:time,toCamera:transform.inverse,
                                    intrinsics:input.k,target:target,person:scanPerson)
            if maskStart==nil {maskStart=time}
            if mask==nil && time-(maskStart ?? time)<0.45 {
                clearOverlay()
                message(scanPerson ? "Person wird erkannt …":"Objekt wird erkannt …")
                return
            }
        }
        if scanPerson && mask==nil {
            clearOverlay()
            message(input==nil ? "Person braucht Kameralicht · Lampe einschalten":"Person in der Bildmitte halten")
            return
        }
        let step=hot ? 2:1
        let showOverlay=paintCoverage && !renderPoints && time-lastOverlay >= (hot ? 0.105:0.045)
        var overlay:Data?
        var method="LiDAR S/W"
        do {
            if let input {
                func fuse(_ data:UnsafeBufferPointer<ProjectedPoint>) throws {
                    overlay=try surface.integrate(depth:depth,pose:transform,colors:data,step:step,overlay:showOverlay)
                }
                if try projector?.project(input,toScan:transform,stride:step,mask:mask,target:surface.target,
                                            radius:surface.radius,maxRange:surface.maxRange,minimum:surface.minimum,
                                            consume:fuse)==true {
                    method="Metal"
                } else if try input.projectCPU(toScan:transform,step:step,mask:mask,maxRange:surface.maxRange,
                                                minimum:surface.minimum,consume:fuse) {
                    method="CPU"
                } else if mask != nil {
                    clearOverlay();message("Motiv erneut anvisieren");return
                } else {
                    overlay=try surface.integrate(depth:depth,pose:transform,colors:nil,step:step,overlay:showOverlay)
                }
            } else {
                overlay=try surface.integrate(depth:depth,pose:transform,colors:nil,step:step,overlay:showOverlay)
            }
        } catch {
            recording=false
            stopped=true
            clearOverlay()
            message("Punktspeicher erschöpft · bisherigen Scan sichern")
            return
        }
        let stats=surface.latest
        trace?.integrated(ar:pose.viaAR,hot:hot,empty:stats.used==0,full:stats.full != 0,points:surface.count)
        trace?.matched(samples:Int(stats.used),confirmed:Int(stats.confirmed),retired:Int(stats.retired),
                       pairs:Int(lastFit.pairs),overlap:lastFit.overlap,applied:lastFit.applied != 0,
                       before:lastFit.before,after:lastFit.after,shift:lastFit.shift,turn:lastFit.turn)
        if var overlay {
            lastOverlay=time
            surface.stabilize(&overlay,pose:transform,time:time)
            present(overlay,surface:surface,depth:depth,step:step,world:reliable && !wasGray ? ar:nil)
        }
        if pivot != nil {method="Standscan"}
        else if !pose.viaAR {method="LiDAR · ICP"}
        if sampleTime==0 {sampleTime=time} else {sampleCount+=1}
        let window=time-sampleTime
        if window>=1 {
            let hz=Int((Double(sampleCount)/window).rounded())
            let text=method+" · "+String(hz)+" Hz"
            DispatchQueue.main.async {self.performance=text}
            sampleCount=0;sampleTime=time
        }
        let n=surface.count
        if stats.used>0 {
            let manual=photoRequest != nil
            let started=recorder?.capture(snapshot:depth,image:photo,gray:input==nil,pose:pose,time:time,
                              target:surface.target,mask:mask,hot:hot,manual:manual) ?? false
            if manual && started {
                photoRequest=nil
                photoFeedback(input==nil ? "Tiefenbild aufgenommen":"Foto aufgenommen")
            }
        }
        if stats.full != 0 {message("Punktlimit · bestehende Punkte werden weiter verfeinert")}
        else if stats.used==0 {
            message(surface.minimum==2 ? "Keine sicheren Punkte · näher heran":"Keine Punkte im Bereich bis "+surface.maxRange.scanDistance)
        }
        else if hot {message("iPhone warm · Leistung angepasst")}
        else if let pivot {
            message("Nur drehen · "+String(Int((pivot.agreement*100).rounded()))+" % Tiefenübereinstimmung",quiet:true)
        } else if scanPerson {message("Person erkannt · langsam umrunden",quiet:true)}
        else if let alignment=pose.alignment {
            let value=Int((alignment.overlap*100).rounded())
            message("LiDAR-Abgleich · "+String(value)+" % Überlappung",quiet:true)
        } else if mask != nil {message("Objekt erkannt · bis "+surface.maxRange.scanDistance,quiet:true)}
        else {message(input==nil ? "LiDAR in S/W · nah hell, fern dunkel":"Aufnahme · bis "+surface.maxRange.scanDistance,quiet:true)}
        // Atomically persist the current geometry, even when the point count
        // stayed constant. An interrupted scan can never replay retired layers.
        let interval=n>350000 ? 6.0:2.5
        if n>0 && time-lastJournal>=interval {writeJournal();lastJournal=time}
        guard n>0,time-lastRender>=0.075 else {return}
        lastRender=time
        if time-lastMap>=0.25 && !hot {
            let sample=surface.sample(limit:24576)
            guide.sweep=pivot?.coverage
            guide.spatial=liveOrbit ? LiveCloud(sample,pose:transform,gray:input==nil,coverage:paintCoverage):nil
            guide.update(sample,transform:transform,seconds:time-(firstScanTime ?? time))
            lastMap=time
            let overview=guide
            DispatchQueue.main.async {self.scanMap=overview}
        }
        let object=renderPoints ? displayGeometry(surface,gray:input==nil):nil
        let visual:simd_float4x4=ar.map{simd_mul($0,transform.inverse)} ?? matrix_identity_float4x4
        let fx=depth.k.x
        let shifts=surface.corrected,removed=surface.retired
        let fraction=Int(stats.confirmed)*100/max(1,Int(stats.used))
        DispatchQueue.main.async {
            if self.direct {
                let upright=simd_float4x4(columns:(SIMD4(0,1,0,0),SIMD4(-1,0,0,0),SIMD4(0,0,1,0),SIMD4(0,0,0,1)))
                self.depthView.pointOfView?.simdTransform=simd_mul(transform,upright)
                self.depthView.pointOfView?.camera?.fieldOfView=CGFloat(2*atan(0.5/Double(fx))*180/Double.pi)
            } else {self.cloudRoot.simdTransform=visual}
            self.install(object)
            self.count=n
            if self.actualPitch != stats.pitch {self.actualPitch=stats.pitch}
            if self.corrections != shifts {self.corrections=shifts}
            if self.retiredPoints != removed {self.retiredPoints=removed}
            if self.confirmed != fraction {self.confirmed=fraction}
        }
    }

    private func present(_ rgba:Data,surface:ScanSurface,depth:DepthSnapshot,step:Int,world:simd_float4x4?) {
        guard frameSlot.wait(timeout:.now()) == .success else {return}
        let width=(depth.width+step-1)/step,height=(depth.height+step-1)/step
        let mesh=world==nil ? nil:surface.coverMesh(rgba).map(ScanDisplay.mesh)
        let image=mesh==nil ? ScanDisplay.image(rgba,width:width,height:height):nil
        DispatchQueue.main.async {
            defer {self.frameSlot.signal()}
            guard self.visible,self.active,!self.pointsOnly else {return}
            self.coatingRevision &+= 1
            SCNTransaction.begin()
            SCNTransaction.disableActions=true
            if let world,mesh != nil {
                // Camera-to-world of this exact exposure. ARSCNView projects
                // the mesh again at 60/120 Hz even when LiDAR runs slower.
                self.coating.simdTransform=world
            }
            self.coating.geometry=mesh
            SCNTransaction.commit()
            if image != nil || self.overlayImage != nil {self.overlayImage=image}
        }
    }

    private func displayGeometry(_ surface:ScanSurface,gray:Bool) -> SCNGeometry {
        let sample=surface.sample(limit:180000)
        return geometry(sample.points,voxel:sample.voxel,depthOnly:gray,hideBacks:true)
    }
    private func redrawSample() {
        guard let surface,surface.count>0 else {return}
        let object=displayGeometry(surface,gray:wasGray)
        DispatchQueue.main.async {self.install(object)}
    }
    private func install(_ geometry:SCNGeometry?) {
        guard let geometry,pointsOnly else {return}
        let node=currentChunk ?? SCNNode()
        node.geometry=geometry
        if node.parent==nil {cloudRoot.addChildNode(node)}
        currentChunk=node
    }
}

#if targetEnvironment(simulator) && DEBUG
extension Scanner {
    @MainActor
    private func exerciseRefinement() async {
        do {
            let check=try await Task.detached {try Fixture.mappingCheck()}.value
            let initial=try Fixture.sensor()
            let pose=matrix_identity_float4x4
            view.scene?.rootNode.addChildNode(cloudRoot)
            show(initial,gray:true,dark:false,time:1)
            process(depth:initial,input:nil,ar:pose,reliable:true,time:1,hot:false)
            await withCheckedContinuation { wait in DispatchQueue.main.async {wait.resume()} }
            guard ready else {throw RecordIssue.corrupt}
            if Fixture.idleControls {
                guard let spot=laserCM,spot>30,spot<500,lens.nativeMM != nil else {throw RecordIssue.corrupt}
                Fixture.report(check+" · aim \(spot) cm · native wide \(lens.aspect)")
                return
            }
            start(radius:nil,spacing:0.01,vision:false,frequency:2,adaptive:true)
            for i in 0...5 {
                let frame=try Fixture.sensor()
                var camera=pose
                if i>=3 {camera[3]=SIMD4<Float>(0.018,-0.022,0.026,1)}
                let capture=camera
                await withCheckedContinuation { wait in
                    queue.async {
                        self.process(depth:frame,input:nil,ar:capture,reliable:true,time:2+Double(i)*0.22,hot:false)
                        _=self.recorder?.finish()
                        DispatchQueue.main.async {wait.resume()}
                    }
                }
            }
            guard count>10000,overlayImage != nil,corrections>0,confirmed>5,let surface else {
                Fixture.report("Incomplete \(count), overlay \(overlayImage != nil), fits \(corrections), confirmed \(confirmed)",error:true)
                return
            }
            let points=surface.sample().points
            guard points.contains(where:{$0.grade==1}),points.contains(where:{$0.grade==3}) else {throw RecordIssue.corrupt}
            if Fixture.mode=="finish" {fixtureStop=true}
            else {Fixture.report(check+" · live alignment \(corrections) · confirmed \(confirmed) %")}
        } catch {Fixture.report(String(describing:error),error:true)}
    }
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
