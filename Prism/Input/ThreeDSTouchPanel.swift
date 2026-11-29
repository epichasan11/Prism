//
//  ThreeDSTouchPanel.swift
//  Prism
//
//  The bottom screen of the DS family is a resistive touch panel; this layer
//  sits over it and turns touches into normalised 0...1 guest coordinates,
//  which InputRouter merges into PadState every frame.
//
//  Ordering in EmulatorView is what keeps this from fighting the buttons: the
//  panel is added *below* VirtualControlsView, so a touch that lands on a
//  control belongs to that control and only the untouched remainder of the
//  panel area reaches this layer. SwiftUI hit-tests siblings front to back and
//  the overlay clusters only claim points inside their own shapes. Because the
//  two use separate gesture recognisers, a held touch and a held button work at
//  the same time, which is what stylus-plus-buttons games expect.
//

import SwiftUI

/// Where the bottom screen sits inside the emulator view.
///
/// Both cores hand over one stacked frame: 3DS at 400x480 (bottom screen 320 wide,
/// centred), DS at 256x384 (bottom screen fills the width). The renderer
/// letterboxes that image, so the touch panel has to be placed with the same
/// fit. If an integration presents the screens some other way, this is the only
/// place to change.
struct TouchScreenLayout {
    let stackWidth: CGFloat
    let stackHeight: CGFloat
    let bottomWidth: CGFloat
    let bottomHeight: CGFloat

    static let threeDS = TouchScreenLayout(stackWidth: 400, stackHeight: 480,
                                           bottomWidth: 320, bottomHeight: 240)
    static let ds = TouchScreenLayout(stackWidth: 256, stackHeight: 384,
                                      bottomWidth: 256, bottomHeight: 192)

    static func forPlatform(_ platform: GamePlatform) -> TouchScreenLayout {
        platform == .nintendoDS ? .ds : .threeDS
    }

    func bottomScreenRect(in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }

        // Fit the stacked image into the view, preserving its aspect ratio.
        let aspect = stackWidth / stackHeight
        let imageWidth = min(size.width, size.height * aspect)
        let imageHeight = imageWidth / aspect
        let imageOriginX = (size.width - imageWidth) / 2
        let imageOriginY = (size.height - imageHeight) / 2

        let scale = imageWidth / stackWidth
        let width = bottomWidth * scale
        let height = bottomHeight * scale

        return CGRect(x: imageOriginX + (imageWidth - width) / 2,
                      y: imageOriginY + imageHeight - height,
                      width: width,
                      height: height)
    }
}

struct ThreeDSTouchPanel: View {
    let platform: GamePlatform
    let input: InputRouter

    @Environment(\.scenePhase) private var scenePhase

    /// Normalised contact point, non-nil while a finger is down.
    @State private var contact: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let panel = TouchScreenLayout.forPlatform(platform).bottomScreenRect(in: geo.size)

            // Exact frame first, so the overlay and the gesture share the
            // panel's bounds. Sizing a ZStack from the geometry and framing it
            // afterwards would centre an oversized stack, and the contact dot
            // would drift away from the finger.
            Rectangle()
                .fill(Color.white.opacity(contact == nil ? 0 : 0.08))
                .frame(width: panel.width, height: panel.height)
                .overlay { contactDot(in: panel) }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
                .gesture(touchGesture(in: panel))
                .position(x: panel.midX, y: panel.midY)
        }
        // Pausing removes this view (EmulatorView gates it on .running) and so
        // does leaving the screen. A cancelled drag never reaches onEnded, so
        // the contact is dropped here as well as on a normal lift.
        .onDisappear(perform: releaseContact)
        .onChange(of: scenePhase) { phase in
            // Backgrounding cancels the gesture but leaves this view in the
            // hierarchy, so nothing else would drop the contact.
            if phase != .active { releaseContact() }
        }
    }

    @ViewBuilder
    private func contactDot(in panel: CGRect) -> some View {
        if let contact = contact {
            Circle()
                .fill(Color.white.opacity(0.35))
                .frame(width: 26, height: 26)
                .position(x: contact.x * panel.width,
                          y: contact.y * panel.height)
                .allowsHitTesting(false)
        }
    }

    private func touchGesture(in panel: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard panel.width > 0, panel.height > 0 else { return }
                let point = normalised(value.location, in: panel)
                contact = point
                input.setOverlayTouch(x: Float(point.x), y: Float(point.y))
            }
            .onEnded { _ in releaseContact() }
    }

    private func releaseContact() {
        contact = nil
        input.clearOverlayTouch()
    }

    /// DragGesture reports in this view's local space, which is the panel rect.
    private func normalised(_ location: CGPoint, in panel: CGRect) -> CGPoint {
        CGPoint(x: min(max(location.x / panel.width, 0), 1),
                y: min(max(location.y / panel.height, 0), 1))
    }
}
