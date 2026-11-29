//
//  InputRouter.swift
//  Prism
//
//  Merges the two live input sources into the flat PRISMPadState the core reads
//  once per frame:
//    * touch overlay  (rendered by VirtualControlsView)
//    * controller     (GameController framework, via ControllerManager)
//    * touch panel    (the console's bottom screen, via ThreeDSTouchPanel)
//
//  Written from the main thread, read from the emulation thread, so every
//  access goes through one lock and returns a value copy.
//

import CoreGraphics
import Foundation

/// Mirror of prism::Button / the button table in PRISMEmulatorBridge.h.
struct PadButton: OptionSet, Hashable {
    let rawValue: UInt32

    static let a         = PadButton(rawValue: 1 << 0)
    static let b         = PadButton(rawValue: 1 << 1)
    static let x         = PadButton(rawValue: 1 << 2)
    static let y         = PadButton(rawValue: 1 << 3)
    static let up        = PadButton(rawValue: 1 << 4)
    static let down      = PadButton(rawValue: 1 << 5)
    static let left      = PadButton(rawValue: 1 << 6)
    static let right     = PadButton(rawValue: 1 << 7)
    static let l         = PadButton(rawValue: 1 << 8)
    static let r         = PadButton(rawValue: 1 << 9)
    static let zl        = PadButton(rawValue: 1 << 10)
    static let zr        = PadButton(rawValue: 1 << 11)
    static let start     = PadButton(rawValue: 1 << 12)
    static let select    = PadButton(rawValue: 1 << 13)
    static let home      = PadButton(rawValue: 1 << 14)
    static let capture   = PadButton(rawValue: 1 << 15)
    static let extra1    = PadButton(rawValue: 1 << 16)
    static let extra2    = PadButton(rawValue: 1 << 17)
}

final class InputRouter {
    static let shared = InputRouter()

    private struct Components {
        var leftX: Float = 0
        var leftY: Float = 0
        var rightX: Float = 0
        var rightY: Float = 0
        var leftTrigger: Float = 0
        var rightTrigger: Float = 0
        var buttons: UInt32 = 0
        // Guest-space contact on the 3DS bottom screen, 0...1, top-left origin.
        var touchActive = false
        var touchX: Float = 0
        var touchY: Float = 0
    }

    private let lock = NSLock()
    private var controller = Components()
    private var overlay = Components()

    private init() {}

    // MARK: - Overlay input

    func setOverlayButton(_ button: PadButton, pressed: Bool) {
        mutate(isController: false) { components in
            if pressed {
                components.buttons |= button.rawValue
            } else {
                components.buttons &= ~button.rawValue
            }
        }
    }

    func setOverlayLeftStick(x: Float, y: Float) {
        mutate(isController: false) { components in
            components.leftX = x
            components.leftY = y
        }
    }

    func setOverlayRightStick(x: Float, y: Float) {
        mutate(isController: false) { components in
            components.rightX = x
            components.rightY = y
        }
    }

    /// Bottom-screen contact for the console touch panel. Coordinates are
    /// normalised to the guest screen, so the host never has to know its size.
    func setOverlayTouch(x: Float, y: Float) {
        mutate(isController: false) { components in
            components.touchActive = true
            components.touchX = min(max(x, 0), 1)
            components.touchY = min(max(y, 0), 1)
        }
    }

    func clearOverlayTouch() {
        mutate(isController: false) { components in
            components.touchActive = false
            components.touchX = 0
            components.touchY = 0
        }
    }

    /// Called when the overlay is hidden or a game closes, so held buttons and
    /// a held touch do not stay latched.
    func clearOverlay() {
        lock.lock()
        overlay = Components()
        lock.unlock()
    }

    // MARK: - Controller input

    func setControllerState(leftX: Float,
                            leftY: Float,
                            rightX: Float,
                            rightY: Float,
                            leftTrigger: Float,
                            rightTrigger: Float,
                            buttons: UInt32) {
        lock.lock()
        controller = Components(leftX: leftX,
                                leftY: leftY,
                                rightX: rightX,
                                rightY: rightY,
                                leftTrigger: leftTrigger,
                                rightTrigger: rightTrigger,
                                buttons: buttons)
        lock.unlock()
    }

    func clearController() {
        lock.lock()
        controller = Components()
        lock.unlock()
    }

    // MARK: - Read

    func mergedPadState() -> PRISMPadState {
        lock.lock()
        defer { lock.unlock() }

        var state = PRISMPadState()
        state.buttons = controller.buttons | overlay.buttons
        state.leftStickX = InputRouter.dominant(controller.leftX, overlay.leftX)
        state.leftStickY = InputRouter.dominant(controller.leftY, overlay.leftY)
        state.rightStickX = InputRouter.dominant(controller.rightX, overlay.rightX)
        state.rightStickY = InputRouter.dominant(controller.rightY, overlay.rightY)
        state.leftTrigger = max(controller.leftTrigger, overlay.leftTrigger)
        state.rightTrigger = max(controller.rightTrigger, overlay.rightTrigger)
        state.touchActive = overlay.touchActive
        state.touchX = overlay.touchX
        state.touchY = overlay.touchY
        return state
    }

    // MARK: - Helpers

    private func mutate(isController: Bool, _ body: (inout Components) -> Void) {
        lock.lock()
        if isController {
            body(&controller)
        } else {
            body(&overlay)
        }
        lock.unlock()
    }

    private static func dominant(_ a: Float, _ b: Float) -> Float {
        abs(a) >= abs(b) ? a : b
    }
}
