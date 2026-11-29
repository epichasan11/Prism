//
//  ControllerManager.swift
//  Prism
//
//  MFi / Xbox / PlayStation controllers via GameController. No polling: the
//  framework calls valueChangedHandler on the queue we choose (.main), and we
//  push a flat snapshot into InputRouter.
//
//  A DualSense (PS5) pad reports an extended profile on iOS 14.5+, so it takes
//  exactly the same path as an Xbox or MFi pad: sticks, d-pad, face buttons,
//  L1/R1, L2/R2 and Menu/Options. The PS button itself is reserved by iOS and
//  never reaches an app.
//

import Combine
import Foundation
import GameController

/// One connected pad, in the shape the UI wants to show.
struct ConnectedController: Identifiable {
    let id: ObjectIdentifier
    let name: String
    /// 0...100, nil when the pad does not report a battery.
    let batteryPercent: Int?
    let isCharging: Bool

    var symbolName: String { "gamecontroller.fill" }

    var batteryDescription: String {
        guard let batteryPercent = batteryPercent else { return "Battery level not reported" }
        return isCharging ? "Charging · \(batteryPercent)%" : "\(batteryPercent)% battery"
    }
}

final class ControllerManager: ObservableObject {
    static let shared = ControllerManager()

    /// Connected pads, published so Settings and the in-game HUD can show them.
    @Published private(set) var controllers: [ConnectedController] = []

    private var connected: [GCController] = []
    private var observers: [NSObjectProtocol] = []

    /// The pad the HUD badge shows (first one connected).
    var primary: ConnectedController? { controllers.first }

    private init() {}

    func start() {
        guard observers.isEmpty else { return }

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .GCControllerDidConnect,
                                           object: nil,
                                           queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            self?.configure(controller)
        })
        observers.append(center.addObserver(forName: .GCControllerDidDisconnect,
                                           object: nil,
                                           queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            self?.forget(controller)
        })

        for controller in GCController.controllers() {
            configure(controller)
        }
        discover()
    }

    /// Scans for nearby MFi pads. A Bluetooth pad paired in iOS Settings
    /// connects without this, but discovery is what makes a freshly paired
    /// controller show up while the app is already open.
    func discover() {
        GCController.startWirelessControllerDiscovery(completionHandler: nil)
    }

    // MARK: - Lifecycle

    private func configure(_ controller: GCController) {
        guard !connected.contains(where: { $0 === controller }) else { return }
        connected.append(controller)

        controller.handlerQueue = .main
        // Index 0 is player 1; a fourth pad falls back to player 1's index.
        if let index = GCControllerPlayerIndex(rawValue: min(connected.count - 1, 3)) {
            controller.playerIndex = index
        }

        // Every modern MFi / Xbox / PlayStation pad reports an extended profile.
        if let pad = controller.extendedGamepad {
            pad.valueChangedHandler = { gamepad, _ in
                ControllerManager.pushExtended(gamepad)
            }
            ControllerManager.pushExtended(pad)
        }

        publishControllers()
    }

    private func forget(_ controller: GCController) {
        connected.removeAll { $0 === controller }
        controller.extendedGamepad?.valueChangedHandler = nil
        // The router mirrors a single pad, so releasing it is the safe state
        // whether or not another controller is still connected.
        InputRouter.shared.clearController()
        publishControllers()
    }

    private func publishControllers() {
        controllers = connected.map { controller in
            let battery = controller.battery
            return ConnectedController(
                id: ObjectIdentifier(controller),
                name: controller.vendorName ?? controller.productCategory,
                batteryPercent: battery.map { Int(($0.batteryLevel * 100).rounded()) },
                isCharging: battery.map { $0.batteryState == .charging || $0.batteryState == .full } ?? false)
        }
    }

    // MARK: - Mapping

    private static func pushExtended(_ pad: GCExtendedGamepad) {
        var buttons: UInt32 = 0

        if pad.buttonA.isPressed { buttons |= PadButton.a.rawValue }
        if pad.buttonB.isPressed { buttons |= PadButton.b.rawValue }
        if pad.buttonX.isPressed { buttons |= PadButton.x.rawValue }
        if pad.buttonY.isPressed { buttons |= PadButton.y.rawValue }
        if pad.dpad.up.isPressed { buttons |= PadButton.up.rawValue }
        if pad.dpad.down.isPressed { buttons |= PadButton.down.rawValue }
        if pad.dpad.left.isPressed { buttons |= PadButton.left.rawValue }
        if pad.dpad.right.isPressed { buttons |= PadButton.right.rawValue }
        if pad.leftShoulder.isPressed { buttons |= PadButton.l.rawValue }
        if pad.rightShoulder.isPressed { buttons |= PadButton.r.rawValue }
        if pad.buttonMenu.isPressed { buttons |= PadButton.start.rawValue }
        if let options = pad.buttonOptions, options.isPressed {
            buttons |= PadButton.select.rawValue
        }
        if let l3 = pad.leftThumbstickButton, l3.isPressed {
            buttons |= PadButton.extra1.rawValue
        }
        if let r3 = pad.rightThumbstickButton, r3.isPressed {
            buttons |= PadButton.extra2.rawValue
        }

        let leftTrigger = triggerValue(pad.leftTrigger.value)
        let rightTrigger = triggerValue(pad.rightTrigger.value)
        if leftTrigger > 0.4 { buttons |= PadButton.zl.rawValue }
        if rightTrigger > 0.4 { buttons |= PadButton.zr.rawValue }

        InputRouter.shared.setControllerState(leftX: deadZone(pad.leftThumbstick.xAxis.value),
                                              leftY: deadZone(pad.leftThumbstick.yAxis.value),
                                              rightX: deadZone(pad.rightThumbstick.xAxis.value),
                                              rightY: deadZone(pad.rightThumbstick.yAxis.value),
                                              leftTrigger: leftTrigger,
                                              rightTrigger: rightTrigger,
                                              buttons: buttons)
    }

    /// Per-axis dead zone with rescale, so a resting DualSense stick reports 0
    /// while the first millimetre of travel still reaches full deflection.
    private static func deadZone(_ value: Float) -> Float {
        let threshold: Float = 0.12
        let magnitude = abs(value)
        guard magnitude > threshold else { return 0 }
        let scaled = (magnitude - threshold) / (1 - threshold)
        return value < 0 ? -scaled : scaled
    }

    /// Analog triggers rest slightly above zero on most pads; everything below
    /// the threshold reads as released, the rest is stretched to 0...1.
    private static func triggerValue(_ value: Float) -> Float {
        let threshold: Float = 0.06
        guard value > threshold else { return 0 }
        return (value - threshold) / (1 - threshold)
    }
}
