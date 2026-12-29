import ARKit
import AVFoundation
import Combine

/// Sample the actual viewfinder luminance. The AR light estimate is a secondary
/// signal because auto exposure can brighten a nearly black input.
struct LightGauge {
    private var since: Double?
    private var lastProbe = -Double.infinity
    private(set) var dark = false

    mutating func update(frame: ARFrame) -> Bool {
        let time = frame.timestamp
        guard time-lastProbe >= 0.12 else { return dark }
        lastProbe = time
        let image = frame.capturedImage
        guard CVPixelBufferGetPlaneCount(image) >= 1,
              CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess else { return dark }
        defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
        guard let yPlane = CVPixelBufferGetBaseAddressOfPlane(image,0) else { return dark }
        let w = CVPixelBufferGetWidthOfPlane(image,0), h = CVPixelBufferGetHeightOfPlane(image,0)
        let row = CVPixelBufferGetBytesPerRowOfPlane(image,0)
        var total = 0, dim = 0, n = 0
        for y in stride(from:h/8,to:h-h/8,by:max(1,h/22)) {
            for x in stride(from:w/8,to:w-w/8,by:max(1,w/30)) {
                let v = Int(yPlane.load(fromByteOffset:y*row+x,as:UInt8.self))
                total += v
                if v < 38 { dim += 1 }
                n += 1
            }
        }
        let ambient = frame.lightEstimate?.ambientIntensity ?? 1000
        let mean = total/max(1,n)
        let tooDim = mean < 36 || dim*100 > n*76 || (ambient < 85 && mean < 85)
        let bright = mean > 58 && dim*100 < n*60 && (ambient > 115 || mean > 95)
        let change = dark ? bright : tooDim
        if !change { since = nil }
        else if let start = since {
            if time-start > (dark ? 0.9 : 0.28) {
                dark.toggle()
                since = nil
            }
        } else { since = time }
        return dark
    }
}

final class ScanLight: ObservableObject {
    @Published private(set) var on = false
    @Published private(set) var busy = false
    @Published var note: String?
    private let queue = DispatchQueue(label:"RaumScan.lamp",qos:.userInitiated)
    private var activeDevice: AVCaptureDevice?

    func set(_ enabled: Bool, level: Float, direct: Bool) {
        busy = true
        note = nil
        queue.async {
            let preferred = direct ? AVCaptureDevice.default(.builtInLiDARDepthCamera,for:.video,position:.back) :
                ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera
            let standard = AVCaptureDevice.default(.builtInWideAngleCamera,for:.video,position:.back)
            let device = self.activeDevice ?? (preferred?.hasTorch == true ? preferred : standard)
            var message: String?
            do {
                guard let device, device.hasTorch, !enabled || device.isTorchAvailable else {
                    throw CameraIssue.light
                }
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if enabled {
                    try device.setTorchModeOn(level:max(0.05,min(level,1)))
                    self.activeDevice = device
                } else {
                    device.torchMode = .off
                    self.activeDevice = nil
                }
            } catch {
                if enabled { message = "Licht derzeit nicht verfügbar. Bei Hitze kann iOS die LED sperren." }
            }
            let state = device?.torchMode == .on
            let warning = message
            DispatchQueue.main.async {
                self.on = state
                self.note = warning
                self.busy = false
            }
        }
    }

    func stop() {
        queue.async {
            if let device = self.activeDevice, (try? device.lockForConfiguration()) != nil {
                device.torchMode = .off
                device.unlockForConfiguration()
            }
            self.activeDevice = nil
            DispatchQueue.main.async {
                self.on = false
                self.busy = false
            }
        }
    }
}

enum CameraIssue: LocalizedError {
    case direct, light
    var errorDescription: String? {
        switch self {
        case .direct: return "Direkter LiDAR-Zugriff ist nicht verfügbar. Wechsle zu „Auto“."
        case .light: return "Die Taschenlampe ist nicht verfügbar."
        }
    }
}

/// Geometry never waits for a feature in the video. A second, optional stream
/// only supplies measured lens calibration if the depth buffer lacks it.
/// RGB pixels from this stream are neither read nor retained.
final class DirectLiDAR: NSObject, AVCaptureDepthDataOutputDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureDepthDataOutput()
    private let video = AVCaptureVideoDataOutput()
    private var videoCalibration: (time: Double, aspect: Float, k: SIMD4<Float>)?
    private let control = DispatchQueue(label:"RaumScan.direct.setup",qos:.userInitiated)
    private let frames = DispatchQueue(label:"RaumScan.direct.frame",qos:.userInteractive)
    var receive: ((AVDepthData,Double,SIMD4<Float>?) -> Void)?
    var failure: ((String) -> Void)?
    var interrupted: (() -> Void)?
    private var observers = [NSObjectProtocol]()
    private var enabled = false

    func start(filtered: Bool) {
        control.async {
            do {
                try self.configure(filtered:filtered)
                self.enabled = true
                let center = NotificationCenter.default
                self.observers.append(center.addObserver(forName:AVCaptureSession.wasInterruptedNotification,
                                                        object:self.session,queue:nil) { [weak self] _ in
                    self?.interrupted?()
                })
                self.observers.append(center.addObserver(forName:AVCaptureSession.runtimeErrorNotification,
                                                        object:self.session,queue:nil) { [weak self] _ in
                    self?.interrupted?()
                })
                self.session.startRunning()
                if !self.session.isRunning { self.failure?(CameraIssue.direct.localizedDescription) }
            } catch { self.failure?(error.localizedDescription) }
        }
    }

    func filter(_ on:Bool) {
        control.async {
            guard self.enabled else {return}
            self.output.isFilteringEnabled = on
        }
    }

    func wake() {
        control.async {
            guard self.enabled,!self.session.isRunning,!self.session.isInterrupted else {return}
            self.session.startRunning()
            if !self.session.isRunning {self.failure?(CameraIssue.direct.localizedDescription)}
        }
    }

    func stop() {
        control.async {
            self.enabled = false
            for token in self.observers {NotificationCenter.default.removeObserver(token)}
            self.observers.removeAll()
            self.output.setDelegate(nil,callbackQueue:nil)
            self.video.setSampleBufferDelegate(nil,queue:nil)
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func configure(filtered:Bool) throws {
        guard let camera = AVCaptureDevice.default(.builtInLiDARDepthCamera,for:.video,position:.back) else { throw CameraIssue.direct }
        let input = try AVCaptureDeviceInput(device:camera)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input) else { throw CameraIssue.direct }
        session.addInput(input)
        if session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority }
        func dimensions(_ f: AVCaptureDevice.Format) -> CMVideoDimensions {
            CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        }
        var best: (video:AVCaptureDevice.Format,depth:AVCaptureDevice.Format,rank:Int)?
        for video in camera.formats {
            let width = Int(dimensions(video).width)
            guard width > 0 else { continue }
            let fullRange = CMFormatDescriptionGetMediaSubType(video.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            for depth in video.supportedDepthDataFormats {
                let kind = CMFormatDescriptionGetMediaSubType(depth.formatDescription)
                guard kind == kCVPixelFormatType_DepthFloat16 || kind == kCVPixelFormatType_DepthFloat32 else { continue }
                let normal = !video.isVideoBinned && width<=2560
                let pixels = Int(dimensions(depth).width)*Int(dimensions(depth).height)
                guard pixels>0 && pixels<=1_500_000 else { continue }
                let rank = (normal ? 50_000_000 : 0) + (fullRange ? 20_000_000 : 0)
                    + pixels*10 - abs(1920-width) + (kind==kCVPixelFormatType_DepthFloat16 ? 1 : 0)
                if best == nil || rank > (best?.rank ?? 0) { best = (video,depth,rank) }
            }
        }
        guard let best else { throw CameraIssue.direct }
        try camera.lockForConfiguration()
        camera.activeFormat = best.video
        camera.activeDepthDataFormat = best.depth
        camera.unlockForConfiguration()
        guard session.canAddOutput(output) else { throw CameraIssue.direct }
        session.addOutput(output)
        output.isFilteringEnabled = filtered
        output.alwaysDiscardsLateDepthData = true
        output.setDelegate(self,callbackQueue:frames)
        guard let connection = output.connection(with:.depthData) else { throw CameraIssue.direct }
        if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
        connection.isEnabled = true
        // Depth delivery stays independent of this optional calibration path.
        if session.canAddOutput(video) {
            session.addOutput(video)
            video.alwaysDiscardsLateVideoFrames = true
            if let lens = video.connection(with:.video), lens.isCameraIntrinsicMatrixDeliverySupported {
                if lens.isVideoRotationAngleSupported(0) { lens.videoRotationAngle = 0 }
                lens.isCameraIntrinsicMatrixDeliveryEnabled = true
                video.setSampleBufferDelegate(self,queue:frames)
            } else { session.removeOutput(video) }
        }
    }

    func captureOutput(_ output: AVCaptureOutput,didOutput sample: CMSampleBuffer,from connection: AVCaptureConnection) {
        guard let data = CMGetAttachment(sample,key:kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix,
                                         attachmentModeOut:nil) as? Data,
              data.count >= MemoryLayout<simd_float3x3>.size,
              let format = CMSampleBufferGetFormatDescription(sample) else { return }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        let w = Float(dimensions.width), h = Float(dimensions.height)
        let m = data.withUnsafeBytes { $0.loadUnaligned(as:simd_float3x3.self) }
        guard w>0, h>0, m[0].x>0, m[1].y>0 else { return }
        let k = SIMD4<Float>(m[0].x/w,m[1].y/h,(m[2].x+0.5)/w,(m[2].y+0.5)/h)
        videoCalibration = (CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)),w/h,k)
    }

    func depthDataOutput(_ output: AVCaptureDepthDataOutput,didOutput depthData: AVDepthData,
                         timestamp: CMTime,connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        let time = CMTimeGetSeconds(timestamp)
        var fallback: SIMD4<Float>?
        if depthData.cameraCalibrationData==nil, let lens = videoCalibration, abs(lens.time-time)<0.12 {
            let buffer = depthData.depthDataMap
            let aspect = Float(CVPixelBufferGetWidth(buffer))/Float(CVPixelBufferGetHeight(buffer))
            if abs(lens.aspect-aspect)<0.003 { fallback = lens.k }
        }
        receive?(depthData,abs(time-now)<1 ? time : now,fallback)
    }
}

import SwiftUI

struct LightBar: View {
    @ObservedObject var scanner: Scanner
    @ObservedObject var lamp: ScanLight
    let level: Double
    let switchMode: () -> Void

    private func sensor(_ title: String,_ symbol: String,_ depth: Bool) -> some View {
        let chosen = depth == scanner.direct
        return Button {
            if !chosen { switchMode() }
        } label: {
            Label(title,systemImage:symbol)
                .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.82)
                .padding(.horizontal,11).frame(minHeight:38)
                .foregroundStyle(chosen ? Color.black:Color.white)
                .background(chosen ? Color.mint:Color.clear,in:Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(chosen ? .isSelected:[])
            .accessibilityHint(depth ? "Direktes LiDAR-Tiefenbild ohne Farbkamera." : "ARKit mit Farbe und automatischem Tiefenbild.")
    }

    var body: some View {
        VStack(spacing:8) {
            HStack(spacing:10) {
                if !scanner.active {
                    HStack(spacing:2) {
                        sensor("Auto","camera",false)
                        sensor("LiDAR S/W","circle.lefthalf.filled",true)
                    }.padding(4).background(.black.opacity(0.67),in:Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.20)))
                }
                if scanner.active {
                    Button { scanner.takePhoto() } label: {
                        HStack(spacing:8) {
                            if scanner.awaitingPhoto { ProgressView() }
                            else { Image(systemName:"camera.fill").font(.title3) }
                            Text(scanner.savedImages.formatted())
                                .font(.subheadline.monospacedDigit().bold()).contentTransition(.numericText())
                        }.padding(.horizontal,14).frame(minHeight:46)
                            .background(.black.opacity(0.68),in:Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.26)))
                    }.buttonStyle(.plain)
                        .disabled(scanner.paused || scanner.awaitingPhoto || scanner.imageNote != nil)
                        .accessibilityLabel("Einzelbild mit Tiefendaten aufnehmen")
                        .accessibilityValue("\(scanner.savedImages) aufgenommen")
                    if !scanner.photoStatus.isEmpty {
                        Text(scanner.photoStatus).font(.caption.bold()).lineLimit(2)
                            .padding(8).background(.black.opacity(0.72),in:RoundedRectangle(cornerRadius:12))
                    }
                }
                Spacer()
                Button {
                    lamp.set(!lamp.on,level:Float(level),direct:scanner.direct)
                } label: {
                    Image(systemName:lamp.on ? "flashlight.on.fill" : "flashlight.off.fill")
                        .font(.title3.bold()).frame(width:48,height:48)
                        .foregroundStyle(lamp.on ? Color.black : Color.white)
                        .background(lamp.on ? Color.yellow : Color.black.opacity(0.65),in:Circle())
                        .overlay(Circle().stroke(.white.opacity(0.25)))
                }.accessibilityLabel(lamp.on ? "Taschenlampe ausschalten" : "Taschenlampe einschalten")
                 .disabled(lamp.busy)
            }.foregroundStyle(.white)
            if let issue = scanner.imageNote {
                Text(issue).font(.footnote).foregroundStyle(.yellow)
                    .padding(8).background(.black.opacity(0.75),in:RoundedRectangle(cornerRadius:12))
            }
            if scanner.permissionDenied {
                Button("Kamerazugriff erlauben") {
                    if let url = URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }.buttonStyle(.borderedProminent)
            } else if let note = lamp.note {
                Text(note).font(.footnote).foregroundStyle(.yellow)
            } else if scanner.active && scanner.trackingLost && !scanner.paused {
                Label("Position gesucht · keine neuen Punkte",systemImage:"exclamationmark.triangle.fill")
                    .font(.footnote.bold()).foregroundStyle(.orange).lineLimit(2)
                    .padding(.horizontal,12).padding(.vertical,8).background(.black.opacity(0.80),in:Capsule())
            } else if scanner.dark {
                Label("Zu dunkel · LiDAR in S/W",systemImage:"moon.fill")
                    .font(.footnote.bold()).foregroundStyle(.yellow)
                    .padding(.horizontal,12).padding(.vertical,8).background(.black.opacity(0.75),in:Capsule())
            }
        }
    }
}
