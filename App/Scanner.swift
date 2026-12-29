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
    let element = SCNGeometryElement(indices: (0..<points.count).map { Int32($0) }, primitiveType: .point)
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
        view.session.pause()
        gps.stopUpdatingLocation()
        gps.stopUpdatingHeading()
        altimeter.stopRelativeAltitudeUpdates()
    }
    func start(radius: Float?) {
        active = true
        if let heading = gps.heading, heading.headingAccuracy >= 0,
           abs(heading.timestamp.timeIntervalSinceNow) < 5 { initialHeading = heading }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                if let data { self?.altitude = data }
            }
        }
        queue.async {
            self.cloud.radius = radius
            self.recording = true
        }
    }
    func save(name: String, done: @escaping (Project) -> Void) {
        busy = true
        let location = fix, heading = initialHeading, reading = altitude
        queue.async {
            self.recording = false
            let c = self.cloud
            do {
                guard !c.points.isEmpty else { throw ScanError.empty }
                let project = Project(name: name, location: location,
                                      magneticHeadingDegrees: heading?.magneticHeading,
                                      headingAccuracyDegrees: heading?.headingAccuracy,
                                      relativeHeightChangeMeters: reading?.relativeAltitude.doubleValue,
                                      pressureKPa: reading?.pressure.doubleValue, extent: c.extent,
                                      crop: c.extent, count: c.points.count, radius: c.radius)
                try project.save(c.points)
                DispatchQueue.main.async { done(project) }
            } catch {
                DispatchQueue.main.async { self.error = error.localizedDescription; self.busy = false }
            }
        }
    }
    private func message(_ text: String) {
        DispatchQueue.main.async { if self.status != text { self.status = text } }
    }
    func session(_ session: ARSession, didFailWithError error: Error) {
        recording = false
        message(error.localizedDescription)
    }
    func sessionWasInterrupted(_ session: ARSession) {
        recording = false
        message("Unterbrochen · bisherigen Scan sichern")
    }
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard frame.timestamp - last > 0.1 else { return }
        last = frame.timestamp
        guard case .normal = frame.camera.trackingState else { message("Langsam bewegen · Tracking sucht"); return }
        guard !recording || cloud.points.count < Cloud.limit else { message("Punktlimit erreicht · sichern"); return }
        guard let depth = frame.sceneDepth, let confidence = depth.confidenceMap else { message("Warte auf LiDAR"); return }
        guard recording else { message("Bereit"); return }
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
        let n = cloud.points.count
        message(n == 0 ? "Kein gültiger Messpunkt" : "Aufnahme · bis 5 m")
        guard n > shown else { return }
        let mesh = geometry(Array(cloud.points[shown..<n]))
        shown = n
        DispatchQueue.main.async {
            let node = SCNNode(geometry: mesh)
            node.simdTransform = base
            self.view.scene.rootNode.addChildNode(node)
            self.count = n
        }
    }
}
