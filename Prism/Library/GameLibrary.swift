//
//  GameLibrary.swift
//  Prism
//
//  JSON-backed library index. The index is the single source of truth for the
//  grid; ROMs themselves are just files in Documents/Games.
//

import Combine
import Foundation

@MainActor
final class GameLibrary: ObservableObject {
    @Published private(set) var games: [GameTitle] = []
    @Published var lastError: String?

    init() {
        AppPaths.prepare()
        load()
        // Games copied into Documents/Games (Files app, Finder) never went
        // through ImportService. Adopt them on launch, so the grid really shows
        // every game that is on the device.
        _ = rescanDisk()
    }

    var sortedGames: [GameTitle] {
        games.sorted { lhs, rhs in
            let left = lhs.lastPlayedAt ?? lhs.importedAt
            let right = rhs.lastPlayedAt ?? rhs.importedAt
            return left > right
        }
    }

    // MARK: - Persistence

    func load() {
        guard let data = try? Data(contentsOf: AppPaths.libraryFile) else {
            games = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            games = try decoder.decode([GameTitle].self, from: data)
        } catch {
            lastError = "Library index could not be read: \(error.localizedDescription)"
            games = []
        }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(games)
            try data.write(to: AppPaths.libraryFile, options: [.atomic])
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: AppPaths.libraryFile.path)
        } catch {
            lastError = "Library index could not be saved: \(error.localizedDescription)"
        }
    }

    // MARK: - Disk scan

    /// Brings the index in line with Documents/Games: drops entries whose ROM
    /// disappeared and adopts game files that are already on disk. Returns how
    /// many files were adopted.
    ///
    /// Imported ROMs keep their generated `<uuid>.<ext>` name, so a title can
    /// only be recovered for files the user named themselves; a bare UUID is
    /// shown as "Recovered Game" instead of 36 hex characters.
    @discardableResult
    func rescanDisk() -> Int {
        let fileManager = FileManager.default
        guard let urls = try? fileManager.contentsOfDirectory(
            at: AppPaths.games,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else {
            // An unreadable folder is not an empty folder: keep the index.
            return 0
        }

        let onDisk = Set(urls.map(\.lastPathComponent))
        var changed = false

        let before = games.count
        games.removeAll { !onDisk.contains($0.fileName) }
        if games.count != before { changed = true }

        var known = Set(games.map(\.fileName))
        var adopted = 0

        for url in urls {
            let fileName = url.lastPathComponent
            guard !known.contains(fileName),
                  let platform = GamePlatform.platform(forExtension: url.pathExtension) else { continue }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let size = Int64(values?.fileSize ?? 0)
            guard size > 0 else { continue }

            let title = Self.title(forStoredFileName: url.deletingPathExtension().lastPathComponent)
            // No artwork is generated here: the card falls back to its monogram
            // tile, which keeps the library model free of UIKit.
            games.insert(GameTitle(title: title,
                                   fileName: fileName,
                                   platform: platform,
                                   fileSize: size),
                         at: 0)
            known.insert(fileName)
            adopted += 1
            changed = true
        }

        if changed { persist() }
        return adopted
    }

    /// Async wrapper so SwiftUI's pull-to-refresh action can call this without
    /// an explicit actor hop of its own.
    func rescan() async {
        _ = rescanDisk()
    }

    private static func title(forStoredFileName name: String) -> String {
        let uuidLength = 36
        if name.count > uuidLength, UUID(uuidString: String(name.prefix(uuidLength))) != nil {
            let remainder = String(name.dropFirst(uuidLength))
                .trimmingCharacters(in: CharacterSet(charactersIn: "-_ "))
            return remainder.isEmpty ? "Recovered Game" : remainder
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Recovered Game" : trimmed
    }

    // MARK: - Mutation

    func insert(_ game: GameTitle) {
        games.removeAll { $0.id == game.id }
        games.insert(game, at: 0)
        persist()
    }

    func rename(_ game: GameTitle, to newTitle: String) {
        guard let index = games.firstIndex(where: { $0.id == game.id }) else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        games[index].title = trimmed
        persist()
    }

    func delete(_ game: GameTitle) {
        try? FileManager.default.removeItem(at: game.romURL)
        try? FileManager.default.removeItem(at: game.saveDirectory)
        if let iconFileName = game.iconFileName {
            try? FileManager.default.removeItem(at: AppPaths.icons.appendingPathComponent(iconFileName))
        }
        games.removeAll { $0.id == game.id }
        persist()
    }

    func markPlayed(_ game: GameTitle, seconds: TimeInterval) {
        guard let index = games.firstIndex(where: { $0.id == game.id }) else { return }
        games[index].lastPlayedAt = Date()
        games[index].playTime += max(0, seconds)
        persist()
    }

    func totalStorageUsed() -> Int64 {
        games.reduce(0) { $0 + $1.fileSize }
    }
}
