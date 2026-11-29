//
//  MetalPresenter.swift
//  Prism
//
//  MTKView-based presentation for cores in PresentationMode::CPUFramebuffer.
//  Frames arrive as RGBA8 and are uploaded into one reused MTLTexture, then
//  drawn as a single fullscreen triangle with a nearest-neighbour sampler
//  (pixel art must not be blurred). Letterboxing is done with the viewport, so
//  no matrix maths is involved.
//
//  Two things here exist purely for smoothness:
//    * the staging buffer is allocated once per resolution, never per frame, so
//      a 60 fps stream does not churn the allocator on the emulation thread;
//    * a frame that arrives while the GPU still has both command buffers in
//      flight is dropped instead of queued, which keeps latency at one frame
//      instead of letting a slow thermal state build a backlog.
//
//  Shaders are compiled at runtime from source. That keeps the target free of a
//  .metal build phase at the cost of a few milliseconds at first launch.
//

import Dispatch
import Foundation
import MetalKit

final class MetalPresenter: NSObject, MTKViewDelegate {
    /// Command buffers the GPU may still be working on. Two hides one frame of
    /// latency without letting a stalled GPU queue up an unbounded backlog.
    private static let maxFramesInFlight = 2

    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var sampler: MTLSamplerState?
    private let inFlight = DispatchSemaphore(value: MetalPresenter.maxFramesInFlight)

    private let frameLock = NSLock()
    /// Written by the emulation thread, read by the draw callback. Reused
    /// buffer: one allocation per resolution change, not one per frame.
    private var staging: [UInt8] = []
    private var pendingWidth = 0
    private var pendingHeight = 0
    private var pendingBytesPerRow = 0
    private var hasPendingFrame = false
    private var texture: MTLTexture?

    override init() {
        device = MTLCreateSystemDefaultDevice()
        commandQueue = device?.makeCommandQueue()
        super.init()
        buildPipeline()
    }

    /// True when this presenter can actually put pixels on screen. The view
    /// uses it to avoid showing a black surface with no explanation.
    var isReady: Bool { device != nil && commandQueue != nil && pipeline != nil }

    // MARK: - Frame input (called from the emulation thread)

    func submit(rgba: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int) {
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return }
        let byteCount = bytesPerRow * height

        frameLock.lock()
        if staging.count != byteCount {
            staging = [UInt8](repeating: 0, count: byteCount)
        }
        staging.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            base.copyMemory(from: rgba, byteCount: byteCount)
        }
        pendingWidth = width
        pendingHeight = height
        pendingBytesPerRow = bytesPerRow
        // Latest frame wins. If the display never got to the previous one, this
        // replaces it, because showing a stale frame only adds latency.
        hasPendingFrame = true
        frameLock.unlock()
    }

    // MARK: - Pressure

    /// Drops the queued frame and the upload texture. Both are recreated on the
    /// next submit/draw, so this only costs one frame and is the host's answer
    /// to an iOS memory warning.
    func trim() {
        frameLock.lock()
        staging = []
        hasPendingFrame = false
        texture = nil
        frameLock.unlock()
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let commandQueue = commandQueue, let pipeline = pipeline else { return }

        // Upload whatever arrived, under the lock that keeps the staging buffer
        // valid. The copy is ~0.1 ms for a 3DS frame.
        frameLock.lock()
        let hasFrame = hasPendingFrame
        if hasFrame { hasPendingFrame = false }
        let uploaded = hasFrame ? uploadLocked() : nil
        frameLock.unlock()

        // Nothing new since the last draw: return before touching a drawable.
        // When the core runs below the display rate this is what stops Prism
        // from burning battery and heat to present identical pixels.
        guard let texture = uploaded else { return }

        // GPU still busy: drop this frame rather than queue another one.
        guard inFlight.wait(timeout: .now()) == .success else { return }

        guard let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            inFlight.signal()
            return
        }

        let target = view.drawableSize
        let sourceWidth = CGFloat(texture.width)
        let sourceHeight = CGFloat(texture.height)
        let scale = min(target.width / sourceWidth, target.height / sourceHeight)
        let width = max(1, sourceWidth * scale)
        let height = max(1, sourceHeight * scale)
        encoder.setViewport(MTLViewport(originX: (target.width - width) / 2,
                                        originY: (target.height - height) / 2,
                                        width: width,
                                        height: height,
                                        znear: 0,
                                        zfar: 1))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(texture, index: 0)
        if let sampler = sampler {
            encoder.setFragmentSamplerState(sampler, index: 0)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        let semaphore = inFlight
        commandBuffer.addCompletedHandler { _ in semaphore.signal() }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - Setup

    private func buildPipeline() {
        guard let device = device else { return }

        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "prism_vertex")
            descriptor.fragmentFunction = library.makeFunction(name: "prism_fragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            print("[Prism] Metal pipeline creation failed: \(error)")
        }

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .nearest
        samplerDescriptor.magFilter = .nearest
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        sampler = device.makeSamplerState(descriptor: samplerDescriptor)
    }

    /// Caller must hold `frameLock`: the staging buffer is read here.
    private func uploadLocked() -> MTLTexture? {
        guard let device = device, pendingWidth > 0, pendingHeight > 0 else { return nil }

        if texture == nil || texture?.width != pendingWidth || texture?.height != pendingHeight {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                     width: pendingWidth,
                                                                     height: pendingHeight,
                                                                     mipmapped: false)
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            texture = device.makeTexture(descriptor: descriptor)
        }

        guard let target = texture else { return nil }
        staging.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            target.replace(region: MTLRegionMake2D(0, 0, pendingWidth, pendingHeight),
                           mipmapLevel: 0,
                           withBytes: base,
                           bytesPerRow: pendingBytesPerRow)
        }
        return target
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut prism_vertex(uint vertexID [[vertex_id]]) {
        float2 positions[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        float2 p = positions[vertexID];
        VertexOut out;
        out.position = float4(p, 0.0, 1.0);
        // Texture rows arrive top-first; flip V so the image is upright.
        out.uv = float2((p.x + 1.0) * 0.5, 1.0 - (p.y + 1.0) * 0.5);
        return out;
    }

    fragment float4 prism_fragment(VertexOut in [[stage_in]],
                                   texture2d<float> source [[texture(0)]],
                                   sampler nearestSampler [[sampler(0)]]) {
        return source.sample(nearestSampler, in.uv);
    }
    """
}
