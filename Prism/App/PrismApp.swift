//
//  PrismApp.swift
//  Prism
//

import SwiftUI

@main
struct PrismApp: App {
    @StateObject private var library = GameLibrary()
    @StateObject private var keys = KeyStore()
    @StateObject private var layout = ControlLayoutStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(keys)
                .environmentObject(layout)
                .preferredColorScheme(.dark)
                .tint(.cyan)
        }
    }
}
