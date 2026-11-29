//
//  SettingsView.swift
//  Prism
//

import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var keys: KeyStore
    @EnvironmentObject private var library: GameLibrary
    @EnvironmentObject private var layoutStore: ControlLayoutStore

    @AppStorage("prism.resolutionScale") private var resolutionScale = 1
    @AppStorage("prism.showOverlayControls") private var showOverlayControls = true
    @AppStorage(DeviceBudget.switchPoolDefaultsKey) private var switchGuestPoolGB = 0
    @AppStorage(JITPreferences.enabledDefaultsKey) private var useJIT = true

    @ObservedObject private var gamepads = ControllerManager.shared

    @State private var showKeyPicker = false
    @State private var jit = JITDiagnostics.evaluate()

    var body: some View {
        NavigationStack {
            Form {
                emulationSection
                keysSection
                controlsSection
                controllerSection
                storageSection
                aboutSection
            }
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.04, green: 0.05, blue: 0.08).ignoresSafeArea())
            .navigationTitle("Settings")
            .sheet(isPresented: $showKeyPicker) {
                DocumentPicker(contentTypes: [.plainText, .data]) { urls in
                    Task { await keys.importKeys(from: urls) }
                }
            }
        }
    }

    // MARK: - Sections

    private var emulationSection: some View {
        // One reading per render, taken outside the ViewBuilder so the closure
        // below contains nothing but views. The stepper's range, the value it
        // displays and the footnote explaining the cap all come from these two
        // numbers, so they cannot disagree with each other. The cap is clamped
        // to at least 1 so `1...cap` can never become an empty range, which
        // would trap at runtime.
        let budget = DeviceBudget.current()
        let cap = max(1, min(budget.maximumResolutionScale, 4))
        let scale = resolutionBinding(cappedBy: cap)
        // What the next session will actually use: the probe minus the user's
        // switch. One value feeds the row, the detail line and the adapter.
        let effectiveJIT = jit.respectingUserSwitch(useJIT)
        return Section {
            coreRow(platform: .nintendo3DS)
            coreRow(platform: .nintendoDS)
            coreRow(platform: .nintendoSwitch)

            HStack {
                Label("JIT", systemImage: effectiveJIT.isAvailable ? "bolt.fill" : "bolt.slash")
                Spacer()
                Text(effectiveJIT.shortLabel)
                    .foregroundStyle(effectiveJIT.isAvailable ? .green : .orange)
                    .font(.subheadline.weight(.semibold))
            }
            .contentShape(Rectangle())
            .onTapGesture { jit = JITDiagnostics.evaluate() }

            VStack(alignment: .leading, spacing: 4) {
                Text(effectiveJIT.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Available memory: \(jit.formattedAvailableMemory) · debugger: \(jit.debuggerAttached ? "yes" : "no") · RX mapping: \(jit.executableMappingWorked ? "ok" : "blocked")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Toggle(isOn: $useJIT) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Use JIT when available")
                    Text("Turn this off if a game crashes at launch with JIT. Takes effect the next time a game is opened.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Stepper(value: scale, in: 1...cap) {
                HStack {
                    Text("Internal resolution")
                    Spacer()
                    Text("\(scale.wrappedValue)x")
                        .foregroundStyle(.secondary)
                }
            }

            // How much guest RAM a Switch core reserves. This is the one lever
            // that decides whether a light title can boot on a small phone.
            Picker("Switch guest RAM", selection: $switchGuestPoolGB) {
                Text("Default (core decides)").tag(0)
                Text("1 GB").tag(1)
                Text("2 GB").tag(2)
                Text("3 GB").tag(3)
                Text("4 GB").tag(4)
            }

            Text(DeviceBudget.switchPoolNote(poolBytes: DeviceBudget.switchPoolBytes(gigabytes: switchGuestPoolGB),
                                             availableMemory: budget.availableMemory))
                .font(.caption2)
                .foregroundStyle(.secondary)
        } header: {
            Text("Emulation")
        } footer: {
            Text("Cores are linked at build time. A sideloaded build without a debugger-attached code cache falls back to the interpreter, which is slow but playable for many 3DS titles; Switch titles require JIT."
                 + resolutionCapNote(cap: cap))
        }
    }

    /// The stored preference is left untouched, so the full range comes back on
    /// a cool device with Low Power Mode off.
    private func resolutionBinding(cappedBy cap: Int) -> Binding<Int> {
        Binding(get: { min(max(resolutionScale, 1), cap) },
                set: { resolutionScale = $0 })
    }

    /// Takes the clamped cap the stepper is actually using, so the footnote can
    /// never quote a limit different from the one in force.
    private func resolutionCapNote(cap: Int) -> String {
        guard cap < 4 else { return "" }
        return " This device is capped at \(cap)x: low free memory, Low Power Mode or a warm chassis. The cap follows the device, so the setting itself is kept."
    }

    private func coreRow(platform: GamePlatform) -> some View {
        let available = PRISMEmulatorCore.isCoreAvailable(forPlatform: platform.bridgeValue)
        let coreName = PRISMEmulatorCore.coreDisplayName(forPlatform: platform.bridgeValue)
        return HStack {
            Image(systemName: platform.symbolName)
                .foregroundStyle(platform.badgeColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(platform.displayName)
                    .font(.subheadline.weight(.medium))
                Text(coreName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(available ? "Linked" : "Missing")
                .font(.caption.weight(.bold))
                .foregroundStyle(available ? .green : .secondary)
        }
    }

    private var keysSection: some View {
        Section {
            if keys.files.isEmpty {
                Text("No key files imported.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(keys.files) { file in
                    HStack {
                        Label(file.name, systemImage: "key.fill")
                            .font(.subheadline)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            keys.remove(file)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }

            Button {
                showKeyPicker = true
            } label: {
                Label("Import Keys…", systemImage: "square.and.arrow.down")
            }

            if let keyError = keys.lastError {
                Text(keyError)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 6) {
                keyStatusLine(platform: .nintendo3DS)
                keyStatusLine(platform: .nintendoSwitch)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } header: {
            Text("Decryption Keys")
        } footer: {
            Text("Keys are stored in Documents/Keys with complete file protection and excluded from iCloud backup. Prism ships no keys: import the ones dumped from your own console.")
        }
    }

    private func keyStatusLine(platform: GamePlatform) -> some View {
        HStack(spacing: 6) {
            Image(systemName: keys.hasKeys(for: platform) ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(keys.hasKeys(for: platform) ? .green : .orange)
            Text("\(platform.rawValue): \(keys.summary(for: platform))")
        }
    }

    private var controlsSection: some View {
        Section {
            Toggle("Show on-screen controls", isOn: $showOverlayControls)
            Button {
                layoutStore.reset()
            } label: {
                Label("Reset control layout", systemImage: "arrow.counterclockwise")
            }
            NavigationLink {
                ControlLayoutEditor(store: layoutStore)
            } label: {
                Label("Customize touch layout", systemImage: "hand.draw")
            }
        } header: {
            Text("Controls")
        } footer: {
            Text("MFi, Xbox and PlayStation controllers connect from iOS Settings › Bluetooth. Prism reads them through the GameController framework and merges them with the touch overlay.")
        }
    }

    private var controllerSection: some View {
        Section {
            if gamepads.controllers.isEmpty {
                Text("No controller connected.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(gamepads.controllers) { pad in
                    HStack(spacing: 10) {
                        Image(systemName: pad.symbolName)
                            .foregroundStyle(.cyan)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pad.name)
                                .font(.subheadline.weight(.medium))
                            Text(pad.batteryDescription)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("Connected")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.green)
                    }
                }
            }

            Button {
                gamepads.start()
                gamepads.discover()
            } label: {
                Label("Search for controllers", systemImage: "dot.radiowaves.left.and.right")
            }
        } header: {
            Text("Controller")
        } footer: {
            Text("Pair a PS5 DualSense, Xbox or MFi pad in iOS Settings › Bluetooth; Prism finds it, shows it here and merges it with the touch overlay. Sticks get a small dead zone, L2/R2 work as ZL/ZR.")
        }
    }

    private var storageSection: some View {
        Section {
            HStack {
                Text("Library")
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: library.totalStorageUsed(), countStyle: .file))
                    .foregroundStyle(.secondary)
            }
            Text(AppPaths.documents.path)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        } header: {
            Text("Storage")
        } footer: {
            Text("Documents is browsable from the Files app (On My iPhone › Prism) because UIFileSharingEnabled and LSSupportsOpeningDocumentsInPlace are set.")
        }
    }

    private var aboutSection: some View {
        Section {
            HStack {
                Text("Version")
                Spacer()
                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Bundle ID")
                Spacer()
                Text(Bundle.main.bundleIdentifier ?? "—")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("About")
        } footer: {
            Text("Prism is an emulator front end. It contains no copyrighted code or keys; you must supply your own game files and use the emulation core you build in.")
        }
    }
}
