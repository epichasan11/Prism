//
//  ControlLayout.swift
//  Prism
//
//  Cluster positions are stored normalised to the safe-area size (0...1), so a
//  layout made on an iPhone still makes sense on an iPad.
//

import Combine
import CoreGraphics
import Foundation

struct ControlPlacement: Codable, Equatable {
    var x: CGFloat
    var y: CGFloat
    var scale: CGFloat
    var opacity: Double

    static let fallback = ControlPlacement(x: 0.5, y: 0.5, scale: 1, opacity: 0.9)
}

enum ControlCluster: String, CaseIterable, Codable, Identifiable {
    case leftStick
    case rightStick
    case dpad
    case face
    case shoulderLeft
    case shoulderRight
    case menu

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leftStick: return "Left stick"
        case .rightStick: return "Right stick"
        case .dpad: return "D-pad"
        case .face: return "A / B / X / Y"
        case .shoulderLeft: return "L / ZL"
        case .shoulderRight: return "R / ZR"
        case .menu: return "Start / Select / Home"
        }
    }
}

struct ControlLayout: Codable, Equatable {
    var placements: [String: ControlPlacement]

    static let standard = ControlLayout(placements: [
        ControlCluster.leftStick.rawValue: ControlPlacement(x: 0.13, y: 0.68, scale: 1.0, opacity: 0.92),
        ControlCluster.rightStick.rawValue: ControlPlacement(x: 0.87, y: 0.78, scale: 0.92, opacity: 0.9),
        ControlCluster.dpad.rawValue: ControlPlacement(x: 0.13, y: 0.90, scale: 0.78, opacity: 0.88),
        ControlCluster.face.rawValue: ControlPlacement(x: 0.87, y: 0.62, scale: 1.0, opacity: 0.95),
        ControlCluster.shoulderLeft.rawValue: ControlPlacement(x: 0.10, y: 0.10, scale: 0.9, opacity: 0.9),
        ControlCluster.shoulderRight.rawValue: ControlPlacement(x: 0.90, y: 0.10, scale: 0.9, opacity: 0.9),
        ControlCluster.menu.rawValue: ControlPlacement(x: 0.50, y: 0.06, scale: 0.9, opacity: 0.85)
    ])

    func placement(for cluster: ControlCluster) -> ControlPlacement {
        placements[cluster.rawValue] ?? .fallback
    }

    mutating func set(_ placement: ControlPlacement, for cluster: ControlCluster) {
        placements[cluster.rawValue] = placement
    }

    func isVisible(_ cluster: ControlCluster, on platform: GamePlatform) -> Bool {
        switch cluster {
        case .rightStick:
            return platform.hasRightStick
        default:
            return true
        }
    }
}

@MainActor
final class ControlLayoutStore: ObservableObject {
    private static let defaultsKey = "prism.controlLayout"

    @Published var layout: ControlLayout {
        didSet { save() }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(ControlLayout.self, from: data) {
            layout = decoded
        } else {
            layout = .standard
        }
    }

    func update(_ placement: ControlPlacement, for cluster: ControlCluster) {
        var next = layout
        next.set(placement, for: cluster)
        layout = next
    }

    func reset() {
        layout = .standard
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(layout) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }
}
