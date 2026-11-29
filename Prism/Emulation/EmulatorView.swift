//
//  EmulatorView.swift
//  Prism
//

import SwiftUI
import UIKit

struct EmulatorView: View {
    let game: GameTitle

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var library: GameLibrary
    @EnvironmentObject private var layoutStore: ControlLayoutStore
    @AppStorage("prism.showOverlayControls") private var overlayEnabled = true

    @ObservedObject private var gamepads = ControllerManager.shared
    @StateObject private var session: EmulatorSession
    @State private var showMenu = false
    @State private var overlayVisible = true

    init(game: GameTitle) {
        self.game = game
        _session = StateObject(wrappedValue: EmulatorSession(game: game))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            surface

            // Below the controls on purpose: buttons win their own touches and
            // the panel only sees what lands on the rest of the bottom screen.
            if game.platform.hasTouchPanel && session.status == .running {
                ThreeDSTouchPanel(platform: game.platform, input: InputRouter.shared)
                    .ignoresSafeArea()
            }

            if shouldShowControls {
                VirtualControlsView(platform: game.platform,
                                    layout: layoutStore.layout,
                                    input: InputRouter.shared)
                    .ignoresSafeArea()
            }

            VStack {
                topBar
                Spacer()
                if let notice = session.budgetNotice, session.status == .running {
                    noticeCapsule(notice, systemImage: "thermometer.medium", tint: .yellow)
                }
                if !session.jit.isAvailable && session.status == .running {
                    jitNotice
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            if session.status == .paused || showMenu {
                pauseOverlay
            }

            if case let .failed(reason) = session.status {
                failureOverlay(reason: reason)
            } else if session.status == .coreUnavailable {
                missingCoreOverlay
            } else if session.status == .loading {
                loadingOverlay
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            overlayVisible = overlayEnabled
            session.start()
        }
        .onDisappear {
            InputRouter.shared.clearOverlay()
            session.stop()
        }
        .onChange(of: scenePhase) { phase in
            // Home screen, call, Control Centre: pause instead of running a
            // guest thread the OS is about to suspend behind our back.
            if phase != .active {
                InputRouter.shared.clearOverlay()
                session.pauseForBackground()
            }
        }
    }

    private var shouldShowControls: Bool {
        overlayVisible && (session.status == .running || session.status == .paused)
    }

    // MARK: - Surface

    @ViewBuilder
    private var surface: some View {
        switch session.presentationMode {
        case .layer:
            MetalHostView { layer, size in
                session.attach(layer: layer, size: size)
            }
            .ignoresSafeArea()
        case .cpuFramebuffer:
            MetalEmulatorView(presenter: session.presenter, frameRate: session.hostFrameRate)
                .ignoresSafeArea()
        }
    }

    // MARK: - Chrome

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                close()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.headline)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.black.opacity(0.35)))
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(game.title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                Text(game.platform.displayName)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
            }

            Spacer()

            if let pad = gamepads.primary {
                HStack(spacing: 4) {
                    Image(systemName: pad.symbolName)
                    if let percent = pad.batteryPercent {
                        Text("\(percent)%")
                    }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.black.opacity(0.35)))
                .accessibilityLabel("Controller connected: \(pad.name)")
            }

            if session.status == .running {
                Text(String(format: "%.0f fps", session.fps))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }

            Button {
                setOverlayVisible(!overlayVisible)
            } label: {
                Image(systemName: overlayVisible ? "hand.tap.fill" : "hand.tap")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.black.opacity(0.35)))
            }

            Button {
                showMenu = true
                if session.status == .running { session.togglePause() }
            } label: {
                Image(systemName: "pause.fill")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.black.opacity(0.35)))
            }
        }
        .foregroundStyle(.white)
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.ultraThinMaterial)
                .opacity(0.85)
        )
    }

    private var jitNotice: some View {
        noticeCapsule("No JIT — interpreter mode", systemImage: "bolt.slash.fill", tint: .orange)
    }

    private func noticeCapsule(_ text: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(text)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.black.opacity(0.45)))
        .padding(.bottom, 6)
    }

    // MARK: - Overlays

    private var pauseOverlay: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
                .onTapGesture {
                    showMenu = false
                    session.resumeIfPaused()
                }

            VStack(spacing: 16) {
                Text("Paused")
                    .font(.title3.weight(.bold))

                Text(game.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                VStack(spacing: 10) {
                    Button {
                        showMenu = false
                        session.resumeIfPaused()
                    } label: {
                        Label("Resume", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)

                    Button {
                        session.restart()
                        showMenu = false
                        session.resumeIfPaused()
                    } label: {
                        Label("Restart core", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Toggle("Show touch controls", isOn: Binding(
                        get: { overlayVisible },
                        set: { setOverlayVisible($0) }
                    ))
                    .padding(.top, 4)

                    if !session.logTail.isEmpty {
                        ScrollView {
                            Text(session.logTail)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 80)
                    }
                }

                Button {
                    close()
                } label: {
                    Text("Close Game")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.red)
                }
            }
            .foregroundStyle(.white)
            .padding(22)
            .frame(maxWidth: 340)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color(red: 0.09, green: 0.10, blue: 0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )
            .padding(24)
        }
    }

    private func failureOverlay(reason: String) -> some View {
        messageCard(title: "Emulation stopped",
                    body: reason,
                    actionTitle: "Back to Library",
                    action: { close() })
    }

    private var missingCoreOverlay: some View {
        messageCard(
            title: "\(session.coreName) is not linked",
            body: game.platform == .nintendo3DS
                ? "Azahar was not loaded from Prism.app/Frameworks/azahar_libretro.dylib. Rebuild with Scripts/fetch-azahar.sh (the CI workflow runs it automatically) and make sure the sideload tool re-signs the embedded dylib with the same certificate as the app."
                : (game.platform == .nintendoDS
                    ? "melonDS DS was not loaded from Prism.app/Frameworks/melondsds_libretro.dylib. Rebuild with Scripts/fetch-melonds.sh (the CI workflow runs it automatically) and make sure the sideload tool re-signs the embedded dylib with the same certificate as the app."
                    : "This build has no \(game.platform.displayName) core compiled in. Vendor the core into Vendor/, enable its PRISM_HAS_* flag in project.yml and rebuild. See Prism/Core/README.md for the exact integration points."),
            actionTitle: "Back to Library",
            action: { close() }
        )
    }

    private var loadingOverlay: some View {
        VStack(spacing: 14) {
            ProgressView()
                .tint(.cyan)
            Text("Loading \(game.title)…")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
        }
        .padding(26)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(Color.black.opacity(0.6)))
    }

    private func messageCard(title: String,
                             body: String,
                             actionTitle: String,
                             action: @escaping () -> Void) -> some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(body)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
            }
            .padding(22)
            .frame(maxWidth: 360)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(red: 0.09, green: 0.10, blue: 0.14)))
            .padding(24)
        }
    }

    // MARK: - Actions

    private func setOverlayVisible(_ visible: Bool) {
        overlayVisible = visible
        if !visible { InputRouter.shared.clearOverlay() }
    }

    private func close() {
        library.markPlayed(game, seconds: session.playDuration)
        InputRouter.shared.clearOverlay()
        session.stop()
        dismiss()
    }
}
