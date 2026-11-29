//
//  MetalSurfaceViews.swift
//  Prism
//
//  Two rendering surfaces:
//    * MetalEmulatorView  - MTKView, used for CPUFramebuffer cores.
//    * MetalHostView      - bare CAMetalLayer handed to cores that present
//                           themselves (Citra's Metal renderer, MoltenVK).
//

import MetalKit
import SwiftUI
import UIKit

// MARK: - MTKView path

struct MetalEmulatorView: UIViewRepresentable {
    let presenter: MetalPresenter?
    /// Host pacing rate; 30 while the device is throttled so the view does not
    /// wake the display link more often than the core produces frames.
    let frameRate: Double

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.delegate = presenter
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = Int(max(1, frameRate.rounded()))
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        view.autoResizeDrawable = true
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        uiView.delegate = presenter
        // SwiftUI re-runs this on every HUD update; assigning an unchanged rate
        // would rebuild the display link for nothing.
        let rate = Int(max(1, frameRate.rounded()))
        if uiView.preferredFramesPerSecond != rate {
            uiView.preferredFramesPerSecond = rate
        }
    }
}

// MARK: - Direct CAMetalLayer path

final class MetalLayerHostView: UIView {
    /// Called from layoutSubviews, i.e. only once the view has a real size.
    var onLayout: ((CAMetalLayer, CGSize) -> Void)?

    override class var layerClass: AnyClass { CAMetalLayer.self }

    var metalLayer: CAMetalLayer {
        // layerClass guarantees this cast.
        layer as! CAMetalLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        metalLayer.drawableSize = CGSize(width: max(1, bounds.width * metalLayer.contentsScale),
                                         height: max(1, bounds.height * metalLayer.contentsScale))
        onLayout?(metalLayer, bounds.size)
    }
}

struct MetalHostView: UIViewRepresentable {
    let onSurfaceReady: (CAMetalLayer, CGSize) -> Void

    func makeUIView(context: Context) -> MetalLayerHostView {
        let view = MetalLayerHostView()
        view.backgroundColor = .black
        view.isMultipleTouchEnabled = true
        view.metalLayer.contentsScale = max(1, UIScreen.main.scale)
        view.metalLayer.pixelFormat = .bgra8Unorm
        view.metalLayer.framebufferOnly = true
        view.metalLayer.maximumDrawableCount = 3
        view.onLayout = onSurfaceReady
        return view
    }

    func updateUIView(_ uiView: MetalLayerHostView, context: Context) {
        uiView.onLayout = onSurfaceReady
    }
}
