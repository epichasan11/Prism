//
//  RootView.swift
//  Prism
//

import SwiftUI

struct RootView: View {
    @EnvironmentObject private var library: GameLibrary

    var body: some View {
        TabView {
            LibraryView()
                .tabItem { Label("Library", systemImage: "square.grid.2x2.fill") }

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
        }
        .onAppear {
            ControllerManager.shared.start()
        }
        .onOpenURL { url in
            // "Open in Prism" from the Files app: import straight away.
            guard url.isFileURL else { return }
            Task { await ImportService.shared.importGames(from: [url], into: library) }
        }
    }
}
