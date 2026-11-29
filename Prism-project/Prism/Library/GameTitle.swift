//
//  GameTitle.swift
//  Prism
//

import Foundation
import SwiftUI

enum GamePlatform: String, Codable, CaseIterable, Identifiable {
    case nintendo3DS = "3DS"
    case nintendoSwitch = "Switch"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .nintendo3DS: return "Nintendo 3DS"
        case .nintendoSwitch: return "Nintendo Switch"
        }
    }

    /// Value understood by PRISMEmulatorCore (see PRISMEmulatorBridge.h).
    var bridgeValue: PRISMPlatform {
        switch self {
        case .nintendo3DS: return PRISMPlatform3DS
        case .nintendoSwitch: return PRISMPlatformSwitch
        }
    }

    var fileExtensions: [String] {
        switch self {
        case .nintendo3DS: return ["3ds", "cia"]
        case .nintendoSwitch: return ["nsp", "xci"]
        }
    }

    static func platform(forExtension ext: String) -> GamePlatform? {
        let lowered = ext.lowercased()
        return allCases.first { $0.fileExtensions.contains(lowered) }
    }

    var accentColor: Color {
        switch self {
        case .nintendo3DS: return Color(red: 0.90, green: 0.20, blue: 0.24)
        case .nintendoSwitch: return Color(red: 0.92, green: 0.24, blue: 0.28)
        }
    }

    var badgeColor: Color {
        switch self {
        case .nintendo3DS: return Color(red: 0.98, green: 0.42, blue: 0.35)
        case .nintendoSwitch: return Color(red: 0.36, green: 0.85, blue: 0.78)
        }
    }

    var symbolName: String {
        switch self {
        case .nintendo3DS: return "rectangle.split.2x1.fill"
        case .nintendoSwitch: return "gamecontroller.fill"
        }
    }

    var hasAnalogTriggers: Bool { self == .nintendoSwitch }
    var hasRightStick: Bool { self == .nintendoSwitch }
    /// The 3DS has a resistive touch panel in its lower screen.
    var hasTouchPanel: Bool { self == .nintendo3DS }
}

struct GameTitle: Identifiable, Codable, Hashable {
    var id: UUID
    var title: String
    /// File name inside Documents/Games (not a full path, so the library stays
    /// valid when the sandbox container UUID changes on reinstall).
    var fileName: String
    var platform: GamePlatform
    var fileSize: Int64
    var importedAt: Date
    var lastPlayedAt: Date?
    var playTime: TimeInterval
    var iconFileName: String?

    init(id: UUID = UUID(),
         title: String,
         fileName: String,
         platform: GamePlatform,
         fileSize: Int64,
         importedAt: Date = Date(),
         lastPlayedAt: Date? = nil,
         playTime: TimeInterval = 0,
         iconFileName: String? = nil) {
        self.id = id
        self.title = title
        self.fileName = fileName
        self.platform = platform
        self.fileSize = fileSize
        self.importedAt = importedAt
        self.lastPlayedAt = lastPlayedAt
        self.playTime = playTime
        self.iconFileName = iconFileName
    }

    var romURL: URL { AppPaths.games.appendingPathComponent(fileName) }

    var iconURL: URL? {
        guard let iconFileName = iconFileName else { return nil }
        let url = AppPaths.icons.appendingPathComponent(iconFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var saveDirectory: URL {
        AppPaths.saves.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    var formattedPlayTime: String {
        guard playTime >= 60 else { return "< 1 min" }
        let minutes = Int(playTime) / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours) h" : "\(hours) h \(remainder) min"
    }
}
