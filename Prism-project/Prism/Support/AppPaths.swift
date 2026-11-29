//
//  AppPaths.swift
//  Prism
//
//  Sandbox layout. Everything lives under Documents/ so the user can also
//  manage it from the Files app (UIFileSharingEnabled + LSSupportsOpeningDocumentsInPlace).
//
//  Documents/
//    Games/<uuid>.<ext>     imported ROMs
//    Keys/prod.keys, title.keys, aes_keys.txt
//    Icons/<uuid>.png       generated library artwork
//    Saves/<game-uuid>/     per-game core user data
//    library.json           game library index
//

import Foundation

enum AppPaths {
    static let fm = FileManager.default

    static var documents: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var games: URL { documents.appendingPathComponent("Games", isDirectory: true) }
    static var keys: URL { documents.appendingPathComponent("Keys", isDirectory: true) }
    static var icons: URL { documents.appendingPathComponent("Icons", isDirectory: true) }
    static var saves: URL { documents.appendingPathComponent("Saves", isDirectory: true) }
    static var libraryFile: URL { documents.appendingPathComponent("library.json") }

    /// Creates the sandbox skeleton, marks it as protected + out of iCloud backup.
    static func prepare() {
        for directory in [games, keys, icons, saves] {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            excludeFromBackup(directory)
        }
        // Keys never leave the device and are unreadable while locked.
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete],
                              ofItemAtPath: keys.path)
        for directory in [games, icons, saves] {
            try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                  ofItemAtPath: directory.path)
        }
    }

    static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
