//
//  VirtualControlsView.swift
//  Prism
//
//  The touch overlay. Everything is drawn from ControlLayout, so the settings
//  editor can move/scale clusters without touching this file.
//

import SwiftUI

struct VirtualControlsView: View {
    let platform: GamePlatform
    let layout: ControlLayout
    let input: InputRouter

    var body: some View {
        GeometryReader { geo in
            ZStack {
                cluster(.leftStick, in: geo) {
                    VirtualStick(input: input, isLeft: true, tint: .white)
                }
                cluster(.dpad, in: geo) {
                    DPadCluster(input: input)
                }
                cluster(.face, in: geo) {
                    FaceCluster(input: input)
                }
                cluster(.shoulderLeft, in: geo) {
                    ShoulderCluster(input: input, isLeft: true, hasTriggers: platform.hasAnalogTriggers)
                }
                cluster(.shoulderRight, in: geo) {
                    ShoulderCluster(input: input, isLeft: false, hasTriggers: platform.hasAnalogTriggers)
                }
                cluster(.menu, in: geo) {
                    MenuCluster(input: input, platform: platform)
                }
                if layout.isVisible(.rightStick, on: platform) {
                    cluster(.rightStick, in: geo) {
                        VirtualStick(input: input, isLeft: false, tint: .white)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func cluster<Content: View>(_ cluster: ControlCluster,
                                        in geo: GeometryProxy,
                                        @ViewBuilder content: () -> Content) -> some View {
        let placement = layout.placement(for: cluster)
        content()
            .scaleEffect(placement.scale)
            .opacity(placement.opacity)
            .position(x: geo.size.width * placement.x,
                      y: geo.size.height * placement.y)
    }
}

// MARK: - Stick

struct VirtualStick: View {
    let input: InputRouter
    let isLeft: Bool
    var tint: Color = .white

    @State private var knob: CGSize = .zero
    @State private var active = false

    private let radius: CGFloat = 58
    private let travel: CGFloat = 46
    private let deadZone: CGFloat = 0.14

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.opacity(0.10))
            Circle()
                .strokeBorder(tint.opacity(0.28), lineWidth: 1.5)
            Circle()
                .fill(tint.opacity(active ? 0.45 : 0.28))
                .frame(width: 54, height: 54)
                .overlay(Circle().strokeBorder(tint.opacity(0.5), lineWidth: 1))
                .offset(knob)
        }
        .frame(width: radius * 2, height: radius * 2)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let dx = value.location.x - radius
                    let dy = value.location.y - radius
                    let distance = min(sqrt(dx * dx + dy * dy), travel)
                    guard distance > 1 else { return }
                    let angle = atan2(dy, dx)
                    knob = CGSize(width: cos(angle) * distance, height: sin(angle) * distance)
                    active = true

                    var nx = Float(distance / travel) * Float(cos(angle))
                    var ny = Float(distance / travel) * Float(sin(angle))
                    if abs(nx) < Float(deadZone) { nx = 0 }
                    if abs(ny) < Float(deadZone) { ny = 0 }

                    // Screen-space dy grows downwards; PadState and the
                    // controller path both use the game convention where up is
                    // positive, so the value is flipped here once.
                    if isLeft {
                        input.setOverlayLeftStick(x: nx, y: -ny)
                    } else {
                        input.setOverlayRightStick(x: nx, y: -ny)
                    }
                }
                .onEnded { _ in
                    knob = .zero
                    active = false
                    if isLeft {
                        input.setOverlayLeftStick(x: 0, y: 0)
                    } else {
                        input.setOverlayRightStick(x: 0, y: 0)
                    }
                }
        )
    }
}

// MARK: - Face buttons

struct FaceCluster: View {
    let input: InputRouter

    private let diameter: CGFloat = 54
    private let spread: CGFloat = 34

    var body: some View {
        ZStack {
            OverlayButton(label: "X", button: .x, input: input, diameter: diameter)
                .offset(y: -spread)
            OverlayButton(label: "B", button: .b, input: input, diameter: diameter)
                .offset(y: spread)
            OverlayButton(label: "Y", button: .y, input: input, diameter: diameter)
                .offset(x: -spread)
            OverlayButton(label: "A", button: .a, input: input, diameter: diameter)
                .offset(x: spread)
        }
        .frame(width: diameter + spread * 2, height: diameter + spread * 2)
    }
}

// MARK: - D-pad

struct DPadCluster: View {
    let input: InputRouter

    private let size: CGFloat = 46

    var body: some View {
        ZStack {
            OverlayButton(label: "", symbol: "chevron.up", button: .up, input: input, diameter: size)
                .offset(y: -size * 0.78)
            OverlayButton(label: "", symbol: "chevron.down", button: .down, input: input, diameter: size)
                .offset(y: size * 0.78)
            OverlayButton(label: "", symbol: "chevron.left", button: .left, input: input, diameter: size)
                .offset(x: -size * 0.78)
            OverlayButton(label: "", symbol: "chevron.right", button: .right, input: input, diameter: size)
                .offset(x: size * 0.78)
        }
        .frame(width: size * 2.8, height: size * 2.8)
    }
}

// MARK: - Shoulders

struct ShoulderCluster: View {
    let input: InputRouter
    let isLeft: Bool
    let hasTriggers: Bool

    var body: some View {
        VStack(spacing: 8) {
            OverlayButton(label: isLeft ? "L" : "R",
                          button: isLeft ? .l : .r,
                          input: input,
                          diameter: 0,
                          width: 86,
                          height: 40)
            if hasTriggers {
                OverlayButton(label: isLeft ? "ZL" : "ZR",
                              button: isLeft ? .zl : .zr,
                              input: input,
                              diameter: 0,
                              width: 86,
                              height: 40)
            }
        }
    }
}

// MARK: - Menu buttons

struct MenuCluster: View {
    let input: InputRouter
    let platform: GamePlatform

    var body: some View {
        HStack(spacing: 10) {
            OverlayButton(label: platform == .nintendoSwitch ? "−" : "SELECT",
                          button: .select,
                          input: input,
                          diameter: 0,
                          width: 64,
                          height: 30)
            OverlayButton(label: "HOME",
                          button: .home,
                          input: input,
                          diameter: 0,
                          width: 64,
                          height: 30)
            OverlayButton(label: platform == .nintendoSwitch ? "+" : "START",
                          button: .start,
                          input: input,
                          diameter: 0,
                          width: 64,
                          height: 30)
        }
    }
}

// MARK: - Button

struct OverlayButton: View {
    let label: String
    var symbol: String? = nil
    let button: PadButton
    let input: InputRouter

    var diameter: CGFloat = 54
    var width: CGFloat = 0
    var height: CGFloat = 0

    @State private var pressed = false

    var body: some View {
        content
            .frame(width: diameter > 0 ? diameter : width,
                   height: diameter > 0 ? diameter : height)
            .background(
                Group {
                    if diameter > 0 {
                        Circle().fill(Color.white.opacity(pressed ? 0.42 : 0.16))
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(pressed ? 0.42 : 0.16))
                    }
                }
            )
            .overlay(
                Group {
                    if diameter > 0 {
                        Circle().strokeBorder(Color.white.opacity(0.38), lineWidth: 1)
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.38), lineWidth: 1)
                    }
                }
            )
            .scaleEffect(pressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.08), value: pressed)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in setPressed(true) }
                    .onEnded { _ in setPressed(false) }
            )
    }

    @ViewBuilder
    private var content: some View {
        if let symbol = symbol {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white.opacity(0.92))
        } else {
            Text(label)
                .font(.system(size: diameter > 0 ? 16 : 11,
                              weight: .heavy,
                              design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .padding(.horizontal, 4)
        }
    }

    private func setPressed(_ isPressed: Bool) {
        guard pressed != isPressed else { return }
        pressed = isPressed
        input.setOverlayButton(button, pressed: isPressed)
    }
}

// MARK: - Layout editor

struct ControlLayoutEditor: View {
    @ObservedObject var store: ControlLayoutStore

    var body: some View {
        Form {
            Section {
                ForEach(ControlCluster.allCases) { cluster in
                    let placement = store.layout.placement(for: cluster)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(cluster.title)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(String(format: "%.2f, %.2f", placement.x, placement.y))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: binding(for: cluster, keyPath: \.x), in: 0.05...0.95)
                            .tint(.cyan)
                        Slider(value: binding(for: cluster, keyPath: \.y), in: 0.05...0.95)
                            .tint(.cyan)
                        HStack(spacing: 12) {
                            Text("Scale")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Slider(value: binding(for: cluster, keyPath: \.scale), in: 0.5...1.6)
                            Text("Opacity")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Slider(value: opacityBinding(for: cluster), in: 0.2...1.0)
                        }
                        .font(.caption)
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Clusters")
            } footer: {
                Text("X and Y are relative to the screen, so the same layout works in portrait and landscape. Changes apply the next time you open a game.")
            }

            Section {
                Button(role: .destructive) {
                    store.reset()
                } label: {
                    Label("Reset to default layout", systemImage: "arrow.counterclockwise")
                }
            }
        }
        .navigationTitle("Touch Layout")
    }

    private func binding(for cluster: ControlCluster,
                         keyPath: WritableKeyPath<ControlPlacement, CGFloat>) -> Binding<Double> {
        Binding(
            get: { Double(store.layout.placement(for: cluster)[keyPath: keyPath]) },
            set: { newValue in
                var placement = store.layout.placement(for: cluster)
                placement[keyPath: keyPath] = CGFloat(newValue)
                store.update(placement, for: cluster)
            }
        )
    }

    private func opacityBinding(for cluster: ControlCluster) -> Binding<Double> {
        Binding(
            get: { store.layout.placement(for: cluster).opacity },
            set: { newValue in
                var placement = store.layout.placement(for: cluster)
                placement.opacity = newValue
                store.update(placement, for: cluster)
            }
        )
    }
}
