//
//  KeyStore.swift
//  Prism
//
//  User-supplied decryption keys. Prism never ships keys: the user imports the
//  ones dumped from their own console.
//
//  Stored in Documents/Keys with NSFileProtectionComplete and excluded from
//  iCloud backup. Note that UIFileSharingEnabled makes Documents visible in the
//  Files app -- that is what the user asked for, but it means the keys are only
//  as private as the device passcode.
//

import Combine
import Foundation

@MainActor
final class KeyStore: ObservableObject {
    struct KeyFile: Identifiable, Hashable {
        let name: String
        let size: Int64
        let modified: Date
        var id: String { name }
    }

    /// Files the cores actually look for.
    static let recognisedNames: Set<String> = ["prod.keys", "title.keys", "aes_keys.txt"]

    @Published private(set) var files: [KeyFile] = []
    @Published var lastError: String?

    init() {
        AppPaths.prepare()
        refresh()
    }

    func refresh() {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(
            at: AppPaths.keys,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles])) ?? []

        files = contents.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return KeyFile(name: url.lastPathComponent,
                           size: Int64(values?.fileSize ?? 0),
                           modified: values?.contentModificationDate ?? Date.distantPast)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func importKeys(from urls: [URL]) async {
        for url in urls where url.isFileURL {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }

            let name = url.lastPathComponent
            let ext = url.pathExtension.lowercased()
            guard KeyStore.recognisedNames.contains(name) || ["keys", "txt"].contains(ext) else {
                lastError = "“\(name)” is not a key file. Import prod.keys, title.keys or aes_keys.txt."
                continue
            }

            let destination = AppPaths.keys.appendingPathComponent(name)
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: url, to: destination)
                try? FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.complete],
                    ofItemAtPath: destination.path)
            } catch {
                lastError = "Could not import \(name): \(error.localizedDescription)"
            }
        }
        refresh()
    }

    func remove(_ file: KeyFile) {
        try? FileManager.default.removeItem(at: AppPaths.keys.appendingPathComponent(file.name))
        refresh()
    }

    // MARK: - Status

    var hasSwitchKeys: Bool {
        files.contains { $0.name == "prod.keys" }
    }

    var has3DSKeys: Bool {
        files.contains { $0.name == "aes_keys.txt" || $0.name == "prod.keys" }
    }

    func hasKeys(for platform: GamePlatform) -> Bool {
        switch platform {
        case .nintendo3DS: return has3DSKeys
        case .nintendoSwitch: return hasSwitchKeys
        case .nintendoDS: return true
        }
    }

    func summary(for platform: GamePlatform) -> String {
        switch platform {
        case .nintendo3DS:
            return has3DSKeys ? "Encrypted CIA/CCI files can be decrypted." : "Only decrypted .3ds files will load."
        case .nintendoSwitch:
            return hasSwitchKeys ? "prod.keys found." : "prod.keys is required for every retail title."
        case .nintendoDS:
            return "No decryption keys are required for DS games."
        }
    }
}
