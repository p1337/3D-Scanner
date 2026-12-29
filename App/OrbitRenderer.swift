import Foundation
import Metal

final class OrbitRenderer {
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let depth: MTLTexture
    private let samples: MTLTexture?
    private let vertices: MTLBuffer
    private let indices: MTLBuffer?
    private let atlas: MTLTexture
    let width: Int
    let height: Int
    private let count: Int
    private let orbit: Orbit

    init(model: ScanModel, gpu: MTLDevice, width:Int,height:Int) throws {
        self.width=width
        self.height=height
        orbit = Orbit(bounds:model.extent,pitch:model.pitch)
        let mesh = model.mesh
        count = Int(mesh.indexCount)
        guard let library = gpu.makeDefaultLibrary(),let vertex = library.makeFunction(name:"orbitVertex"),
              let fragment = library.makeFunction(name:"orbitFragment") else { throw ModelError.movie }
        let sampleCount = gpu.supportsTextureSampleCount(4) ? 4 : 1
        let spec = MTLRenderPipelineDescriptor()
        spec.vertexFunction = vertex
        spec.fragmentFunction = fragment
        spec.rasterSampleCount = sampleCount
        spec.colorAttachments[0].pixelFormat = .bgra8Unorm
        spec.depthAttachmentPixelFormat = .depth32Float
        pipeline = try gpu.makeRenderPipelineState(descriptor:spec)
        func target(_ format: MTLPixelFormat) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:width,height:height,mipmapped:false)
            if sampleCount>1 { desc.textureType = .type2DMultisample }
            desc.sampleCount = sampleCount
            desc.storageMode = .private
            desc.usage = .renderTarget
            guard let texture = gpu.makeTexture(descriptor:desc) else { throw ModelError.movie }
            return texture
        }
        depth = try target(.depth32Float)
        samples = sampleCount>1 ? try target(.bgra8Unorm) : nil
        let state = MTLDepthStencilDescriptor()
        state.depthCompareFunction = .less
        state.isDepthWriteEnabled = true
        guard let test = gpu.makeDepthStencilState(descriptor:state) else { throw ModelError.movie }
        depthState = test
        let photo = rsPhotoTexture(mesh)
        let side = max(1,Int(photo.side))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:side,height:side,mipmapped:false)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let texture = gpu.makeTexture(descriptor:desc) else { throw ModelError.movie }
        if photo.rgb != nil {
            guard let buffer = gpu.makeBuffer(length:count*32,options:.storageModeShared),
                  rsExpandUV(mesh,buffer.contents().assumingMemoryBound(to:Float.self),Int32(count*8))==1 else {
                throw ModelError.movie
            }
            vertices = buffer
            indices = nil
            // Upload 32 rows at a time rather than keep a second 64 MB atlas.
            var rows = [UInt8](repeating:255,count:side*32*4)
            for y in stride(from:0,to:side,by:32) {
                try Task.checkCancellation()
                let n = min(32,side-y)
                try rows.withUnsafeMutableBufferPointer { block in
                    guard rsPhotoRows(mesh,Int32(y),Int32(n),block.baseAddress,Int32(block.count))==1,
                          let bytes = block.baseAddress else { throw ModelError.movie }
                    texture.replace(region:MTLRegionMake2D(0,y,side,n),mipmapLevel:0,withBytes:bytes,bytesPerRow:side*4)
                }
            }
        } else {
            guard let v = mesh.vertices, let t = mesh.indices,
                  let buffer = gpu.makeBuffer(bytes:v,length:Int(mesh.vertexCount)*MemoryLayout<RSVertex>.stride,options:.storageModeShared),
                  let order = gpu.makeBuffer(bytes:t,length:count*4,options:.storageModeShared) else {
                throw ModelError.movie
            }
            vertices = buffer
            indices = order
            var white = UInt32.max
            texture.replace(region:MTLRegionMake2D(0,0,1,1),mipmapLevel:0,withBytes:&white,bytesPerRow:4)
        }
        atlas = texture
    }

    func render(into texture: MTLTexture, command: MTLCommandBuffer, fraction: Float,view:Orbit.Camera?=nil) throws {
        guard texture.width==width && texture.height==height else {throw ModelError.movie}
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = samples ?? texture
        if samples != nil { pass.colorAttachments[0].resolveTexture = texture }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = samples == nil ? .store : .multisampleResolve
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0.041,0.06,0.081,1)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        guard let encoder = command.makeRenderCommandEncoder(descriptor:pass) else { throw ModelError.movie }
        var camera = view ?? orbit.camera(fraction:fraction,textured:indices==nil)
        // The shader chooses the vertex layout from this flag. It always
        // belongs to the mesh and cannot be changed by a camera path.
        camera.up.w = indices==nil ? 1:0
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        encoder.setViewport(MTLViewport(originX:0,originY:0,width:Double(width),height:Double(height),znear:0,zfar:1))
        encoder.setVertexBuffer(vertices,offset:0,index:0)
        encoder.setVertexBytes(&camera,length:MemoryLayout<Orbit.Camera>.stride,index:1)
        encoder.setFragmentTexture(atlas,index:0)
        if let indices {
            encoder.drawIndexedPrimitives(type:.triangle,indexCount:count,indexType:.uint32,indexBuffer:indices,indexBufferOffset:0)
        } else {
            encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:count)
        }
        encoder.endEncoding()
    }
}
