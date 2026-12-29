import SwiftUI
import MetalKit
import simd

private struct SplatCamera {
    var right,up,forward,eye,surface: SIMD4<Float>
}

final class SplatRenderer: NSObject,MTKViewDelegate {
    private let model: SplatAsset
    private var pipeline: MTLRenderPipelineState?
    private var queue: MTLCommandQueue?
    private var points: MTLBuffer?
    private var orders = [MTLBuffer]()
    private var current = 0
    private let slots = DispatchSemaphore(value:3)
    private var yaw: Float = 0
    private var pitch: Float = 0.18
    private var zoom: Float = 1
    private var focus: V
    var radius: Float = 1
    var dark = true

    init(model: SplatAsset) {
        self.model = model
        focus = model.extent.center
        super.init()
    }

    func attach(_ view: MTKView) {
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.isMultipleTouchEnabled = true
        view.colorPixelFormat = .bgra8Unorm
        view.isOpaque = true
        do {
            guard MemoryLayout<RSGaussian>.stride==64,MemoryLayout<SplatCamera>.stride==80,
                  let device = view.device, let library = device.makeDefaultLibrary() else { throw SplatError.graphics }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name:"gaussianVertex")
            desc.fragmentFunction = library.makeFunction(name:"gaussianFragment")
            guard desc.vertexFunction != nil, desc.fragmentFunction != nil else { throw SplatError.graphics }
            let target = desc.colorAttachments[0]!
            target.pixelFormat = view.colorPixelFormat
            target.isBlendingEnabled = true
            target.sourceRGBBlendFactor = .one
            target.destinationRGBBlendFactor = .oneMinusSourceAlpha
            target.sourceAlphaBlendFactor = .one
            target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try device.makeRenderPipelineState(descriptor:desc)
            queue = device.makeCommandQueue()
            points = device.makeBuffer(bytes:model.bytes,length:model.count*64,options:.storageModeShared)
            for _ in 0..<3 {
                guard let buffer = device.makeBuffer(length:model.count*4,options:.storageModeShared) else {
                    throw SplatError.graphics
                }
                orders.append(buffer)
            }
            guard queue != nil && points != nil else { throw SplatError.graphics }
            view.delegate = self
            let turn = UIPanGestureRecognizer(target:self,action:#selector(orbit(_:)))
            turn.maximumNumberOfTouches = 1
            view.addGestureRecognizer(turn)
            let pan = UIPanGestureRecognizer(target:self,action:#selector(translate(_:)))
            pan.minimumNumberOfTouches = 2
            view.addGestureRecognizer(pan)
            view.addGestureRecognizer(UIPinchGestureRecognizer(target:self,action:#selector(pinch(_:))))
            let double = UITapGestureRecognizer(target:self,action:#selector(reset(_:)))
            double.numberOfTapsRequired = 2
            view.addGestureRecognizer(double)
        } catch {
            let label = UILabel()
            label.text = SplatError.graphics.localizedDescription
            label.numberOfLines = 0
            label.textAlignment = .center
            label.textColor = .secondaryLabel
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:24),
                label.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-24),
                label.centerYAnchor.constraint(equalTo:view.centerYAnchor)
            ])
        }
    }

    private func camera(_ width: Float,_ height: Float) -> SplatCamera {
        let back = V(sin(yaw)*cos(pitch),sin(pitch),cos(yaw)*cos(pitch))
        let right = V(cos(yaw),0,-sin(yaw))
        let up = simd_cross(back,right)
        let objectSize = max(0.035,simd_length(model.extent.high-model.extent.low))
        let distance = objectSize*1.35/zoom
        let focal = min(width,height)*1.12
        return SplatCamera(right:SIMD4(right,0),up:SIMD4(up,0),forward:SIMD4(-back,0),
                           eye:SIMD4(focus+back*distance,1),surface:SIMD4(width,height,focal,radius))
    }

    @objc private func orbit(_ gesture: UIPanGestureRecognizer) {
        guard let view = gesture.view as? MTKView else { return }
        let d = gesture.translation(in:view)
        yaw -= Float(d.x)*0.009
        pitch = min(1.52,max(-1.52,pitch+Float(d.y)*0.009))
        gesture.setTranslation(.zero,in:view)
        view.setNeedsDisplay()
    }
    @objc private func translate(_ gesture: UIPanGestureRecognizer) {
        guard let view = gesture.view as? MTKView else { return }
        let d = gesture.translation(in:view)
        let c = camera(Float(view.bounds.width),Float(view.bounds.height))
        let right = V(c.right.x,c.right.y,c.right.z), up = V(c.up.x,c.up.y,c.up.z)
        let distance = simd_distance(focus,V(c.eye.x,c.eye.y,c.eye.z))
        focus += (up*Float(d.y)-right*Float(d.x))*(distance/max(c.surface.z,1))
        gesture.setTranslation(.zero,in:view)
        view.setNeedsDisplay()
    }
    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        zoom = min(32,max(0.14,zoom*Float(gesture.scale)))
        gesture.scale = 1
        gesture.view?.setNeedsDisplay()
    }
    @objc private func reset(_ gesture: UITapGestureRecognizer) {
        yaw = 0
        pitch = 0.18
        zoom = 1
        focus = model.extent.center
        gesture.view?.setNeedsDisplay()
    }
    func mtkView(_ view: MTKView,drawableSizeWillChange size: CGSize) { view.setNeedsDisplay() }

    func draw(in view: MTKView) {
        guard let queue,let pipeline,let points,orders.count==3,view.drawableSize.width>0,view.drawableSize.height>0 else { return }
        guard slots.wait(timeout:.now()) == .success else {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.016) { [weak view] in view?.setNeedsDisplay() }
            return
        }
        var dispatched = false
        defer { if !dispatched { slots.signal() } }
        var params = camera(Float(view.drawableSize.width),Float(view.drawableSize.height))
        let axis = V(params.forward.x,params.forward.y,params.forward.z)
        let order = orders[current]
        guard model.order(axis,output:order.contents().assumingMemoryBound(to:UInt32.self)) else { return }
        view.clearColor = dark ? MTLClearColorMake(0.04,0.06,0.08,1) : MTLClearColorMake(0.9,0.92,0.94,1)
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let command = queue.makeCommandBuffer(),let encoder = command.makeRenderCommandEncoder(descriptor:pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(points,offset:0,index:0)
        encoder.setVertexBuffer(order,offset:0,index:1)
        encoder.setVertexBytes(&params,length:MemoryLayout<SplatCamera>.stride,index:2)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:6,instanceCount:model.count)
        encoder.endEncoding()
        command.present(drawable)
        let semaphore = slots
        command.addCompletedHandler { _ in semaphore.signal() }
        current = (current+1)%3
        dispatched = true
        command.commit()
    }
}

struct SplatViewer: UIViewRepresentable {
    let model: SplatAsset
    let radius: Float
    let dark: Bool
    func makeCoordinator() -> SplatRenderer { SplatRenderer(model:model) }
    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame:.zero,device:MTLCreateSystemDefaultDevice())
        context.coordinator.attach(view)
        return view
    }
    func updateUIView(_ uiView: MTKView,context: Context) {
        context.coordinator.radius = radius
        context.coordinator.dark = dark
        uiView.setNeedsDisplay()
    }
}
