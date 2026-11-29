//
//  ImportService.swift
//  Prism
//
//  Copies user-picked ROMs into Documents/Games. Nothing is ever downloaded or
//  read from the network: Prism only plays files the user already owns.
//

import Combine
import Foundation
import UIKit

enum ImportError: LocalizedError {
    case unsupportedExtension(String)
    case emptyFile
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedExtension(let ext):
            return "“\(ext)” is not a supported game file. Use .3ds, .cia, .nsp, .xci or .nds."
        case .emptyFile:
            return "The selected file is empty."
        case .copyFailed(let reason):
            return "The file could not be copied: \(reason)"
        }
    }
}

@MainActor
final class ImportService: ObservableObject {
    static let shared = ImportService()

    @Published private(set) var isImporting = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var statusText: String = ""
    @Published var lastError: String?

    private init() {}

    func importGames(from urls: [URL], into library: GameLibrary) async {
        let candidates = urls.filter { $0.isFileURL }
        guard !candidates.isEmpty else { return }

        isImporting = true
        progress = 0
        defer {
            isImporting = false
            statusText = ""
            progress = 0
        }

        for (offset, url) in candidates.enumerated() {
            statusText = "Importing \(url.lastPathComponent)…"
            do {
                let game = try await Self.importOne(url: url) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self = self else { return }
                        let overall = (Double(offset) + fraction) / Double(candidates.count)
                        self.progress = min(1, max(0, overall))
                    }
                }
                library.insert(game)
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    // MARK: - Single file

    nonisolated private static func importOne(
        url: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> GameTitle {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }

        let ext = url.pathExtension.lowercased()
        guard let platform = GamePlatform.platform(forExtension: ext) else {
            throw ImportError.unsupportedExtension(ext)
        }

        let id = UUID()
        let fileName = "\(id.uuidString).\(ext)"
        let destination = AppPaths.games.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: destination)

        let byteCount = try await copyFile(from: url, to: destination, progress: progress)
        guard byteCount > 0 else {
            try? FileManager.default.removeItem(at: destination)
            throw ImportError.emptyFile
        }

        let title = url.deletingPathExtension().lastPathComponent
        let iconName = await MainActor.run {
            GameArtwork.makeIcon(title: title, platform: platform, id: id)
        }

        return GameTitle(id: id,
                         title: title,
                         fileName: fileName,
                         platform: platform,
                         fileSize: byteCount,
                         iconFileName: iconName)
    }

    nonisolated private static func copyFile(
        from source: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Int64 {
        try await Task.detached(priority: .userInitiated) { () -> Int64 in
            let fm = FileManager.default
            guard fm.createFile(atPath: destination.path, contents: nil) else {
                throw ImportError.copyFailed("could not create destination file")
            }
            let input = try FileHandle(forReadingFrom: source)
            let output = try FileHandle(forWritingTo: destination)
            defer {
                try? input.close()
                try? output.close()
            }

            let expected = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                .map { Int64($0) } ?? 1
            let chunkSize = 8 * 1024 * 1024
            var written: Int64 = 0

            while true {
                let data = try input.read(upToCount: chunkSize) ?? Data()
                if data.isEmpty { break }
                try output.write(contentsOf: data)
                written += Int64(data.count)
                progress(min(1, Double(written) / Double(max(expected, 1))))
            }

            try? output.synchronize()
            try? fm.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: destination.path)
            return written
        }.value
    }
}
